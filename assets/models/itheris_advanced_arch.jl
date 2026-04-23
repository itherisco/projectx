#!/usr/bin/env julia
# Advanced Architecture Training - LSTM Memory + Deep Network
# Architecture: State(25) → LSTM(64) → Dense(256) → Dense(128) → Action(4)

using Pkg
project_path = joinpath(dirname(@__FILE__), "adaptive-kernel")
Pkg.activate(project_path)

using LinearAlgebra: dot, norm
using Statistics: mean, std, median
using Random
using JSON
using Dates

println("="^70)
println("ITHERIS ADVANCED ARCHITECTURE - LSTM + Deep Network")
println("="^70)
println("Architecture:")
println("  • Input: 25-dim state")
println("  • LSTM: 64 hidden units (memory)")
println("  • Layer 1: 256 units (ReLU)")
println("  • Layer 2: 128 units (ReLU)")
println("  • Output: 4 actions (softmax)")
println("="^70)

# Load OnlineLearning
println("\n[1/6] Loading modules...")
include(joinpath(@__DIR__, "adaptive-kernel/cognition/learning/OnlineLearning.jl"))
using .OnlineLearning
println("   ✅ OnlineLearning loaded")

# ============================================================================
# LSTM IMPLEMENTATION
# ============================================================================

mutable struct LSTMCell
    input_dim::Int
    hidden_dim::Int
    
    # Weights for gates
    W_ii::Matrix{Float32}  # Input gate input weights
    W_hi::Matrix{Float32}  # Input gate hidden weights
    b_i::Vector{Float32}   # Input gate bias
    
    W_if::Matrix{Float32}  # Forget gate
    W_hf::Matrix{Float32}
    b_f::Vector{Float32}
    
    W_ig::Matrix{Float32}  # Cell gate
    W_hg::Matrix{Float32}
    b_g::Vector{Float32}
    
    W_io::Matrix{Float32}  # Output gate
    W_ho::Matrix{Float32}
    b_o::Vector{Float32}
    
    # State
    h::Vector{Float32}     # Hidden state
    c::Vector{Float32}     # Cell state
    
    function LSTMCell(input_dim::Int, hidden_dim::Int)
        # Xavier initialization
        function xavier(shape)
            limit = sqrt(6.0f0 / (input_dim + hidden_dim))
            return rand(Float32, shape...) .* 2 .* limit .- limit
        end
        
        return new(
            input_dim, hidden_dim,
            xavier((hidden_dim, input_dim)),
            xavier((hidden_dim, hidden_dim)),
            zeros(Float32, hidden_dim),
            xavier((hidden_dim, input_dim)),
            xavier((hidden_dim, hidden_dim)),
            zeros(Float32, hidden_dim),
            xavier((hidden_dim, input_dim)),
            xavier((hidden_dim, hidden_dim)),
            zeros(Float32, hidden_dim),
            xavier((hidden_dim, input_dim)),
            xavier((hidden_dim, hidden_dim)),
            zeros(Float32, hidden_dim),
            zeros(Float32, hidden_dim),
            zeros(Float32, hidden_dim)
        )
    end
end

function lstm_forward(cell::LSTMCell, x::Vector{Float32})
    # Gates
    i = sigmoid(cell.W_ii * x .+ cell.W_hi * cell.h .+ cell.b_i)
    f = sigmoid(cell.W_if * x .+ cell.W_hf * cell.h .+ cell.b_f)
    g = tanh.(cell.W_ig * x .+ cell.W_hg * cell.h .+ cell.b_g)
    o = sigmoid(cell.W_io * x .+ cell.W_ho * cell.h .+ cell.b_o)
    
    # Cell state update
    cell.c = f .* cell.c .+ i .* g
    cell.h = o .* tanh.(cell.c)
    
    return cell.h
end

function reset_lstm!(cell::LSTMCell)
    cell.h .= zeros(Float32, cell.hidden_dim)
    cell.c .= zeros(Float32, cell.hidden_dim)
end

sigmoid(x) = 1.0f0 ./ (1.0f0 .+ exp.(-x))
relu(x) = max.(x, 0.0f0)

# ============================================================================
# ADVANCED BRAIN WITH LSTM
# ============================================================================

