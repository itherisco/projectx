# ITHERIS Core v2 - Consolidated Cognitive Engine
# Merges Core.jl (1205 lines) and consolidated_core.jl (514 lines)
# Target: ~800-900 lines with type-safe structures and enhanced safety

module ITHERISCore

using Random, Statistics, LinearAlgebra, Dates, UUIDs, Logging

# ============================================================================
# EXPORTS
# ============================================================================

export BrainCore, BrainHealth, Experience, Thought, Obsession, Plan, MetaGoal, Memory, SelfModification, DreamBuffer,
        CircularBuffer, push_cb!, get_batch,
        GradientFailureTracker, check_and_trip!, reset!, reset_gradient_tracker!,
        get_backoff_delay, record_gradient_failure!, record_gradient_success!,
        should_trip_circuit_breaker, open_circuit_breaker!, close_circuit_breaker!,
        is_circuit_breaker_open, get_gradient_status, get_gradient_stats,
        initialize_brain, infer, learn!, dream!, check_value_drift!, detect_novelty!,
        update_belief!, evaluate_self_modification!, emotion_gates, decay_weights!,
        encode_perception, get_stats, ARCH_LOCK_CYCLES, decay_plan_confidence!,
        generate_plan!, select_action_hierarchical!, adapt_plans_hierarchical!,
        generate_meta_goals!, select_action_meta!, adapt_meta_goals!,
        imagine_scenarios!, enhance_planning_with_imagination!,
        reflect, get_brain_health, update_narrative!, counterfactual_infer,
        NeuralLayer, forward_pass, apply_policy_bias!, reset_policy_bias!

# ============================================================================
# CONSTANTS
# ============================================================================

const ARCH_LOCK_CYCLES = 5000
const BUFFER_SIZE = 64
const BATCH_SIZE = 16
const MAX_EXPERIENCES = 2000
const DREAM_INTERVAL = 100
const WEIGHT_DECAY_RATE = 1f-4

# ============================================================================
# CIRCULAR BUFFER (from consolidated_core.jl)
# ============================================================================

mutable struct CircularBuffer{T}
    data::Vector{T}
    head::Int
    tail::Int
    count::Int
    max_size::Int
end

CircularBuffer{T}(size::Int) where T =
    CircularBuffer{T}(Vector{T}(undef, size), 1, 1, 0, size)

function push_cb!(cb::CircularBuffer, x)
    cb.data[cb.head] = x
    cb.head = mod1(cb.head + 1, cb.max_size)
    if cb.count < cb.max_size
        cb.count += 1
    else
        cb.tail = mod1(cb.tail + 1, cb.max_size)
    end
end

function get_batch(cb::CircularBuffer, n::Int)
    n = min(n, cb.count)
    if n == 0
        return cb.data[1:0]
    end
    # head points to next write position (1-indexed)
    # tail points to oldest element
    # Use mod1 for 1-based indexing to get elements from oldest to newest
    indices = [mod1(cb.tail + i - 1, cb.max_size) for i in 1:n]
    return cb.data[indices]
end

# ============================================================================
# GRADIENT FAILURE CIRCUIT BREAKER (from Core.jl)
# ============================================================================

mutable struct GradientFailureTracker
    failure_count::Int
    consecutive_failures::Int
    max_failures::Int
    backoff_factor::Float32
    is_tripped::Bool
    last_backoff_seconds::Float32
    safe_mode_active::Bool
    backoff_count::Int
    circuit_breaker_open::Bool
    value_failures::Int
    policy_failures::Int
    predictor_failures::Int
    success_count::Int
    warning_threshold::Int
    critical_threshold::Int
    recovery_threshold::Int
    consecutive_failure_window::Float64
    first_consecutive_failure_time::Float64
    
    function GradientFailureTracker(max_failures::Int = 5, backoff_factor::Float32 = 2.0f0)
        new(0, 0, max_failures, backoff_factor, false, 0.0f0, false, 0, false, 0, 0, 0, 0, 10, 20, 30, 60.0, time())
    end
end

# Keyword argument constructor for test compatibility
function GradientFailureTracker(; max_failures::Int = 5, backoff_factor::Float32 = 2.0f0)
    return GradientFailureTracker(max_failures, backoff_factor)
end

# Reset the tracker
function reset!(tracker::GradientFailureTracker)
    tracker.failure_count = 0
    tracker.consecutive_failures = 0
    tracker.is_tripped = false
    tracker.last_backoff_seconds = 0.0f0
    tracker.safe_mode_active = false
    tracker.backoff_count = 0
    tracker.circuit_breaker_open = false
    tracker.value_failures = 0
    tracker.policy_failures = 0
    tracker.predictor_failures = 0
    tracker.success_count = 0
    tracker.first_consecutive_failure_time = time()
end

# Reset gradient tracker (alias for test compatibility)
function reset_gradient_tracker!(tracker::GradientFailureTracker)
    reset!(tracker)
end

# Check and handle gradient divergence
function check_and_trip!(tracker::GradientFailureTracker, value::Float32)
    if isnan(value) || isinf(value)
        tracker.consecutive_failures += 1
        tracker.failure_count += 1
        if tracker.consecutive_failures >= tracker.max_failures
            tracker.is_tripped = true
            tracker.circuit_breaker_open = true
            tracker.last_backoff_seconds = tracker.backoff_factor ^ tracker.consecutive_failures
            @warn "Gradient circuit breaker TRIPPED" 
                failures=tracker.consecutive_failures 
                backoff_seconds=tracker.last_backoff_seconds
        end
        return false
    else
        if tracker.consecutive_failures > 0
            tracker.consecutive_failures = max(0, tracker.consecutive_failures - 1)
        end
        return true
    end
