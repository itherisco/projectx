# ITHERIS Core Consolidation
# Pure cognitive engine extracting gold-standard algorithms from info/ source files
# Single self-contained file optimized for 7.5GB RAM

module ITHERISCore

using Random, Statistics, LinearAlgebra, Dates, UUIDs

export BrainCore, Experience, Thought, Obsession, Plan, MetaGoal, Memory, SelfModification,
       CircularBuffer, push_cb!, get_batch,
       initialize_brain, infer, learn!, dream!, check_value_drift!, detect_novelty!,
       update_belief!, evaluate_self_modification!, emotion_gates, decay_weights!,
       encode_perception, get_stats, ARCH_LOCK_CYCLES, decay_plan_confidence!

# ============================================================================
# CONSTANTS (from gold standard requirements)
# ============================================================================

const ARCH_LOCK_CYCLES = 5000
const BUFFER_SIZE = 64
const BATCH_SIZE = 16
const MAX_EXPERIENCES = 2000
const DREAM_INTERVAL = 100
const WEIGHT_DECAY_RATE = 1f-4

# ============================================================================
# CIRCULAR BUFFER (from 1.txt/2.txt - clean bounded memory pattern)
# ============================================================================

mutable struct CircularBuffer{T}
    data::Vector{T}
    head::Int
    count::Int
    max_size::Int
end

CircularBuffer{T}(size::Int) where T =
    CircularBuffer{T}(Vector{T}(undef, size), 1, 0, size)

function push_cb!(cb::CircularBuffer, x)
    cb.data[cb.head] = x
    cb.head = cb.head % cb.max_size + 1
    cb.count = min(cb.count + 1, cb.max_size)
end

function get_batch(cb::CircularBuffer, n::Int)
    n = min(n, cb.count)
    start_idx = cb.head - n
    indices = mod.((start_idx:(cb.head-1)) .- 1, cb.max_size) .+ 1
    return cb.data[indices]
end

# ============================================================================
# CORE STRUCTURES
# ============================================================================

mutable struct NeuralLayer
    W::Matrix{Float32}
    b::Vector{Float32}
    activation::Function
end

mutable struct SelfModification
    learning_rate::Float32
    gamma::Float32
    drive_weights::Dict{String, Float32}
    layer_scaling::Dict{Int, Float32}
    last_update_cycle::Int
end

mutable struct Obsession
    target::String
    intensity::Float32
    horizon::Int
    sub_obsessions::Vector{Obsession}
end

mutable struct Plan
    obsession_target::String
    actions::Vector{String}
    expected_rewards::Vector{Float32}
    horizon::Int
    confidence::Float32
    sub_plans::Vector{Plan}
end

mutable struct MetaGoal
    target::String
    priority::Float32
    horizon::Int
    confidence::Float32
    sub_obsessions::Vector{Obsession}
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
    confidence::Float64
    prediction::Vector{Float32}
    perception_hash::UInt64
    cycle::Int
end

mutable struct Memory
    episodic::Vector{Any}
    experiences::Vector{Experience}
    drives::Dict{String, Float32}
    emotional_state::Dict{String, Float32}
    obsessions::Vector{Obsession}
    plans::Vector{Plan}
    meta_goals::Vector{MetaGoal}
    self_mod::SelfModification
    imaginary_experiences::Vector{Dict{String, Any}}
    narrative::Vector{String}
end

mutable struct BrainCore
    layers::Vector{NeuralLayer}
    value_net::NeuralLayer
    policy_net::NeuralLayer
    predictor_net::NeuralLayer
    belief_state::Vector{Float32}
    context_state::Vector{Float32}
    latent_belief::Vector{Float32}
    last_hidden::Vector{Float32}
    recurrence_buffer::Vector{Float32}
    belief_inertia::Float32
    memory::Memory
    learning_rate::Float32
    gamma::Float32
    policy_temperature::Float32
    cycle_count::Int
end

# ============================================================================
# INITIALIZATION
# ============================================================================

