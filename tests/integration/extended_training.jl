#!/usr/bin/env julia

"""
Extended Training Run - 100 Episodes
"""

using Statistics: mean, std

println("="^70)
println("EXTENDED TRAINING - 100 Episodes")
println("="^70)

include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "training", "UnifiedTrainingPipeline.jl"))
using .UnifiedTrainingPipeline

# Initialize trainer
trainer = UnifiedTrainingPipeline.UnifiedTrainer()

# Run 100 episodes
println("\n[Phase 1] Running 100 training episodes...")
results = []

for episode in 1:100
    # Suggest hyperparameters every 20 episodes
    if episode % 20 == 1 && episode > 1
        suggested = UnifiedTrainingPipeline.suggest_params(trainer.tuner)
        trainer.state.hyperparams = suggested
    end
    
    # Create mock environment
    env = (state = rand(Float32, 25),)
    policy = s -> rand(1:4)
    
    # Train episode
    result = UnifiedTrainingPipeline.train_episode!(trainer, env, policy)
    push!(results, result)
    
    # Update success rate
    recent = results[max(1, end-10):end]
    trainer.state.success_rate = mean([r["success"] for r in recent])
    
    # Bayesian update every 20 episodes
    if episode % 20 == 0
        performance = mean([r["reward"] for r in recent])
        UnifiedTrainingPipeline.update_tuner!(trainer.tuner, trainer.state.hyperparams, 
                         performance, trainer.state.success_rate > 0.5f0)
        println("  Episode $episode: reward=$(round(performance, digits=2)), " *
                "success_rate=$(round(trainer.state.success_rate*100, digits=1))%, " *
                "level=$(trainer.curriculum.current_level)")
    end
    
    # Curriculum advancement check every 25 episodes
    if episode % 25 == 0
        advanced = UnifiedTrainingPipeline.advance_level!(trainer.curriculum, trainer.state.success_rate)
        if advanced
            println("  >>> Advanced to curriculum level $(trainer.curriculum.current_level): " *
                    UnifiedTrainingPipeline.get_current_config(trainer.curriculum)["name"])
        end
    end
    
    trainer.state.episode += 1
end

# Summary
println("\n" * "="^70)
println("EXTENDED TRAINING COMPLETE")
println("="^70)

rewards = [r["reward"] for r in results]
successes = [r["success"] for r in results]

println("\nPerformance Summary:")
println("  Total episodes: $(length(results))")
println("  Average reward: $(round(mean(rewards), digits=3))")
println("  Reward std: $(round(std(rewards), digits=3))")
println("  Success rate: $(round(mean(successes)*100, digits=1))%")
println("  Final curriculum level: $(trainer.curriculum.current_level)")
println("  Final metabolic budget: $(round(trainer.metabolic.budget, digits=2))")

println("\nCurriculum Progression:")
for (i, level) in enumerate(trainer.curriculum.levels)
    status = i <= trainer.curriculum.current_level ? "✓" : "○"
    println("  $status Level $i: $(level["name"]) ($(level["grid_size"])×$(level["grid_size"]), " *
            "$(level["obstacles"]) obstacles)")
end

println("\nHyperparameter Convergence:")
final_params = UnifiedTrainingPipeline.suggest_params(trainer.tuner)
for (param, value) in final_params
    println("  $param: $(round(value, digits=4))")
end

println("\nBuffer Statistics:")
println("  Total experiences: $(trainer.buffer.size)")
println("  Capacity: $(trainer.buffer.capacity)")
println("  Utilization: $(round(trainer.buffer.size/trainer.buffer.capacity*100, digits=1))%")

println("\n" * "="^70)