end

# Open circuit breaker
function open_circuit_breaker!(tracker::GradientFailureTracker, network_type::Symbol)
    tracker.circuit_breaker_open = true
    tracker.is_tripped = true
    if network_type == :value
        tracker.value_failures += 1
    elseif network_type == :policy
        tracker.policy_failures += 1
    else
        tracker.predictor_failures += 1
    end
end

# Close circuit breaker
function close_circuit_breaker!(tracker::GradientFailureTracker, network_type::Symbol)
    tracker.circuit_breaker_open = false
    tracker.is_tripped = false
    tracker.consecutive_failures = 0
end

# Check if circuit breaker is open for a specific network
function is_circuit_breaker_open(tracker::GradientFailureTracker, network_type::Symbol)
    return tracker.circuit_breaker_open
end

# Should trip circuit breaker based on failures
function should_trip_circuit_breaker(tracker::GradientFailureTracker, network_type::Symbol)
    if network_type == :value
        return tracker.value_failures >= 5
    elseif network_type == :policy
        return tracker.policy_failures >= 5
    else
        return tracker.predictor_failures >= 5
    end
end

# Get backoff delay
function get_backoff_delay(tracker::GradientFailureTracker)
    if tracker.consecutive_failures == 0
        return 0.0f0
    end
    return tracker.backoff_factor ^ tracker.consecutive_failures * tracker.consecutive_failures
end

# Record gradient failure
function record_gradient_failure!(tracker::GradientFailureTracker; network_type::Symbol=:value)
    current_time = time()
    if current_time - tracker.first_consecutive_failure_time > tracker.consecutive_failure_window
        tracker.consecutive_failures = 0
    end
    
    tracker.failure_count += 1
    tracker.consecutive_failures += 1
    
    if network_type == :value
        tracker.value_failures += 1
    elseif network_type == :policy
        tracker.policy_failures += 1
    else
        tracker.predictor_failures += 1
    end
    
    if tracker.consecutive_failures >= tracker.warning_threshold
        tracker.safe_mode_active = true
    end
    
    return :failure
end

# Record gradient success
function record_gradient_success!(tracker::GradientFailureTracker)
    tracker.success_count += 1
    tracker.value_failures = max(0, tracker.value_failures - 1)
    tracker.policy_failures = max(0, tracker.policy_failures - 1)
    tracker.predictor_failures = max(0, tracker.predictor_failures - 1)
    tracker.consecutive_failures = 0
    tracker.first_consecutive_failure_time = time()
    return :success
end

# Get gradient status
function get_gradient_status(tracker::GradientFailureTracker)
    if tracker.consecutive_failures >= tracker.critical_threshold
        return :critical
    elseif tracker.consecutive_failures >= tracker.warning_threshold
        return :warning
    elseif tracker.consecutive_failures >= tracker.recovery_threshold
        return :recovery
    else
        return :healthy
    end
end

# Get gradient statistics
function get_gradient_stats(tracker::GradientFailureTracker)
    return Dict(
        :failure_count => tracker.failure_count,
        :consecutive_failures => tracker.consecutive_failures,
        :status => get_gradient_status(tracker),
        :is_tripped => tracker.is_tripped,
        :circuit_breaker_open => tracker.circuit_breaker_open,
        :safe_mode_active => tracker.safe_mode_active
    )
end

# ============================================================================
# CORE STRUCTURES (type-safe from consolidated_core.jl)
# ============================================================================

# ============================================================================
# DREAM BUFFER - PRE-ALLOCATION FOR ZERO-GC DREAM CYCLES
# ============================================================================

"""
    DreamBuffer - Pre-allocated buffer for zero-allocation dream! cycles

Eliminates GC pressure by reusing pre-allocated arrays during world model learning.
All operations use BLAS in-place mutations via @views and mul!.
"""
mutable struct DreamBuffer
    input_buffer::Vector{Float32}      # Pre-allocated dream input (size: 2*hidden_size)
    error_buffer::Vector{Float32}      # Pre-allocated prediction error
    temp_buffer::Vector{Float32}       # General purpose temp buffer (size: hidden_size)
    indices_buffer::Vector{Int}        # Pre-allocated sample indices (size: 32 for max batch)
end

DreamBuffer(input_size::Int, hidden_size::Int) = DreamBuffer(
    zeros(Float32, input_size + hidden_size),
    zeros(Float32, input_size),
    zeros(Float32, hidden_size),
    zeros(Int, 32)
)

# ============================================================================
# GOAL ENGINE TYPES (integrated for autonomous operation)
# ============================================================================

mutable struct Goal
    id::String
    description::String
    priority::Float32
    deadline::Int
    confidence::Float32
    reward_estimate::Float32
    created_at::Int
    completed::Bool
end

Goal(description::String, priority::Float32, deadline::Int, confidence::Float32, reward_estimate::Float32) =
    Goal(string(uuid4()), description, priority, deadline, confidence, reward_estimate, 0, false)

mutable struct GoalQueue
    active::Vector{Goal}
    completed::Vector{Goal}
end

GoalQueue() = GoalQueue(Goal[], Goal[])

mutable struct PressureSignal
    type::Symbol
    magnitude::Float32
    timestamp::Int
end

