#!/usr/bin/env julia
# IMPROVED Real System Task Training for Itheris
# Enhancements: Curriculum learning, partial rewards, more episodes, better architecture

using Pkg
project_path = joinpath(dirname(@__FILE__), "adaptive-kernel")
Pkg.activate(project_path)

using LinearAlgebra: dot, norm
using Statistics: mean, std, median
using Random
using JSON
using Dates

println("="^70)
println("ITHERIS IMPROVED SYSTEM TASK TRAINING")
println("="^70)
println("Enhancements:")
println("  • Curriculum: 2→4→8 actions (progressive complexity)")
println("  • 3000 episodes per task (vs 1000)")
println("  • Partial reward shaping (close = partial credit)")
println("  • Task-specific optimization phases")
println("  • Hidden dim: 128→256 (more capacity)")
println("="^70)

# Load OnlineLearning
println("\n[1/6] Loading learning module...")
include(joinpath(@__DIR__, "adaptive-kernel/cognition/learning/OnlineLearning.jl"))
using .OnlineLearning
println("   ✅ OnlineLearning loaded")

# ============================================================================
# IMPROVED SYSTEM TASK ENVIRONMENT
# ============================================================================

@enum TaskType FILE_OP=1 SHELL_CMD=2 CODE_ANALYSIS=3 RESOURCE_MGMT=4

const TASK_NAMES = ["File Ops", "Shell Cmds", "Code Analysis", "Resource Mgmt"]

# Curriculum levels per task
const CURRICULUM = Dict(
    FILE_OP => [(2, 500), (3, 1000), (5, 1500)],  # Start with 2 actions
    SHELL_CMD => [(2, 500), (4, 1000), (8, 1500)], # 2→4→8 actions
    CODE_ANALYSIS => [(2, 500), (3, 1000), (5, 1500)],
    RESOURCE_MGMT => [(2, 500), (3, 1000), (5, 1500)]
)

mutable struct ImprovedSystemTaskEnv
    current_task::TaskType
    curriculum_level::Int
    max_actions::Int
    episode_count::Vector{Int}
    success_count::Vector{Int}
    
    # State features
    features::Vector{Float32}
    optimal_action::Int
end

function ImprovedSystemTaskEnv()
    return ImprovedSystemTaskEnv(
        FILE_OP, 1, 2, zeros(Int, 4), zeros(Int, 4),
        zeros(Float32, 20), 1
    )
end

function reset_task!(env::ImprovedSystemTaskEnv, task::TaskType, level::Int=1)
    env.current_task = task
    env.curriculum_level = level
    
    # Get max actions for this level
    curriculum = CURRICULUM[task]
    env.max_actions = curriculum[level][1]
    
    # Generate random state features based on task
    if task == FILE_OP
        # File characteristics
        env.features[1] = rand(Float32)  # size 0-1
        env.features[2] = rand(Float32)  # age 0-1
        env.features[3] = rand(Float32)  # type indicator
        env.features[4] = rand(Float32)  # permissions
        
        # Compute optimal action
        if env.features[4] > 0.8  # No access
            env.optimal_action = min(4, env.max_actions)  # Ignore/Delete
        elseif env.features[2] > 0.8 && env.features[3] > 0.7
            env.optimal_action = min(3, env.max_actions)  # Delete old temp
        elseif env.features[1] > 0.3 && env.features[2] > 0.5
            env.optimal_action = min(5, env.max_actions)  # Archive
        elseif env.features[4] > 0.4
            env.optimal_action = min(2, env.max_actions)  # Write
        else
            env.optimal_action = 1  # Read
        end
        
    elseif task == SHELL_CMD
        # Task and system context
        env.features[5] = rand(Float32)  # task type
        env.features[6] = rand(Float32)  # system load
        env.features[7] = rand(Float32)  # urgency
        
        # Map task type to optimal command (8 max)
        task_type = Int(floor(env.features[5] * 8)) + 1
        env.optimal_action = min(task_type, env.max_actions)
        
    elseif task == CODE_ANALYSIS
        # Code characteristics
        env.features[8] = rand(Float32)  # complexity
        env.features[9:13] = rand(Float32, 5)  # patterns
        
        # Score determines priority
        score = env.features[8] * 10 + sum(env.features[9:13]) * 5
        if score > 12
            env.optimal_action = min(5, env.max_actions)  # Deep
        elseif score > 8
            env.optimal_action = min(1, env.max_actions)  # High
        elseif score > 5
            env.optimal_action = min(2, env.max_actions)  # Medium
        elseif score > 2
            env.optimal_action = min(3, env.max_actions)  # Low
        else
            env.optimal_action = min(4, env.max_actions)  # Skip
        end
        
    elseif task == RESOURCE_MGMT
        # System load
        env.features[14] = rand(Float32)  # CPU
        env.features[15] = rand(Float32)  # Memory
        env.features[16] = rand(Float32)  # Queue depth
        
        # Load score determines action
        load_score = (env.features[14] + env.features[15]) * 50 + env.features[16] * 20
        if load_score < 40
            env.optimal_action = min(1, env.max_actions)  # Execute
        elseif load_score < 80
            env.optimal_action = min(2, env.max_actions)  # Queue
        elseif load_score < 120
            env.optimal_action = min(3, env.max_actions)  # Defer
        elseif env.features[16] < 0.25
            env.optimal_action = min(4, env.max_actions)  # Parallel
        else
            env.optimal_action = min(5, env.max_actions)  # Reject
        end
    end
