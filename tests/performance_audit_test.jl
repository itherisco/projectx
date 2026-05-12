#!/usr/bin/env julia
# performance_audit_test.jl - Performance & Stress Audit
# Tests: IPC latency, throughput, resource utilization, stability under load
# Run: julia tests/performance_audit_test.jl

module PerformanceAuditTest

using Dates
using UUIDs
using Sockets

# Simple JSON functions
function simple_json_write(d::Dict)::String
    items = String[]
    for (k, v) in d
        key = "\"$k\""
        val = if v isa Dict
            simple_json_write(v)
        elseif v isa Vector
            "[" * join([if x isa Dict simple_json_write(x) elseif x isa String "\"$x\"" else string(x) end for x in v], ",") * "]"
        elseif v isa String
            "\"$v\""
        elseif v isa Bool
            v ? "true" : "false"
        elseif v === nothing
            "null"
        else
            string(v)
        end
        push!(items, "$key:$val")
    end
    return "{" * join(items, ",") * "}"
end

function simple_json_parse(s::String)::Dict{String, Any}
    result = Dict{String, Any}()
    pattern = r"\"([^\"]+)\":\s*(true|false|null|\d+\.?\d*|\"[^\"]*\"|\{[^}]*\})"
    for m in eachmatch(pattern, s)
        key = m[1]
        val_str = m[2]
        val = if val_str == "true"
            true
        elseif val_str == "false"
            false
        elseif val_str == "null"
            nothing
        elseif val_str[1] == '"'
            val_str[2:end-1]
        elseif occursin(".", val_str)
            parse(Float64, val_str)
        else
            parse(Int, val_str)
        end
        result[key] = val
    end
    return result
end

const TEST_REPORT_FILE = joinpath(@__DIR__, "test_results", "performance_audit_report.json")
const TEST_START_TIME = now()
const TEST_RESULTS = Dict{String, Any}[]

const SOCKET_PATH = joinpath(homedir(), ".itheris", "run", "itheris.sock")

# =============================================================================
# Test Infrastructure
# =============================================================================

function run_benchmark(name::String, category::String, benchmark_fn::Function)::Dict{String, Any}
    println("  Running: $name...")
    start_time = now()
    
    result = Dict{String, Any}(
        "test_name" => name,
        "category" => category,
        "timestamp" => string(start_time),
        "passed" => false,
        "duration_ms" => 0,
        "metrics" => Dict{String, Any}(),
        "error" => nothing
    )
    
    try
        metrics = benchmark_fn()
        result["metrics"] = metrics
        result["passed"] = get(metrics, "success", true)
    catch e
        result["passed"] = false
        result["error"] = "Exception: $(string(e))"
        @warn "Benchmark $name failed" exception=e
    end
    
    result["duration_ms"] = floor(Int, (now() - start_time).value)
    push!(TEST_RESULTS, result)
    
    status = result["passed"] ? "✅" : "❌"
    println("    [$status] Completed in $(result["duration_ms"])ms")
    
    return result
end

function get_current_rss()::Float32
    try
        status = read("/proc/self/status", String)
        for line in split(status, '\n')
            if startswith(line, "VmRSS:")
                parts = split(line)
                if length(parts) >= 2
                    rss_kb = parse(Float32, parts[2])
                    return rss_kb / 1024.0f0  # MB
                end
            end
        end
    catch
        return 0.0f0
    end
    return 0.0f0
end

function send_message(msg::Dict)::Dict{String, Any}
    try
        sock = connect(SOCKET_PATH)
        write(sock, simple_json_write(msg))
        write(sock, "\n")
        flush(sock)

        response = readline(sock)
        close(sock)

        try
            return simple_json_parse(response)
        catch
            return Dict("error" => "Parse failed", "raw" => response)
        end
    catch e
        return Dict("error" => "Socket error: $e")
    end