PressureSignal(type::Symbol, magnitude::Float32) = PressureSignal(type, magnitude, 0)

mutable struct WorldPressures
    signals::Vector{PressureSignal}
end

WorldPressures() = WorldPressures(PressureSignal[])

# ============================================================================
# BRAIN CORE STRUCTURE (type-safe from consolidated_core.jl)
# ============================================================================

mutable struct NeuralLayer{F}
    W::Matrix{Float32}  # Using W/b naming convention
    b::Vector{Float32}
    activation::F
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

mutable struct ImaginaryExperience
    scenario::String
    predicted_state::Vector{Float32}
    predicted_reward::Float32
    confidence::Float32
end

mutable struct SelfModel
    traits::Dict{String, Float32}
    competence::Float32
    identity_confidence::Float32
end

mutable struct Memory
    experiences::Vector{Experience}  # Type-safe buffer (not Dict)
    drives::Dict{String, Float32}
    emotional_state::Dict{String, Float32}
    obsessions::Vector{Obsession}
    plans::Vector{Plan}
    meta_goals::Vector{MetaGoal}
    self_mod::SelfModification
    imaginary_experiences::Vector{ImaginaryExperience}
    narrative::Vector{String}
end

abstract type AbstractBrainCore end

mutable struct BrainCore <: AbstractBrainCore
    layers::Tuple{NeuralLayer, NeuralLayer}
    value_net::NeuralLayer
    policy_net::NeuralLayer
    predictor_net::NeuralLayer
    belief_state::Vector{Float32}
    context_state::Vector{Float32}
    latent_belief::Vector{Float32}
    last_hidden::Vector{Float32}
    last_h1::Vector{Float32}
    recurrence_buffer::Vector{Float32}
    # Pre-allocated buffers for in-place forward pass
    value_buffer::Vector{Float32}
    policy_buffer::Vector{Float32}
    predictor_buffer::Vector{Float32}
    belief_inertia::Float32
    memory::Memory
    self_model::SelfModel
    learning_rate::Float32
    gamma::Float32
    policy_temperature::Float32
    cycle_count::Int
    gradient_tracker::GradientFailureTracker  # NEW: Circuit breaker
    dream_buffer::DreamBuffer                # Pre-allocated for zero-GC dream cycles
    goal_queue::GoalQueue                   # Goal Engine: priority queue for active goals
    pressures::WorldPressures               # Reality feedback: pressure signals from world state
    policy_bias::Vector{Float32}           # Neuro-symbolic bias injection for action constraints
end

# ============================================================================
# BRAIN HEALTH (from Core.jl)
# ============================================================================

mutable struct BrainHealth
    healthy::Bool
    performance::Float32
    status::String
    cycles::Int
    experience_count::Int
end

# Property accessor for cycle_count -> cycles aliasing (test compatibility)
function Base.getproperty(bh::BrainHealth, sym::Symbol)
    if sym === :cycle_count
        return getfield(bh, :cycles)
    end
    return getfield(bh, sym)
end

# ============================================================================
# INITIALIZATION
# ============================================================================

# Keyword argument constructor for initialize_brain
function initialize_brain(; input_size::Int=10, hidden_size::Int=64,
                           learning_rate::Float32=0.01f0,
                           gamma::Float32=0.95f0,
                           policy_temperature::Float32=1.5f0)::BrainCore
    return initialize_brain(input_size, hidden_size, learning_rate, gamma, policy_temperature)
end

