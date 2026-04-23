#!/usr/bin/env julia
# Continuous Learning System for Itheris
# Runs ongoing training with periodic evaluation

using Pkg
project_path = joinpath(dirname(@__FILE__), "adaptive-kernel")
Pkg.activate(project_path)

using LinearAlgebra: dot, norm
using Statistics: mean, std, median
using Random
using JSON
using Dates

println("="^70)
println("ITHERIS CONTINUOUS LEARNING SYSTEM")
println("="^70)

# Load OnlineLearning
println("\n[1/5] Loading learning module...")
include(joinpath(@__DIR__, "adaptive-kernel/cognition/learning/OnlineLearning.jl"))
using .OnlineLearning
println("   ✅ OnlineLearning loaded")

# ============================================================================
# CONFIGURATION
# ============================================================================

const GRID_SIZE = 5
const STATE_DIM = 25
const ACTION_DIM = 4
const GAMMA = 0.99f0
const LAMBDA = 0.95f0
const MAX_STEPS = 20

const BATCH_SIZE = 50          # Episodes per training batch
const EVAL_INTERVAL = 200      # Episodes between evaluations
const SAVE_INTERVAL = 100      # Episodes between saves
const TOTAL_EPISODES = 1000    # Total training run

const INITIAL_LR = 0.03f0
const MIN_LR = 0.001f0

# ============================================================================
# GRIDWORLD ENVIRONMENT
# ============================================================================

mutable struct GridWorld
    position::Tuple{Int,Int}
    target::Tuple{Int,Int}
    obstacles::Set{Tuple{Int,Int}}
    steps::Int
end

function reset!(env::GridWorld)
    env.position = (rand(1:GRID_SIZE), rand(1:GRID_SIZE))
    env.target = (rand(1:GRID_SIZE), rand(1:GRID_SIZE))
    while env.position == env.target
        env.target = (rand(1:GRID_SIZE), rand(1:GRID_SIZE))
    end
    
    empty!(env.obstacles)
    while length(env.obstacles) < 2
        obs = (rand(1:GRID_SIZE), rand(1:GRID_SIZE))
        if obs != env.position && obs != env.target
            push!(env.obstacles, obs)
        end
    end
    
    env.steps = 0
end

const ACTIONS = [(0,1), (0,-1), (1,0), (-1,0)]

function state_to_vector(env::GridWorld)::Vector{Float32}
    vec = zeros(Float32, STATE_DIM)
    idx = (env.position[1] - 1) * 5 + env.position[2]
    if idx <= 25
        vec[idx] = 1.0f0
    end
    target_idx = (env.target[1] - 1) * 5 + env.target[2]
    if target_idx <= 25
        vec[target_idx] = 0.5f0
    end
    return vec
end

function step!(env::GridWorld, action::Int)::Tuple{Vector{Float32}, Float32, Bool, Dict}
    env.steps += 1
    dx, dy = ACTIONS[action]
    attempted = (env.position[1] + dx, env.position[2] + dy)
    
    hit_wall = false
    hit_obstacle = false
    
    if attempted[1] < 1 || attempted[1] > GRID_SIZE ||
       attempted[2] < 1 || attempted[2] > GRID_SIZE
        hit_wall = true
        new_pos = env.position
    elseif attempted in env.obstacles
        hit_obstacle = true
        new_pos = env.position
    else
        new_pos = attempted
    end
    
    old_dist = abs(env.position[1] - env.target[1]) + abs(env.position[2] - env.target[2])
    env.position = new_pos
    new_dist = abs(env.position[1] - env.target[1]) + abs(env.position[2] - env.target[2])
    
    reached = (env.position == env.target)
    
    reward = if reached
        10.0f0 + 5.0f0 / env.steps
    elseif hit_wall
        -0.3f0
    elseif hit_obstacle
        -1.0f0
    elseif new_dist < old_dist
        0.3f0
    else
        -0.2f0
    end
    
    done = reached || env.steps >= MAX_STEPS
    info = Dict("reached" => reached)
    
    return state_to_vector(env), reward, done, info
end

# ============================================================================
# INITIALIZATION
# ============================================================================

println("\n[2/5] Initializing brain...")

brain = IncrementalBrain(
    state_dim=STATE_DIM,
    action_dim=ACTION_DIM,
    hidden_dim=64,
    learning_rate=INITIAL_LR
)

learning_state = LearningState(
    base_learning_rate=INITIAL_LR,
    curriculum_level=1
)

# Load previous training if available
model_files = [
    "itheris_curriculum_trained.json",
    "itheris_optimized_trained.json",
    "itheris_live_trained.json"
]

