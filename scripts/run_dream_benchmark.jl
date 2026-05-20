#!/usr/bin/env julia

# run_dream_benchmark.jl - Memory-optimized dream cycle benchmark with Float32, aggressive GC, and MessagePack
# Features: Float32 tensors, aggressive GC, memory profiling, 950MB threshold, MessagePack serialization

using Pkg
project_path = get(ENV, "ADAPTIVE_KERNEL", joinpath(@__DIR__, "..", "adaptive-kernel"))
Pkg.activate(project_path)

println("Loading brain modules with Float32 optimization...")

include(joinpath(@__DIR__, "..", "adaptive-kernel", "brain", "itheris_core", "itheris_core_v2.jl"))
using .ITHERISCore

using JSON3
using Statistics: mean

HAS_MSGPACK = false
try
    using MessagePack
    global HAS_MSGPACK = true
catch
    @warn "MessagePack not available, using JSON serialization for ZMQ payload"
end

const MEMORY_THRESHOLD_MB = 950.0f0
const MEMORY_THRESHOLD_BYTES = MEMORY_THRESHOLD_MB * 1024^2
const INITIAL_HEAP_BYTES = Ref(0)

function get_julia_heap_bytes()
    return Base.gc_live_bytes()
end

mutable struct MemoryProfile
    timestamps::Vector{Float64}
    stages::Vector{String}
    memory_mb::Vector{Float64}
end

MemoryProfile() = MemoryProfile(Float64[], String[], Float64[])

function record_memory_profile!(profile::MemoryProfile, stage::String)
    current_mem = get_julia_heap_bytes()
    push!(profile.timestamps, time())
    push!(profile.stages, stage)
    push!(profile.memory_mb, current_mem / 1024^2)
    println("[$stage] Memory: $(round(current_mem / 1024^2, digits=1)) MB")
    return current_mem
end

function check_memory_threshold(mem_bytes::Integer, profile::MemoryProfile)
    growth_mb = (mem_bytes - INITIAL_HEAP_BYTES[]) / 1024^2
    if growth_mb > MEMORY_THRESHOLD_MB
        println("\n🚨 MEMORY GROWTH THRESHOLD EXCEEDED: $(round(growth_mb, digits=1)) MB growth > $(MEMORY_THRESHOLD_MB) MB")
        println("Aborting benchmark to prevent OOM...")
        GC.gc(true)
        return false
    end
    return true
end

function dream_with_gc!(brain::BrainCore, error_vec::Vector{Float32}, iterations::Int)
    for i in 1:iterations
        error = dream!(brain)
        push!(error_vec, error)
        GC.gc(true)
    end
    return error_vec
end

function build_zmq_payload(msgpack_data::Vector{UInt8}, json_summary::Dict{String, Any})
    return Dict(
        "binary_payload" => string(msgpack_data),
        "json_summary" => json_summary
    )
end

