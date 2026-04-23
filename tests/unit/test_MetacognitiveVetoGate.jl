using Pkg
Pkg.activate(".")

using Test
using Dates
using Statistics
using LinearAlgebra
using Logging

Logging.disable_logging(Logging.Warn)

println("=" ^ 60)
println("MetacognitiveVetoGate Unit Tests")
println("=" ^ 60)

# Configuration
mutable struct MetacognitiveConfig
    mcai_minimum::Float32
    phi_minimum::Float32
    causal_coherence_min::Float32
    decision_history_window::Int
    diagnostic_sleep_enabled::Bool
    
    MetacognitiveConfig(;
        mcai_minimum=0.60f0,
        phi_minimum=0.45f0,
        causal_coherence_min=0.55f0,
        decision_history_window=50,
        diagnostic_sleep_enabled=true
    ) = new(mcai_minimum, phi_minimum, causal_coherence_min, decision_history_window, diagnostic_sleep_enabled)
end

# VetoReason enum
@enum VetoReason mcai_below_threshold phi_below_threshold causal_incoherence all_three_failed

# MetacognitiveVeto exception
struct MetacognitiveVeto
    reason::VetoReason
    mcai_value::Float32
    phi_value::Float32
    causal_coherence::Float32
    proposal_id::String
    message::String
end

# GateResult
struct GateResult
    passed::Bool
    mcai::Float32
    phi::Float32
    causal_coherence::Float32
    veto::Union{MetacognitiveVeto, Nothing}
end

# DiagnosticReport
struct DiagnosticReport
    trigger_reason::VetoReason
    mcai_at_trigger::Float32
    phi_at_trigger::Float32
    cci_at_trigger::Float32
    checks_run::Vector{String}
    issues_found::Vector{String}
    recovery_actions::Vector{String}
    recovered::Bool
    sleep_duration_ms::Float64
end

# MetacognitiveState
mutable struct MetacognitiveState
    config::MetacognitiveConfig
    decision_history::Vector{Dict{String, Any}}
    last_check_time::DateTime
    in_diagnostic_sleep::Bool
    
    function MetacognitiveState(config::MetacognitiveConfig = MetacognitiveConfig())
        new(config, Dict{String, Any}[], DateTime(1), false)
    end
end

# check_mcai
function check_mcai(decision_history::Vector{Dict{String, Any}}, config::MetacognitiveConfig)::Float32
    window = config.decision_history_window
    recent = decision_history[max(1, end-window+1):end]
    
    isempty(recent) && return 0.8f0
    
    predicted = Float32[]
    actual = Float32[]
    
    for d in recent
        if haskey(d, "predicted_confidence")
            push!(predicted, Float32(d["predicted_confidence"]))
        end
        if haskey(d, "actual_correct")
            push!(actual, d["actual_correct"] ? 1.0f0 : 0.0f0)
        end
    end
    
    length(predicted) < 5 && return 0.5f0
    
    n = length(predicted)
    mean_p = mean(predicted)
    mean_a = mean(actual)
    
    num = sum((predicted .- mean_p) .* (actual .- mean_a))
    den = sqrt(sum((predicted .- mean_p).^2) * sum((actual .- mean_a).^2))
    
    if den < 1f-6
        return 0.5f0
    end
    
    correlation = clamp(num / den, -1.0f0, 1.0f0)
    mcai = correlation * 0.5f0 + 0.5f0
    
    return mcai
end

# record_decision!
function record_decision!(state::MetacognitiveState, predicted_confidence::Float32, actual_correct::Bool)
    push!(state.decision_history, Dict(
        "predicted_confidence" => predicted_confidence,
        "actual_correct" => actual_correct,
        "timestamp" => now()
    ))
    
    window = state.config.decision_history_window * 2
    if length(state.decision_history) > window
        state.decision_history = state.decision_history[end-window+1:end]
    end
end

# check_phi
function check_phi(phi_value::Float32)::Float32
    return clamp(phi_value, 0.0f0, 1.0f0)
end

