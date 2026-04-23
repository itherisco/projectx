#!/usr/bin/env julia
# Itheris System with Integrated Learning
# Runs the full Itheris brain while continuously training on experiences

using Pkg
project_path = joinpath(dirname(@__FILE__), "adaptive-kernel")
Pkg.activate(project_path)

using LinearAlgebra: dot, norm
using Statistics: mean, std, median
using Random
using JSON
using Dates

println("="^70)
println("ITHERIS SYSTEM + CONTINUOUS LEARNING")
println("="^70)

# Load Itheris Core
println("\n[1/7] Loading Itheris Core...")
include(joinpath(@__DIR__, "assets/models/ItherisCore.jl"))
println("   ✅ ItherisCore loaded")

# Load OnlineLearning
println("\n[2/7] Loading OnlineLearning module...")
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

const EPISODES_PER_BATCH = 50  # Train every N episodes
const LEARNING_RATE = 0.02f0

# ============================================================================
# DUAL-MODE ENVIRONMENT
# ============================================================================
# Simulates both gridworld tasks AND real system interactions

mutable struct HybridEnvironment
    mode::Symbol  # :gridworld or :system
    # Gridworld state
    position::Tuple{Int,Int}
    target::Tuple{Int,Int}
    obstacles::Set{Tuple{Int,Int}}
    steps::Int
    # System interaction tracking
    last_action_success::Bool
    last_action_reward::Float32
    system_task_queue::Vector{Dict}
end

function HybridEnvironment()
    return HybridEnvironment(
        :gridworld,
        (1, 1),
        (GRID_SIZE, GRID_SIZE),
        Set{Tuple{Int,Int}}(),
        0,
        true,
        0.0f0,
        Vector{Dict}()
    )
end

const ACTIONS = [(0,1), (0,-1), (1,0), (-1,0)]

function reset!(env::HybridEnvironment, mode::Symbol=:gridworld)
    env.mode = mode
    env.steps = 0
    
    if mode == :gridworld
        env.position = (rand(1:GRID_SIZE), rand(1:GRID_SIZE))
        env.target = (rand(1:GRID_SIZE), rand(1:GRID_SIZE))
        while env.position == env.target
            env.target = (rand(1:GRID_SIZE), rand(1:GRID_SIZE))
        end
        
        # 2 obstacles
        empty!(env.obstacles)
        while length(env.obstacles) < 2
            obs = (rand(1:GRID_SIZE), rand(1:GRID_SIZE))
            if obs != env.position && obs != env.target
                push!(env.obstacles, obs)
            end
        end
    end
    
    env.last_action_success = true
    env.last_action_reward = 0.0f0
end

function state_to_vector(env::HybridEnvironment)::Vector{Float32}
    vec = zeros(Float32, STATE_DIM)
    
    # Agent position
    idx = (env.position[1] - 1) * 5 + env.position[2]
    if idx <= 25
        vec[idx] = 1.0f0
    end
    
    # Target
    target_idx = (env.target[1] - 1) * 5 + env.target[2]
    if target_idx <= 25
        vec[target_idx] = 0.5f0
    end
    
    # System mode indicator
    if env.mode == :system
        vec[25] = 0.8f0
    end
    
    return vec
end

function step!(env::HybridEnvironment, action::Int)::Tuple{Vector{Float32}, Float32, Bool, Dict}
    env.steps += 1
    
    if env.mode == :gridworld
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
        info = Dict("reached" => reached, "mode" => "gridworld")
        
        return state_to_vector(env), reward, done, info
    else
        # System mode - use tracked reward from real interactions
        reward = env.last_action_reward
        done = !env.last_action_success || env.steps >= 10
        info = Dict("mode" => "system", "success" => env.last_action_success)
        return state_to_vector(env), reward, done, info
    end
end

# ============================================================================
# INITIALIZATION
# ============================================================================

println("\n[3/7] Initializing brain and environment...")

brain = IncrementalBrain(
    state_dim=STATE_DIM,
    action_dim=ACTION_DIM,
    hidden_dim=64,
    learning_rate=LEARNING_RATE
)

learning_state = LearningState(
    base_learning_rate=LEARNING_RATE,
    curriculum_level=1
)