function initialize_brain(input_size::Int=10, hidden_size::Int=64)::BrainCore
    recurrence_input_size = input_size + hidden_size

    layer1 = NeuralLayer(
        randn(Float32, hidden_size, recurrence_input_size) .* 0.1f0,
        zeros(Float32, hidden_size),
        x -> tanh.(x)
    )

    layer2 = NeuralLayer(
        randn(Float32, hidden_size, hidden_size) .* 0.1f0,
        zeros(Float32, hidden_size),
        x -> max.(0f0, x)
    )

    value_net = NeuralLayer(
        randn(Float32, 1, hidden_size) .* 0.1f0,
        zeros(Float32, 1),
        identity
    )

    policy_net = NeuralLayer(
        randn(Float32, 4, hidden_size) .* 0.1f0,
        zeros(Float32, 4),
        x -> begin
            exp_x = exp.(x .- maximum(x))
            exp_x ./ sum(exp_x)
        end
    )

    predictor_net = NeuralLayer(
        randn(Float32, input_size, hidden_size) .* 0.1f0,
        zeros(Float32, input_size),
        identity
    )

    self_mod = SelfModification(
        0.01f0,
        0.95f0,
        Dict("curiosity" => 1.0f0, "control" => 1.0f0, "exploration" => 1.0f0, "creativity" => 1.0f0),
        Dict(1 => 1.0f0, 2 => 1.0f0),
        0
    )

    memory = Memory(
        Any[],
        Experience[],
        Dict("curiosity" => 0.5f0, "stability" => 0.5f0, "boredom" => 0.0f0, "control" => 0.5f0, "creativity" => 0.3f0),
        Dict("valence" => 0.0f0, "arousal" => 0.5f0, "confidence" => 0.5f0),
        Obsession[],
        Plan[],
        MetaGoal[],
        self_mod,
        Dict{String, Any}[],
        String[]
    )

    return BrainCore(
        [layer1, layer2],
        value_net,
        policy_net,
        predictor_net,
        zeros(Float32, input_size),
        zeros(Float32, hidden_size),
        zeros(Float32, hidden_size),
        zeros(Float32, hidden_size),
        zeros(Float32, recurrence_input_size),
        0.97f0,
        memory,
        0.01f0,
        0.95f0,
        1.5f0,
        0
    )
end

# ============================================================================
# PERCEPTION ENCODING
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
    return features[1:10]
end

# ============================================================================
# FORWARD PASS
# ============================================================================

function forward_pass(layer::NeuralLayer, input::Vector{Float32})::Vector{Float32}
    return layer.activation(layer.W * input .+ layer.b)
end

# ============================================================================
# BELIEF STATE UPDATE (gold standard criterion 1: Recurrent State Tracking)
# ============================================================================

function update_belief!(brain::BrainCore, perception_vec::Vector{Float32})
    brain.belief_state .=
        brain.belief_inertia .* brain.belief_state .+
        (1f0 - brain.belief_inertia) .* perception_vec

    if norm(brain.last_hidden) > 1f-6
        brain.latent_belief .=
            0.9f0 .* brain.latent_belief .+
            0.1f0 .* brain.last_hidden
    end
end

# ============================================================================
# EMOTIONAL GATING (gold standard criterion 12: Emotional Memory)
# ============================================================================

function emotion_gates(brain::BrainCore)
    e = brain.memory.emotional_state
    return (
        exploration = clamp(1f0 - e["confidence"], 0.1f0, 1f0),
        inhibition = clamp(-e["valence"], 0f0, 1f0)
    )
end

# ============================================================================
# INFERENCE
# ============================================================================

sample_categorical(probs::Vector{Float32})::Int = 
    (r = rand(Float32); cumsum = 0.0f0; for (i, p) in enumerate(probs); cumsum += p; r <= cumsum && return i; end; length(probs))

function infer(brain::BrainCore, perception::Dict{String, Any})::Thought
    encoded_input = encode_perception(perception)
    update_belief!(brain, encoded_input)

    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded_input .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state

    h1 = forward_pass(brain.layers[1], brain.recurrence_buffer)

    brain.context_state .= 0.8f0 .* brain.context_state .+ 0.2f0 .* h1
    brain.context_state .= clamp.(brain.context_state, -1f0, 1f0)
    brain.context_state ./= max(norm(brain.context_state), 1f0)

    h2 = forward_pass(brain.layers[2], h1)
    brain.last_hidden .= h2

    value = forward_pass(brain.value_net, h2)[1]
    action_probs = forward_pass(brain.policy_net, h2)
    action_probs = apply_obsession_bias!(brain, action_probs)

    predicted_next_state = forward_pass(brain.predictor_net, h2)
    exploration_factor = brain.policy_temperature
    scaled = exp.(log.(action_probs .+ 1f-8) ./ exploration_factor)
    scaled ./= sum(scaled)

    action_idx = sample_categorical(scaled)
    confidence = clamp(Float64(maximum(action_probs)), 0.05, 0.95)

    return Thought(
        action_idx, action_probs, value, confidence,
        predicted_next_state, simple_hash(perception), brain.cycle_count
    )
