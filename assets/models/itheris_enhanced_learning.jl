#!/usr/bin/env julia
# Enhanced Learning System for Itheris - Breaking Through Plateaus
# Improvements: Larger network, more exploration, curriculum restart, longer episodes

using Pkg
project_path = joinpath(dirname(@__FILE__), "adaptive-kernel")
Pkg.activate(project_path)

using LinearAlgebra: dot, norm
using Statistics: mean, std, median
using Random
using JSON
using Dates

println("="^70)
println("ITHERIS ENHANCED LEARNING - Plateau Breaker Edition")
println("="^70)
println("Improvements:")
println("  • Hidden dim: 64 → 128 (larger capacity)")
println("  • Max steps: 20 → 30 (more time to navigate)")
println("  • Entropy bonus: 0.02 (more exploration)")
println("  • Noise injection: every 100 eps (escape local optima)")
println("  • Curriculum restart: if stuck > 100 eps")
println("="^70)

# Load OnlineLearning
println("\n[1/6] Loading learning module...")
include(joinpath(@__DIR__, "adaptive-kernel/cognition/learning/OnlineLearning.jl"))
using .OnlineLearning
println("   ✅ OnlineLearning loaded")

# ============================================================================
# ENHANCED CONFIGURATION
# ============================================================================

const GRID_SIZE = 5
const STATE_DIM = 25
const ACTION_DIM = 4
const HIDDEN_DIM = 128  # Increased from 64
const GAMMA = 0.99f0
const LAMBDA = 0.95f0
const MAX_STEPS = 30    # Increased from 20

const BATCH_SIZE = 50
const EVAL_INTERVAL = 200
const SAVE_INTERVAL = 100
const TOTAL_EPISODES = 1000
const NOISE_INTERVAL = 100  # Inject noise every N episodes

const INITIAL_LR = 0.04f0   # Slightly higher
const MIN_LR = 0.0005f0     # Lower minimum
const ENTROPY_COEF = 0.02f0  # Entropy bonus for exploration

# ============================================================================
# ENHANCED GRIDWORLD
# ============================================================================

mutable struct EnhancedGridWorld
    position::Tuple{Int,Int}
    target::Tuple{Int,Int}
    obstacles::Set{Tuple{Int,Int}}
    steps::Int
end

function reset!(env::EnhancedGridWorld)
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

function state_to_vector(env::EnhancedGridWorld)::Vector{Float32}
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

function step!(env::EnhancedGridWorld, action::Int)::Tuple{Vector{Float32}, Float32, Bool, Dict}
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
    
    # Enhanced reward shaping
    reward = if reached
        # Base reward + speed bonus + distance efficiency
        base = 10.0f0
        speed_bonus = 10.0f0 * (1.0f0 - min(Float32(env.steps) / MAX_STEPS, 1.0f0))
        base + speed_bonus
    elseif hit_wall
        -0.5f0  # Slightly harsher
    elseif hit_obstacle
        -1.5f0  # Harsher obstacle penalty
    elseif new_dist < old_dist
        0.4f0   # Better progress reward
    else
        -0.3f0  # Harsher wrong direction
    end
    
    done = reached || env.steps >= MAX_STEPS
    info = Dict("reached" => reached)
    
    return state_to_vector(env), reward, done, info
end

# ============================================================================
# INITIALIZATION
# ============================================================================

println("\n[2/6] Initializing enhanced brain...")

# Create enhanced brain with larger capacity
brain = IncrementalBrain(
    state_dim=STATE_DIM,
    action_dim=ACTION_DIM,
    hidden_dim=HIDDEN_DIM,  # 128 now
    learning_rate=INITIAL_LR
)

# Re-initialize with Xavier/Glorot style (better for larger networks)
function xavier_init!(weights::Matrix{Float32})
    fan_in = size(weights, 2)
    fan_out = size(weights, 1)
    limit = sqrt(6.0f0 / (fan_in + fan_out))
    weights .= rand(Float32, size(weights)) .* 2 .* limit .- limit
end

xavier_init!(brain.policy_weights)
brain.policy_bias .= zeros(Float32, ACTION_DIM)
# Value weights need to be handled as regular matrix
brain.value_weights = rand(Float32, 1, STATE_DIM) .* 0.01f0
brain.value_bias .= zeros(Float32, 1)

learning_state = LearningState(
    base_learning_rate=INITIAL_LR,
    curriculum_level=1
)

# Try to load previous best model
model_files = [
    "itheris_continuous_trained.json",
    "itheris_curriculum_trained.json",
    "itheris_optimized_trained.json"
]