# Try to load trained model
trained_model_path = joinpath(@__DIR__, "itheris_curriculum_trained.json")
if isfile(trained_model_path)
    println("   📂 Loading trained model from curriculum training...")
    try
        model_data = JSON.parsefile(trained_model_path)
        brain.policy_weights = Float32.(hcat(model_data["policy_weights"]...))
        brain.policy_bias = Float32.(model_data["policy_bias"])
        brain.value_weights = Float32.(hcat(model_data["value_weights"]...))
        brain.value_bias = Float32.(model_data["value_bias"])
        println("   ✅ Loaded pre-trained model")
    catch e
        println("   ⚠️  Could not load model: $e")
        println("   🔄 Starting with fresh brain")
    end
else
    println("   🔄 No trained model found, starting fresh")
end

env = HybridEnvironment()
reset!(env, :gridworld)

buffer = create_replay_buffer(10000)

println("   ✅ Brain initialized")
println("   ✅ Hybrid environment ready")

# ============================================================================
# POLICY FUNCTIONS
# ============================================================================

softmax(x::Vector{Float32}) = begin
    mx = maximum(x)
    ex = exp.(x .- mx)
    ex ./ sum(ex)
end

function select_action(brain::IncrementalBrain, state::Vector{Float32})
    logits = brain.policy_weights * state .+ brain.policy_bias
    probs = softmax(logits)
    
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
    
    log_prob = log(clamp(probs[action], 1f-8, 1f0))
    value = dot(vec(brain.value_weights), state) + brain.value_bias[1]
    entropy = -sum(probs .* log.(clamp.(probs, 1f-8, 1f0)))
    
    return action, log_prob, value, entropy, probs
end

# ============================================================================
# MAIN SYSTEM LOOP WITH LEARNING
# ============================================================================

println("\n[4/7] Starting main system loop...")
println("-"^70)
println("Commands:")
println("  gridworld    - Run gridworld training episode")
println("  status       - Show learning statistics")
println("  learn N      - Run N learning episodes")
println("  system       - Switch to system interaction mode")
println("  quit/exit    - Stop and save")
println("-"^70)

# Statistics
rewards_history = Float32[]
success_history = Bool[]
entropy_history = Float32[]
global_best = Float32(-Inf)
total_episodes = 0

function run_learning_episode(env::HybridEnvironment, brain::IncrementalBrain)
    reset!(env, :gridworld)
    
    episode_states = Vector{Float32}[]
    episode_actions = Int[]
    episode_rewards = Float32[]
    episode_log_probs = Float32[]
    episode_values = Float32[]
    
    total_reward = Float32(0.0)
    done = false
    
    while !done
        s = state_to_vector(env)
        a, lp, v, ent, _ = select_action(brain, s)
        
        _, r, done, info = step!(env, a)
        
        push!(episode_states, s)
        push!(episode_actions, a)
        push!(episode_rewards, r)
        push!(episode_log_probs, lp)
        push!(episode_values, v)
        
        total_reward += r
    end
    
    # Store in buffer
    T = length(episode_states)
    for t in 1:T
        next_s = t < T ? episode_states[t+1] : episode_states[t]
        done_flag = t == T
        push_experience!(buffer, episode_states[t], episode_actions[t],
                        episode_rewards[t], next_s, done_flag;
                        value=episode_values[t], log_prob=episode_log_probs[t])
    end
    
    return total_reward, episode_states, episode_actions, episode_rewards, episode_values, episode_log_probs
end

function update_policy!(brain::IncrementalBrain, 
                       states::Vector{Vector{Float32}},
                       actions::Vector{Int},
                       rewards::Vector{Float32},
                       values::Vector{Float32},
                       log_probs::Vector{Float32})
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
        
        # Forward
        logits = brain.policy_weights * s .+ brain.policy_bias
        probs = softmax(logits)
        new_lp = log(clamp(probs[a], 1f-8, 1f0))
        
        # PPO
        ratio = exp(new_lp - old_lp)
        surr1 = ratio * adv
        surr2 = clamp(ratio, 0.8f0, 1.2f0) * adv
        policy_loss = -min(surr1, surr2)
        
        # Policy grad
        for j in 1:ACTION_DIM
            if j == a
                grad_scale = (1f0 - probs[j]) * policy_loss
            else
                grad_scale = -probs[j] * policy_loss
            end
            brain.policy_weights[j, :] .+= lr * grad_scale .* s / Float32(T)
        end
        
        # Value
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

# Main interactive loop
println("\n🧠 ITHERIS is ready. Enter commands:")