end

function state_to_vector(env::ImprovedSystemTaskEnv)::Vector{Float32}
    vec = zeros(Float32, 25)
    
    # Copy features
    for i in 1:20
        vec[i] = env.features[i]
    end
    
    # Task indicator
    vec[21 + Int(env.current_task)] = 1.0f0
    
    # Curriculum level indicator
    vec[25] = Float32(env.curriculum_level) / 3.0f0
    
    return vec
end

const MAX_TOTAL_ACTIONS = 8

function step!(env::ImprovedSystemTaskEnv, action::Int)::Tuple{Vector{Float32}, Float32, Bool, Dict}
    # Ensure action is valid
    action = clamp(action, 1, env.max_actions)
    
    # Calculate distance from optimal
    optimal = env.optimal_action
    distance = abs(action - optimal)
    
    # IMPROVED: Partial reward shaping
    reward = if action == optimal
        10.0f0  # Perfect
    elseif distance == 1
        5.0f0   # Close
    elseif distance == 2
        1.0f0   # Somewhat close
    else
        -3.0f0  # Wrong
    end
    
    # Task-specific adjustments
    if env.current_task == FILE_OP
        if action == 3 && env.features[4] < 0.3  # Delete with low permissions
            reward -= 2.0f0
        end
    elseif env.current_task == RESOURCE_MGMT
        if action == 1 && env.features[14] > 0.9  # Execute at high CPU
            reward -= 4.0f0
        elseif action == 5 && load_score(env) < 60  # Reject at low load
            reward -= 2.0f0
        end
    end
    
    success = action == optimal
    env.episode_count[Int(env.current_task)] += 1
    if success
        env.success_count[Int(env.current_task)] += 1
    end
    
    info = Dict(
        "task" => Int(env.current_task),
        "level" => env.curriculum_level,
        "optimal" => optimal,
        "success" => success,
        "distance" => distance
    )
    
    return state_to_vector(env), reward, true, info
end

function load_score(env::ImprovedSystemTaskEnv)::Float32
    return (env.features[14] + env.features[15]) * 50 + env.features[16] * 20
end

# ============================================================================
# INITIALIZATION
# ============================================================================

println("\n[2/6] Initializing improved brain (hidden=256)...")

const STATE_DIM = 25
const MAX_ACTIONS = 8

brain = IncrementalBrain(
    state_dim=STATE_DIM,
    action_dim=MAX_ACTIONS,
    hidden_dim=256,  # Increased from 128
    learning_rate=0.03f0
)

learning_state = LearningState(
    base_learning_rate=0.03f0,
    curriculum_level=1
)