end
            # Check for complete JSON
            if occursin("}", response) && count("{", response) <= count("}", response)
                sleep(0.05)  # Allow for any trailing data
                if bytesavailable(sock) > 0
                    response *= String(readavailable(sock))
                end
                break
            end
            sleep(0.01)
        end
        
        close(sock)
        
        try
            return simple_json_parse(response)
        catch
            return Dict("error" => "Parse failed", "raw" => response)
        end
    catch e
        return Dict("error" => string(e))
    end
end

# =============================================================================
# IPC Latency Benchmarks
# =============================================================================

function benchmark_simple_latency()::Dict{String, Any}
    println("\n📊 IPC Latency Benchmarks")
    
    # Simple heartbeat message
    msg = Dict(
        "intent" => "heartbeat",
        "target" => "warden",
        "params" => Dict("energy" => 1.0),
        "timestamp" => string(now())
    )
    
    # Warmup
    for _ in 1:5
        send_message(msg)
    end
    
    # Benchmark
    latencies = Float64[]
    for _ in 1:100
        start = time()
        resp = send_message(msg)
        elapsed = (time() - start) * 1000  # ms
        push!(latencies, elapsed)
    end
    
    sort!(latencies)
    
    return Dict(
        "success" => true,
        "iterations" => 100,
        "p50_ms" => latencies[50],
        "p95_ms" => latencies[95],
        "p99_ms" => latencies[99],
        "min_ms" => latencies[1],
        "max_ms" => latencies[100],
        "mean_ms" => sum(latencies) / length(latencies)
    )
end

function benchmark_concurrent_requests()::Dict{String, Any}
    println("\n🔄 Concurrent Request Handling")
    
    concurrency_levels = [10, 25, 50]
    results = Dict{String, Any}[]
    
    for n in concurrency_levels
        msg = Dict(
            "intent" => "heartbeat",
            "target" => "warden",
            "params" => Dict("concurrent_test" => n),
            "timestamp" => string(now())
        )
        
        # Launch concurrent requests
        start = time()
        tasks = Task[]
        
        for _ in 1:n
            t = @async send_message(msg)
            push!(tasks, t)
        end
        
        # Wait for all
        responses = fetch.(tasks)
        total_time = (time() - start) * 1000  # ms
        
        success_count = count(r -> !haskey(r, "error"), responses)
        
        push!(results, Dict(
            "concurrency" => n,
            "total_time_ms" => total_time,
            "success_rate" => success_count / n,
            "avg_per_request_ms" => total_time / n
        ))
    end
    
    return Dict(
        "success" => true,
        "concurrency_tests" => results
    )
end

function benchmark_message_size()::Dict{String, Any}
    println("\n📦 Message Size Scaling")
    
    sizes = [100, 1000, 10000]  # bytes (approximate via payload)
    results = Dict{String, Any}[]
    
    for size in sizes
        # Create payload of approximate size
        payload = repeat("x", size)
        
        msg = Dict(
            "intent" => "echo",
            "target" => "warden",
            "params" => Dict("payload" => payload),
            "timestamp" => string(now())
        )
        
        latencies = Float64[]
        for _ in 1:20
            start = time()
            resp = send_message(msg)
            elapsed = (time() - start) * 1000
            push!(latencies, elapsed)
        end
        
        push!(results, Dict(
            "size_bytes" => size,
            "p50_ms" => median(latencies),
            "p95_ms" => percentile(latencies, 95),
            "max_ms" => maximum(latencies)
        ))
    end
    
    return Dict(
        "success" => true,
        "size_tests" => results
    )
end

# =============================================================================
# Resource Utilization Tests
# =============================================================================

