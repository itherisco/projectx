# ITHERIS Cognitive Core - Minimal Implementation
# Pure learning engine: ~300 lines

module ITHERISCore

using Random, Statistics, LinearAlgebra, Distributions
using Distributions: Categorical

export BrainCore, Experience, Thought,
       initialize_brain, infer, learn!, dream!, encode_perception

# ============================================================================
# CORE STRUCTURES (50 lines)
# ============================================================================

struct NeuralLayer
    W::Matrix{Float32}
    b::Vector{Float32}
    activation::Function
end

struct Experience
    perception::Vector{Float32}
    next_perception::Vector{Float32}
    action::Int
    probs::Vector{Float32}
    value::Float32
    reward::Float32
end

struct Thought
    action::Int
    probs::Vector{Float32}
    value::Float32
end

mutable struct BrainCore
    # Network layers
    layers::Vector{NeuralLayer}
    value_net::NeuralLayer
    policy_net::NeuralLayer
    predictor_net::NeuralLayer
    
    # State (recurrent)
    belief_state::Vector{Float32}
    context_state::Vector{Float32}
    last_hidden::Vector{Float32}
    recurrence_buffer::Vector{Float32}
    
    # Memory
    episodic::Vector{Experience}
    reward_trace::Vector{Float32}
    
    # Hyperparameters (constant)
    learning_rate::Float32
    gamma::Float32
    belief_inertia::Float32
    policy_temperature::Float32
    
    # Counters
    cycle_count::Int
end

# ============================================================================
# INITIALIZATION (40 lines)
# ============================================================================

function initialize_brain(input_size::Int=10, hidden_size::Int=64)::BrainCore
    recurrence_input_size = input_size + hidden_size
    
    # Layer 1: Recurrent input processing
    layer1 = NeuralLayer(
        randn(Float32, hidden_size, recurrence_input_size) .* 0.1f0,
        zeros(Float32, hidden_size),
        x -> tanh.(x)
    )
    
    # Layer 2: Hidden processing
    layer2 = NeuralLayer(
        randn(Float32, hidden_size, hidden_size) .* 0.1f0,
        zeros(Float32, hidden_size),
        x -> max.(0f0, x)  # ReLU
    )
    
    # Value network
    value_net = NeuralLayer(
        randn(Float32, 1, hidden_size) .* 0.1f0,
        zeros(Float32, 1),
        identity
    )
    
    # Policy network
    policy_net = NeuralLayer(
        randn(Float32, 4, hidden_size) .* 0.1f0,
        zeros(Float32, 4),
        x -> begin
            exp_x = exp.(x .- maximum(x))
            exp_x ./ sum(exp_x)
        end
    )
    
    # Predictor network (world model)
    predictor_net = NeuralLayer(
        randn(Float32, input_size, hidden_size) .* 0.1f0,
        zeros(Float32, input_size),
        identity
    )
    
    return BrainCore(
        [layer1, layer2],
        value_net,
        policy_net,
        predictor_net,
        zeros(Float32, input_size),      # belief_state
        zeros(Float32, hidden_size),     # context_state
        zeros(Float32, hidden_size),     # last_hidden
        zeros(Float32, recurrence_input_size),  # recurrence_buffer
        Experience[],                     # episodic
        Float32[],                        # reward_trace
        0.01f0,                           # learning_rate
        0.95f0,                           # gamma
        0.97f0,                           # belief_inertia
        1.5f0,                            # policy_temperature
        0                                 # cycle_count
    )
end

# ============================================================================
# PERCEPTION ENCODING (15 lines)
# ============================================================================

function encode_perception(perception::Dict{String, Any})::Vector{Float32}
    features = Float32[
        get(perception, "cpu_load", 0.5),
        get(perception, "memory_usage", 0.5),
        get(perception, "disk_io", 0.3),
        get(perception, "network_latency", 50.0) / 200.0,
        get(perception, "overall_severity", 0.0),
        length(get(perception, "threats", [])) / 10.0,
        get(perception, "file_count", 0) / 1000.0,
        get(perception, "process_count", 100) / 200.0,
        0.0f0,
        0.0f0
    ]
    
    return features[1:10]  # Ensure exactly 10 dimensions
end

# ============================================================================
# FORWARD PASS (30 lines)
# ============================================================================

function forward_pass(layer::NeuralLayer, input::Vector{Float32})::Vector{Float32}
    return layer.activation(layer.W * input .+ layer.b)
end

function update_belief!(brain::BrainCore, perception_vec::Vector{Float32})
    brain.belief_state .=
        brain.belief_inertia .* brain.belief_state .+
        (1f0 - brain.belief_inertia) .* perception_vec
end

function infer(brain::BrainCore, perception::Dict{String, Any})::Thought
    # Encode perception
    encoded_input = encode_perception(perception)
    update_belief!(brain, encoded_input)
    
    # Build recurrent input: [perception_error; previous_context]
    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded_input .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state
    
    # Forward pass through layers
    h1 = forward_pass(brain.layers[1], brain.recurrence_buffer)
    
    # Update context with temporal smoothing
    brain.context_state .= 0.8f0 .* brain.context_state .+ 0.2f0 .* h1
    brain.context_state .= clamp.(brain.context_state, -1f0, 1f0)
    brain.context_state ./= max(norm(brain.context_state), 1f0)
    
    h2 = forward_pass(brain.layers[2], h1)
    brain.last_hidden .= h2
    
    # Generate value and policy
    value = forward_pass(brain.value_net, h2)[1]
    action_probs = forward_pass(brain.policy_net, h2)
    
    # Temperature-based action selection
    exploration_factor = brain.policy_temperature
    scaled = exp.(log.(action_probs .+ 1f-8) ./ exploration_factor)
    scaled ./= sum(scaled)
    
    action_idx = rand(Categorical(scaled))
    
    return Thought(action_idx, action_probs, value)