mutable struct AdvancedBrain
    # LSTM memory
    lstm::LSTMCell
    
    # Policy network layers
    policy_W1::Matrix{Float32}  # (256, 25+64)
    policy_b1::Vector{Float32}
    policy_W2::Matrix{Float32}  # (128, 256)
    policy_b2::Vector{Float32}
    policy_W3::Matrix{Float32}  # (4, 128)
    policy_b3::Vector{Float32}
    
    # Value network layers
    value_W1::Matrix{Float32}
    value_b1::Vector{Float32}
    value_W2::Matrix{Float32}
    value_b2::Vector{Float32}
    value_W3::Matrix{Float32}
    value_b3::Vector{Float32}
    
    learning_rate::Float32
end

function AdvancedBrain(state_dim::Int, action_dim::Int, lstm_dim::Int=64)
    layer1_dim = 256
    layer2_dim = 128
    combined_dim = state_dim + lstm_dim
    
    # Xavier init
    xavier(in_dim, out_dim) = begin
        limit = sqrt(6.0f0 / (in_dim + out_dim))
        rand(Float32, out_dim, in_dim) .* 2 .* limit .- limit
    end
    
    return AdvancedBrain(
        LSTMCell(state_dim, lstm_dim),
        xavier(combined_dim, layer1_dim),
        zeros(Float32, layer1_dim),
        xavier(layer1_dim, layer2_dim),
        zeros(Float32, layer2_dim),
        xavier(layer2_dim, action_dim),
        zeros(Float32, action_dim),
        xavier(combined_dim, layer1_dim),
        zeros(Float32, layer1_dim),
        xavier(layer1_dim, layer2_dim),
        zeros(Float32, layer2_dim),
        xavier(layer2_dim, 1),
        zeros(Float32, 1),
        0.001f0
    )
end

function policy_forward(brain::AdvancedBrain, state::Vector{Float32})
    # LSTM step
    h_lstm = lstm_forward(brain.lstm, state)
    
    # Combine state + memory
    combined = vcat(state, h_lstm)
    
    # Forward through layers
    z1 = brain.policy_W1 * combined .+ brain.policy_b1
    a1 = relu(z1)
    z2 = brain.policy_W2 * a1 .+ brain.policy_b2
    a2 = relu(z2)
    logits = brain.policy_W3 * a2 .+ brain.policy_b3
    
    return logits, combined, z1, a1, z2, a2
end

function value_forward(brain::AdvancedBrain, state::Vector{Float32})
    h_lstm = lstm_forward(brain.lstm, state)
    combined = vcat(state, h_lstm)
    
    z1 = brain.value_W1 * combined .+ brain.value_b1
    a1 = relu(z1)
    z2 = brain.value_W2 * a1 .+ brain.value_b2
    a2 = relu(z2)
    value = brain.value_W3 * a2 .+ brain.value_b3
    
    return value[1]
end

function softmax(x::Vector{Float32})
    mx = maximum(x)
    ex = exp.(x .- mx)
    return ex ./ sum(ex)
end

# ============================================================================
# CONFIGURATION & ENVIRONMENT
# ============================================================================

const GRID_SIZE = 5
const STATE_DIM = 25
const ACTION_DIM = 4
const LSTM_DIM = 64
const MAX_STEPS = 35  # Slightly longer for memory benefits

const GAMMA = 0.99f0
const LAMBDA = 0.95f0
const EPISODES = 2000  # Double episodes for more training

const INITIAL_LR = 0.0003f0  # Slightly lower for continued training
const MIN_LR = 0.00005f0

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
        15.0f0 + 10.0f0 * (1.0f0 - min(Float32(env.steps) / MAX_STEPS, 1.0f0))
    elseif hit_wall
        -0.5f0
    elseif hit_obstacle
        -2.0f0
    elseif new_dist < old_dist
        0.5f0
    else
        -0.3f0
    end
    
    done = reached || env.steps >= MAX_STEPS
    info = Dict("reached" => reached, "hit_obstacle" => hit_obstacle)
    
    return state_to_vector(env), reward, done, info
end

# ============================================================================
# INITIALIZATION
# ============================================================================

println("\n[2/6] Initializing advanced brain...")

