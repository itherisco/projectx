# Neural Operations Performance Benchmarks
# Establishes baselines for core neural operations in the ITHERIS system

using Test
using Dates
using Random
using Statistics
using JSON3

println("="^70)
println("NEURAL OPERATIONS PERFORMANCE BENCHMARKS")
println("="^70)
println("Julia version: $(VERSION)")
println("Timestamp: $(now())")
println("="^70)

# Import the brain module
const BRAIN_MODULE_PATH = joinpath(dirname(@__DIR__), "adaptive-kernel", "brain", "itheris_core", "itheris_core_v2.jl")

module NeuralBenchmarks

using Dates
using Random
using Statistics

export run_benchmarks, BenchmarkResult

struct BenchmarkResult
    name::String
    iterations::Int
    total_time::Float64
    avg_time::Float64
    min_time::Float64
    max_time::Float64
    ops_per_sec::Float64
end

function run_benchmark(name::String, fn, iterations::Int=1000)
    times = Float64[]
    
    for i in 1:iterations
        start = time()
        fn()
        push!(times, time() - start)
    end
    
    total = sum(times)
    avg = total / iterations
    min_t = minimum(times)
    max_t = maximum(times)
    ops_per_sec = iterations / total
    
    return BenchmarkResult(name, iterations, total, avg, min_t, max_t, ops_per_sec)
end

end # module NeuralBenchmarks

using .NeuralBenchmarks

# ============================================================================
# Benchmark Categories
# ============================================================================

println("\n>>> Running Neural Operation Benchmarks...")

results = BenchmarkResult[]

# Benchmark 1: Random Number Generation (Activation Simulation)
println("\n[Benchmark 1] Activation Simulation (Random Number Gen)")
let
    result = NeuralBenchmarks.run_benchmark("Activation Simulation", () -> rand())
    push!(results, result)
    println("  Iterations: $(result.iterations)")
    println("  Total time: $(round(result.total_time, digits=4))s")
    println("  Avg time: $(round(result.avg_time * 1000, digits=4))ms")
    println("  Throughput: $(round(result.ops_per_sec, digits=1)) ops/sec")
end

# Benchmark 2: Neural Layer Forward Pass (Small Network)
println("\n[Benchmark 2] Neural Layer Forward Pass (Small)")
let
    weights = randn(64, 74)
    bias = zeros(64)
    
    result = NeuralBenchmarks.run_benchmark("Small Neural Layer", () -> begin
        input = randn(74)
        output = weights * input .+ bias
        relu.(output)
    end, 1000)
    push!(results, result)
    println("  Iterations: $(result.iterations)")
    println("  Throughput: $(round(result.ops_per_sec, digits=1)) ops/sec")
end

# Benchmark 3: Neural Layer Forward Pass (Large Network)
println("\n[Benchmark 3] Neural Layer Forward Pass (Large)")
let
    weights = randn(256, 128)
    bias = zeros(256)
    
    result = NeuralBenchmarks.run_benchmark("Large Neural Layer", () -> begin
        input = randn(128)
        output = weights * input .+ bias
        relu.(output)
    end, 1000)
    push!(results, result)
    println("  Iterations: $(result.iterations)")
    println("  Throughput: $(round(result.ops_per_sec, digits=1)) ops/sec")
end

# Benchmark 4: JSON Serialization (Experience Recording)
println("\n[Benchmark 4] JSON Serialization (Experience)")
let
    test_data = Dict(
        "prompt" => "test prompt with some length",
        "action" => "test_action",
        "result" => "test output",
        "success" => true,
        "metadata" => Dict("key" => "value", "number" => 42)
    )
    
    result = NeuralBenchmarks.run_benchmark("JSON Serialization", () -> begin
        JSON3.write(test_data)
    end, 1000)
    push!(results, result)
    println("  Iterations: $(result.iterations)")
    println("  Throughput: $(round(result.ops_per_sec, digits=1)) ops/sec")
end

# Benchmark 5: DateTime Operations
println("\n[Benchmark 5] DateTime Operations")
let
    result = NeuralBenchmarks.run_benchmark("DateTime Format", () -> begin
        Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
    end, 10000)
    push!(results, result)
    println("  Iterations: $(result.iterations)")
    println("  Throughput: $(round(result.ops_per_sec, digits=1)) ops/sec")
end

# Benchmark 6: Memory Allocation Patterns
println("\n[Benchmark 6] Memory Allocation (Struct Creation)")
let
    result = NeuralBenchmarks.run_benchmark("Memory Allocation", () -> begin
        struct TestStruct
            a::Int
            b::Float64
            c::String
        end
        TestStruct(1, 2.0, "test")
    end, 10000)
    push!(results, result)
    println("  Iterations: $(result.iterations)")
    println("  Throughput: $(round(result.ops_per_sec, digits=1)) ops/sec")
end

# Benchmark 7: Vector Operations (Perception Encoding)
println("\n[Benchmark 7] Vector Operations (Perception Encoding)")
let
    inputs = [rand() for _ in 1:10]
    
    result = NeuralBenchmarks.run_benchmark("Vector Normalization", () -> begin
        v = Float32.(inputs)
        v ./ maximum(v)
    end, 10000)
    push!(results, result)
    println("  Iterations: $(result.iterations)")
    println("  Throughput: $(round(result.ops_per_sec, digits=1)) ops/sec")
end

# ============================================================================
# Summary
# ============================================================================

println("\n" * "="^70)
println("BENCHMARK RESULTS SUMMARY")
println("="^70)

println("\n| Benchmark Name | Ops/sec | Avg Time (ms) |")
println("|---------------|---------|---------------|")
for r in results
    println("| $(r.name) | $(round(r.ops_per_sec, digits=1)) | $(round(r.avg_time * 1000, digits=4)) |")
end

println("\n" * "="^70)
println("BASELINE ESTABLISHMENT COMPLETE")
println("="^70)

# Write results to file
open("neural_benchmark_results.txt", "w") do f
    write(f, "Neural Operations Benchmark Results\n")
    write(f, "==================================\n")
    write(f, "Julia version: $VERSION\n")
    write(f, "Timestamp: $(now())\n\n")
    for r in results
        write(f, "$(r.name): $(round(r.ops_per_sec, digits=1)) ops/sec\n")
    end
end

println("\nResults saved to: neural_benchmark_results.txt")