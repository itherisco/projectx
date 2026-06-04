#!/usr/bin/env julia
# run_dream_benchmark.jl - Dream Cycle Memory Benchmark
# Triggers the Oneiric Dream Cycle and measures memory usage under 1GB heap constraint.

using Pkg
Pkg.activate("adaptive-kernel")

using JSON
using Dates
using Sys

# Include required modules directly (no heavy package deps needed beyond stdlib)
include(joinpath(@__DIR__, "adaptive-kernel", "kernel", "ipc", "SocketConnector.jl"))
using .SocketConnector
include(joinpath(@__DIR__, "adaptive-kernel", "cognition", "oneiric", "OneiricWardenIntegration.jl"))
using .OneiricWardenIntegration
include(joinpath(@__DIR__, "adaptive-kernel", "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

# ============================================================================
# CONFIGURATION
# ============================================================================
const BENCHMARK_DURATION_SECS = 300  # 5 minutes default
const BATCH_SIZE = 50
const MEMORY_THRESHOLD_MB = 950  # Abort if approaching 1GB limit

# ============================================================================
# MEMORY PROFILING UTILITIES
# ============================================================================

function get_memory_usage_mb()
    total = Sys.total_memory()
    free = Sys.free_memory()
    used = total - free
    return (used / 1024^2, total / 1024^2, free / 1024^2)
end

function log_memory_snapshot(label::String)
    used_mb, total_mb, free_mb = get_memory_usage_mb()
    println("[$(label)] Memory: used=$(round(used_mb; digits=1))MB total=$(round(total_mb; digits=1))MB free=$(round(free_mb; digits=1))MB")
    return used_mb
end

function check_memory_threshold(limit_mb::Real)
    used_mb, _, _ = get_memory_usage_mb()
    if used_mb > limit_mb
        @error "Memory threshold reached" used_mb=used_mb limit_mb=limit_mb
        return true
    end
    return false
end

# ============================================================================
# MAIN BENCHMARK LOOP
# ============================================================================

function main()
    # Parse command line arguments
    duration = BENCHMARK_DURATION_SECS
    batch_size = BATCH_SIZE
    memory_limit = MEMORY_THRESHOLD_MB
    
    for arg in ARGS
        if arg == "--help" || arg == "-h"
            println("Usage: julia run_dream_benchmark.jl [--duration SECONDS] [--batch-size N] [--memory-limit MB]")
            println("  --duration SECONDS    Total benchmark duration (default: 300)")
            println("  --batch-size N        Experiences per dream cycle (default: 50)")
            println("  --memory-limit MB     Abort threshold in MB (default: 950)")
            exit(0)
        elseif startswith(arg, "--duration=")
            duration = parse(Int, split(arg, "=")[2])
        elseif startswith(arg, "--batch-size=")
            batch_size = parse(Int, split(arg, "=")[2])
        elseif startswith(arg, "--memory-limit=")
            memory_limit = parse(Int, split(arg, "=")[2])
        end
    end

    println("="^60)
    println("ITHERIS Dream Cycle Memory Benchmark")
    println("  Duration: $(duration)s")
    println("  Batch size: $(batch_size) experiences/cycle")
    println("  Memory limit: $(memory_limit)MB")
    println("  Heap constraint: --heap-size-hint=1G")
    println("="^60)

    # Initialize Hippocampus
    println("\n[HIPPO] Initializing Hippocampus...")
    try
        db_path = SQLiteMemory.DEFAULT_DB_PATH
        mkpath(dirname(db_path))
        SQLiteMemory.init_memory_db(db_path)
        println("[HIPPO] Database ready at $db_path")
    catch e
        @error "Failed to initialize Hippocampus" error=e
        exit(1)
    end

    # Initialize Oneiric Warden state (create once, reuse)
    println("\n[ONEIRIC] Initializing Oneiric Warden Integration...")
    state = create_oneiric_warden_state(;
        activation_threshold=0.20,
        max_operations_per_day=50,
        enable_monitoring=false
    )
    println("[ONEIRIC] State created")

    # --- PHASE 1: IPC BRIDGE VALIDATION ---
    println("\n" * "="^60)
    println("PHASE 1: IPC Bridge Validation")
    println("="^60)
    
    socket_state = SocketConnector.SocketState()
    dream_action = Dict(
        "intent" => "user_message",
        "target" => "dream_cycle_trigger",
        "params" => Dict(
            "command" => "trigger_dream_cycle",
            "benchmark_mode" => true,
            "batch_size" => batch_size
        ),
        "requested_by" => "benchmark_runner"
    )
    
    println("[PHASE1] Sending dream cycle trigger via IPC...")
    start_probe = time()
    
    try
        response = SocketConnector.send_action(dream_action, socket_state)
        probe_latency = (time() - start_probe) * 1000
        println("[PHASE1] Response received in $(round(probe_latency; digits=1))ms")
        println("[PHASE1] Status: $(get(response, "status", "unknown"))")
        if get(response, "status", "") == "sanctioned"
            println("[PHASE1] ✓ IPC bridge validated - Warden sanctioned dream cycle trigger")
        else
            println("[PHASE1] ✗ Warden response not sanctioned: $(get(response, "error", "no error"))")
        end
    catch e
        println("[PHASE1] ✗ IPC communication failed: $e")
    end

    # --- PHASE 2: DREAM CYCLE BENCHMARK ---
    println("\n" * "="^60)
    println("PHASE 2: Dream Cycle Memory Benchmark")
    println("="^60)
    
    total_cycles = 0
    successful_cycles = 0
    total_aborted = 0
    start_benchmark = time()
    
    while (time() - start_benchmark) < duration
        cycle_start = time()
        println("\n[CYCLE $total_cycles] Starting dream cycle...")
        
        # Fetch experiences from Hippocampus
        experiences = Experience[]
        try
            experiences = SQLiteMemory.getRecentExperiences(batch_size)
            println("[HIPPO] Retrieved $(length(experiences)) recent experiences")
        catch e
            @warn "Failed to query Hippocampus" error=e
        end
        
        # Build synapses from experiences
        synapses = Synapse[]
        for exp in experiences
            weight = exp.success ? 0.8 : 0.2
            push!(synapses, Synapse(1, 2, weight))
        end
        
        if isempty(synapses)
            @warn "No synapses available - skipping cycle"
            result = Dict("status" => "skipped", "reason" => "no_experiences")
        else
            # Pre-cycle memory check
            GC.gc()
            if check_memory_threshold(memory_limit)
                result = Dict(
                    "status" => "aborted",
                    "reason" => "memory_threshold_reached",
                    "memory_mb_at_abort" => round(get_memory_usage_mb()[1]; digits=1)
                )
            else
                # Execute dream cycle
                GC.gc()
                result = oneiric_dream_cycle(state; metabolic_energy=0.15, synapses=synapses)
                GC.gc()
            end
        end
        
        total_cycles += 1
        
        if get(result, "status", "") == "success"
            successful_cycles += 1
            println("[CYCLE $total_cycles] ✓ Success")
            if haskey(result, "synapse_count")
                println("  Synapses: $(result["synapse_count"])")
                println("  Gradient: $(round(get(result, "gradient_norm", 0.0); digits=4))")
            end
        elseif get(result, "status", "") == "aborted"
            total_aborted += 1
            println("[CYCLE $total_cycles] ⚠ Aborted: $(get(result, "reason", "unknown"))")
            if haskey(result, "memory_mb_at_abort")
                println("  Memory at abort: $(result["memory_mb_at_abort"])MB")
            end
            if get(result, "memory_mb_at_abort", 0) > memory_limit
                break
            end
        else
            println("[CYCLE $total_cycles] ⚠ Skipped: $(get(result, "reason", "no data"))")
        end
        
        # Throttled sleep between cycles
        cycle_duration = time() - cycle_start
        sleep(max(1.0, 5.0 - cycle_duration))
    end

    # --- SUMMARY ---
    total_time = time() - start_benchmark
    final_used, final_total, final_free = get_memory_usage_mb()
    
    println("\n" * "="^60)
    println("BENCHMARK RESULTS")
    println("="^60)
    println("Total cycles:      $total_cycles")
    println("Successful:        $successful_cycles")
    println("Aborted:           $total_aborted")
    println("Duration:          $(round(total_time; digits=1))s")
    println("Throughput:        $(round(total_cycles / max(1,total_time); digits=2)) cycles/s")
    println("Final memory: used=$(round(final_used; digits=1))MB free=$(round(final_free; digits=1))MB")
    
    results = Dict(
        "benchmark" => "dream_cycle_memory",
        "timestamp" => Dates.now(),
        "total_cycles" => total_cycles,
        "successful_cycles" => successful_cycles,
        "aborted_cycles" => total_aborted,
        "duration_seconds" => round(total_time; digits=2),
        "final_memory_mb" => round(final_used; digits=1),
        "heap_limit_mb" => 1024,
        "status" => total_aborted > 0 ? "OVER_LIMIT" : "WITHIN_LIMIT"
    )
    
    results_file = "dream_benchmark_results_$(Dates.format(now(), \"yyyy-mm-dd_HHMMSS\")).json"
    open(results_file, "w") do f
        JSON.print(f, results, 4)
    end
    println("\nResults saved to: $results_file")
    
    if results["status"] == "WITHIN_LIMIT"
        println("\n✓ BENCHMARK PASSED: Dream cycle operated within memory constraints")
        exit(0)
    else
        println("\n✗ BENCHMARK FAILED: Memory limit exceeded or cycles aborted", file=stderr)
        exit(1)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    GC.gc()
    try
        main()
    catch e
        @error "Benchmark crashed" exception=(e, catch_backtrace())
        println("\n✗ FATAL ERROR: Benchmark terminated abnormally", file=stderr)
        exit(1)
    finally
        GC.gc()
    end
end