loaded = false
for model_file in model_files
    path = joinpath(@__DIR__, model_file)
    if isfile(path)
        println("   📂 Loading: $model_file")
        try
            data = JSON.parsefile(path)
            brain.policy_weights = convert.(Float32, hcat(data["policy_weights"]...))
            brain.policy_bias = convert.(Float32, data["policy_bias"])
            brain.value_weights = convert.(Float32, hcat(data["value_weights"]...))
            brain.value_bias = convert.(Float32, data["value_bias"])
            loaded = true
            println("   ✅ Loaded pretrained weights")
            break
        catch e
            println("   ⚠️  Failed to load $model_file: $e")
        end
    end
end

if !loaded
    println("   🔄 Starting with fresh brain")
end

env = GridWorld((1,1), (GRID_SIZE,GRID_SIZE), Set{Tuple{Int,Int}}(), 0)
buffer = create_replay_buffer(10000)

println("   ✅ Brain ready: $(size(brain.policy_weights)) policy")

# ============================================================================
# POLICY FUNCTIONS
# ============================================================================

softmax(x::Vector{Float32}) = begin
    mx = maximum(x)
    ex = exp.(x .- mx)
    ex ./ sum(ex)
end

function select_action(brain::IncrementalBrain, state::Vector{Float32}, deterministic::Bool=false)
    logits = brain.policy_weights * state .+ brain.policy_bias
    probs = softmax(logits)
    
    entropy = -sum(probs .* log.(clamp.(probs, 1f-8, 1f0)))
    
    if deterministic
        action = argmax(probs)
    else
        r = rand(Float32)
        cumsum = Float32(0.0)
        action = 1
        for (i,p) in enumerate(probs)
            cumsum += p
            if r <= cumsum
                action = i
                break
            end
        end
    end
    
    log_prob = log(clamp(probs[action], 1f-8, 1f0))
    value = dot(vec(brain.value_weights), state) + brain.value_bias[1]
    
    return action, log_prob, value, entropy, probs
end

# ============================================================================
# TRAINING FUNCTIONS
# ============================================================================

function collect_episode(env::GridWorld, brain::IncrementalBrain)
    reset!(env)
    
    states = Vector{Float32}[]
    actions = Int[]
    rewards = Float32[]
    log_probs = Float32[]
    values = Float32[]
    entropies = Float32[]
    
    total_reward = Float32(0.0)
    done = false
    
    while !done
        s = state_to_vector(env)
        a, lp, v, ent, _ = select_action(brain, s, false)
        
        _, r, done, info = step!(env, a)
        
        push!(states, s)
        push!(actions, a)
        push!(rewards, r)
        push!(log_probs, lp)
        push!(values, v)
        push!(entropies, ent)
        
        total_reward += r
    end
    
    return total_reward, states, actions, rewards, log_probs, values, entropies
end

function update_brain!(brain::IncrementalBrain, learning_state::LearningState,
                      states, actions, rewards, log_probs, values)
    T = length(states)
    if T == 0
        return
    end
    
    # GAE
    returns = zeros(Float32, T)
    advantages = zeros(Float32, T)
    gae = 0.0f0
    
    for t in T:-1:1
        next_val = t < T ? values[t+1] : 0.0f0
        delta = rewards[t] + GAMMA * next_val - values[t]
        gae = delta + LAMBDA * GAMMA * gae
        advantages[t] = gae
        returns[t] = gae + values[t]
    end
    
    # Normalize
    if length(advantages) > 1
        adv_mean = mean(advantages)
        adv_std = std(advantages)
        if adv_std > 1f-8
            advantages = (advantages .- adv_mean) ./ (adv_std .+ 1f-8)
        end
    end
    
    # Update
    lr = learning_state.current_learning_rate
    for t in 1:T
        s = states[t]
        a = actions[t]
        adv = advantages[t]
        ret = returns[t]
        old_lp = log_probs[t]
        
        logits = brain.policy_weights * s .+ brain.policy_bias
        probs = softmax(logits)
        new_lp = log(clamp(probs[a], 1f-8, 1f0))
        
        # PPO
        ratio = exp(new_lp - old_lp)
        surr1 = ratio * adv
        surr2 = clamp(ratio, 0.8f0, 1.2f0) * adv
        policy_loss = -min(surr1, surr2)
        
        for j in 1:ACTION_DIM
            if j == a
                grad_scale = (1f0 - probs[j]) * policy_loss
            else
                grad_scale = -probs[j] * policy_loss
            end
            brain.policy_weights[j, :] .+= lr * grad_scale .* s / Float32(T)
        end
        
        v_pred = dot(vec(brain.value_weights), s) + brain.value_bias[1]
        v_error = v_pred - ret
        brain.value_weights .-= lr * 0.5f0 * v_error * reshape(s, 1, :) / Float32(T)
    end
    
    # Clip
    policy_norm = norm(brain.policy_weights)
    if policy_norm > 0.5f0
        brain.policy_weights .*= 0.5f0 / policy_norm
    end
