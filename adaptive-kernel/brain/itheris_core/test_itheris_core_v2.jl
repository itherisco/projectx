# Validation test for itheris_core_v2.jl
# Tests basic functionality and compares with expected behavior

include("itheris_core_v2.jl")

using .ITHERISCore
using Test

println("Testing ITHERIS Core v2...")

# Test 1: Brain initialization
println("\n[Test 1] Brain initialization...")
brain = initialize_brain()
@test brain isa BrainCore
@test length(brain.layers) == 2
@test !brain.gradient_tracker.is_tripped
println("✓ Brain initialized successfully")

# Test 2: Type-safe structures
println("\n[Test 2] Type-safe structures...")
@test brain.memory.experiences isa Vector{Experience}
@test isempty(brain.memory.imaginary_experiences)
@test brain.memory.self_mod isa SelfModification
println("✓ Type-safe structures verified")

# Test 3: Perception encoding
println("\n[Test 3] Perception encoding...")
perception = Dict(
    "cpu_load" => 0.7,
    "memory_usage" => 0.6,
    "disk_io" => 0.4,
    "network_latency" => 30.0,
    "overall_severity" => 0.2,
    "threats" => ["malware"],
    "file_count" => 500,
    "process_count" => 150
)
encoded = encode_perception(perception)
@test length(encoded) == 10
@test all(x -> 0.0f0 <= x <= 1.0f0, encoded)
println("✓ Perception encoding works")

# Test 4: Inference
println("\n[Test 4] Inference...")
thought = infer(brain, perception)
@test thought isa Thought
@test thought.action in 1:4
@test 0.0 <= thought.confidence <= 1.0
@test length(thought.probs) == 4
println("✓ Inference produces valid Thought")

# Test 5: Learning with circuit breaker
println("\n[Test 5] Learning with circuit breaker...")
next_perception = Dict(
    "cpu_load" => 0.6,
    "memory_usage" => 0.5,
    "disk_io" => 0.3,
    "network_latency" => 25.0,
    "overall_severity" => 0.1,
    "threats" => [],
    "file_count" => 450,
    "process_count" => 140
)
learn!(brain, perception, next_perception, thought, 0.5f0, 0.6f0)
@test length(brain.memory.experiences) == 1
@test !brain.gradient_tracker.is_tripped
println("✓ Learning works and circuit breaker not tripped")

# Test 6: Gradient failure circuit breaker
println("\n[Test 6] Gradient failure circuit breaker...")
# Simulate NaN/Inf to trigger circuit breaker
brain.gradient_tracker.consecutive_failures = 5
@test check_and_trip!(brain.gradient_tracker, NaN32) == false
@test brain.gradient_tracker.is_tripped
println("✓ Circuit breaker trips on NaN")

# Reset for further tests
reset!(brain.gradient_tracker)

# Test 7: Hierarchical planning
println("\n[Test 7] Hierarchical planning...")
obs = Obsession("Investigate high severity threats", 0.8f0, 50, Obsession[])
generate_plan!(brain, obs, perception)
@test length(brain.memory.plans) == 1
@test brain.memory.plans[1].obsession_target == "Investigate high severity threats"
println("✓ Plan generation works")

action = select_action_hierarchical!(brain, perception)
@test action !== nothing
@test action in ["monitor", "optimize", "alert", "mitigate"]
println("✓ Hierarchical action selection works")

# Test 8: Meta-goals
println("\n[Test 8] Meta-goals...")
push!(brain.memory.obsessions, obs)
generate_meta_goals!(brain)
@test length(brain.memory.meta_goals) >= 1
println("✓ Meta-goal generation works")

# Test 9: Imaginary experiences
println("\n[Test 9] Imaginary experiences...")
brain.memory.drives["creativity"] = 0.8f0
imagine_scenarios!(brain, perception)
@test length(brain.memory.imaginary_experiences) > 0
println("✓ Imaginary scenario generation works")

# Test 10: Introspection
println("\n[Test 10] Introspection utilities...")
stats = reflect(brain)
@test haskey(stats, "avg_reward")
@test haskey(stats, "experience_count")

health = get_brain_health(brain)
@test health isa BrainHealth
@test health.healthy == true
println("✓ Introspection utilities work")

# Test 11: Dreaming
println("\n[Test 11] Dreaming...")
# Add more experiences for dreaming
for i in 1:20
    learn!(brain, perception, next_perception, thought, rand(Float32), rand(Float32))
end
dream_error = dream!(brain)
@test dream_error >= 0.0f0
println("✓ Dreaming works")

# Test 12: Weight decay
println("\n[Test 12] Weight decay...")
original_weights = copy(brain.layers[1].W)
decay_weights!(brain.layers[1])
@test brain.layers[1].W != original_weights
println("✓ Weight decay works")

# Test 13: Statistics
println("\n[Test 13] Statistics...")
stats = get_stats(brain)
@test haskey(stats, "avg_reward")
@test haskey(stats, "experience_count")
@test stats["experience_count"] > 0
println("✓ Statistics collection works")

# Test 14: Plan confidence decay
println("\n[Test 14] Plan confidence decay...")
original_confidence = brain.memory.plans[1].confidence
decay_plan_confidence!(brain, 0.5f0)
@test brain.memory.plans[1].confidence <= original_confidence
println("✓ Plan confidence decay works")

println("\n" * "="^50)
println("All tests passed! ✓")
println("="^50)
println("\nSummary:")
println("- Type-safe structures: ✓")
println("- Gradient failure circuit breaker: ✓")
println("- Hierarchical planning: ✓")
println("- Meta-goals: ✓")
println("- Imaginary experiences: ✓")
println("- Introspection utilities: ✓")
println("- All core cognitive functions: ✓")