# Load previous best
system_tasks_path = joinpath(@__DIR__, "itheris_system_tasks_trained.json")
if isfile(system_tasks_path)
    println("   📂 Loading previous system tasks model...")
    try
        data = JSON.parsefile(system_tasks_path)
        # Transfer weights
        for i in 1:MAX_ACTIONS
            for j in 1:STATE_DIM
                if i <= length(data["policy_weights"]) && j <= length(data["policy_weights"][1])
                    brain.policy_weights[i, j] = Float32(data["policy_weights"][i][j])
                end
            end
        end
        brain.policy_bias[1:min(length(data["policy_bias"]), MAX_ACTIONS)] = 
            convert.(Float32, data["policy_bias"][1:min(end, MAX_ACTIONS)])
        println("   ✅ Loaded and enhanced previous model")
    catch e
        println("   ⚠️  Could not load: $e")
    end
else
    println("   🔄 Starting fresh with larger capacity")
end

env = ImprovedSystemTaskEnv()
buffer = create_replay_buffer(20000)

println("   ✅ Brain ready: $(size(brain.policy_weights)) policy")

# ============================================================================
# POLICY FUNCTIONS
# ============================================================================

softmax(x::Vector{Float32}) = begin
    mx = maximum(x)
    ex = exp.(x .- mx)
    ex ./ sum(ex)
end

function select_action(brain::IncrementalBrain, state::Vector{Float32}, max_actions::Int, deterministic::Bool=false)
    logits = brain.policy_weights * state .+ brain.policy_bias
    probs = softmax(logits)
    
    # Mask to valid actions
    valid_probs = probs[1:max_actions]
    valid_probs ./= sum(valid_probs)
    
    entropy = -sum(valid_probs .* log.(clamp.(valid_probs, 1f-8, 1f0)))
    
    if deterministic
        action = argmax(valid_probs)
    else
        r = rand(Float32)
        cumsum = Float32(0.0)
        action = 1
        for i in 1:max_actions
            cumsum += valid_probs[i]
            if r <= cumsum
                action = i
                break
            end
        end
    end
    
    log_prob = log(clamp(valid_probs[action], 1f-8, 1f0))
    value = dot(vec(brain.value_weights), state) + brain.value_bias[1]
    
    return action, log_prob, value, entropy
end

# ============================================================================
# TRAINING FUNCTIONS
# ============================================================================

function collect_episode(env::ImprovedSystemTaskEnv, brain::IncrementalBrain, task::TaskType, level::Int)
    reset_task!(env, task, level)
    
    s = state_to_vector(env)
    a, lp, v, ent = select_action(brain, s, env.max_actions, false)
    
    _, r, done, info = step!(env, a)
    
    return r, s, a, lp, v, ent, info
end

function update_brain!(brain::IncrementalBrain, learning_state::LearningState,
                      states, actions, rewards, log_probs, values)
    T = length(states)
    if T < 2
        return
    end
    
    # Returns
    returns = Float32[rewards[t] + 0.99f0 * (t < T ? values[t+1] : 0.0f0) for t in 1:T]
    advantages = returns .- values
    
    # Normalize
    if length(advantages) > 1
        adv_mean = mean(advantages)
        adv_std = std(advantages)
        if adv_std > 1f-8
            advantages = (advantages .- adv_mean) ./ (adv_std .+ 1f-8)
        end
    end
    
    # Update with PPO
    lr = learning_state.current_learning_rate
    for t in 1:T
        s = states[t]
        a = actions[t]
        adv = advantages[t]
        old_lp = log_probs[t]
        
        logits = brain.policy_weights * s .+ brain.policy_bias
        probs = softmax(logits)
        new_lp = log(clamp(probs[a], 1f-8, 1f0))
        
        ratio = exp(new_lp - old_lp)
        surr1 = ratio * adv
        surr2 = clamp(ratio, 0.8f0, 1.2f0) * adv
        policy_loss = -min(surr1, surr2)
        
        # Policy grad
        for j in 1:MAX_ACTIONS
            if j == a
                pg = (1f0 - probs[j]) * policy_loss
            else
                pg = -probs[j] * policy_loss
            end
            brain.policy_weights[j, :] .+= lr * pg .* s / Float32(T)
        end
        
        # Value
        v_pred = dot(vec(brain.value_weights), s) + brain.value_bias[1]
        v_error = v_pred - returns[t]
        brain.value_weights .-= lr * 0.5f0 * v_error * reshape(s, 1, :) / Float32(T)
    end
    
    # Clip
    policy_norm = norm(brain.policy_weights)
    if policy_norm > 1.0f0
        brain.policy_weights .*= 1.0f0 / policy_norm
    end