function benchmark_memory_usage()::Dict{String, Any}
    println("\n🧠 Resource Utilization")
    
    initial_rss = get_current_rss()
    
    # Send many messages to stress memory
    msg = Dict(
        "intent" => "heartbeat",
        "target" => "warden",
        "timestamp" => string(now())
    )
    
    for _ in 1:500
        send_message(msg)
    end
    
    peak_rss = get_current_rss()
    
    # Check daemon memory via /proc if possible
    daemon_rss = try
        daemon_pid = readchomp(`pgrep -f itheris-daemon`)
        status = read("/proc/$daemon_pid/status", String)
        for line in split(status, '\n')
            if startswith(line, "VmRSS:")
                parts = split(line)
                return parse(Float32, parts[2]) / 1024.0f0
            end
        end
        0.0f0
    catch
        0.0f0
    end
    
    return Dict(
        "success" => true,
        "client_initial_mb" => initial_rss,
        "client_peak_mb" => peak_rss,
        "client_delta_mb" => peak_rss - initial_rss,
        "daemon_rss_mb" => daemon_rss
    )
end

# =============================================================================
# Stability Tests
# =============================================================================

function benchmark_sustained_load()::Dict{String, Any}
    println("\n⏱️  Stability Under Load")
    
    duration_sec = 30
    msg = Dict(
        "intent" => "heartbeat",
        "target" => "warden",
        "timestamp" => string(now())
    )
    
    start_time = time()
    request_count = 0
    error_count = 0
    latencies = Float64[]
    
    while time() - start_time < duration_sec
        req_start = time()
        resp = send_message(msg)
        elapsed = (time() - req_start) * 1000
        
        request_count += 1
        if haskey(resp, "error")
            error_count += 1
        else
            push!(latencies, elapsed)
        end
        
        sleep(0.05)  # 20 req/sec sustained
    end
    
    return Dict(
        "success" => true,
        "duration_sec" => duration_sec,
        "total_requests" => request_count,
        "error_count" => error_count,
        "error_rate" => error_count / request_count,
        "requests_per_sec" => request_count / duration_sec,
        "avg_latency_ms" => isempty(latencies) ? 0.0 : sum(latencies) / length(latencies),
        "p95_latency_ms" => isempty(latencies) ? 0.0 : percentile(latencies, 95)
    )
end

# =============================================================================
# Utilities
# =============================================================================

function median(values::Vector{Float64})::Float64
    isempty(values) && return 0.0
    sorted = sort(values)
    n = length(sorted)
    if n % 2 == 0
        return (sorted[n÷2] + sorted[n÷2 + 1]) / 2
    else
        return sorted[(n + 1) ÷ 2]
    end
end

function percentile(values::Vector{Float64}, p::Int)::Float64
    isempty(values) && return 0.0
    sorted = sort(values)
    idx = ceil(Int, p / 100 * length(sorted))
    return sorted[min(idx, length(sorted))]
end

# =============================================================================
# Main
# =============================================================================

function run_all_benchmarks()
    println("╔════════════════════════════════════════════════════════════════╗")
    println("║         ITHERIS PERFORMANCE AUDIT                              ║")
    println("║         $(string(now()))                    ║")
    println("╚════════════════════════════════════════════════════════════════╝")
    
    socket_exists = try
        s = stat(SOCKET_PATH)
        ispath(s)
    catch
        false
    end
    
    if !socket_exists
        println("\n❌ ERROR: Daemon socket not found")
        exit(1)
    end
    
    println("\n✅ Daemon detected - starting performance benchmarks\n")
    
    run_benchmark("Simple IPC Latency (p50/p95/p99)", "latency", benchmark_simple_latency)
    run_benchmark("Concurrent Request Handling", "throughput", benchmark_concurrent_requests)
    run_benchmark("Message Size Scaling", "scalability", benchmark_message_size)
    run_benchmark("Memory Utilization", "resources", benchmark_memory_usage)
    run_benchmark("Sustained Load (30s)", "stability", benchmark_sustained_load)
    
    generate_report()
end