end

# ============================================================================
# LEARNING (40 lines)
# ============================================================================

function learn!(brain::BrainCore, 
                perception::Dict{String, Any},
                next_perception::Dict{String, Any},
                thought::Thought,
                reward::Float32,
                next_value::Float32)
    
    # Encode states
    encoded = encode_perception(perception)
    update_belief!(brain, encoded)
    
    # Build recurrent input
    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state
    
    # Forward pass to get current value
    h1 = forward_pass(brain.layers[1], brain.recurrence_buffer)
    h2 = forward_pass(brain.layers[2], h1)
    current_value = forward_pass(brain.value_net, h2)[1]
    
    # TD error
    td_error = reward + brain.gamma * next_value - current_value
    
    # Value network update
    brain.value_net.W .+= brain.learning_rate * td_error * h2'
    brain.value_net.b .+= brain.learning_rate * td_error
    
    # Policy gradient update
    action_idx = thought.action
    probs = thought.probs
    
    if action_idx > 0 && action_idx <= length(probs)
        advantage = td_error
        h_normalized = h2 ./ max(norm(h2), 1f-6)
        
        for i in 1:length(probs)
            indicator = (i == action_idx) ? 1f0 : 0f0
            grad_scalar = advantage * (indicator - probs[i])
            grad = grad_scalar .* h_normalized
            
            brain.policy_net.W[i, :] .+= (brain.learning_rate * 0.3f0) .* clamp.(grad, -1f0, 1f0)
            brain.policy_net.b[i] += brain.learning_rate * 0.3f0 * grad_scalar
        end
    end
    
    # Store experience
    experience = Experience(
        encode_perception(perception),
        encode_perception(next_perception),
        action_idx,
        probs,
        thought.value,
        reward
    )
    
    push!(brain.episodic, experience)
    push!(brain.reward_trace, reward)
    
    # Limit memory size
    if length(brain.episodic) > 2000
        deleteat!(brain.episodic, 1:100)
    end
    if length(brain.reward_trace) > 50
        popfirst!(brain.reward_trace)
    end
    
    brain.cycle_count += 1
end

# ============================================================================
# WORLD MODEL / DREAMING (30 lines)
# ============================================================================

function dream!(brain::BrainCore)::Float32
    if length(brain.episodic) < 10
        return 0.0f0
    end
    
    # Sample batch
    batch_size = min(length(brain.episodic), 32)
    indices = shuffle(1:length(brain.episodic))[1:batch_size]
    samples = brain.episodic[indices]
    
    total_prediction_error = 0.0f0
    
    for exp in samples
        state_t = exp.perception
        state_t_plus_1 = exp.next_perception
        
        # Build input for dream (no temporal leakage)
        dream_input = vcat(
            state_t .- state_t_plus_1,
            zeros(Float32, length(brain.context_state))
        )
        dream_input ./= max(norm(dream_input), 1f0)
        
        # Forward pass
        h1 = forward_pass(brain.layers[1], dream_input)
        h2 = forward_pass(brain.layers[2], h1)
        prediction = forward_pass(brain.predictor_net, h2)
        
        # Prediction error
        error = prediction - state_t_plus_1
        loss = sum(error .^ 2)
        total_prediction_error += loss
        
        # Update predictor
        grad = -2.0f0 .* clamp.(error * h2', -1f0, 1f0)
        brain.predictor_net.W .+= (brain.learning_rate * 0.5f0) .* grad
    end
    
    return total_prediction_error / Float32(batch_size)
end

# ============================================================================
# UTILITIES (20 lines)
# ============================================================================

function decay_weights!(layer::NeuralLayer; rate=1f-4)
    layer.W .*= (1f0 - rate)
end

function get_stats(brain::BrainCore)::Dict{String, Any}
    if isempty(brain.reward_trace)
        return Dict(
            "avg_reward" => 0.0,
            "experience_count" => 0
        )
    end
    
    return Dict(
        "avg_reward" => mean(brain.reward_trace),
        "experience_count" => length(brain.episodic),
        "total_cycles" => brain.cycle_count
    )
end

end # module ITHERISCore


# ============================================================================
# EXAMPLE USAGE
# ============================================================================

# using .ITHERISCore
#
# # Initialize
# brain = initialize_brain(input_size=10, hidden_size=64)
#
# # Main loop (host provides I/O)
# for cycle in 1:1000
#     # Host gets perception (from sensors, ZMQ, etc.)
#     perception = Dict("cpu_load" => 0.5, "memory_usage" => 0.6, ...)
#     
#     # Brain infers action
#     thought = infer(brain, perception)
#     
#     # Host executes action, gets reward
#     next_perception = Dict(...)
#     reward = 0.5f0
#     next_value = 0.0f0
#     
#     # Brain learns
#     learn!(brain, perception, next_perception, thought, reward, next_value)
#     
#     # Periodically dream
#     if cycle % 100 == 0
#         error = dream!(brain)
#         println("Dream error: $error")
#     end
# end