end

function evaluate_task(env::ImprovedSystemTaskEnv, brain::IncrementalBrain, task::TaskType, level::Int, n_eps::Int=30)
    correct = 0
    close = 0  # Within 1 action
    rewards = Float32[]
    
    for _ in 1:n_eps
        r, _, _, _, _, _, info = collect_episode(env, brain, task, level)
        push!(rewards, r)
        if info["success"]
            correct += 1
        elseif info["distance"] == 1
            close += 1
        end
    end
    
    return mean(rewards), correct / n_eps * 100, close / n_eps * 100
end

# ============================================================================
# MAIN TRAINING LOOP
# ============================================================================

println("\n[3/6] Starting improved curriculum training...")
println("-"^70)
println("Training: 3000 episodes per task (3 curriculum levels)")
println("-"^70)

all_rewards = Float32[]
task_stats = [Dict("rewards" => Float32[], "perfect" => 0, "close" => 0) for _ in 1:4]
global_best = Float32(-Inf)
global best_brain_state = nothing

start_time = now()

global total_eps = 0
for task_idx in 1:4
    task = TaskType(task_idx)
    task_name = TASK_NAMES[task_idx]
    curriculum = CURRICULUM[task]
    
    println("\n📚 $task_name - Curriculum Training:")
    
    for (level_idx, (num_actions, level_eps)) in enumerate(curriculum)
        println("  Level $level_idx: $num_actions actions ($level_eps episodes)")
        
        for ep in 1:level_eps
            global total_eps += 1
            
            # Collect and learn
            r, s, a, lp, v, ent, info = collect_episode(env, brain, task, level_idx)
            
            push!(all_rewards, r)
            push!(task_stats[task_idx]["rewards"], r)
            
            if info["success"]
                task_stats[task_idx]["perfect"] += 1
            elseif info["distance"] == 1
                task_stats[task_idx]["close"] += 1
            end
            
            # Store and learn
            push_experience!(buffer, s, a, r, s, true; value=v, log_prob=lp)
            
            if buffer.size >= 32 && ep % 4 == 0
                batch = sample_batch(buffer, 32)
                update_brain!(brain, learning_state,
                             batch["states"], batch["actions"], batch["rewards"],
                             batch["log_probs"], batch["values"])
            end
            
            # Track best
            global global_best, best_brain_state
            if total_eps >= 100
                recent = all_rewards[max(1, end-99):end]
                recent_avg = mean(recent)
                if recent_avg > global_best
                    global_best = recent_avg
                    best_brain_state = Dict(
                        "policy_weights" => deepcopy(brain.policy_weights),
                        "policy_bias" => deepcopy(brain.policy_bias),
                        "value_weights" => deepcopy(brain.value_weights),
                        "value_bias" => deepcopy(brain.value_bias)
                    )
                end
            end
            
            # Progress
            if ep % 200 == 0
                recent_task = task_stats[task_idx]["rewards"][max(1, end-199):end]
                perf = count(recent_task .> 5.0) / length(recent_task) * 100
                close_rate = count(x -> x > 0 && x < 10, recent_task) / length(recent_task) * 100
                
                elapsed = now() - start_time
                eps_per_sec = total_eps / (Dates.value(elapsed) / 1000)
                
                println("    L$(level_idx) Ep $(lpad(ep,4)): perfect=$(round(perf,digits=0))% " *
                        "close=$(round(close_rate,digits=0))% " *
                        "best=$(round(global_best,digits=2)) " *
                        "[$(round(eps_per_sec,digits=1)) eps/s]")
            end
        end
        
        # Level completion eval
        avg_r, perfect_rate, close_rate = evaluate_task(env, brain, task, level_idx, 50)
        println("    ✅ Level $level_idx complete: $(round(perfect_rate,digits=1))% perfect, " *
                "$(round(close_rate,digits=1))% close")
    end