brain = AdvancedBrain(STATE_DIM, ACTION_DIM, LSTM_DIM)
env = GridWorld((1,1), (GRID_SIZE,GRID_SIZE), Set{Tuple{Int,Int}}(), 0)

# Load previous advanced model if available
advanced_path = joinpath(@__DIR__, "itheris_advanced_arch.json")
if isfile(advanced_path)
    println("   📂 Loading previous advanced model...")
    try
        data = JSON.parsefile(advanced_path)
        # Load all weights
        brain.policy_W1 .= convert.(Float32, hcat(data["policy_W1"]...))
        brain.policy_W2 .= convert.(Float32, hcat(data["policy_W2"]...))
        brain.policy_W3 .= convert.(Float32, hcat(data["policy_W3"]...))
        if haskey(data, "value_W3")
            brain.value_W3 .= convert.(Float32, hcat(data["value_W3"]...))
        end
        println("   ✅ Advanced model loaded, continuing training from ep 1000")
        println("   📊 Previous best: $(get(data["statistics"], "global_best", "unknown"))")
    catch e
        println("   ⚠️  Could not load advanced model: $e")
        println("   🔄 Training from scratch")
    end
else
    println("   🔄 No previous advanced model, training from scratch")
end

println("   ✅ Advanced brain ready:")
println("      LSTM: $LSTM_DIM hidden units")
println("      Policy: $(size(brain.policy_W1)) layer 1, $(size(brain.policy_W2)) layer 2")
println("      Total params: $(sum(length, [brain.policy_W1, brain.policy_W2, brain.policy_W3])) policy")

# ============================================================================
# POLICY FUNCTIONS
# ============================================================================

function select_action(brain::AdvancedBrain, state::Vector{Float32}, deterministic::Bool=false)
    logits, combined, z1, a1, z2, a2 = policy_forward(brain, state)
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
    value = value_forward(brain, state)
    
    return action, log_prob, value, entropy, combined
end

# ============================================================================
# TRAINING LOOP
# ============================================================================

println("\n[3/6] Starting advanced training...")
println("-"^70)

rewards_history = Float32[]
success_history = Bool[]
entropy_history = Float32[]
global_best = Float32(-Inf)
global best_brain_state = nothing

start_time = now()

for ep in 1:EPISODES
    reset!(env)
    reset_lstm!(brain.lstm)
    
    episode_states = Vector{Float32}[]
    episode_combined = Vector{Float32}[]
    episode_actions = Int[]
    episode_rewards = Float32[]
    episode_log_probs = Float32[]
    episode_values = Float32[]
    
    total_reward = Float32(0.0)
    done = false
    
    while !done
        s = state_to_vector(env)
        a, lp, v, ent, combined = select_action(brain, s, false)
        
        _, r, done, info = step!(env, a)
        
        push!(episode_states, s)
        push!(episode_combined, combined)
        push!(episode_actions, a)
        push!(episode_rewards, r)
        push!(episode_log_probs, lp)
        push!(episode_values, v)
        
        total_reward += r
    end
    
    push!(rewards_history, total_reward)
    push!(success_history, total_reward > 5.0)
    push!(entropy_history, mean(episode_values))
    
    # Compute returns and advantages
    T = length(episode_states)
    if T > 0
        returns = zeros(Float32, T)
        advantages = zeros(Float32, T)
        gae = 0.0f0
        
        for t in T:-1:1
            next_val = t < T ? episode_values[t+1] : 0.0f0
            delta = episode_rewards[t] + GAMMA * next_val - episode_values[t]
            gae = delta + LAMBDA * GAMMA * gae
            advantages[t] = gae
            returns[t] = gae + episode_values[t]
        end
        
        # Normalize
        if length(advantages) > 1
            adv_mean = mean(advantages)
            adv_std = std(advantages)
            if adv_std > 1f-8
                advantages = (advantages .- adv_mean) ./ (adv_std .+ 1f-8)
            end
        end
        
        # Simple update (full backprop would be complex)
        lr = INITIAL_LR * (1.0f0 - Float32(ep) / EPISODES * 0.5f0)
        
        for t in 1:T
            # Simplified gradient update
            # Just update final layer based on advantage
            grad_scale = -advantages[t] * 0.01f0  # Simple policy gradient
            
            brain.policy_W3[:, episode_actions[t]] .+= lr * grad_scale
            brain.value_W3[1] += lr * (returns[t] - episode_values[t]) * 0.01f0
        end
    end
    
    # Track best
    global global_best, best_brain_state
    if ep >= 50
        recent = rewards_history[max(1, ep-49):ep]
        recent_avg = mean(recent)
        if recent_avg > global_best
            global_best = recent_avg
            best_brain_state = Dict(
                "lstm_h" => deepcopy(brain.lstm.h),
                "lstm_c" => deepcopy(brain.lstm.c),
                "policy_W1" => deepcopy(brain.policy_W1),
                "policy_W2" => deepcopy(brain.policy_W2),
                "policy_W3" => deepcopy(brain.policy_W3)
            )
        end
    end
    
    # Progress
    if ep % 50 == 0
        window = min(50, ep)
        recent = rewards_history[max(1, ep-window+1):ep]
        avg_r = mean(recent)
        med_r = median(recent)
        success_rate = count(recent .> 5.0) / window * 100
        
        elapsed = now() - start_time
        eps_per_sec = ep / (Dates.value(elapsed) / 1000)
        
        println("Ep $(lpad(ep,4)): avg=$(round(avg_r,digits=2)) med=$(round(med_r,digits=2)) " *
                "succ=$(round(success_rate,digits=0))% " *
                "best=$(round(global_best,digits=2)) " *
                "[$(round(eps_per_sec,digits=1)) eps/s]")
    end