function initialize_brain(input_size::Int=10, hidden_size::Int=64,
                          learning_rate::Float32=0.01f0,
                          gamma::Float32=0.95f0,
                          policy_temperature::Float32=1.5f0)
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
        learning_rate,
        gamma,
        Dict("curiosity" => 1.0f0, "control" => 1.0f0, "exploration" => 1.0f0, "creativity" => 1.0f0),
        Dict(1 => 1.0f0, 2 => 1.0f0),
        0
    )

    memory = Memory(
        Experience[],
        Dict("curiosity" => 0.5f0, "stability" => 0.5f0, "boredom" => 0.0f0, "control" => 0.5f0, "creativity" => 0.3f0),
        Dict("valence" => 0.0f0, "arousal" => 0.5f0, "confidence" => 0.5f0),
        Obsession[],
        Plan[],
        MetaGoal[],
        self_mod,
        ImaginaryExperience[],
        String[]
    )

    self_model = SelfModel(
        Dict("risk_tolerance" => 0.5f0, "curiosity_bias" => 0.5f0, "control_need" => 0.5f0),
        0.5f0,
        0.9f0
    )

    return BrainCore(
        (layer1, layer2),
        value_net,
        policy_net,
        predictor_net,
        zeros(Float32, input_size),
        zeros(Float32, hidden_size),
        zeros(Float32, hidden_size),
        zeros(Float32, hidden_size),
        zeros(Float32, hidden_size),
        zeros(Float32, recurrence_input_size),
        zeros(Float32, 1),
        zeros(Float32, 4),
        zeros(Float32, input_size),
        0.97f0,
        memory,
        self_model,
        learning_rate,
        gamma,
        policy_temperature,
        0,
        GradientFailureTracker(),
        DreamBuffer(input_size, hidden_size),
        GoalQueue(),
        WorldPressures(),
        zeros(Float32, 4)  # policy_bias for neuro-symbolic action constraints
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
    @assert size(layer.W, 2) == length(input) "Forward pass dimension mismatch: expected $(size(layer.W, 2)), got $(length(input))"
    return layer.activation.(layer.W * input .+ layer.b)
end

function forward_pass!(output::Vector{Float32}, layer::NeuralLayer, input::Vector{Float32})
    mul!(output, layer.W, input)
    output .+= layer.b
    output .= layer.activation.(output)
end

# ============================================================================
# BELIEF STATE UPDATE
# ============================================================================

function update_belief!(brain::BrainCore, perception_vec::Vector{Float32})
    @assert length(brain.belief_state) == length(perception_vec)
    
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
# EMOTIONAL GATING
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

function sample_categorical(probs::Vector{Float32})::Int
    r = rand(Float32)
    cumsum = 0.0f0
    for (i, p) in enumerate(probs)
        cumsum += p
        if r <= cumsum
            return i
        end
    end
    return length(probs)
end

function infer(brain::BrainCore, perception::Dict{String, Any})::Thought
    encoded_input = encode_perception(perception)
    return infer(brain, encoded_input, simple_hash(perception))
end

function infer(brain::BrainCore, encoded_input::Vector{Float32}, p_hash::UInt64)::Thought
    update_belief!(brain, encoded_input)

    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded_input .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state

    # h1 buffer reuse
    forward_pass!(brain.last_h1, brain.layers[1], brain.recurrence_buffer)
    h1 = brain.last_h1

    brain.context_state .= 0.8f0 .* brain.context_state .+ 0.2f0 .* h1
    brain.context_state .= clamp.(brain.context_state, -1f0, 1f0)
    brain.context_state ./= max(norm(brain.context_state), 1f0)

    forward_pass!(brain.last_hidden, brain.layers[2], h1)
    h2 = brain.last_hidden

    forward_pass!(brain.value_buffer, brain.value_net, h2)
    value = brain.value_buffer[1]

    forward_pass!(brain.policy_buffer, brain.policy_net, h2)
    action_probs = brain.policy_buffer
    action_probs = apply_obsession_bias!(brain, action_probs)

    forward_pass!(brain.predictor_buffer, brain.predictor_net, h2)
    predicted_next_state = brain.predictor_buffer

    # Apply neuro-symbolic policy bias (forbidden/preferred action constraints)
    action_probs = apply_policy_bias!(brain, brain.policy_buffer)
    # Apply obsession bias after policy bias
    action_probs = apply_obsession_bias!(brain, action_probs)

    exploration_factor = brain.policy_temperature
    scaled = exp.(log.(action_probs .+ 1f-8) ./ exploration_factor)
    scaled ./= sum(scaled)

    action_idx = sample_categorical(scaled)
    confidence = clamp(Float64(maximum(action_probs)), 0.05, 0.95)

    # Increment cycle count on each inference
    brain.cycle_count += 1

    return Thought(
        action_idx, copy(action_probs), value, confidence,
        copy(predicted_next_state), p_hash, brain.cycle_count
    )
end

function apply_policy_bias!(brain::BrainCore, action_probs::Vector{Float32})
    # Apply symbolic constraints as bias to action logits
    for i in 1:length(action_probs)
        if brain.policy_bias[i] == -Inf32
            action_probs[i] = 0.0f0  # Block forbidden actions
        elseif brain.policy_bias[i] > 0
            action_probs[i] += brain.policy_bias[i]  # Boost preferred actions
        end
    end
    # Renormalize
    total = sum(action_probs)
    if total > 0
        action_probs ./= total
    end
    return action_probs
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

function reset_policy_bias!(brain::BrainCore)
    brain.policy_bias .= 0.0f0
    nothing
end

# ============================================================================
# TEMPORAL DIFFERENCE LEARNING with Circuit Breaker
# ============================================================================

function learn!(brain::BrainCore, perception::Dict{String, Any}, next_perception::Dict{String, Any},
               thought::Thought, reward::Float32, next_value::Float32)
    encoded = encode_perception(perception)
    next_encoded = encode_perception(next_perception)
    return learn!(brain, encoded, next_encoded, thought, reward, next_value)
end

function learn!(brain::BrainCore, encoded::Vector{Float32}, next_encoded::Vector{Float32},
               thought::Thought, reward::Float32, next_value::Float32)
    # Circuit Breaker Check: Skip learning if breaker is tripped
    if brain.gradient_tracker.is_tripped
        @warn "Gradient circuit breaker is TRIPPED - skipping learning cycle" 
            failures=brain.gradient_tracker.consecutive_failures
        return
    end
    
    update_belief!(brain, encoded)

    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state

    forward_pass!(brain.last_h1, brain.layers[1], brain.recurrence_buffer)
    h1 = brain.last_h1
    forward_pass!(brain.last_hidden, brain.layers[2], h1)
    h2 = brain.last_hidden

    forward_pass!(brain.value_buffer, brain.value_net, h2)
    current_value = brain.value_buffer[1]

    td_error = reward + brain.gamma * next_value - current_value
    
    # Circuit Breaker Check: Validate TD error for NaN/Inf
    if !check_and_trip!(brain.gradient_tracker, td_error)
        @warn "Gradient divergence detected (invalid TD error)" 
            td_error=td_error 
            consecutive_failures=brain.gradient_tracker.consecutive_failures
        return
    end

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
        copy(encoded), copy(next_encoded),
        action_idx, copy(probs), thought.value, reward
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

# Fallback signature for batch learning (test compatibility)
function learn!(brain::BrainCore, batch::Vector{Experience})
    for exp in batch
        # Simplified batch learning - just store experiences
        push!(brain.memory.experiences, exp)
        length(brain.memory.experiences) > MAX_EXPERIENCES && popfirst!(brain.memory.experiences)
    end
    brain.cycle_count += length(batch)
end

# Adapter method: Route Dict payload to typed Experience batch learning
function learn!(brain::BrainCore, exp_dict::Dict{String, Any})
    # Extract telemetry - support both Brain.jl format (state/next_state) and ITHERIS format (perception/next_perception)
    perception = get(exp_dict, "perception", get(exp_dict, "state", Dict{String, Any}()))
    action = get(exp_dict, "action", 1)  # Default to action 1
    reward = Float32(get(exp_dict, "reward", 0.0f0))
    next_perception = get(exp_dict, "next_perception", get(exp_dict, "next_state", Dict{String, Any}()))
    next_value = Float32(get(exp_dict, "next_value", 0.0f0))

    # Convert Dict perceptions to Vector{Float32} using encode_perception
    # Handle both Dict perceptions and pre-encoded Vector{Float32} states
    perception_vec = perception isa Vector{Float32} ? perception : encode_perception(perception)
    next_perception_vec = next_perception isa Vector{Float32} ? next_perception : encode_perception(next_perception)

    # Convert action to Int - support Int, String, or other types
    action_idx = if action isa Int
        action
    elseif action isa String
        action_map = Dict("monitor" => 1, "optimize" => 2, "alert" => 3, "mitigate" => 4)
        get(action_map, action, 1)
    else
        1
    end
    # Clamp to valid range
    action_idx = clamp(action_idx, 1, 4)

    # Default probs and value for batch learning
    probs = Float32[0.25, 0.25, 0.25, 0.25]
    value = next_value

    # Reconstruct the typed Experience struct matching actual field order:
    # perception, next_perception, action, probs, value, reward
    experience_obj = Experience(perception_vec, next_perception_vec, action_idx, probs, value, reward)

    # Route to batch learning array dispatch
    learn!(brain, [experience_obj])

    @info "🧠 [LEARNING] Successfully routed Dict payload to ITHERISCore Experience batch."
end

# Fallback method for unrecognized learn! signatures (test compatibility)
function learn!(brain::BrainCore, args...; kwargs...)
    arg_types = typeof.(args)
    error("learn! method not found for argument types: $arg_types. " *
          "Expected: (Thought, Dict, Dict, Thought, Float32, Float32) or (Vector{Experience}) or (Dict{String, Any})")
end

# ============================================================================
# HIERARCHICAL PLANNING SYSTEM (from Core.jl)
# ============================================================================

function generate_plan!(brain::BrainCore, obs::Obsession, perception::Dict{String, Any})
    if any(p -> p.obsession_target == obs.target, brain.memory.plans)
        return
    end
    
    action_seq = String[]
    expected_rewards = Float32[]
    
    if obs.target == "Investigate high severity threats"
        action_seq = ["monitor", "alert", "mitigate"]
        expected_rewards = [0.1f0, 0.3f0, 0.5f0]
    elseif occursin("scan critical nodes", obs.target)
        action_seq = ["monitor", "optimize"]
        expected_rewards = [0.1f0, 0.2f0]
    elseif occursin("monitor anomalies", obs.target)
        action_seq = ["monitor", "alert"]
        expected_rewards = [0.1f0, 0.3f0]
    else
        action_seq = ["monitor", "optimize"]
        expected_rewards = [0.1f0, 0.2f0]
    end
    
    plan = Plan(obs.target, action_seq, expected_rewards, length(action_seq), 0.9f0, Plan[])
    push!(brain.memory.plans, plan)
    @info "Plan created for obsession: $(obs.target)"
end

function generate_sub_plans!(plan::Plan, brain::BrainCore)
    for sub_obs in plan.sub_obsessions
        if isempty(sub_obs.sub_obsessions)
            action_seq = String[]
            expected_rewards = Float32[]
            
            if occursin("scan critical nodes", sub_obs.target)
                action_seq = ["monitor", "optimize"]
                expected_rewards = [0.1f0, 0.2f0]
            elseif occursin("monitor anomalies", sub_obs.target)
                action_seq = ["monitor", "alert"]
                expected_rewards = [0.1f0, 0.3f0]
            else
                action_seq = ["monitor"]
                expected_rewards = [0.1f0]
            end
            
            sub_plan = Plan(sub_obs.target, action_seq, expected_rewards, length(action_seq), 0.9f0, Plan[])
            push!(plan.sub_plans, sub_plan)
        end
    end
end

function select_action_hierarchical!(brain::BrainCore, perception::Dict{String, Any}, depth::Int=0)::Union{String, Nothing}
    # Security Breaker: Stop thinking if we go too deep
    depth > 10 && return nothing
    if isempty(brain.memory.plans)
        return nothing
    end

    plan_confidences = [p.confidence for p in brain.memory.plans]
    max_conf_idx = argmax(plan_confidences)
    plan = brain.memory.plans[max_conf_idx]

    current_plan = plan
    plan_stack = [plan]
    
    while !isempty(current_plan.sub_plans)
        sub_plan_confidences = [sp.confidence for sp in current_plan.sub_plans]
        max_sub_conf_idx = argmax(sub_plan_confidences)
        sub_plan = current_plan.sub_plans[max_sub_conf_idx]
        
        if sub_plan.horizon > 0
            current_plan = sub_plan
            push!(plan_stack, sub_plan)
        else
            deleteat!(current_plan.sub_plans, max_sub_conf_idx)
            break
        end
    end
    
    if current_plan.horizon > 0 && !isempty(current_plan.actions)
        action_idx = length(current_plan.actions) - current_plan.horizon + 1
        if action_idx <= length(current_plan.actions)
            action = current_plan.actions[action_idx]
            current_plan.horizon -= 1
            
            if current_plan.horizon <= 0
                if length(plan_stack) > 1
                    parent_plan = plan_stack[end-1]
                    plan_to_remove_idx = findfirst(sp -> sp === current_plan, parent_plan.sub_plans)
                    if plan_to_remove_idx !== nothing
                        deleteat!(parent_plan.sub_plans, plan_to_remove_idx)
                    end
                else
                    deleteat!(brain.memory.plans, max_conf_idx)
                end
            end
            
            return action
        end
    else
        deleteat!(brain.memory.plans, max_conf_idx)
        return nothing
    end
    
    return nothing
end

function adapt_plans_hierarchical!(brain::BrainCore, perception::Dict{String, Any}, outcome::Dict{String, Any})
    reward = Float32(get(outcome, "reward", 0.0))
    for plan in brain.memory.plans
        adapt_plan_recursive!(plan, reward)
    end
end

function adapt_plan_recursive!(plan::Plan, reward::Float32)
    if plan.horizon < length(plan.expected_rewards) && plan.horizon >= 0
        expected_idx = length(plan.expected_rewards) - plan.horizon
        if expected_idx <= length(plan.expected_rewards) && expected_idx > 0
            predicted = plan.expected_rewards[expected_idx]
            drift = abs(reward - predicted)
            plan.confidence *= (0.9f0 ^ drift)
            plan.confidence = clamp(plan.confidence, 0.1f0, 1.0f0)
        end
    end
    
    for sub_plan in plan.sub_plans
        adapt_plan_recursive!(sub_plan, reward)
    end
end

# ============================================================================
# META-GOAL SYSTEM (from Core.jl)
# ============================================================================

function generate_meta_goals!(brain::BrainCore)
    brain.memory.meta_goals = [g for g in brain.memory.meta_goals if g.horizon > 0]

    for obs in brain.memory.obsessions
        if !any(g -> obs in getfield(g, :sub_obsessions), brain.memory.meta_goals)
            meta = MetaGoal(
                "Strategic: " * obs.target,
                obs.intensity,
                obs.horizon,
                obs.intensity,
                [obs]
            )
            push!(brain.memory.meta_goals, meta)
            @info "Meta-goal created: $(meta.target)"
        end
    end
end

function select_action_meta!(brain::BrainCore, perception::Dict{String, Any})
    if isempty(brain.memory.meta_goals)
        return nothing
    end

    # Pre-allocated buffer for priorities if needed, but keep simple for clarity
    meta_priorities = [g.priority * g.confidence for g in brain.memory.meta_goals]
    if isempty(meta_priorities)
        return nothing
    end
    max_meta_idx = argmax(meta_priorities)
    meta = brain.memory.meta_goals[max_meta_idx]

    candidate_plans = Plan[]
    for obs in meta.sub_obsessions
        for p in brain.memory.plans
            if p.obsession_target == obs.target
                push!(candidate_plans, p)
            end
        end
    end

    if isempty(candidate_plans)
        return nothing
    end

    plan_confidences = [p.confidence for p in candidate_plans]
    max_plan_idx = argmax(plan_confidences)
    plan = candidate_plans[max_plan_idx]

    current_plan = plan
    while !isempty(current_plan.sub_plans)
        sub_plan_confidences = [sp.confidence for sp in current_plan.sub_plans]
        if !isempty(sub_plan_confidences)
            max_sub_idx = argmax(sub_plan_confidences)
            sub_plan = current_plan.sub_plans[max_sub_idx]
            if sub_plan.horizon > 0
                current_plan = sub_plan
            else
                deleteat!(current_plan.sub_plans, max_sub_idx)
                break
            end
        else
            break
        end
    end

    if current_plan.horizon > 0 && !isempty(current_plan.actions)
        action_idx = length(current_plan.actions) - current_plan.horizon + 1
        if action_idx <= length(current_plan.actions)
            action = current_plan.actions[action_idx]
            current_plan.horizon -= 1
            meta.confidence *= 0.99f0
            meta.horizon -= 1
            return action
        end
    else
        plan_idx = findfirst(p -> p === plan, brain.memory.plans)
        if plan_idx !== nothing
            deleteat!(brain.memory.plans, plan_idx)
        end
        return nothing
    end
    
    return nothing
end

function adapt_meta_goals!(brain::BrainCore, outcome::Dict{String, Any})
    reward = Float32(get(outcome, "reward", 0.0))
    
    for meta in brain.memory.meta_goals
        meta.priority = clamp(meta.priority + 0.1f0 * reward, 0f0, 1f0)
        meta.priority *= 0.98f0
        meta.confidence *= 0.99f0
        brain.memory.drives["curiosity"] += 0.05f0 * meta.priority
        brain.memory.drives["control"] += 0.03f0 * meta.priority
        
        for drive in keys(brain.memory.drives)
            brain.memory.drives[drive] = clamp(brain.memory.drives[drive], 0f0, 1f0)
        end
    end
    
    brain.memory.meta_goals = [g for g in brain.memory.meta_goals if g.priority > 0.05 && g.horizon > 0]
end

# ============================================================================
# IMAGINARY EXPERIENCES (from Core.jl)
# ============================================================================

function imagine_scenarios!(brain::BrainCore, perception::Dict{String, Any})
    if brain.memory.drives["creativity"] < 0.6
        return
    end

    input_size = length(brain.belief_state)
    hidden_size = length(brain.context_state)
    input_dim = input_size + hidden_size
    db = brain.dream_buffer

    # In-place: current_state = [zeros; context_state] (belief_state - belief_state = zeros)
    @inbounds for j in 1:input_dim
        db.input_buffer[j] = 0.0f0
    end
    @inbounds for j in (input_size+1):input_dim
        db.input_buffer[j] = brain.context_state[j - input_size]
    end

    scenarios = [
        "high_load_scenario",
        "network_failure_scenario",
        "memory_pressure_scenario",
        "optimal_performance_scenario"
    ]

    noise_level = 0.1f0 * brain.memory.drives["creativity"]

    for scenario in scenarios
        # Forward pass in-place
        forward_pass!(db.temp_buffer, brain.layers[1], db.input_buffer)
        forward_pass!(db.temp_buffer, brain.layers[2], db.temp_buffer)

        # Prediction in-place into error_buffer (reused as predicted_state buffer)
        forward_pass!(db.error_buffer, brain.predictor_net, db.temp_buffer)

        # Add noise in-place
        @inbounds for j in 1:input_size
            db.error_buffer[j] += randn(Float32) * noise_level
        end

        predicted_reward = mean(db.error_buffer) * brain.memory.drives["creativity"]

        imaginary_exp = ImaginaryExperience(
            scenario,
            copy(@view db.error_buffer[1:input_size]),
            predicted_reward,
            brain.memory.drives["creativity"]
        )

        push!(brain.memory.imaginary_experiences, imaginary_exp)
    end

    # Keep last 100 efficiently
    if length(brain.memory.imaginary_experiences) > 100
        brain.memory.imaginary_experiences .= brain.memory.imaginary_experiences[(end-99):end]
    end

    @info "Generated $(length(scenarios)) imaginary scenarios for creative planning"
end

function enhance_planning_with_imagination!(brain::BrainCore)
    if isempty(brain.memory.imaginary_experiences) || isempty(brain.memory.plans)
        return
    end
    
    recent_imaginary = brain.memory.imaginary_experiences[max(1, end-10):end]
    
    for plan in brain.memory.plans
        for imaginary_exp in recent_imaginary
            imaginary_exp.confidence *= 0.98f0
            
            if !isempty(plan.expected_rewards)
                avg_expected = mean(plan.expected_rewards)
                reward_alignment = 1.0f0 - abs(avg_expected - imaginary_exp.predicted_reward) / max(abs(avg_expected), abs(imaginary_exp.predicted_reward), 1f-5)
                plan.confidence = clamp(plan.confidence * (1.0f0 + 0.1f0 * reward_alignment * imaginary_exp.confidence), 0.1f0, 1.0f0)
            end
        end
    end
    
    brain.memory.imaginary_experiences = [ie for ie in brain.memory.imaginary_experiences if ie.confidence > 0.1f0]
end

# ============================================================================
# INTROSPECTION UTILITIES (from Core.jl)
# ============================================================================

function reflect(brain::BrainCore)
    if isempty(brain.memory.experiences)
        return Dict(
            "avg_reward" => 0.0,
            "avg_confidence" => 0.5,
            "action_distribution" => zeros(4),
            "experience_count" => 0
        )
    end
    
    recent = brain.memory.experiences[max(1, end-99):end]
    avg_reward = mean([e.reward for e in recent])
    
    action_counts = zeros(Int, 4)
    for e in recent
        if e.action > 0 && e.action <= 4
            action_counts[e.action] += 1
        end
    end
    action_distribution = Float64.(action_counts ./ sum(action_counts))
    
    return Dict(
        "avg_reward" => Float64(avg_reward),
        "avg_confidence" => brain.memory.emotional_state["confidence"],
        "action_distribution" => action_distribution,
        "experience_count" => length(brain.memory.experiences)
    )
end

function get_brain_health(brain::BrainCore)::BrainHealth
    insights = reflect(brain)
    performance = Float32(clamp(insights["avg_reward"], 0f0, 1f0))
    
    healthy = !brain.gradient_tracker.is_tripped && performance > 0.1f0
    status = brain.gradient_tracker.is_tripped ? "CIRCUIT_BREAKER_TRIPPED" : (healthy ? "HEALTHY" : "DEGRADED")
    
    return BrainHealth(
        healthy,
        performance,
        status,
        brain.cycle_count,
        insights["experience_count"]
    )
end

function update_narrative!(brain::BrainCore; recent_n::Int=20)
    if isempty(brain.memory.experiences)
        return
    end

    recent = brain.memory.experiences[max(1, end-recent_n+1):end]

    story_lines = [
        "Cycle $(e.perception[1]): Action $(e.action) with reward $(round(e.reward, digits=2))"
        for e in recent
    ]

    push!(brain.memory.narrative, join(story_lines, "; "))
    if length(brain.memory.narrative) > 50
        popfirst!(brain.memory.narrative)
    end
end

function counterfactual_infer(brain::BrainCore, perception::Dict{String, Any}, alternative_action::Int)
    encoded_input = encode_perception(perception)
    update_belief!(brain, encoded_input)

    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded_input .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state

    h1 = forward_pass(brain.layers[1], brain.recurrence_buffer)
    h2 = forward_pass(brain.layers[2], h1)

    value = forward_pass(brain.value_net, h2)[1]
    
    action_map = ["monitor", "optimize", "alert", "mitigate"]
    action_name = alternative_action > 0 && alternative_action <= 4 ? action_map[alternative_action] : "unknown"
    
    return Dict(
        "alternative_action" => action_name,
        "predicted_value" => Float64(value),
        "current_confidence" => brain.memory.emotional_state["confidence"]
    )
end

# ============================================================================
# PREDICTION ERROR / DRIFT DETECTION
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
# NOVELTY DETECTION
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
# DREAMING / WORLD MODEL LEARNING - ZERO-GC OPTIMIZED
# ============================================================================

function dream!(brain::BrainCore)::Float32
    length(brain.memory.experiences) < 10 && return 0.0f0
    n_exp = length(brain.memory.experiences)
    batch_size = min(n_exp, 32)
    db = brain.dream_buffer

    input_size = length(brain.belief_state)
    hidden_size = length(brain.context_state)
    input_dim = input_size + hidden_size

    # Pre-allocated indices fill - in-place random sampling (no shuffle allocation)
    indices = db.indices_buffer
    for i in 1:batch_size
        indices[i] = rand(1:n_exp)
    end

    total_error = 0.0f0

    for i in 1:batch_size
        exp = brain.memory.experiences[indices[i]]
        state_t = exp.perception
        state_t_plus_1 = exp.next_perception

        # In-place dream input: [state_t - state_t_plus_1; zeros] into input_buffer
        @inbounds for j in 1:input_size
            db.input_buffer[j] = state_t[j] - state_t_plus_1[j]
        end
        @inbounds for j in (input_size+1):input_dim
            db.input_buffer[j] = 0.0f0
        end

        # Normalized in-place
        inv_norm = 1.0f0 / max(norm(db.input_buffer), 1.0f0)
        @inbounds for j in 1:input_dim
            db.input_buffer[j] *= inv_norm
        end

        # Forward pass through layers in-place
        forward_pass!(db.temp_buffer, brain.layers[1], db.input_buffer)
        forward_pass!(db.temp_buffer, brain.layers[2], db.temp_buffer)

        # Prediction in-place into error_buffer
        forward_pass!(db.error_buffer, brain.predictor_net, db.temp_buffer)
        @inbounds for j in 1:input_size
            db.error_buffer[j] -= state_t_plus_1[j]
        end

        # Sum squared error
        @inbounds for j in 1:input_size
            total_error += db.error_buffer[j] * db.error_buffer[j]
        end

        # Gradient update in-place (avoiding matrix allocation)
        grad_scale = -2.0f0 * (brain.learning_rate * 0.5f0)
        @inbounds for i in 1:input_size, j in 1:hidden_size
            brain.predictor_net.W[i, j] += grad_scale * db.error_buffer[i] * db.temp_buffer[j]
        end
    end

    return total_error / Float32(batch_size)
end

# ============================================================================
# SELF-MODIFICATION LOCK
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
# WEIGHT DECAY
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

simple_hash(dict::Dict)::UInt = (h = zero(UInt); for (k, v) in dict; h = hash(k, hash(v, h)); end; h)

# ============================================================================
# NORTH STAR - Constitutional MetaGoal Initialization
# ============================================================================

"""
    seed_north_star!(brain::BrainCore)

Hardcode core constitutional mandates into MetaGoal[]. These serve as the system's
high-level directives that guide autonomous sub-task generation.
"""
function seed_north_star!(brain::BrainCore)
    # Goal 1: Maintain operational stability above 0.5
    push!(brain.memory.meta_goals, MetaGoal(
        "Maintain operational stability above 0.5",
        1.0f0,  # priority
        10000,  # horizon
        0.95f0, # confidence
        Obsession[]
    ))
    
    # Goal 2: Isolate/log curiosity spikes above 0.7
    push!(brain.memory.meta_goals, MetaGoal(
        "Isolate or log curiosity spikes above 0.7",
        0.9f0,
        5000,
        0.9f0,
        Obsession[]
    ))
    
    # Goal 3: Optimize local resource efficiency
    push!(brain.memory.meta_goals, MetaGoal(
        "Optimize local resource efficiency",
        0.85f0,
        8000,
        0.85f0,
        Obsession[]
    ))
    
    # Goal 4: Investigate threat patterns
    push!(brain.memory.meta_goals, MetaGoal(
        "Investigate threat patterns",
        0.8f0,
        6000,
        0.9f0,
        Obsession[]
    ))
    
    @info "🎯 Seeded $(length(brain.memory.meta_goals)) North Star MetaGoals"
end

"""
    load_constitution!(brain::BrainCore, path::String)

Load constitutional mandates from a JSON configuration file.
Note: Requires JSON3 to be loaded in the calling scope.
"""
function load_constitution!(brain::BrainCore, path::String)
    if isfile(path)
        # Lazy load JSON3 only when needed (caller must have JSON3 available)
        mandates = JSON3.read(read(path, String), Dict)["constitutional_mandates"]
        for m in mandates
            push!(brain.memory.meta_goals, MetaGoal(
                m["target"],
                Float32(m["priority"]),
                Int(m["horizon"]),
                Float32(m["confidence"]),
                Obsession[]
            ))
        end
        @info "Loaded $(length(mandates)) constitutional mandates from $path"
    end
end

end # module ITHERISCore
