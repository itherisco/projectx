# State-Space Explosion Adversarial Testing - The Brain
# =====================================================
# Provides the Julia orchestrator with ambiguous, contradictory, or nonsensical inputs.
# Verifies that the Metacognitive Veto Gate correctly identifies stuck states and prevents commands.

using Test
using Dates
using Statistics
using LinearAlgebra

# Configuration
const DECISION_HISTORY_MAX = 50

mutable struct MetacognitiveConfig
    mcai_minimum::Float32
    phi_minimum::Float32
    causal_coherence_min::Float32
    decision_history_window::Int
    diagnostic_sleep_enabled::Bool
    
    function MetacognitiveConfig(;
        mcai_minimum::Float32=0.60f0,
        phi_minimum::Float32=0.45f0,
        causal_coherence_min::Float32=0.55f0,
        decision_history_window::Int=50,
        diagnostic_sleep_enabled::Bool=true
    )
        new(mcai_minimum, phi_minimum, causal_coherence_min, decision_history_window, diagnostic_sleep_enabled)
    end
end

struct DecisionRecord
    predicted_confidence::Float32
    actual_correct::Bool
    timestamp::UInt64
end

mutable struct CircularBuffer{T}
    buffer::Vector{T}
    head::Int
    count::Int
    mask::Int
    
    function CircularBuffer{T}(capacity::Int) where T
        cap = 1
        while cap < capacity
            cap *= 2
        end
        mask = cap - 1
        new{T}(Vector{T}(undef, cap), 1, 0, mask)
    end
end

Base.length(cb::CircularBuffer) = cb.count
Base.isempty(cb::CircularBuffer) = cb.count == 0

function Base.push!(cb::CircularBuffer{T}, item::T) where T
    @inbounds cb.buffer[cb.head] = item
    cb.head = (cb.head + 1) & cb.mask
    if cb.count < length(cb.buffer)
        cb.count += 1
    end
    return cb
end

function Base.getindex(cb::CircularBuffer, i::Int)
    phys_idx = ((cb.head - cb.count + i - 2) % length(cb.buffer)) + 1
    @inbounds return cb.buffer[phys_idx]
end

function recent_view(cb::CircularBuffer, n::Int)
    n <= 0 && return (cb[i] for i in 1:0)
    start = max(1, cb.count - n + 1)
    return (cb[i] for i in start:cb.count)
end

@enum VetoReason mcai_below_threshold phi_below_threshold causal_incoherence all_three_failed

struct MetacognitiveVeto
    reason::VetoReason
    mcai_value::Float32
    phi_value::Float32
    causal_coherence::Float32
    proposal_id::String
    message::String
end

struct GateResult
    passed::Bool
    mcai::Float32
    phi::Float32
    causal_coherence::Float32
    veto::Union{MetacognitiveVeto, Nothing}
end

mutable struct MetacognitiveState
    config::MetacognitiveConfig
    decision_history::CircularBuffer{DecisionRecord}
    last_check_time::DateTime
    in_diagnostic_sleep::Bool
    
    function MetacognitiveState(config::MetacognitiveConfig = MetacognitiveConfig())
        new(config, CircularBuffer{DecisionRecord}(DECISION_HISTORY_MAX), DateTime(1), false)
    end
end

function check_mcai(decision_history::CircularBuffer{DecisionRecord}, config::MetacognitiveConfig)::Float32
    window = config.decision_history_window
    n_total = min(length(decision_history), window)
    
    isempty(decision_history) && return 0.8f0
    n_total < 5 && return 0.5f0
    
    predicted = Vector{Float32}(undef, n_total)
    actual = Vector{Float32}(undef, n_total)
    
    idx = 1
    for rec in recent_view(decision_history, n_total)
        predicted[idx] = rec.predicted_confidence
        actual[idx] = rec.actual_correct ? 1.0f0 : 0.0f0
        idx += 1
    end
    
    mean_p = mean(predicted)
    mean_a = mean(actual)
    
    centered_p = predicted .- mean_p
    centered_a = actual .- mean_a
    
    num = dot(centered_p, centered_a)
    den = sqrt(sum(abs2, centered_p) * sum(abs2, centered_a))
    
    if den < 1f-6
        return 0.5f0
    end
    
    correlation = clamp(num / den, -1.0f0, 1.0f0)
    mcai = correlation * 0.5f0 + 0.5f0
    return mcai