end

function apply_obsession_bias!(brain::BrainCore, action_probs::Vector{Float32})
    if !isempty(brain.memory.obsessions)
        top_obs = brain.memory.obsessions[end]
        if top_obs.intensity > 0.5 && top_obs.target == "Investigate high severity threats"
            action_probs[3] += 0.3f0
            action_probs ./= sum(action_probs)
        end
        top_obs.horizon -= 1
        top_obs.horizon <= 0 && pop!(brain.memory.obsessions)
    end
    return action_probs
end

# ============================================================================
# TEMPORAL DIFFERENCE LEARNING (gold standard criterion 6)
# ============================================================================

function learn!(brain::BrainCore, perception::Dict{String, Any}, next_perception::Dict{String, Any},
               thought::Thought, reward::Float32, next_value::Float32)
    encoded = encode_perception(perception)
    update_belief!(brain, encoded)

    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state

    h1 = forward_pass(brain.layers[1], brain.recurrence_buffer)
    h2 = forward_pass(brain.layers[2], h1)
    current_value = forward_pass(brain.value_net, h2)[1]

    td_error = reward + brain.gamma * next_value - current_value

    brain.value_net.W .+= brain.learning_rate * td_error * h2'
    brain.value_net.b .+= brain.learning_rate * td_error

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

    experience = Experience(
        encode_perception(perception), encode_perception(next_perception),
        action_idx, probs, thought.value, reward
    )
    push!(brain.memory.experiences, experience)
    length(brain.memory.experiences) > MAX_EXPERIENCES && popfirst!(brain.memory.experiences)

    v = thought.value
    v > 0.5f0 ? 
        brain.memory.emotional_state["valence"] = 0.9f0 * brain.memory.emotional_state["valence"] + 0.1f0 * v :
        brain.memory.emotional_state["valence"] = 0.9f0 * brain.memory.emotional_state["valence"] - 0.1f0 * abs(v)
    brain.memory.emotional_state["confidence"] = Float32(thought.confidence)

    d = brain.memory.drives
    d["curiosity"] += 0.1f0 * abs(td_error)
    d["boredom"] += 0.01f0
    d["stability"] -= 0.05f0 * abs(td_error)
    d["creativity"] += 0.02f0 * abs(td_error)
    for k in keys(d) d[k] = clamp(d[k], 0f0, 1f0) end

    brain.cycle_count += 1
end

# ============================================================================
# PREDICTION ERROR / DRIFT DETECTION (gold standard criterion 4)
# ============================================================================

function check_value_drift!(brain::BrainCore)
    !isempty(brain.memory.experiences) && norm(brain.last_hidden) > 1f-6 || return
    pred = forward_pass(brain.predictor_net, brain.last_hidden)
    drift = mean(abs.(pred - brain.belief_state))
    if drift > 0.3
        brain.memory.emotional_state["arousal"] += 0.2
        brain.memory.drives["curiosity"] += 0.1
        brain.memory.drives["creativity"] += 0.1
    end
end

# ============================================================================
# NOVELTY DETECTION (gold standard criterion 5)
# ============================================================================

function detect_novelty!(brain::BrainCore)
    d = brain.memory.drives
    d["curiosity"] < 0.3 && (d["curiosity"] += 0.05f0)
    if d["curiosity"] > 1.0f0 && isempty(brain.memory.obsessions)
        push!(brain.memory.obsessions, Obsession("Investigate anomaly", 0.8f0, 50, Obsession[]))
    end
    for k in keys(d) d[k] = clamp(d[k], 0f0, 1f0) end
end

# ============================================================================
# DREAMING / WORLD MODEL LEARNING (gold standard criterion 11)
# ============================================================================

