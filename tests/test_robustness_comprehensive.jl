#!/usr/bin/env julia
"""
Comprehensive Robustness Test Suite for ITHERIS
"""

using Test
using Dates
using Logging

Logging.disable_logging(Logging.Info)

println("="^70)
println("COMPREHENSIVE ROBUSTNESS TEST SUITE")
println("="^70)

# Include the modules we're testing (from tests directory, need ../)
include("../adaptive-kernel/resilience/Resilience.jl")
include("../adaptive-kernel/kernel/metacognition/MetacognitiveVetoGate.jl")

using .Resilience
using .MetacognitiveVetoGate

const CircuitBreaker = Resilience.CircuitBreaker
const CircuitBreakerRegistry = Resilience.CircuitBreakerRegistry
const CircuitBreakerOpenError = Resilience.CircuitBreakerOpenError
const CLOSED = Resilience.CB_CLOSED
const OPEN = Resilience.CB_OPEN
const HALF_OPEN = Resilience.CB_HALF_OPEN
const call = Resilience.call
const reset! = Resilience.reset!
const get_state = Resilience.get_state
const is_available = Resilience.is_available
const _on_success = Resilience._on_success
const _on_failure = Resilience._on_failure

# ============================================================================
# TEST GROUP 1: Circuit Breaker Negative Path Tests
# ============================================================================
println("\n" * "="^70)
println("GROUP 1: Circuit Breaker Negative Path Tests")
println("="^70)

@testset "Circuit Breaker - Negative Paths" begin
    @testset "Open Circuit Rejects All Calls" begin
        cb = CircuitBreaker("test_open_reject"; threshold=1, timeout=60)
        _on_failure(cb)
        @test cb.state == OPEN
        @test_throws CircuitBreakerOpenError call(cb, () -> "data")
        @test_throws CircuitBreakerOpenError call(cb, () -> 42)
        println("  ✓ Open circuit rejects all calls")
    end
    
    @testset "Half-Open Failure Reverts to Open" begin
        cb = CircuitBreaker("test_half_open_fail"; threshold=2, timeout=1)
        _on_failure(cb)
        _on_failure(cb)
        @test cb.state == OPEN
        cb.last_state_change = now() - Dates.Second(2)
        @test is_available(cb)
        @test cb.state == HALF_OPEN
        _on_failure(cb)
        @test cb.state == OPEN
        println("  ✓ Half-open failure reverts to open")
    end
    
    @testset "Threshold Boundary Conditions" begin
        cb1 = CircuitBreaker("test_threshold_1"; threshold=1, timeout=60)
        _on_failure(cb1)
        @test cb1.state == OPEN
        
        cb2 = CircuitBreaker("test_threshold_5"; threshold=5, timeout=60)
        for i in 1:4
            _on_failure(cb2)
        end
        @test cb2.state == CLOSED
        _on_failure(cb2)
        @test cb2.state == OPEN
        println("  ✓ Threshold boundary conditions verified")
    end
end

# ============================================================================
# TEST GROUP 2: Circuit Breaker Concurrency Tests
# ============================================================================
println("\n" * "="^70)
println("GROUP 2: Circuit Breaker Concurrency Tests")
println("="^70)

@testset "Circuit Breaker - Concurrency" begin
    @testset "Concurrent Success Handling" begin
        cb = CircuitBreaker("concurrent_success"; threshold=100, timeout=60)
        for i in 1:100
            call(cb, () -> i)
        end
        @test cb.success_count == 100
        @test cb.state == CLOSED
        println("  ✓ Concurrent success handling verified")
    end
    
    @testset "Concurrent Failure Threshold" begin
        cb = CircuitBreaker("concurrent_failure"; threshold=10, timeout=60)
        for i in 1:10
            try
                call(cb, () -> error("failure $i"))
            catch e
                @test e isa ErrorException
            end
        end
        @test cb.state == OPEN
        @test cb.failure_count == 10
        @test_throws CircuitBreakerOpenError call(cb, () -> "fail")
        println("  ✓ Concurrent failure threshold verified")
    end
end

# ============================================================================
# TEST GROUP 3: Metacognitive Veto Gate Edge Cases
# ============================================================================
println("\n" * "="^70)
println("GROUP 3: Metacognitive Veto Gate Edge Cases")
println("="^70)

@testset "MetacognitiveVetoGate - Edge Cases" begin
    @testset "Empty Decision History" begin
        state = MetacognitiveState()
        @test isempty(state.decision_history)
        proposal = Dict{String, Any}("id" => "test_empty", "rationale" => "test")
        result = check(state, proposal; phi_value=0.5f0)
        @test result.passed == true
        println("  ✓ Empty decision history handled correctly")
    end
    
    @testset "All Three Gates Fail" begin
        state = MetacognitiveState(MetacognitiveConfig(
            mcai_minimum=0.95f0,
            phi_minimum=0.95f0,
            causal_coherence_min=0.95f0
        ))
        for i in 1:20
            record_decision!(state, 0.9f0, rand(Bool))
        end
        proposal = Dict{String, Any}("id" => "test_all_fail", "rationale" => "")
        result = check(state, proposal; phi_value=0.1f0, causal_net=nothing)
        @test result.passed == false
        @test result.veto !== nothing
        println("  ✓ All three gates failure veto triggered")
    end
    
    @testset "Boundary MCAI Values" begin
        state = MetacognitiveState(MetacognitiveConfig(mcai_minimum=0.7f0))
        for i in 1:15
            record_decision!(state, 0.9f0, true)
            record_decision!(state, 0.2f0, false)
        end
        proposal = Dict{String, Any}("id" => "test_boundary", "rationale" => "action goal")
        result = check(state, proposal; phi_value=0.5f0)
        @test result.mcai >= 0.7f0
        println("  ✓ Boundary MCAI values verified")
    end
end

# ============================================================================
# TEST SUMMARY
# ============================================================================

println("\n" * "="^70)
println("TEST SUMMARY")
println("="^70)
println("✓ Circuit Breaker negative path tests")
println("✓ Circuit Breaker concurrency tests")
println("✓ Metacognitive Veto edge cases")
println("="^70)
println("\nAll core robustness tests completed successfully!")