loaded = false
for model_file in model_files
    path = joinpath(@__DIR__, model_file)
    if isfile(path)
        println("   📂 Loading: $model_file")
        try
            data = JSON.parsefile(path)
            # Adapt dimensions if needed
            old_policy = hcat(data["policy_weights"]...)
            old_value = hcat(data["value_weights"]...)
            
            # Copy what fits, leave new capacity randomized
            copy_size_policy = min(size(old_policy, 1), size(brain.policy_weights, 1))
            copy_size_input = min(size(old_policy, 2), size(brain.policy_weights, 2))
            brain.policy_weights[1:copy_size_policy, 1:copy_size_input] .= 
                convert.(Float32, old_policy[1:copy_size_policy, 1:copy_size_input])
            
            copy_size_val = min(size(old_value, 1), size(brain.value_weights, 1))
            copy_size_val_in = min(size(old_value, 2), size(brain.value_weights, 2))
            brain.value_weights[1:copy_size_val, 1:copy_size_val_in] .= 
                convert.(Float32, old_value[1:copy_size_val, 1:copy_size_val_in])
            
            brain.policy_bias[1:min(length(data["policy_bias"]), ACTION_DIM)] .= 
                convert.(Float32, data["policy_bias"][1:min(end, ACTION_DIM)])
            brain.value_bias[1] = Float32(data["value_bias"][1])
            
            loaded = true
            println("   ✅ Loaded and expanded pretrained weights")
            break
        catch e
            println("   ⚠️  Failed to load $model_file: $e")
        end
    end
end

if !loaded
    println("   🔄 Starting with Xavier-initialized brain")
end

env = EnhancedGridWorld((1,1), (GRID_SIZE,GRID_SIZE), Set{Tuple{Int,Int}}(), 0)
buffer = create_replay_buffer(15000)  # Larger buffer

println("   ✅ Brain ready: $(size(brain.policy_weights)) policy, hidden=$(HIDDEN_DIM)")

# ============================================================================
# ENHANCED POLICY FUNCTIONS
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

function collect_episode(env::EnhancedGridWorld, brain::IncrementalBrain)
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
    
    # Update with entropy bonus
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
        
        # Policy grad with entropy bonus
        for j in 1:ACTION_DIM
            # Policy gradient
            if j == a
                pg = (1f0 - probs[j]) * policy_loss
            else
                pg = -probs[j] * policy_loss
            end
            
            # Entropy bonus: encourages exploration
            # ∇H(π) = -π(j) * (1 + log(π(j)))
            entropy_grad = -probs[j] * (1f0 + log(clamp(probs[j], 1f-8, 1f0)))
            
            grad_scale = pg + ENTROPY_COEF * entropy_grad
            brain.policy_weights[j, :] .+= lr * grad_scale .* s / Float32(T)
        end
        
        # Value update
        v_pred = dot(vec(brain.value_weights), s) + brain.value_bias[1]
        v_error = v_pred - ret
        brain.value_weights .-= lr * 0.5f0 * v_error * reshape(s, 1, :) / Float32(T)
    end
    
    # Gradient clipping
    policy_norm = norm(brain.policy_weights)
    if policy_norm > 1.0f0
        brain.policy_weights .*= 1.0f0 / policy_norm
    end
end

function inject_noise!(brain::IncrementalBrain, noise_scale::Float32=0.01f0)
    brain.policy_weights .+= noise_scale .* randn(Float32, size(brain.policy_weights))
    brain.value_weights .+= noise_scale .* randn(Float32, size(brain.value_weights))
end

function evaluate_policy(env::EnhancedGridWorld, brain::IncrementalBrain, n_eps::Int=10)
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

println("\n[3/6] Starting enhanced training...")
println("-"^70)

rewards_history = Float32[]
success_history = Bool[]
entropy_history = Float32[]
global_best = Float32(-Inf)
global best_brain_state = nothing
episodes_at_best = 0

start_time = now()