while true
    print("\nitheris> ")
    line = readline()
    
    if isempty(line)
        continue
    end
    
    parts = split(line)
    cmd = lowercase(parts[1])
    
    if cmd == "quit" || cmd == "exit"
        println("\n   💾 Saving brain state...")
        break
        
    elseif cmd == "status"
        println("\n📊 SYSTEM STATUS:")
        println("   Episodes completed: $total_episodes")
        if !isempty(rewards_history)
            recent = rewards_history[max(1, end-49):end]
            println("   Last 50 avg reward: $(round(mean(recent), digits=2))")
            println("   Last 50 success: $(round(count(recent .> 5.0)/length(recent)*100, digits=1))%")
            println("   Best avg reward: $(round(global_best, digits=2))")
        end
        println("   Buffer size: $(buffer.size)")
        println("   Learning rate: $(round(learning_state.current_learning_rate, digits=5))")
        
    elseif cmd == "gridworld"
        # Run single episode
        total_r, states, actions, rewards, values, log_probs = run_learning_episode(env, brain)
        update_policy!(brain, states, actions, rewards, values, log_probs)
        
        push!(rewards_history, total_r)
        push!(success_history, total_r > 5.0)
        global total_episodes += 1
        
        println("   Episode $total_episodes: reward=$(round(total_r, digits=2))")
        
        # Track best
        if total_episodes >= 50
            recent = rewards_history[max(1, end-49):end]
            recent_avg = mean(recent)
            if recent_avg > global_best
                global_best = recent_avg
            end
        end
        
    elseif cmd == "learn" && length(parts) >= 2
        n = parse(Int, parts[2])
        println("   Running $n learning episodes...")
        
        for i in 1:n
            total_r, states, actions, rewards, values, log_probs = run_learning_episode(env, brain)
            update_policy!(brain, states, actions, rewards, values, log_probs)
            
            push!(rewards_history, total_r)
            push!(success_history, total_r > 5.0)
            global total_episodes += 1
            
            if i % 10 == 0
                print(".")
            end
        end
        println(" Done!")
        
        # Stats
        recent = rewards_history[max(1, end-min(n,50)+1):end]
        println("   Batch avg: $(round(mean(recent), digits=2))")
        
    elseif cmd == "system"
        println("   🖥️  System mode active")
        println("   (In full system, this would process real tasks)")
        println("   For now, running gridworld simulation...")
        
    elseif cmd == "demo"
        # Demonstration
        println("\n   Running demonstration episodes:")
        demo_rewards = Float32[]
        for i in 1:3
            total_r, _, _, _, _, _ = run_learning_episode(env, brain)
            push!(demo_rewards, total_r)
            reached = total_r > 5.0
            println("   Demo $i: reward=$(round(total_r, digits=2)) | Reached: $reached")
        end
        println("   Demo avg: $(round(mean(demo_rewards), digits=2))")
        
    else
        println("   Unknown command: $cmd")
        println("   Try: gridworld, status, learn N, demo, system, quit")
    end
end

# ============================================================================
# SAVE AND EXIT
# ============================================================================

println("\n[5/7] Saving final state...")

save_data = Dict(
    "policy_weights" => brain.policy_weights,
    "policy_bias" => brain.policy_bias,
    "value_weights" => brain.value_weights,
    "value_bias" => brain.value_bias,
    "total_episodes" => total_episodes,
    "rewards_history" => rewards_history,
    "statistics" => Dict(
        "final_avg" => isempty(rewards_history) ? 0.0f0 : mean(rewards_history[max(1,end-49):end]),
        "best_avg" => global_best,
        "total_episodes" => total_episodes
    ),
    "saved_at" => string(now())
)

save_path = joinpath(@__DIR__, "itheris_live_trained.json")
open(save_path, "w") do f
    JSON.print(f, save_data, 2)
end

println("   ✅ Brain saved to: $save_path")

println("\n[6/7] Final statistics:")
if !isempty(rewards_history)
    println("   Total episodes: $total_episodes")
    println("   Final 50 avg: $(round(mean(rewards_history[max(1,end-49):end]), digits=2))")
    println("   Best avg: $(round(global_best, digits=2))")
    println("   Overall success: $(round(count(rewards_history .> 5.0)/length(rewards_history)*100, digits=1))%")
end

println("\n[7/7] Shutdown complete.")
println("="^70)
println("ITHERIS SYSTEM + LEARNING COMPLETE")
println("="^70)
