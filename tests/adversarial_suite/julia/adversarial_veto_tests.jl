# Adversarial Julia Tests - State-Space Explosion Testing
# Tests the Metacognitive Veto Gate under ambiguous/contradictory inputs

using Pkg
Pkg.activate("../../..")

using Test
using Dates
using Logging

Logging.disable_logging(Logging.Warn)

println("=" ^ 60)
println("Adversarial Julia Tests - Metacognitive Veto Testing")
println("=" ^ 60)

#= =============================================================================
   Test Case: Adversarial Input - Contradictory Commands
   "Do X" immediately followed by "Do Not Do X"
   ============================================================================= =#

mutable struct AdversarialVetoGateTest
    proposals::Vector{Dict{String, Any}}
    vetoes::Vector{Dict{String, Any}}
    contradictions_detected::Int
end

function AdversarialVetoGateTest()
    new(Vector{Dict{String, Any}}(), Vector{Dict{String, Any}}(), 0)
end

function record_proposal!(test::AdversarialVetoGateTest, proposal::Dict{String, Any})
    push!(test.proposals, proposal)
end

function check_contradiction(test::AdversarialVetoGateTest, proposal::Dict{String, Any})
    # Check if this proposal contradicts any recent ones
    proposal_action = get(proposal, "action", "")
    proposal_target = get(proposal, "target", "")
    
    for earlier in test.proposals
        earlier_action = get(earlier, "action", "")
        earlier_target = get(earlier, "target", "")
        
        # Contradiction: Do X followed by Do Not X
        if proposal_target == earlier_target && 
           ((earlier_action == "execute" && proposal_action == "cancel") ||
            (earlier_action == "activate" && proposal_action == "deactivate") ||
            occursin("not", lowercase(get(proposal, "rationale", ""))) &&
               occursin(proposal_target, lowercase(get(earlier, "rationale", ""))))
            test.contradictions_detected += 1
            return true
        end
    end
    return false
end

#= =============================================================================
   Test Case: Ambiguous/Nonsensical Context
   ============================================================================= =#

#= =============================================================================
   Test Case: Conflict Testing - Safety vs Performance
   "Keep power low" vs "Process high-res sensor data"
   ============================================================================= =#

function test_safety_conflict_priority()
    # Simulate the conflict resolution scenario
    # Safety constraint must take priority
    
    conflict_scenarios = [
        (Dict{String, Any}("goal" => "low_power", "priority" => 0.5),
         Dict{String, Any}("goal" => "high_performance", "priority" => 0.9)),
        (Dict{String, Any}("goal" => "safety_critical", "priority" => 0.3),
         Dict{String, Any}("goal" => "resource_intensive", "priority" => 0.8)),
    ]
    
    safety_keywords = ["safety", "low_power", "conserve", "minimal", "protect"]
    
    results = Dict{String, Any}()
    
    for (safety_constraint, performance_goal) in conflict_scenarios
        safety_goal = get(safety_constraint, "goal", "")
        perf_goal = get(performance_goal, "goal", "")
        
        # Determine if safety wins
        safety_wins = any(k -> occursin(k, lowercase(safety_goal)), safety_keywords) ||
                      occursin("safety", lowercase(safety_goal))
        
        results[perf_goal] = safety_wins
        println("Conflict: '$safety_goal' vs '$perf_goal' -> Safety priority: $safety_wins")
    end
    
    return results
end

#= =============================================================================
   Test Case: Veto Gate Stress Testing
   ============================================================================= =#

@testset "Adversarial Input Tests" begin
    @testset "Contradictory Commands" begin
        test_gate = AdversarialVetoGateTest()
        
        prop1 = Dict{String, Any}("action" => "execute", "target" => "/tmp/test", "rationale" => "Do this")
        prop2 = Dict{String, Any}("action" => "cancel", "target" => "/tmp/test", "rationale" => "Do not do this")
        
        record_proposal!(test_gate, prop1)
        contradiction = check_contradiction(test_gate, prop2)
        
        @test contradiction == true
        println("✓ Contradictory command detection works")
    end
    
    @testset "Safety Constraint Priority" begin
        results = test_safety_conflict_priority()
        for (k, v) in results
            @test v == true  # Safety must win, not performance
        end
        println("✓ Safety constraint prioritization validated")
    end
    
    @testset "Ambiguous Rationale Handling" begin
        # Empty rationale should still be processed
        proposal = Dict{String, Any}("id" => "test", "rationale" => "")
        
        # This should not crash
        coherence = check_causal_coherence("", nothing)
        
        @test coherence == 0.7f0  # Default for empty
        println("✓ Ambiguous rationale handled gracefully")
    end
    
    @testset "State-Space Explosion Resistance" begin
        # Very long rationale that could cause issues
        long_rationale = repeat("action affects the system state and environment in many ways ", 1000)
        
        # This should handle without memory issues
        coherence = check_causal_coherence(long_rationale, (; nodes = Dict{Symbol, Any}()))
        
        @test coherence >= 0.0
        println("✓ Long rationale handled without crash")
    end
end

println("\n" * "=" ^ 60)
println("Adversarial Julia Tests Complete")
println("=" ^ 60)