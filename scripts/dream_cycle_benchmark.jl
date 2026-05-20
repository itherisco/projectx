#!/usr/bin/env julia

# dream_cycle_benchmark.jl - Memory profiling benchmark for ITHERIS Brain dream cycle

using Pkg
Pkg.activate(ENV["ADAPTIVE_KERNEL"])

println("Loading brain modules...")

include("brain/itheris_core/itheris_core_v2.jl")
using .ITHERISCore

println("Starting memory profiling benchmark...")

# Record initial memory
initial_mem = Sys.total_memory() - Sys.free_memory()
println("Initial memory usage: $(round(Int, initial_mem / 1024^2, digits=1)) MB")

# Initialize brain
brain = initialize_brain()

# Memory after initialization
after_init_mem = Sys.total_memory() - Sys.free_memory()
println("Memory after brain init: $(round(Int, after_init_mem / 1024^2, digits=1)) MB")

# Add experiences for dreaming
println("Generating experiences...")
for i in 1:50
    perception = Dict(
        "cpu_load" => rand(Float32),
        "memory_usage" => rand(Float32),
        "disk_io" => rand(Float32),
        "network_latency" => rand(Float32) * 100,
        "overall_severity" => rand(Float32),
        "threats" => [],
        "file_count" => rand(1:1000),
        "process_count" => rand(1:200)
    )
    next_perception = Dict(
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
end

# Memory after experiences
after_exp_mem = Sys.total_memory() - Sys.free_memory()
println("Memory after 50 experiences: $(round(Int, after_exp_mem / 1024^2, digits=1)) MB")

# Run dream cycle multiple times
println("Running dream cycle benchmark (10 iterations)...")
dream_errors = Float32[]
@time for i in 1:10
    error = dream!(brain)
    push!(dream_errors, error)
end

# Memory after dreaming
after_dream_mem = Sys.total_memory() - Sys.free_memory()
println("Memory after dream cycles: $(round(Int, after_dream_mem / 1024^2, digits=1)) MB")

# Final garbage collection
GC.gc(true)
final_mem = Sys.total_memory() - Sys.free_memory()
println("Memory after GC: $(round(Int, final_mem / 1024^2, digits=1)) MB")

# Summary
println("\n=== Memory Profiling Summary ===")
println("Initial: $(round(Int, initial_mem / 1024^2, digits=1)) MB")
println("After init: $(round(Int, after_init_mem / 1024^2, digits=1)) MB")
println("After experiences: $(round(Int, after_exp_mem / 1024^2, digits=1)) MB")
println("After dream cycles: $(round(Int, after_dream_mem / 1024^2, digits=1)) MB")
println("Final (after GC): $(round(Int, final_mem / 1024^2, digits=1)) MB")
println("Dream errors (avg): $(round(mean(dream_errors), digits=6))")

println("\n✓ Dream cycle benchmark completed successfully")