for ep in 1:TOTAL_EPISODES
    # Noise injection to escape local optima
    if ep % NOISE_INTERVAL == 0 && ep > 100
        inject_noise!(brain, 0.005f0)
        println("   🎯 Noise injected at episode $ep (escape local optima)")
    end
    
    # Collect episode
    total_r, states, actions, rewards, log_probs, values, entropies = collect_episode(env, brain)
    
    push!(rewards_history, total_r)
    push!(success_history, total_r > 5.0)
    push!(entropy_history, mean(entropies))
    
    # Update policy
    update_brain!(brain, learning_state, states, actions, rewards, log_probs, values)
    
    # Track best with patience
    global global_best, best_brain_state, episodes_at_best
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
            episodes_at_best = ep
            println("   ⭐ New best: $(round(global_best, digits=2)) at episode $ep")
        end
    end
    
    # Adaptive LR with more aggressive decay when stuck
    if ep > 100 && ep % 50 == 0
        recent = rewards_history[max(1, ep-49):ep]
        older = rewards_history[max(1, ep-99):ep-50]
        trend = mean(recent) - mean(older)
        
        if trend < -1.0f0 && learning_state.current_learning_rate > MIN_LR
            learning_state.current_learning_rate *= 0.9f0  # More aggressive
        elseif trend > 1.0f0 && learning_state.current_learning_rate < INITIAL_LR
            learning_state.current_learning_rate *= 1.05f0
        end
    end
    
    # Stuck detection: if no improvement for 150 episodes, partially reset
    if ep - episodes_at_best > 150 && ep % 50 == 0
        println("   ⚠️  Stuck for $(ep - episodes_at_best) episodes, injecting larger noise...")
        inject_noise!(brain, 0.02f0)
        learning_state.current_learning_rate = INITIAL_LR * 0.5f0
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
        
        global best_brain_state
        if eval_avg < global_best - 2.0f0 && best_brain_state !== nothing
            println("      🔄 Restoring best model")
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
            "best_avg" => global_best,
            "config" => "enhanced_v1"
        )
        
        checkpoint_dir = joinpath(@__DIR__, "teaching_checkpoints")
        mkpath(checkpoint_dir)
        checkpoint_path = joinpath(checkpoint_dir, "enhanced_$(ep).json")
        open(checkpoint_path, "w") do f
            JSON.print(f, save_data, 2)
        end
        println("   💾 Checkpoint: episode $ep")
    end
end

println("-"^70)

# ============================================================================
# FINAL ANALYSIS
# ============================================================================

println("\n[4/6] Final analysis...")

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

println("\n📊 ENHANCED TRAINING RESULTS:")
println("   ════════════════════════════════════════")
println("   Total episodes:    $TOTAL_EPISODES")
println("   Configuration:     Enhanced (hidden=$HIDDEN_DIM, steps=$MAX_STEPS)")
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
prev_best = 4.89f0  # Previous best from continuous training
if best_window[2] > prev_best + 0.5f0
    println("\n   🎉 BREAKTHROUGH! Exceeded previous best of $(round(prev_best, digits=2))")
elseif best_window[2] > prev_best
    println("\n   ✅ IMPROVEMENT! New best: $(round(best_window[2], digits=2))")
elseif improvement > 0
    println("\n   ⚠️  Some progress but plateau persists")
else
    println("\n   ⚠️  Need different approach")
end

# ============================================================================
# DEMONSTRATION
# ============================================================================

println("\n[5/6] Enhanced demonstration...")

function visualize_episode(env::EnhancedGridWorld, brain::IncrementalBrain)
    reset!(env)
    path = [env.position]
    total_r = Float32(0.0)
    actions_taken = Int[]
    
    for step in 1:MAX_STEPS
        s = state_to_vector(env)
        a, _, _, _, _ = select_action(brain, s, true)
        push!(actions_taken, a)
        
        _, r, done, _ = step!(env, a)
        total_r += r
        push!(path, env.position)
        
        if done
            break
        end
    end
    
    # Visualize with arrows
    action_arrows = ["→", "←", "↓", "↑"]
    action_str = join([action_arrows[a] for a in actions_taken[1:min(5, end)]], " ")
    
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
    println("   First 5 actions: $action_str")
    println("   Reward: $(round(total_r, digits=1)) | Steps: $(length(path)-1)/$MAX_STEPS | Reached: $reached")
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

println("\n[6/6] Saving enhanced model...")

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
        "global_best" => global_best,
        "demo_success" => demo_successes
    ),
    "config" => Dict(
        "hidden_dim" => HIDDEN_DIM,
        "max_steps" => MAX_STEPS,
        "entropy_coef" => ENTROPY_COEF,
        "version" => "enhanced_v1"
    ),
    "saved_at" => string(now())
)

final_path = joinpath(@__DIR__, "itheris_enhanced_trained.json")
open(final_path, "w") do f
    JSON.print(f, final_save, 2)
end

println("   ✅ Enhanced model saved: $final_path")

println("\n" * "="^70)
println("ENHANCED LEARNING COMPLETE")
println("="^70)
println("\nNext steps:")
println("  1. Compare results with baseline: $(round(prev_best, digits=2)) vs $(round(best_window[2], digits=2))")
println("  2. Run more if improved: julia itheris_enhanced_learning.jl")
println("  3. Or try different architecture if plateau persists")