function main()
    profile = MemoryProfile()
    start_time = time()
    INITIAL_HEAP_BYTES[] = get_julia_heap_bytes()
    
    initial_mem = record_memory_profile!(profile, "initial")
    if !check_memory_threshold(initial_mem, profile)
        return create_result(profile, start_time, "aborted", "Memory threshold exceeded at initial")
    end
    
    println("Initializing brain with Float32 precision...")
    brain = initialize_brain()
    
    after_init_mem = record_memory_profile!(profile, "after_init")
    GC.gc(true)
    after_init_gc = record_memory_profile!(profile, "after_init_gc")
    if !check_memory_threshold(after_init_gc, profile)
        return create_result(profile, start_time, "aborted", "Memory threshold exceeded after init")
    end
    
    println("Generating experiences with Float32 arrays...")
    dream_errors = Float32[]
    experience_count = 50
    
    for i in 1:experience_count
        perception = Dict{String, Any}(
            "cpu_load" => rand(Float32),
            "memory_usage" => rand(Float32),
            "disk_io" => rand(Float32),
            "network_latency" => rand(Float32) * 100,
            "overall_severity" => rand(Float32),
            "threats" => [],
            "file_count" => rand(1:1000),
            "process_count" => rand(1:200)
        )
        next_perception = Dict{String, Any}(
            "cpu_load" => rand(Float32),
            "memory_usage" => rand(Float32),
            "disk_io" => rand(Float32),
            "network_latency" => rand(Float32) * 100,
            "overall_severity" => rand(Float32),
            "threats" => [],
            "file_count" => rand(1:1000),
            "process_count" => rand(1:200)
        )
        thought = infer(brain, perception)
        learn!(brain, perception, next_perception, thought, rand(Float32), rand(Float32))
        
        if i % 10 == 0
            GC.gc(true)
            mem = record_memory_profile!(profile, "experience_$i")
            if !check_memory_threshold(mem, profile)
                return create_result(profile, start_time, "aborted", "Memory threshold exceeded at experience $i")
            end
        end
    end
    
    after_exp_mem = record_memory_profile!(profile, "after_experiences")
    GC.gc(true)
    after_exp_gc = record_memory_profile!(profile, "after_experiences_gc")
    if !check_memory_threshold(after_exp_gc, profile)
        return create_result(profile, start_time, "aborted", "Memory threshold exceeded after experiences")
    end
    
    println("Running dream cycle benchmark (10 iterations with aggressive GC)...")
    dream_errors = dream_with_gc!(brain, dream_errors, 10)
    
    after_dream_mem = record_memory_profile!(profile, "after_dream_cycles")
    GC.gc(true)
    after_dream_gc = record_memory_profile!(profile, "after_dream_gc")
    if !check_memory_threshold(after_dream_gc, profile)
        return create_result(profile, start_time, "aborted", "Memory threshold exceeded after dream cycles")
    end
    
    brain_health = get_brain_health(brain)
    stats = get_stats(brain)
    
    final_mem = record_memory_profile!(profile, "final")
    GC.gc(true)
    final_mem_after_gc = record_memory_profile!(profile, "final_gc")
    
    elapsed = time() - start_time
    avg_dream_error = isempty(dream_errors) ? 0.0f0 : mean(dream_errors)
    
    result = create_result(profile, start_time, "success", "Benchmark completed",
        avg_dream_error=avg_dream_error,
        elapsed_seconds=elapsed,
        brain_health=brain_health,
        stats=stats
    )
    
    println("\n=== Benchmark Summary ===")
    println("Status: $(result["status"])")
    println("Message: $(result["message"])")
    println("Elapsed: $(round(elapsed, digits=2)) seconds")
    println("Avg Dream Error: $(round(avg_dream_error, digits=6))")
    println("Brain Health: $(brain_health.status)")
    println("Experiences: $(stats["experience_count"])")
    println("Brain Cycles: $(brain.cycle_count)")
    
    if HAS_MSGPACK
        msgpack_payload = pack(result)
        println("\nMessagePack serialized payload size: $(length(msgpack_payload)) bytes")
    else
        msgpack_payload = Vector{UInt8}(JSON3.write(result))
        println("\nJSON fallback payload size: $(length(msgpack_payload)) bytes")
    end
    
    println("\n✓ Dream benchmark completed successfully")
    return result
end

function create_result(profile::MemoryProfile, start_time::Float64, status::String, message::String;
                     avg_dream_error::Float32=0.0f0, elapsed_seconds::Float64=0.0,
                     brain_health=nothing, stats=Dict{String, Any}())
    return Dict{String, Any}(
        "status" => status,
        "message" => message,
        "performance" => Dict{String, Any}(
            "elapsed_seconds" => elapsed_seconds,
            "avg_dream_error" => Float32(avg_dream_error),
            "brain_cycles" => get(stats, "cycle_count", 0),
            "experience_count" => get(stats, "experience_count", 0)
        ),
        "memory_profile" => Dict{String, Any}(
            "stages" => profile.stages,
            "memory_mb" => profile.memory_mb,
            "initial_mb" => profile.memory_mb[1],
            "final_mb" => profile.memory_mb[end],
            "peak_mb" => maximum(profile.memory_mb)
        ),
        "brain_health" => brain_health !== nothing ? 
            Dict("healthy" => brain_health.healthy, "status" => brain_health.status, "performance" => brain_health.performance) : nothing
    )
end

result = main()
println("\nJSON Result:")
println(JSON3.write(result))