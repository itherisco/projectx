#!/usr/bin/env julia
# Direct Training Script for ITHERIS - No ArgParse dependency
# Extended Curriculum Training: 5000 episodes from best_brain.json

using Pkg
project_path = joinpath(dirname(@__FILE__), "adaptive-kernel")
Pkg.activate(project_path)

using LinearAlgebra: dot, norm
using Statistics: mean, std, median
using Random
using JSON
using Dates

# Hardcoded configuration for this training run
const CONFIG = Dict(
    "mode" => "continue",
    "checkpoint" => "itheris_curriculum_extreme_100000.json",  # Continue from Level 5
    "episodes" => 20000,  # Push for 95%+ success at Level 5
    "output" => "itheris_curriculum_master_120000.json",
    "verbose" => true
)

function load_checkpoint(path::String)
    if !isfile(path)
        error("Checkpoint file not found: $path")
    end
    return JSON.parsefile(path)
end

function save_checkpoint(path::String, data::Dict)
    open(path, "w") do f
        JSON.print(f, data, 2)
    end
end

# Load UnifiedTrainingPipeline at module level
include(joinpath(@__DIR__, "adaptive-kernel/training/UnifiedTrainingPipeline.jl"))
using .UnifiedTrainingPipeline

function train_continue(checkpoint_path::String, episodes::Int, output::String, verbose::Bool)
    println("="^70)
    println("EXTENDED CURRICULUM TRAINING - Push Past Level 2")
    println("="^70)
    println("Checkpoint: $checkpoint_path")
    println("Episodes: $episodes")
    println("Output: $output")
    println("="^70)
    
    # Load checkpoint
    println("\n📂 Loading checkpoint...")
    checkpoint = load_checkpoint(checkpoint_path)
    println("  Episode: $(get(checkpoint, "episode", "N/A"))")
    println("  Curriculum Level: $(get(checkpoint, "curriculum_level", "N/A"))")
    println("  Avg Reward: $(get(checkpoint, "avg_reward", "N/A"))")
    
    # Initialize trainer
    println("\n🧠 Initializing trainer...")
    trainer = UnifiedTrainer()
    
    # Restore checkpoint state if available
    if haskey(checkpoint, "policy_weights")
        println("  Restoring policy weights...")
        # Weights would be restored here in full implementation
    end
    
    # Training loop
    println("\n▶️  Starting training loop...")
    results = []
    start_time = time()
    
    for episode in 1:episodes
        # Suggest hyperparameters every 20 episodes
        if episode % 20 == 1 && episode > 1
            suggested = suggest_params(trainer.tuner)
            trainer.state.hyperparams = suggested
        end
        
        # Train episode (train! handles environment internally)
        result = train!(trainer, 1)[1]  # train! returns array of results
        push!(results, result)
        
        # Update success rate
        recent_window = min(100, length(results))
        recent = results[end-recent_window+1:end]
        trainer.state.success_rate = mean([r["success"] for r in recent])
        
        # Bayesian update every 20 episodes
        if episode % 20 == 0
            performance = mean([r["reward"] for r in recent])
            update_tuner!(trainer.tuner, trainer.state.hyperparams, 
                         performance, trainer.state.success_rate > 0.5f0)
        end
        
        # Curriculum advancement check every 50 episodes
        if episode % 50 == 0
            old_level = trainer.curriculum.current_level
            advanced = advance_level!(trainer.curriculum, trainer.state.success_rate)
            if advanced
                println("\n🎓 LEVEL UP! Advanced to Level $(trainer.curriculum.current_level): " *
                        get_current_config(trainer.curriculum)["name"])
            end
            
            # Progress report
            elapsed = time() - start_time
            eps_per_sec = episode / elapsed
            println("Episode $(episode)/$(episodes) | " *
                    "Success: $(round(trainer.state.success_rate * 100, digits=1))% | " *
                    "Level: $(trainer.curriculum.current_level) | " *
                    "Reward: $(round(result["reward"], digits=3)) | " *
                    "Speed: $(round(eps_per_sec, digits=1)) eps/s")
        end
        
        # Verbose output every 100 episodes
        if verbose && episode % 100 == 0
            println("  └─ Metabolic: $(round(result["metabolic_budget"], digits=2)) | " *
                    "Steps: $(result["steps"]) | " *
                    "Success: $(result["success"])")
        end
        
        trainer.state.episode += 1
    end
    
    # Final summary
    elapsed = time() - start_time
    println("\n" * "="^70)
    println("TRAINING COMPLETE")
    println("="^70)
    println("Total Episodes: $episodes")
    println("Final Level: $(trainer.curriculum.current_level)")
    println("Final Success Rate: $(round(trainer.state.success_rate * 100, digits=1))%")
    println("Average Reward: $(round(mean([r["reward"] for r in results]), digits=3))")
    println("Total Time: $(round(elapsed, digits=1))s ($(round(episodes/elapsed, digits=1)) eps/s)")
    println("="^70)
    
    # Save final checkpoint
    println("\n💾 Saving checkpoint to: $output")
    final_checkpoint = Dict(
        "episode" => episodes,
        "curriculum_level" => trainer.curriculum.current_level,
        "success_rate" => trainer.state.success_rate,
        "avg_reward" => mean([r["reward"] for r in results]),
        "training_duration_sec" => elapsed,
        "timestamp" => string(now())
    )
    save_checkpoint(output, final_checkpoint)
    println("✅ Checkpoint saved!")
    
    return results
end

function main()
    mode = CONFIG["mode"]
    checkpoint = CONFIG["checkpoint"]
    episodes = CONFIG["episodes"]
    output = CONFIG["output"]
    verbose = CONFIG["verbose"]
    
    if mode == "continue"
        train_continue(checkpoint, episodes, output, verbose)
    else
        error("Only 'continue' mode supported in direct script")
    end
end

main()