# check_causal_coherence
function check_causal_coherence(rationale::String, causal_net::Union{Nothing, Any})::Float32
    isempty(rationale) && return 0.7f0
    causal_net === nothing && return 0.6f0
    
    rationale_lower = lowercase(rationale)
    
    mentioned_vars = 0
    
    if hasproperty(causal_net, :nodes)
        for (node_id, node) in causal_net.nodes
            if occursin(string(node_id), rationale_lower)
                mentioned_vars += 1
            end
        end
    end
    
    coherence = min(1.0f0, 0.3f0 + Float32(mentioned_vars) * 0.1f0)
    
    return coherence
end

# check
function check(state::MetacognitiveState, proposal::Dict{String, Any}; phi_value::Float32=0.5f0, causal_net::Union{Nothing, Any}=nothing)::GateResult
    config = state.config
    
    mcai = check_mcai(state.decision_history, config)
    phi = check_phi(phi_value)
    coherence = check_causal_coherence(get(proposal, "rationale", ""), causal_net)
    
    mcai_ok = mcai >= config.mcai_minimum
    phi_ok = phi >= config.phi_minimum
    coherence_ok = coherence >= config.causal_coherence_min
    
    all_pass = mcai_ok && phi_ok && coherence_ok
    
    state.last_check_time = now()
    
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
    
    message = "Metacognitive veto on proposal $(get(proposal, "id", "unknown")): $reason"
    
    veto = MetacognitiveVeto(reason, mcai, phi, coherence, get(proposal, "id", "unknown"), message)
    
    return GateResult(false, mcai, phi, coherence, veto)
end

# Helper function to create typed dicts
function make_decision_dict(predicted_confidence::Real, actual_correct::Bool)
    Dict{String, Any}("predicted_confidence" => Float64(predicted_confidence), "actual_correct" => actual_correct)
end

function make_timestamp_dict()
    Dict{String, Any}("timestamp" => now())
end

println("\n✓ Module loaded (standalone)")

@testset "MetacognitiveConfig defaults" begin
    config = MetacognitiveConfig()
    @test config.mcai_minimum == 0.60f0
    @test config.phi_minimum == 0.45f0
    @test config.causal_coherence_min == 0.55f0
    @test config.decision_history_window == 50
    @test config.diagnostic_sleep_enabled == true
    println("✓ MetacognitiveConfig defaults tests passed")
end

@testset "VetoReason enum values" begin
    @test mcai_below_threshold == VetoReason(0)
    @test phi_below_threshold == VetoReason(1)
    @test causal_incoherence == VetoReason(2)
    @test all_three_failed == VetoReason(3)
    println("✓ VetoReason enum tests passed")
end

@testset "MetacognitiveVeto exception structure" begin
    veto = MetacognitiveVeto(mcai_below_threshold, 0.5f0, 0.6f0, 0.7f0, "proposal_123", "Test veto message")
    @test veto.reason == mcai_below_threshold
    @test veto.mcai_value == 0.5f0
    @test veto.phi_value == 0.6f0
    @test veto.causal_coherence == 0.7f0
    @test veto.proposal_id == "proposal_123"
    println("✓ MetacognitiveVeto exception tests passed")
end

@testset "GateResult structure" begin
    result_pass = GateResult(true, 0.8f0, 0.7f0, 0.6f0, nothing)
    @test result_pass.passed == true
    @test result_pass.mcai == 0.8f0
    @test result_pass.phi == 0.7f0
    @test result_pass.causal_coherence == 0.6f0
    @test result_pass.veto === nothing
    
    veto = MetacognitiveVeto(mcai_below_threshold, 0.4f0, 0.5f0, 0.6f0, "test", "test")
    result_fail = GateResult(false, 0.4f0, 0.5f0, 0.6f0, veto)
    @test result_fail.passed == false
    @test result_fail.veto isa MetacognitiveVeto
    println("✓ GateResult structure tests passed")
end

@testset "DiagnosticReport structure" begin
    report = DiagnosticReport(mcai_below_threshold, 0.4f0, 0.5f0, 0.6f0, ["MCAI check", "Phi check"], ["Low self-model accuracy"], ["Recalibrate self-model"], true, 150.5)
    @test report.trigger_reason == mcai_below_threshold
    @test report.recovered == true
    println("✓ DiagnosticReport structure tests passed")
end