end

println("-"^70)

# ============================================================================
# FINAL ANALYSIS
# ============================================================================

println("\n[4/6] Final analysis...")

println("\n📊 PER-TASK PERFORMANCE (with curriculum):")
for i in 1:4
    task_name = TASK_NAMES[i]
    stats = task_stats[i]
    total_eps = length(stats["rewards"])
    if total_eps > 0
        perfect_rate = stats["perfect"] / total_eps * 100
        close_rate = stats["close"] / total_eps * 100
        avg_r = mean(stats["rewards"])
        
        println("   $task_name:")
        println("      Perfect decisions: $(round(perfect_rate, digits=1))%")
        println("      Close decisions:   $(round(close_rate, digits=1))%")
        println("      Total effective:   $(round(perfect_rate + close_rate, digits=1))%")
        println("      Avg reward:        $(round(avg_r, digits=2))")
        println("      Episodes:          $total_eps")
    end
end

overall_perfect = sum([s["perfect"] for s in task_stats]) / total_eps * 100
overall_close = sum([s["close"] for s in task_stats]) / total_eps * 100

println("\n📊 OVERALL STATISTICS:")
println("   ════════════════════════════════════════")
println("   Total episodes:     $total_eps")
println("   Perfect accuracy:   $(round(overall_perfect, digits=1))%")
println("   Close accuracy:     $(round(overall_close, digits=1))%")
println("   Effective total:    $(round(overall_perfect + overall_close, digits=1))%")
println("   Global best:        $(round(global_best, digits=2))")
println("   Buffer size:        $(buffer.size)")
println("   ════════════════════════════════════════")

# ============================================================================
# CROSS-TASK EVALUATION
# ============================================================================

println("\n[5/6] Cross-task evaluation...")

println("\n   Full capability test (100 episodes per task):")
for i in 1:4
    task = TaskType(i)
    task_name = TASK_NAMES[i]
    
    # Test on full action space
    avg_r, perfect, close = evaluate_task(env, brain, task, 3, 100)
    
    println("   $task_name:")
    println("      Perfect: $(round(perfect, digits=1))%")
    println("      Close:   $(round(close, digits=1))%")
    println("      Total:   $(round(perfect + close, digits=1))%")
end

# ============================================================================
# SAVE MODEL
# ============================================================================

println("\n[6/6] Saving improved system tasks model...")

final_save = Dict(
    "policy_weights" => brain.policy_weights,
    "policy_bias" => brain.policy_bias,
    "value_weights" => brain.value_weights,
    "value_bias" => brain.value_bias,
    "total_episodes" => total_eps,
    "task_performance" => Dict(
        TASK_NAMES[i] => Dict(
            "perfect" => task_stats[i]["perfect"] / length(task_stats[i]["rewards"]) * 100,
            "close" => task_stats[i]["close"] / length(task_stats[i]["rewards"]) * 100,
            "episodes" => length(task_stats[i]["rewards"])
        ) for i in 1:4
    ),
    "overall_perfect" => overall_perfect,
    "overall_close" => overall_close,
    "global_best" => global_best,
    "config" => "improved_v2_curriculum",
    "saved_at" => string(now())
)

final_path = joinpath(@__DIR__, "itheris_system_tasks_improved.json")
open(final_path, "w") do f
    JSON.print(f, final_save, 2)
end

println("   ✅ Improved model saved: $final_path")

println("\n" * "="^70)
println("IMPROVED SYSTEM TASK TRAINING COMPLETE")
println("="^70)

prev_overall = 15.5f0
new_overall = overall_perfect + overall_close
if new_overall > prev_overall + 10
    println("\n🎉 SIGNIFICANT IMPROVEMENT!")
    println("   Previous: $(round(prev_overall, digits=1))% effective")
    println("   New:      $(round(new_overall, digits=1))% effective")
    println("   Gain:     +$(round(new_overall - prev_overall, digits=1)) percentage points")
elseif new_overall > prev_overall
    println("\n✅ Improvement achieved: $(round(new_overall - prev_overall, digits=1)) points")
else
    println("\n⚠️  Need further optimization")
end