function dream!(brain::BrainCore)::Float32
    length(brain.memory.experiences) < 10 && return 0.0f0
    batch_size = min(length(brain.memory.experiences), 32)
    indices = shuffle(1:length(brain.memory.experiences))[1:batch_size]
    samples = [brain.memory.experiences[i] for i in indices]
    total_error = 0.0f0

    for exp in samples
        state_t = exp.perception
        state_t_plus_1 = exp.next_perception
        dream_input = vcat(state_t .- state_t_plus_1, zeros(Float32, length(brain.context_state)))
        dream_input ./= max(norm(dream_input), 1f0)
        h1 = forward_pass(brain.layers[1], dream_input)
        h2 = forward_pass(brain.layers[2], h1)
        prediction = forward_pass(brain.predictor_net, h2)
        error = prediction - state_t_plus_1
        total_error += sum(error .^ 2)
        grad = -2.0f0 .* clamp.(error * h2', -1f0, 1f0)
        brain.predictor_net.W .+= (brain.learning_rate * 0.5f0) .* grad
    end
    return total_error / Float32(batch_size)
end

# ============================================================================
# SELF-MODIFICATION LOCK (gold standard criterion 10)
# ============================================================================

function evaluate_self_modification!(brain::BrainCore)
    brain.cycle_count < ARCH_LOCK_CYCLES && return
    avg_reward = isempty(brain.memory.experiences) ? 0.0f0 :
        mean([e.reward for e in brain.memory.experiences[max(1, end-99):end]])
    stability_score = 1.0f0 - abs(avg_reward)

    brain.memory.self_mod.learning_rate *= 1.0f0 + 0.1f0 * (0.5f0 - stability_score)
    brain.learning_rate = clamp(brain.memory.self_mod.learning_rate, 0.001f0, 0.1f0)
    brain.memory.self_mod.gamma *= 1.0f0 + 0.05f0 * (0.5f0 - stability_score)
    brain.gamma = clamp(brain.memory.self_mod.gamma, 0.8f0, 0.99f0)

    for (i, layer) in enumerate(brain.layers)
        activity = mean(abs.(layer.W))
        scale = 1.0f0 + 0.1f0 * (0.5f0 - activity)
        brain.memory.self_mod.layer_scaling[i] = scale
        layer.W .*= scale
    end
    brain.memory.self_mod.last_update_cycle = brain.cycle_count
end

# ============================================================================
# WEIGHT DECAY (gold standard criterion 8)
# ============================================================================

decay_weights!(layer::NeuralLayer; rate::Float32=WEIGHT_DECAY_RATE) =
    (layer.W .*= (1f0 - rate))

# ============================================================================
# STATISTICS AND UTILITIES
# ============================================================================

get_stats(brain::BrainCore)::Dict{String, Any} = isempty(brain.memory.experiences) ?
    Dict("avg_reward" => 0.0, "experience_count" => 0, "emotional_state" => brain.memory.emotional_state, "drives" => brain.memory.drives) :
    Dict("avg_reward" => Float64(mean([e.reward for e in brain.memory.experiences[max(1, end-99):end]])),
         "experience_count" => length(brain.memory.experiences), "cycle_count" => brain.cycle_count,
         "emotional_state" => brain.memory.emotional_state, "drives" => brain.memory.drives,
         "obsessions" => length(brain.memory.obsessions), "plans" => length(brain.memory.plans),
         "meta_goals" => length(brain.memory.meta_goals))

decay_plan_confidence!(brain::BrainCore, reward::Float32) = begin
    for plan in brain.memory.plans
        drift = abs(reward - mean(plan.expected_rewards))
        plan.confidence = clamp(plan.confidence * (0.9f0 ^ drift), 0.1f0, 1.0f0)
    end
    for meta in brain.memory.meta_goals
        meta.priority *= 0.98f0
        meta.confidence *= 0.99f0
    end
    brain.memory.plans = [p for p in brain.memory.plans if p.horizon > 0]
    brain.memory.meta_goals = [g for g in brain.memory.meta_goals if g.priority > 0.05 && g.horizon > 0]
end

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

simple_hash(dict::Dict)::UInt = (h = zero(UInt); for (k, v) in dict; h = hash(k, hash(v, h)); end; h)

end # module ITHERISCore