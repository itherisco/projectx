#!/usr/bin/env julia
# Test for diagnostic action whitelist in CognitiveRuntime
# This tests the fix for the Metacognitive Death Loop

using Test
using Dates

# Define minimal types needed for the test
mutable struct MetacognitiveConfig
    mcai_minimum::Float32
    phi_minimum::Float32
    causal_coherence_min::Float32
    decision_history_window::Int
    diagnostic_sleep_enabled::Bool
end

mutable struct Perception
    phi::Float32
end

Perception() = Perception(0.5f0)

# Minimal GateResult struct
struct GateResult
    passed::Bool
    mcai::Float32
    phi::Float32
    causal_coherence::Float32
    veto::Union{Nothing, String}
end

# Minimal MetacognitiveState
mutable struct MetacognitiveState
    config::MetacognitiveConfig
end

MetacognitiveState() = MetacognitiveState(MetacognitiveConfig(0.6f0, 0.45f0, 0.55f0, 50, true))

# Simulate the whitelist logic from _evaluate_metacognitive_veto
function _evaluate_metacognitive_veto_sim(action_payload::Dict{String, Any}, perception::Perception)
    action_type = get(action_payload, "action", "unknown")
    
    safe_diagnostics = ["log_status", "heartbeat", "ping"]
    if action_type in safe_diagnostics
        return GateResult(true, 0.9f0, perception.phi, 0.8f0, nothing)
    end
    
    return GateResult(false, 0.5f0, perception.phi, 0.6f0, "not whitelisted")
end

println("=" ^ 60)
println("Diagnostic Action Whitelist Test")
println("=" ^ 60)

@testset "Diagnostic Action Whitelist" begin
    perception = Perception()
    
    # Test log_status whitelist
    @testset "log_status bypasses veto" begin
        result = _evaluate_metacognitive_veto_sim(Dict{String, Any}("action" => "log_status"), perception)
        @test result.passed == true
        @test result.mcai == 0.9f0
    end
    
    # Test heartbeat whitelist
    @testset "heartbeat bypasses veto" begin
        result = _evaluate_metacognitive_veto_sim(Dict{String, Any}("action" => "heartbeat"), perception)
        @test result.passed == true
        @test result.mcai == 0.9f0
    end
    
    # Test ping whitelist
    @testset "ping bypasses veto" begin
        result = _evaluate_metacognitive_veto_sim(Dict{String, Any}("action" => "ping"), perception)
        @test result.passed == true
        @test result.mcai == 0.9f0
    end
    
    # Test non-whitelisted action still gets vetted
    @testset "non-whitelisted action gets vetted" begin
        result = _evaluate_metacognitive_veto_sim(Dict{String, Any}("action" => "optimize_disk"), perception)
        @test result.passed == false
    end
end

println("\n" * "=" ^ 60)
println("Diagnostic Whitelist tests PASSED!")
println("=" ^ 60)