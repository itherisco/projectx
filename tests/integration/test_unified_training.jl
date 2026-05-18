#!/usr/bin/env julia

"""
Test script for Unified Training Pipeline

Demonstrates integration of:
- Bayesian Hyperparameter Optimization
- Curriculum Learning with PPO
- Prioritized Experience Replay (PER)
- Metabolic Gating
"""

using Statistics: mean

println("="^70)
println("Unified Training Pipeline Test")
println("="^70)

# Load the unified training module
println("\n[1/5] Loading UnifiedTrainingPipeline module...")
include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "training", "UnifiedTrainingPipeline.jl"))
using .UnifiedTrainingPipeline
println("  ✓ Module loaded")

# Test 1: Initialize trainer
println("\n[2/5] Initializing trainer...")
trainer = UnifiedTrainingPipeline.UnifiedTrainer()
println("  ✓ Trainer created")
println("  ✓ Initial curriculum level: $(trainer.curriculum.current_level)")
println("  ✓ Metabolic budget: $(round(trainer.metabolic.budget, digits=2))")
println("  ✓ Experience buffer capacity: $(trainer.buffer.capacity)")

# Test 2: Bayesian parameter suggestion
println("\n[3/5] Testing Bayesian hyperparameter optimization...")
initial_params = UnifiedTrainingPipeline.suggest_params(trainer.tuner)
println("  ✓ Initial hyperparameters suggested:")
for (param, value) in initial_params
    println("    - $param: $(round(value, digits=4))")
end

# Simulate some observations
for i in 1:5
    params = UnifiedTrainingPipeline.suggest_params(trainer.tuner)
    performance = Float32(rand() * 100)
    success = performance > 50
    UnifiedTrainingPipeline.update_tuner!(trainer.tuner, params, performance, success)
end

# Get optimized params
optimized_params = UnifiedTrainingPipeline.suggest_params(trainer.tuner)
println("  ✓ After 5 Bayesian updates:")
for (param, value) in optimized_params
    println("    - $param: $(round(value, digits=4))")
end

# Test 3: Experience buffer with prioritization
println("\n[4/5] Testing Prioritized Experience Replay...")
for i in 1:50
    state = rand(Float32, 25)
    action = rand(1:4)
    reward = rand(Float32) * 2.0f0 - 1.0f0
    priority = abs(reward) + 0.01f0
    UnifiedTrainingPipeline.push_experience!(trainer.buffer, state, action, reward; priority=priority)
end
println("  ✓ Added 50 experiences to buffer")
println("  ✓ Buffer size: $(trainer.buffer.size)")

# Sample batch with prioritization
batch = UnifiedTrainingPipeline.sample_batch(trainer.buffer, 16; beta=0.4f0)
if batch !== nothing
    println("  ✓ Sampled batch of $(length(batch[:actions])) experiences")
    println("  ✓ Average reward: $(round(mean(batch[:rewards]), digits=3))")
end

# Test 4: Metabolic gating
println("\n[5/5] Testing Metabolic Gating...")
println("  Initial metabolic state:")
println("    - Budget: $(round(trainer.metabolic.budget, digits=2))")
println("    - Can update: $(UnifiedTrainingPipeline.can_update(trainer.metabolic))")

# Simulate updates
for i in 1:10
    if UnifiedTrainingPipeline.can_update(trainer.metabolic)
        trainer.metabolic = UnifiedTrainingPipeline.apply_update!(trainer.metabolic)
    end
end

println("  After 10 attempted updates:")
println("    - Budget: $(round(trainer.metabolic.budget, digits=2))")
println("    - Can update: $(UnifiedTrainingPipeline.can_update(trainer.metabolic))")

# Recharge
trainer.metabolic = UnifiedTrainingPipeline.recharge!(trainer.metabolic, 0.5f0)
println("  After recharging (+0.5):")
println("    - Budget: $(round(trainer.metabolic.budget, digits=2))")

# Test 5: Curriculum advancement
println("\n[6/5] Testing Curriculum Learning...")
curr = UnifiedTrainingPipeline.CurriculumConfig()
println("  Initial level: $(curr.current_level) - $(UnifiedTrainingPipeline.get_current_config(curr)["name"])")

# Simulate high success rate
for i in 1:3
    success = 0.8f0  # Above threshold
    advanced = UnifiedTrainingPipeline.advance_level!(curr, success)
    println("  Level $(curr.current_level) " * (advanced ? "✓ advanced" : "✗ stayed"))
end

# Test 6: Mini training run
println("\n[7/5] Running mini training demonstration...")
mini_trainer = UnifiedTrainingPipeline.UnifiedTrainer()
results = UnifiedTrainingPipeline.train!(mini_trainer, 20)

println("  Training results:")
println("    - Episodes: $(length(results))")
println("    - Avg reward: $(round(mean([r["reward"] for r in results]), digits=2))")
println("    - Avg steps: $(round(mean([r["steps"] for r in results]), digits=1))")
println("    - Final curriculum level: $(results[end]["curriculum_level"])")

# Summary
println("\n" * "="^70)
println("Unified Training Pipeline Test Complete!")
println("="^70)
println("\nFeatures demonstrated:")
println("  ✓ Bayesian Hyperparameter Optimization - Adaptive parameter tuning")
println("  ✓ Prioritized Experience Replay - TD-based priority sampling")
println("  ✓ Metabolic Gating - Energy-aware training control")
println("  ✓ Curriculum Learning - Progressive difficulty levels")
println("  ✓ End-to-end Training Loop - Integrated pipeline")
println("\nFiles created:")
println("  - adaptive-kernel/training/UnifiedTrainingPipeline.jl (NEW)")
println("  - tests/test_unified_training.jl (NEW)")
println("\nIntegration points:")
println("  - Connects to BayesianHyperparameterTuner for parameter optimization")
println("  - Uses curriculum logic from teach_itheris_advanced.jl")
println("  - Implements PER from OnlineLearning.jl patterns")
println("  - Applies metabolic gating for energy efficiency")
println("="^70)