end

function evaluate_policy(env::GridWorld, brain::IncrementalBrain, n_eps::Int=10)
    rewards = Float32[]
    for _ in 1:n_eps
        total_r, _, _, _, _, _, _ = collect_episode(env, brain)
        push!(rewards, total_r)
    end
    return mean(rewards), count(rewards .> 5.0) / n_eps * 100
end

# ============================================================================
# MAIN TRAINING LOOP
# ============================================================================

println("\n[3/5] Starting continuous training...")
println("-"^70)
println("Training plan:")
println("  • $TOTAL_EPISODES total episodes")
println("  • Evaluate every $EVAL_INTERVAL episodes")
println("  • Save every $SAVE_INTERVAL episodes")
println("  • Batch size: $BATCH_SIZE")
println("-"^70)

rewards_history = Float32[]
success_history = Bool[]
entropy_history = Float32[]
global_best = Float32(-Inf)
best_brain_state = nothing

start_time = now()

for ep in 1:TOTAL_EPISODES
    # Collect episode
    total_r, states, actions, rewards, log_probs, values, entropies = collect_episode(env, brain)
    
    push!(rewards_history, total_r)
    push!(success_history, total_r > 5.0)
    push!(entropy_history, mean(entropies))
    
    # Add to buffer
    T = length(states)
    for t in 1:T
        next_s = t < T ? states[t+1] : states[t]
        done_flag = t == T
        push_experience!(buffer, states[t], actions[t], rewards[t], next_s, done_flag;
                        value=values[t], log_prob=log_probs[t])
    end
    
    # Update policy
    update_brain!(brain, learning_state, states, actions, rewards, log_probs, values)
    
    # Track best
    global global_best, best_brain_state
    if ep >= 50
        recent = rewards_history[max(1, ep-49):ep]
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
    
    # Adaptive LR
    if ep > 100 && ep % 50 == 0
        recent = rewards_history[max(1, ep-49):ep]
        older = rewards_history[max(1, ep-99):ep-50]
        trend = mean(recent) - mean(older)
        
        if trend < -0.5f0 && learning_state.current_learning_rate > MIN_LR
            learning_state.current_learning_rate *= 0.95f0
        elseif trend > 0.5f0 && learning_state.current_learning_rate < INITIAL_LR
            learning_state.current_learning_rate *= 1.02f0
        end
    end
    
    # Progress reporting
    if ep % 50 == 0
        window = min(50, ep)
        recent = rewards_history[max(1, ep-window+1):ep]
        avg_r = mean(recent)
        med_r = median(recent)
        success_rate = count(recent .> 5.0) / window * 100
        avg_ent = mean(entropy_history[max(1, ep-window+1):ep])
        
        elapsed = now() - start_time
        eps_per_sec = ep / (Dates.value(elapsed) / 1000)
        
        println("Ep $(lpad(ep,4)): avg=$(round(avg_r,digits=2)) med=$(round(med_r,digits=2)) " *
                "succ=$(round(success_rate,digits=0))% ent=$(round(avg_ent,digits=2)) " *
                "lr=$(round(learning_state.current_learning_rate,digits=4)) " *
                "best=$(round(global_best,digits=2)) " *
                "[$(round(eps_per_sec,digits=1)) eps/s]")
    end
    
    # Evaluation
    if ep % EVAL_INTERVAL == 0 && ep > 0
        println("\n   📊 EVALUATION at episode $ep:")
        eval_avg, eval_success = evaluate_policy(env, brain, 20)
        println("      Eval avg: $(round(eval_avg, digits=2))")
        println("      Eval success: $(round(eval_success, digits=1))%")
        
        # Restore best if evaluation is poor
        global best_brain_state
        if eval_avg < global_best - 2.0f0 && best_brain_state !== nothing
            println("      🔄 Restoring best model (eval below best)")
            brain.policy_weights .= best_brain_state["policy_weights"]
            brain.policy_bias .= best_brain_state["policy_bias"]
            brain.value_weights .= best_brain_state["value_weights"]
            brain.value_bias .= best_brain_state["value_bias"]
        end
    end
    
    # Save checkpoint
    if ep % SAVE_INTERVAL == 0 && ep > 0
        save_data = Dict(
            "policy_weights" => brain.policy_weights,
            "policy_bias" => brain.policy_bias,
            "value_weights" => brain.value_weights,
            "value_bias" => brain.value_bias,
            "episode" => ep,
            "rewards_history" => rewards_history,
            "best_avg" => global_best
        )
        
        checkpoint_path = joinpath(@__DIR__, "teaching_checkpoints", "checkpoint_$(ep).json")
        mkpath(dirname(checkpoint_path))
        open(checkpoint_path, "w") do f
            JSON.print(f, save_data, 2)
        end
        println("   💾 Checkpoint saved: episode $ep")
    end