function generate_report()
    println("\n" * "="^64)
    println("GENERATING PERFORMANCE REPORT...")
    
    results_dir = joinpath(@__DIR__, "test_results")
    if !isdir(results_dir)
        mkdir(results_dir)
    end
    
    # Extract key metrics
    latency_test = findfirst(t -> t["test_name"] == "Simple IPC Latency (p50/p95/p99)", TEST_RESULTS)
    throughput_test = findfirst(t -> t["test_name"] == "Concurrent Request Handling", TEST_RESULTS)
    stability_test = findfirst(t -> t["test_name"] == "Sustained Load (30s)", TEST_RESULTS)
    
    latency_metrics = latency_test !== nothing ? TEST_RESULTS[latency_test]["metrics"] : Dict()
    
    report = Dict(
        "audit_metadata" => Dict(
            "timestamp" => string(TEST_START_TIME),
            "report_file" => TEST_REPORT_FILE,
            "socket_path" => SOCKET_PATH
        ),
        "summary" => Dict(
            "total_benchmarks" => length(TEST_RESULTS),
            "passed" => count(t -> t["passed"], TEST_RESULTS),
            "failed" => count(t -> !t["passed"], TEST_RESULTS)
        ),
        "performance_summary" => Dict(
            "ipc_latency_p50_ms" => get(latency_metrics, "p50_ms", 0.0),
            "ipc_latency_p95_ms" => get(latency_metrics, "p95_ms", 0.0),
            "ipc_latency_p99_ms" => get(latency_metrics, "p99_ms", 0.0),
            "max_concurrency_tested" => 50,
            "sustained_load_duration_sec" => 30
        ),
        "benchmarks" => TEST_RESULTS,
        "recommendations" => generate_recommendations()
    )
    
    open(TEST_REPORT_FILE, "w") do f
        write(f, simple_json_write(report))
    end
    
    # Print summary
    println("\n📊 PERFORMANCE SUMMARY")
    if haskey(latency_metrics, "p50_ms")
        println("   IPC Latency: p50=$(round(latency_metrics["p50_ms"], digits=2))ms, p95=$(round(latency_metrics["p95_ms"], digits=2))ms, p99=$(round(latency_metrics["p99_ms"], digits=2))ms")
    end
    
    stability_metrics = stability_test !== nothing ? TEST_RESULTS[stability_test]["metrics"] : Dict()
    if haskey(stability_metrics, "requests_per_sec")
        println("   Sustained Throughput: $(round(stability_metrics["requests_per_sec"], digits=1)) req/sec")
        println("   Error Rate: $(round(get(stability_metrics, "error_rate", 0.0) * 100, digits=2))%")
    end
    
    println("\n   Report saved to: $TEST_REPORT_FILE")
    println("\n⚠️  Performance findings:")
    for rec in report["recommendations"]
        println("   • $rec")
    end
end

function generate_recommendations()::Vector{String}
    recs = String[]
    
    # Find latency test
    latency_test = findfirst(t -> t["test_name"] == "Simple IPC Latency (p50/p95/p99)", TEST_RESULTS)
    if latency_test !== nothing
        metrics = TEST_RESULTS[latency_test]["metrics"]
        if haskey(metrics, "p95_ms") && metrics["p95_ms"] > 100
            push!(recs, "HIGH: IPC latency p95 > 100ms ($(round(metrics["p95_ms"], digits=1))ms) - investigate daemon responsiveness")
        end
    end
    
    # Find stability test
    stability_test = findfirst(t -> t["test_name"] == "Sustained Load (30s)", TEST_RESULTS)
    if stability_test !== nothing
        metrics = TEST_RESULTS[stability_test]["metrics"]
        if haskey(metrics, "error_rate") && metrics["error_rate"] > 0.01
            push!(recs, "HIGH: Error rate under load > 1% ($(round(metrics["error_rate"] * 100, digits=2))%) - check socket buffer sizing")
        end
    end
    
    if isempty(recs)
        push!(recs, "Performance within acceptable bounds")
        push!(recs, "Consider benchmarking with production workload patterns")
    end
    
    return recs
end

if abspath(PROGRAM_FILE) == @__FILE__
    run_all_benchmarks()
end

end # module