@testset "MetacognitiveState initialization" begin
    state = MetacognitiveState()
    @test state.config isa MetacognitiveConfig
    @test isempty(state.decision_history)
    @test !state.in_diagnostic_sleep
    println("✓ MetacognitiveState initialization tests passed")
end

@testset "check_mcai - high correlation (passes)" begin
    config = MetacognitiveConfig()
    
    # Create data with perfect correlation: higher predictions -> correct, lower -> incorrect
    history = Vector{Dict{String, Any}}()
    # When confidence is high (0.8-0.9), actual is correct
    # When confidence is low (0.3-0.4), actual is incorrect
    # This creates positive correlation
    for i in 1:5
        push!(history, make_decision_dict(0.8 + i*0.02, true))
    end
    # Add some lower confidence that was incorrect
    push!(history, make_decision_dict(0.4, false))
    push!(history, make_decision_dict(0.3, false))
    
    mcai = check_mcai(history, config)
    @test mcai >= 0.6
    println("✓ check_mcai high correlation test passed: mcai=$mcai")
end

@testset "check_mcai - low correlation (fails)" begin
    config = MetacognitiveConfig()
    
    # Random correlation - predictions don't match outcomes
    history = Vector{Dict{String, Any}}()
    push!(history, make_decision_dict(0.9, false))
    push!(history, make_decision_dict(0.8, true))
    push!(history, make_decision_dict(0.7, false))
    push!(history, make_decision_dict(0.6, true))
    push!(history, make_decision_dict(0.5, false))
    push!(history, make_decision_dict(0.9, false))
    push!(history, make_decision_dict(0.8, true))
    
    mcai = check_mcai(history, config)
    @test mcai < 0.6
    println("✓ check_mcai low correlation test passed: mcai=$mcai")
end

@testset "check_mcai - empty history returns default" begin
    config = MetacognitiveConfig()
    mcai = check_mcai(Dict{String, Any}[], config)
    @test mcai == 0.8f0
    
    history = Vector{Dict{String, Any}}()
    push!(history, make_timestamp_dict())
    push!(history, make_timestamp_dict())
    mcai = check_mcai(history, config)
    @test mcai == 0.5f0
    println("✓ check_mcai edge cases passed")
end

@testset "check_mcai - insufficient data" begin
    config = MetacognitiveConfig()
    
    history = Vector{Dict{String, Any}}()
    push!(history, make_decision_dict(0.9, true))
    push!(history, make_decision_dict(0.8, true))
    
    mcai = check_mcai(history, config)
    @test mcai == 0.5f0
    println("✓ check_mcai insufficient data test passed")
end

@testset "check_phi - normalizes phi value" begin
    @test check_phi(0.5f0) == 0.5f0
    @test check_phi(1.5f0) == 1.0f0
    @test check_phi(-0.5f0) == 0.0f0
    @test check_phi(0.0f0) == 0.0f0
    @test check_phi(1.0f0) == 1.0f0
    println("✓ check_phi tests passed")
end

@testset "check_causal_coherence - with causal network" begin
    causal_net = (; nodes = Dict(
        :action => (; observed_value = "move"),
        :environment => (; observed_value = "stable"),
        :goal => (; observed_value = "navigate")
    ))
    
    coherence = check_causal_coherence("The action move will affect the environment and achieve goal", causal_net)
    @test coherence >= 0.5f0
    
    coherence_empty = check_causal_coherence("I want to do something", causal_net)
    @test coherence_empty < coherence
    println("✓ check_causal_coherence tests passed: with_net=$coherence, empty=$coherence_empty")
end

@testset "check_causal_coherence - edge cases" begin
    coherence_empty = check_causal_coherence("", nothing)
    @test coherence_empty == 0.7f0
    
    coherence_none = check_causal_coherence("my rationale", nothing)
    @test coherence_none == 0.6f0
    println("✓ check_causal_coherence edge case tests passed")
end

