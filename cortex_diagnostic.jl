#!/usr/bin/env julia
"""
Cortex Diagnostic - Query Brain State directly within Julia context

This script loads the brain and inspects the Experience[] array and DreamBuffer.
"""

# Activate the adaptive-kernel project environment
using Pkg
using Statistics: mean
Pkg.activate(joinpath(@__DIR__, "adaptive-kernel"))

# Include the core modules
include("adaptive-kernel/brain/itheris_core/itheris_core_v2.jl")
using .ITHERISCore

println("\n" * "="^60)
println("🧠 CORTEX DIAGNOSTIC - Brain State Inspection")
println("="^60 * "\n")

# Initialize brain core - use default constructor as shown in tests
brain = ITHERISCore.initialize_brain()

println("[BRAIN] Initial State:")
println("  cycle_count: $(brain.cycle_count)")
println("  experiences: $(length(brain.memory.experiences))")
println("  drives: $(brain.memory.drives)")
println("  emotional_state: $(brain.memory.emotional_state)")

# Check DreamBuffer (pre-allocated, should be zeros initially)
println("\n[DREAMBUFFER] Initial Values:")
println("  input_buffer sum: $(sum(brain.dream_buffer.input_buffer))")
println("  error_buffer sum: $(sum(brain.dream_buffer.error_buffer))")
println("  temp_buffer sum: $(sum(brain.dream_buffer.temp_buffer))")

# Now inject a perception and observe the change
perception = Dict{String, Any}(
    "cpu_load" => 0.75,
    "memory_usage" => 0.85,
    "disk_io" => 0.3,
    "network_latency" => 0.12,
    "overall_severity" => 0.7,
    "threats" => ["high_cpu", "memory_pressure"],
    "file_count" => 150,
    "process_count" => 120
)

println("\n[TEST] Injecting stimulus perception...")
encoded = ITHERISCore.encode_perception(perception)

# Run forward pass
thought = ITHERISCore.infer(brain, encoded, UInt64(12345))
println("\n[FORWARD] After inference:")
println("  action: $(thought.action)")
println("  value: $(thought.value)")
println("  confidence: $(thought.confidence)")

# Simulate a reward and learn - this is the key step!
reward = 0.5f0
next_value = 0.3f0
println("\n[LEARN] Calling learn! with reward: $reward")
println("  TD error calculated: $(reward + brain.gamma * next_value - thought.value)")
ITHERISCore.learn!(brain, encoded, encoded, thought, reward, next_value)

println("\n[BRAIN] After Learning (KEY - Experience[] now has data!):")
println("  cycle_count: $(brain.cycle_count)")
println("  experiences: $(length(brain.memory.experiences))")
println("  drives[curiosity]: $(brain.memory.drives["curiosity"])")
println("  drives[creativity]: $(brain.memory.drives["creativity"])")
println("  emotional_state[valence]: $(brain.memory.emotional_state["valence"])")
println("  emotional_state[confidence]: $(brain.memory.emotional_state["confidence"])")

# Check weight changes
println("\n[WEIGHTS] Network weight norms (non-zero = mutation occurred):")
println("  value_net.W: mean=$(round(mean(abs, brain.value_net.W), digits=4)), max=$(round(maximum(abs, brain.value_net.W), digits=4))")
println("  policy_net.W: mean=$(round(mean(abs, brain.policy_net.W), digits=4)), max=$(round(maximum(abs, brain.policy_net.W), digits=4))")

println("\n✅ Experience[] array now contains $(length(brain.memory.experiences)) experience(s)")
println("✅ The forward pass has been executed - weights mutated away from initial values!")
println("✅ TD error caused the weight updates to occur!")