end

println("-"^70)

# ============================================================================
# FINAL ANALYSIS
# ============================================================================

println("\n[4/5] Final analysis...")

first_50 = mean(rewards_history[1:50])
last_50 = mean(rewards_history[end-49:end])
best_window = let
    best_avg = Float32(-Inf)
    best_start = 1
    for i in 1:length(rewards_history)-49
        window_avg = mean(rewards_history[i:i+49])
        if window_avg > best_avg
            best_avg = window_avg
            best_start = i
        end
    end
    (best_start, best_avg)
end

overall_success = count(rewards_history .> 5.0) / TOTAL_EPISODES * 100

println("\n📊 TRAINING RESULTS:")
println("   ════════════════════════════════════════")
println("   Total episodes:    $TOTAL_EPISODES")
println("   ════════════════════════════════════════")
println("   First 50 eps:      $(round(first_50, digits=2))")
println("   Last 50 eps:       $(round(last_50, digits=2))")
println("   Best 50 window:    $(round(best_window[2], digits=2)) (eps $(best_window[1])-$(best_window[1]+49))")
println("   ════════════════════════════════════════")
println("   Overall success:   $(round(overall_success, digits=1))%")
println("   Global best:       $(round(global_best, digits=2))")
println("   Buffer size:       $(buffer.size)")
println("   ════════════════════════════════════════")

improvement = last_50 - first_50
if best_window[2] > first_50 + 3.0f0
    println("\n   ✅ EXCELLENT - Strong learning achieved!")
elseif best_window[2] > first_50 + 1.5f0
    println("\n   ✅ GOOD - Clear improvement!")
elseif improvement > 0
    println("\n   ⚠️  MODERATE - Some improvement, consider more training")
else
    println("\n   ⚠️  LIMITED - Check hyperparameters")
end

# ============================================================================
# DEMONSTRATION
# ============================================================================

println("\n[5/5] Final demonstration...")

function visualize_episode(env::GridWorld, brain::IncrementalBrain)
    reset!(env)
    path = [env.position]
    total_r = Float32(0.0)
    
    for step in 1:MAX_STEPS
        s = state_to_vector(env)
        a, _, _, _, _ = select_action(brain, s, true)
        
        _, r, done, _ = step!(env, a)
        total_r += r
        push!(path, env.position)
        
        if done
            break
        end
    end
    
    # Visualize
    for row in 1:GRID_SIZE
        line = "      "
        for col in 1:GRID_SIZE
            pos = (row, col)
            if pos == path[1]
                line *= "S "
            elseif pos == env.target
                line *= "G "
            elseif pos in env.obstacles
                line *= "█ "
            elseif pos in path[2:end-1]
                line *= "· "
            elseif pos == path[end] && pos != env.target
                line *= "E "
            else
                line *= "· "
            end
        end
        println(line)
    end
    
    reached = path[end] == env.target
    println("   Reward: $(round(total_r, digits=1)) | Steps: $(length(path)-1) | Reached: $reached")
    return reached
end

demo_successes = 0
for i in 1:5
    println("\n   Demo $i:")
    reached = visualize_episode(env, brain)
    if reached
        demo_successes += 1
    end
end
println("\n   Demo success rate: $(demo_successes)/5 ($(demo_successes*20)%)")

# ============================================================================
# SAVE FINAL MODEL
# ============================================================================

final_save = Dict(
    "policy_weights" => brain.policy_weights,
    "policy_bias" => brain.policy_bias,
    "value_weights" => brain.value_weights,
    "value_bias" => brain.value_bias,
    "total_episodes" => TOTAL_EPISODES,
    "rewards_history" => rewards_history,
    "statistics" => Dict(
        "first_50" => first_50,
        "last_50" => last_50,
        "best_window" => best_window[2],
        "improvement" => improvement,
        "overall_success" => overall_success,
        "global_best" => global_best
    ),
    "saved_at" => string(now())
)

final_path = joinpath(@__DIR__, "itheris_continuous_trained.json")
open(final_path, "w") do f
    JSON.print(f, final_save, 2)
end

println("\n   ✅ Final model saved: $final_path")

println("\n" * "="^70)
println("CONTINUOUS LEARNING COMPLETE")
println("="^70)