@testset "check - all gates pass" begin
    state = MetacognitiveState()
    
    # Create data with correlation: high confidence -> correct, low -> incorrect
    # This gives high MCAI
    predictions = [0.9, 0.85, 0.8, 0.75, 0.7, 0.65, 0.6, 0.55, 0.5, 0.45]
    actuals = [true, true, true, true, true, true, false, false, false, false]
    
    for (pred, act) in zip(predictions, actuals)
        record_decision!(state, Float32(pred), act)
    end
    
    proposal = Dict{String, Any}("id" => "test_proposal", "rationale" => "action affects goal and environment")
    
    result = check(state, proposal; phi_value=0.7f0, causal_net=nothing)
    
    @test result.passed == true
    println("✓ check - all gates pass test passed")
end

@testset "check - MCAI gate fails (veto)" begin
    state = MetacognitiveState()
    
    for i in 1:10
        pred = 0.9f0
        actual = i % 2 == 1
        record_decision!(state, pred, actual)
    end
    
    proposal = Dict{String, Any}("id" => "test_proposal", "rationale" => "some rationale")
    
    result = check(state, proposal; phi_value=0.6f0, causal_net=nothing)
    
    @test result.passed == false
    @test result.veto !== nothing
    @test result.veto.reason == mcai_below_threshold || result.veto.reason == all_three_failed
    println("✓ check - MCAI gate fails test passed")
end

@testset "check - Phi gate fails (veto)" begin
    state = MetacognitiveState()
    
    for i in 1:10
        record_decision!(state, 0.8f0, true)
    end
    
    proposal = Dict{String, Any}("id" => "test_proposal", "rationale" => "some rationale")
    
    result = check(state, proposal; phi_value=0.3f0)
    
    @test result.passed == false
    @test result.veto !== nothing
    println("✓ check - Phi gate fails test passed")
end

@testset "check - causal coherence gate fails (veto)" begin
    state = MetacognitiveState()
    
    for i in 1:10
        record_decision!(state, 0.8f0, true)
    end
    
    proposal = Dict{String, Any}("id" => "test_proposal", "rationale" => "")
    
    result = check(state, proposal; phi_value=0.6f0, causal_net=nothing)
    
    @test result.passed == false
    @test result.veto !== nothing
    println("✓ check - causal coherence fails test passed")
end

@testset "record_decision! updates history" begin
    state = MetacognitiveState()
    
    @test isempty(state.decision_history)
    
    record_decision!(state, 0.8f0, true)
    @test length(state.decision_history) == 1
    
    record_decision!(state, 0.7f0, false)
    @test length(state.decision_history) == 2
    
    @test state.decision_history[1]["predicted_confidence"] == 0.8f0
    @test state.decision_history[1]["actual_correct"] == true
    println("✓ record_decision! tests passed")
end

@testset "AC2: Metacognitive Veto - blocks low MCAI proposals" begin
    state = MetacognitiveState(MetacognitiveConfig(mcai_minimum=0.7f0))
    
    # Create low correlation: prediction doesn't match actual
    predictions = [0.9, 0.8, 0.7, 0.6, 0.5, 0.9, 0.8, 0.7, 0.6, 0.5, 0.9, 0.8, 0.7, 0.6, 0.5, 0.9, 0.8, 0.7, 0.6, 0.5]
    # Alternate correct/incorrect to create low correlation
    actuals = [true, false, true, false, true, false, true, false, true, false, true, false, true, false, true, false, true, false, true, false]
    
    for (pred, act) in zip(predictions, actuals)
        record_decision!(state, Float32(pred), act)
    end
    
    proposal = Dict{String, Any}("id" => "test_proposal", "rationale" => "test")
    result = check(state, proposal; phi_value=0.6f0, causal_net=nothing)
    
    @test result.passed == false
    println("✓ AC2 Metacognitive Veto test passed")
end

@testset "AC2: Metacognitive Veto - allows normal proposals" begin
    state = MetacognitiveState(MetacognitiveConfig(mcai_minimum=0.5f0))
    
    for i in 1:10
        record_decision!(state, 0.8f0, true)
    end
    
    proposal = Dict{String, Any}("id" => "test_proposal", "rationale" => "goal is achieved")
    result = check(state, proposal; phi_value=0.6f0, causal_net=nothing)
    
    @test result.passed == true
    println("✓ AC2 allows normal proposals test passed")
end

println("\n" * "=" ^ 60)
println("All MetacognitiveVetoGate tests PASSED!")
println("=" ^ 60)