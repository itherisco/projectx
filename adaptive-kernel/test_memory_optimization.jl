#!/usr/bin/env julia
"""
Memory Optimization Test for Jarvis Brain

Tests memory usage and optimization functions.
"""

using Pkg
Pkg.activate(".")

# Include the Brain module
include("brain/Brain.jl")
using .Brain

println("🧠 Jarvis Brain Memory Optimization Test")
println("=" ^ 50)

# Create a brain instance
println("Creating brain instance...")
brain = create_brain()

# Get initial memory stats
println("\n📊 Initial Memory Statistics:")
initial_stats = get_memory_stats(brain)
for (key, value) in initial_stats
    println("  $key: $value")
end

# Add some experiences to test buffer growth
println("\n📈 Testing Experience Buffer Growth...")
for i in 1:50
    # Create a sample experience
    state = rand(Float32, 12)  # 12D state vector
    next_state = rand(Float32, 12)
    exp = Experience(
        state,
        "test_action_$i",
        rand(Float32),
        next_state,
        rand() > 0.9  # 10% chance of done
    )
    push!(brain.experience_buffer, exp)
end

println("Added 50 experiences to buffer")
growth_stats = get_memory_stats(brain)
println("Buffer size after growth: $(growth_stats["experience_buffer_size"])")

# Test memory optimization
println("\n🔧 Testing Memory Optimization...")
optimize_result = optimize_memory!(brain)
println("Memory optimization completed: $optimize_result")

optimized_stats = get_memory_stats(brain)
println("Buffer size after optimization: $(optimized_stats["experience_buffer_size"])")

# Compare memory usage
println("\n📊 Memory Usage Comparison:")
println("Before optimization: $(initial_stats["system_used_mb"]) MB")
println("After optimization:  $(optimized_stats["system_used_mb"]) MB")

# Test inference to ensure brain still works
println("\n🧠 Testing Brain Functionality After Optimization...")
test_input = BrainInput(rand(Float32, 12))
try
    result = infer_brain(brain, test_input)
    println("✓ Brain inference successful")
    println("  Thought: $(result.thought)")
    println("  Confidence: $(result.confidence)")
catch e
    println("✗ Brain inference failed: $e")
end

println("\n✅ Memory optimization test completed successfully!")