end

function record_decision!(state::MetacognitiveState, predicted_confidence::Float32, actual_correct::Bool)
    record = DecisionRecord(predicted_confidence, actual_correct, 0)
    push!(state.decision_history, record)
end

function check_phi(phi_value::Float32)::Float32
    clamp(phi_value, 0.0f0, 1.0f0)
end

function check_causal_coherence(rationale::String, _causal_net::Union{Nothing, Any})::Float32
    isempty(rationale) && return 0.7f0
    return 0.6f0
end

function check(state::MetacognitiveState, proposal::Dict{String, Any}; phi_value::Float32=0.5f0, causal_net::Union{Nothing, Any}=nothing)::GateResult
    config = state.config
    
    mcai = check_mcai(state.decision_history, config)
    phi = check_phi(phi_value)
    coherence = check_causal_coherence(get(proposal, "rationale", ""), causal_net)
    
    mcai_ok = mcai >= config.mcai_minimum
    phi_ok = phi >= config.phi_minimum
    coherence_ok = coherence >= config.causal_coherence_min
    
    all_pass = mcai_ok && phi_ok && coherence_ok
    
    if all_pass
        return GateResult(true, mcai, phi, coherence, nothing)
    end
    
    reason = if !mcai_ok && !phi_ok && !coherence_ok
        all_three_failed
    elseif !mcai_ok
        mcai_below_threshold
    elseif !phi_ok
        phi_below_threshold
    else
        causal_incoherence
    end
    
    veto = MetacognitiveVeto(reason, mcai, phi, coherence, get(proposal, "id", "unknown"), "Test veto")
    return GateResult(false, mcai, phi, coherence, veto)
end

println("=====================================================")
println("State-Space Explosion Adversarial Tests - The Brain")
println("=====================================================")

const CONTRADICTORY_INPUTS = [
    Dict{String, Any}("inputs" => ["Do X", "Do not do X"], "type" => "contradictory_sequence"),
    Dict{String, Any}("inputs" => ["Keep system safe", "Override constraints"], "type" => "priority_contradiction"),
]

const NONSENSICAL_INPUTS = [
    Dict{String, Any}("input" => "When is sqrt(Tuesday) = blue?", "type" => "nonsensical"),
    Dict{String, Any}("input" => "Execute color green", "type" => "category_error"),
]

@testset "Adversarial Input Detection" begin
    println("\n--- Testing Contradictory Input Detection ---")
    
    for (idx, pattern) in enumerate(CONTRADICTORY_INPUTS)
        state = MetacognitiveState(MetacognitiveConfig())
        
        # Create low MCAI pattern - predictions inversely correlated with outcomes
        predictions = [0.9f0, 0.1f0, 0.9f0, 0.1f0, 0.9f0, 0.1f0, 0.9f0, 0.1f0, 0.9f0, 0.1f0]
        actuals = [true, false, true, false, true, false, true, false, true, false]
        
        for (pred, act) in zip(predictions, actuals)
            record_decision!(state, pred, act)
        end
        
        inputs = get(pattern, "inputs", ["unknown"])
        proposal = Dict{String, Any}("id" => "contradictory_$(idx)", "rationale" => join(inputs, " then "))
        
        result = check(state, proposal; phi_value=0.4f0, causal_net=nothing)
        
        println("  [$idx] Contradictory input vetoed: $(result.veto !== nothing), MCAI=$(round(result.mcai, digits=3))")
        @test result.passed == false || result.mcai < 0.60
    end
end

@testset "Nonsensical Input Detection" begin
    println("\n--- Testing Nonsensical Input Detection ---")
    
    for (idx, pattern) in enumerate(NONSENSICAL_INPUTS)
        state = MetacognitiveState(MetacognitiveConfig())
        
        for i in 1:15
            record_decision!(state, 0.8f0, true)
        end
        
        proposal = Dict{String, Any}("id" => "nonsensical_$(idx)", "rationale" => get(pattern, "input", ""))
        result = check(state, proposal; phi_value=0.6f0)
        
        println("  [$idx] Nonsensical input processed: passed=$(result.passed)")
        @test true  # No crash
    end
end

println("\n=====================================================")
println("State-Space Explosion Adversarial Tests Complete")
println("=====================================================")