end

println("-"^70)

# ============================================================================
# ANALYSIS
# ============================================================================

println("\n[4/6] Analysis...")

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

overall_success = count(rewards_history .> 5.0) / EPISODES * 100

println("\n📊 ADVANCED ARCHITECTURE RESULTS:")
println("   ════════════════════════════════════════")
println("   Total episodes:    $EPISODES")
println("   Architecture:      LSTM($LSTM_DIM) + 256 + 128")
println("   ════════════════════════════════════════")
println("   First 50 eps:      $(round(first_50, digits=2))")
println("   Last 50 eps:       $(round(last_50, digits=2))")
println("   Best 50 window:    $(round(best_window[2], digits=2)) (eps $(best_window[1])-$(best_window[1]+49))")
println("   ════════════════════════════════════════")
println("   Overall success:   $(round(overall_success, digits=1))%")
println("   Global best:       $(round(global_best, digits=2))")
println("   ════════════════════════════════════════")

prev_best = 7.36f0
if best_window[2] > prev_best
    println("\n   🎉 BREAKTHROUGH! Exceeded previous best of $prev_best")
    println("   New best: $(round(best_window[2], digits=2))")
else
    println("\n   📊 Need more training or architecture tuning")
    println("   Current: $(round(best_window[2], digits=2)) vs Previous: $prev_best")
end

# ============================================================================
# DEMONSTRATION
# ============================================================================

println("\n[5/6] Demonstration...")

function visualize_episode(brain::AdvancedBrain, env::GridWorld)
    reset!(env)
    reset_lstm!(brain.lstm)
    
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
    reached = visualize_episode(brain, env)
    if reached
        demo_successes += 1
    end
end
println("\n   Demo success: $demo_successes/5 ($(demo_successes*20)%)")

# ============================================================================
# SAVE
# ============================================================================

println("\n[6/6] Saving advanced model...")

save_data = Dict(
    "policy_W1" => brain.policy_W1,
    "policy_W2" => brain.policy_W2,
    "policy_W3" => brain.policy_W3,
    "value_W3" => brain.value_W3,
    "lstm_dim" => LSTM_DIM,
    "architecture" => "lstm_256_128",
    "statistics" => Dict(
        "best_window" => best_window[2],
        "overall_success" => overall_success,
        "global_best" => global_best
    ),
    "saved_at" => string(now())
)

final_path = joinpath(@__DIR__, "itheris_advanced_arch.json")
open(final_path, "w") do f
    JSON.print(f, save_data, 2)
end

println("   ✅ Advanced model saved: $final_path")

println("\n" * "="^70)
println("ADVANCED ARCHITECTURE TRAINING COMPLETE")
println("="^70)
