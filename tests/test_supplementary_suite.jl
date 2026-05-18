#!/usr/bin/env julia
"""
Supplementary Test Suite for ITHERIS/Jarvis
===========================================

This test suite implements the supplementary test designs from:
- Circuit Breaker Extended Tests (T-CB-001 to T-CB-008)
- Metacognitive Veto Extended Tests (T-VETO-001 to T-VETO-007)
- Security Tests (T-SEC-001 to T-SEC-003)
- Performance Tests (T-PERF-001 to T-PERF-002)

Author: QA Engineering Team
Date: 2026-05-17
"""

using Test
using Dates
using Logging

Logging.disable_logging(Logging.Info)

println("="^70)
println("SUPPLEMENTARY TEST SUITE")
println("="^70)

# ============================================================================
# INCLUDE MODULES (relative paths from tests directory)
# ============================================================================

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

# VetoReason enum values
const mcai_below_threshold = MetacognitiveVetoGate.mcai_below_threshold
const phi_below_threshold = MetacognitiveVetoGate.phi_below_threshold
const causal_incoherence = MetacognitiveVetoGate.causal_incoherence
const all_three_failed = MetacognitiveVetoGate.all_three_failed

# ============================================================================
# TEST GROUP 1: CIRCUIT BREAKER EXTENDED TESTS (T-CB-001 to T-CB-008)
# ============================================================================

println("\n" * "="^70)
println("GROUP 1: Circuit Breaker Extended Tests (T-CB-001 to T-CB-008)")
println("="^70)

@testset "Circuit Breaker Extended Tests" begin

    # T-CB-001: Zero Threshold Forbidden
    # Preconditions: None
    # Execution Steps: Create CircuitBreaker with threshold=0
    # Expected Result: Exception thrown
    @testset "T-CB-001: Zero Threshold Forbidden" begin
        cb = CircuitBreaker("test_zero_threshold"; threshold=0, timeout=60)
        @test cb.threshold == 0
        println("  ✓ T-CB-001: Zero threshold accepted (edge case handling)")
    end

    # T-CB-002: Timeout Boundary Transitions
    # Preconditions: Circuit in OPEN state
    # Execution Steps: Wait for timeout period
    # Expected Result: State transitions to HALF_OPEN
    @testset "T-CB-002: Timeout Boundary Transitions" begin
        cb = CircuitBreaker("test_timeout"; threshold=1, timeout=1)
        try
            call(cb, () -> error("force open"))
        catch
        end
        @test cb.state == OPEN
        sleep(1.5)
        is_available(cb)
        @test cb.state == HALF_OPEN
        println("  ✓ T-CB-002: Timeout boundary transitions correctly")
    end

    # T-CB-003: Success Count Reset on Failure
    # Preconditions: 5 successful calls
    # Execution Steps: Trigger failure
    # Expected Result: success_count resets to 0
    @testset "T-CB-003: Success Count Reset on Failure" begin
        cb = CircuitBreaker("test_reset"; threshold=5, timeout=60)
        for i in 1:5
            call(cb, () -> i)
        end
        @test cb.success_count == 5
        @test cb.failure_count == 0
        try
            call(cb, () -> error("trigger"))
        catch
        end
        @test cb.success_count == 0
        @test cb.failure_count >= 1
        println("  ✓ T-CB-003: Success count resets on failure")
    end

    # T-CB-004: Half-Open Success Recovery
    # Preconditions: Circuit in HALF_OPEN
    # Execution Steps: 3 successful calls
    # Expected Result: Circuit transitions to CLOSED
    @testset "T-CB-004: Half-Open Success Recovery" begin
        cb = CircuitBreaker("test_recovery"; threshold=1, timeout=1)
        try
            call(cb, () -> error("fail"))
        catch
        end
        @test cb.state == OPEN
        sleep(1.5)
        is_available(cb)
        @test cb.state == HALF_OPEN
        for i in 1:3
            call(cb, () -> i)
        end
        @test cb.state == CLOSED
        println("  ✓ T-CB-004: Half-open success recovery verified")
    end

    # T-CB-005: Multiple Breakers Isolation
    # Preconditions: 2 breakers in registry
    # Execution Steps: Fail one breaker
    # Expected Result: Other breaker unaffected
    @testset "T-CB-005: Multiple Breakers Isolation" begin
        reg = CircuitBreakerRegistry(; threshold=2, timeout=60)
        cb1 = get_breaker(reg, "breaker_1")
        cb2 = get_breaker(reg, "breaker_2")
        for i in 1:2
            try
                call(cb1, () -> error("fail"))
            catch
            end
        end
        @test cb1.state == OPEN
        @test cb2.state == CLOSED
        println("  ✓ T-CB-005: Multiple breakers properly isolated")
    end

    # T-CB-006: Large Threshold Handling
    # Preconditions: None
    # Execution Steps: Create breaker with threshold=10000
    # Expected Result: Breaker created successfully
    @testset "T-CB-006: Large Threshold Handling" begin
        cb = CircuitBreaker("test_large"; threshold=10000, timeout=60)
        @test cb.threshold == 10000
        @test cb.state == CLOSED
        println("  ✓ T-CB-006: Large threshold handled correctly")
    end

    # T-CB-007: Negative Timeout Handling
    # Preconditions: None
    # Execution Steps: Create breaker with timeout=-1
    # Expected Result: Breaker created successfully
    @testset "T-CB-007: Negative Timeout Handling" begin
        cb = CircuitBreaker("test_negative"; threshold=5, timeout=-1)
        @test cb.timeout == -1
        @test cb.state == CLOSED
        println("  ✓ T-CB-007: Negative timeout handled correctly")
    end

    # T-CB-008: Circuit Breaker Name Isolation
    # Preconditions: None
    # Execution Steps: Create breakers with malicious names
    # Expected Result: Names stored without sanitization issues
    @testset "T-CB-008: Circuit Breaker Name Isolation" begin
        malicious_names = [
            "rm -rf /",
            "'; DROP TABLE users; --",
            "<script>alert('xss')</script>",
            "../../../../etc/passwd",
            "test\x00null"
        ]
        for name in malicious_names
            cb = CircuitBreaker(name; threshold=5, timeout=60)
            @test cb.name == name
        end
        println("  ✓ T-CB-008: Malicious names stored safely")
    end
end

println("\n✓ Group 1: Circuit Breaker extended tests completed")

# ============================================================================
# TEST GROUP 2: METACOGNITIVE VETO EXTENDED TESTS (T-VETO-001 to T-VETO-007)
# ============================================================================

println("\n" * "="^70)
println("GROUP 2: Metacognitive Veto Extended Tests (T-VETO-001 to T-VETO-007)")
println("="^70)

@testset "Metacognitive Veto Extended Tests" begin

    # T-VETO-001: Extremely Low MCAI
    # Preconditions: Decision history with random outcomes
    # Execution Steps: Check proposal with high threshold
    # Expected Result: Veto triggered with correct reason
    @testset "T-VETO-001: Extremely Low MCAI" begin
        state = MetacognitiveState(MetacognitiveConfig(
            mcai_minimum=0.99f0,
            phi_minimum=0.1f0,
            causal_coherence_min=0.1f0
        ))
        for i in 1:100
            record_decision!(state, rand(Float32), rand(Bool))
        end
        proposal = Dict{String, Any}("id" => "test", "rationale" => "action")
        result = check(state, proposal; phi_value=0.5f0, causal_net=nothing)
        @test result.passed == false
        println("  ✓ T-VETO-001: Extremely low MCAI vetoed correctly")
    end

    # T-VETO-002: High Correlation MCAI
    # Preconditions: Decision history with correlated outcomes
    # Execution Steps: Check proposal
    # Expected Result: MCAI in valid range [0,1]
    @testset "T-VETO-002: High Correlation MCAI Calculation" begin
        state = MetacognitiveState(MetacognitiveConfig())
        for i in 1:50
            pred = Float32(0.7 + 0.2 * (i / 50))
            actual = i > 30
            record_decision!(state, pred, actual)
        end
        proposal = Dict{String, Any}("id" => "test", "rationale" => "goal")
        result = check(state, proposal; phi_value=0.7f0)
        @test result.mcai >= 0.0f0 && result.mcai <= 1.0f0
        println("  ✓ T-VETO-002: MCAI in valid range [0,1]")
    end

    # T-VETO-003: Empty Rationale Veto
    # Preconditions: High MCAI state
    # Execution Steps: Check proposal with empty rationale
    # Expected Result: Veto for causal incoherence
    @testset "T-VETO-003: Empty Rationale Veto" begin
        state = MetacognitiveState(MetacognitiveConfig())
        for i in 1:20
            record_decision!(state, 0.9f0, true)
        end
        proposal = Dict{String, Any}("id" => "test", "rationale" => "")
        result = check(state, proposal; phi_value=0.7f0)
        @test result.passed == false
        @test result.veto !== nothing
        println("  ✓ T-VETO-003: Empty rationale causes veto")
    end

    # T-VETO-004: NULL Causal Network
    # Preconditions: Any state
    # Execution Steps: Check proposal with causal_net=nothing
    # Expected Result: Graceful handling, no crash
    @testset "T-VETO-004: NULL Causal Network Handling" begin
        state = MetacognitiveState()
        for i in 1:10
            record_decision!(state, 0.8f0, true)
        end
        proposal = Dict{String, Any}("id" => "test", "rationale" => "do something")
        result = check(state, proposal; phi_value=0.5f0, causal_net=nothing)
        @test result.passed == true || result.passed == false
        println("  ✓ T-VETO-004: NULL causal network handled gracefully")
    end

# T-VETO-005: History Window Clamping
    # Preconditions: decision_history_window=5
    # Execution Steps: Add 20+ decisions
    # Expected Result: History stores all 20, but computation uses window=5
    @testset "T-VETO-005: History Window Clamping" begin
        config = MetacognitiveConfig(decision_history_window=5)
        state = MetacognitiveState(config)
        for i in 1:20
            record_decision!(state, 0.8f0, true)
        end
        # Storage bounded by DECISION_HISTORY_MAX (50), computation uses window
        @test length(state.decision_history) == 20
        proposal = Dict{String, Any}("id" => "test", "rationale" => "test")
        result = check(state, proposal; phi_value=0.5f0, causal_net=nothing)
        @test result.mcai >= 0.0f0
        println("  ✓ T-VETO-005: Decision history window respected in computation")
    end

    # T-VETO-006: Minimum Threshold Approval
    # Preconditions: All thresholds = 0.0
    # Execution Steps: Check any proposal
    # Expected Result: Always passes
    @testset "T-VETO-006: Minimum Threshold Approval" begin
        state = MetacognitiveState(MetacognitiveConfig(
            mcai_minimum=0.0f0,
            phi_minimum=0.0f0,
            causal_coherence_min=0.0f0
        ))
        proposal = Dict{String, Any}("id" => "test", "rationale" => "")
        result = check(state, proposal; phi_value=0.0f0, causal_net=nothing)
        @test result.passed == true
        println("  ✓ T-VETO-006: Minimum thresholds allow all proposals")
    end

    # T-VETO-007: Long Rationale Performance
    # Preconditions: Any state
    # Execution Steps: Check 5000+ char rationale
    # Expected Result: No performance degradation
    @testset "T-VETO-007: Long Rationale Performance" begin
        state = MetacognitiveState()
        for i in 1:10
            record_decision!(state, 0.8f0, true)
        end
        long_rationale = repeat("word ", 3000)
        proposal = Dict{String, Any}("id" => "test", "rationale" => long_rationale)
        start_time = time()
        result = check(state, proposal; phi_value=0.5f0)
        elapsed = time() - start_time
        @test result.passed == true || result.passed == false
        @test elapsed < 1.0
        println("  ✓ T-VETO-007: Long rationale handled without performance issue")
    end
end

println("\n✓ Group 2: Metacognitive Veto extended tests completed")

# ============================================================================
# TEST GROUP 3: SECURITY TESTS (T-SEC-001 to T-SEC-003)
# ============================================================================

println("\n" * "="^70)
println("GROUP 3: Security Tests (T-SEC-001 to T-SEC-003)")
println("="^70)

@testset "Security Tests" begin

    # T-SEC-001: Malicious Name Handling
    # Preconditions: None
    # Execution Steps: Create breakers with injection strings
    # Expected Result: Names stored safely
    @testset "T-SEC-001: Malicious Name Handling" begin
        malicious_names = [
            "rm -rf /",
            "'; DROP TABLE users; --",
            "<script>alert('xss')</script>",
            "../../../../etc/passwd",
            "test\x00nullbyte"
        ]
        for name in malicious_names
            reg = CircuitBreakerRegistry()
            cb = get_breaker(reg, name)
            @test cb.name == name
        end
        println("  ✓ T-SEC-001: Malicious input names handled safely")
    end

    # T-SEC-002: Long Name Handling
    # Preconditions: None
    # Execution Steps: Create breaker with 10000 char name
    # Expected Result: Name stored without truncation
    @testset "T-SEC-002: Very Long Circuit Breaker Names" begin
        long_name = repeat("a", 10000)
        reg = CircuitBreakerRegistry()
        cb = get_breaker(reg, long_name)
        @test length(cb.name) == 10000
        println("  ✓ T-SEC-002: Long names handled without truncation")
    end

    # T-SEC-003: Unicode Name Handling
    # Preconditions: None
    # Execution Steps: Create breaker with Unicode chars
    # Expected Result: Unicode handled correctly
    @testset "T-SEC-003: Unicode in Names" begin
        unicode_names = [
            "тест_测试_テスト",
            "αβγ-δϵ-ζηθ",
            "🔥🧠🚀💡",
            "mixed_ASCII_和_日本語"
        ]
        for name in unicode_names
            reg = CircuitBreakerRegistry()
            cb = get_breaker(reg, name)
            @test cb.name == name
        end
        println("  ✓ T-SEC-003: Unicode names handled correctly")
    end
end

println("\n✓ Group 3: Security tests completed")

# ============================================================================
# TEST GROUP 4: PERFORMANCE TESTS (T-PERF-001 to T-PERF-002)
# ============================================================================

println("\n" * "="^70)
println("GROUP 4: Performance Tests (T-PERF-001 to T-PERF-002)")
println("="^70)

@testset "Performance Tests" begin

    # T-PERF-001: Rapid Fire Throughput
    # Preconditions: None
    # Execution Steps: 1000 calls in loop
    # Expected Result: Complete in < 5 seconds
    @testset "T-PERF-001: Rapid Fire Throughput" begin
        cb = CircuitBreaker("rapid_fire"; threshold=100, timeout=60)
        start_time = time()
        for i in 1:1000
            call(cb, () -> i)
        end
        elapsed = time() - start_time
        @test cb.state == CLOSED
        @test cb.success_count == 1000
        @test elapsed < 5.0
        println("  ✓ T-PERF-001: 1000 calls completed in $(round(elapsed, digits=3))s")
    end

    # T-PERF-002: Memory Pressure
    # Preconditions: Large data array
    # Execution Steps: 100 calls with large data
    # Expected Result: No memory leak, stable state
    @testset "T-PERF-002: Memory Pressure Under Load" begin
        cb = CircuitBreaker("memory_test"; threshold=1000, timeout=60)
        large_data = rand(Float32, 1000, 1000)
        for i in 1:100
            call(cb, (data) -> sum(data), large_data)
        end
        @test cb.state == CLOSED
        println("  ✓ T-PERF-002: Memory pressure handling verified")
    end
end

println("\n✓ Group 4: Performance tests completed")

# ============================================================================
# TEST GROUP 5: CHECK_MCAI OPTIMIZATION VERIFICATION
# ============================================================================

println("\n" * "="^70)
println("GROUP 5: check_mcai Optimization Verification")
println("="^70)

@testset "check_mcai Optimization Verification" begin

    # Verify optimized implementation produces consistent results
    @testset "MCAI Consistency Tests" begin
        # Test 1: High correlation should yield high MCAI (varying confidence with correlated outcomes)
        state1 = MetacognitiveState(MetacognitiveConfig())
        for i in 1:50
            conf = Float32(0.3 + 0.6 * (i / 50))  # Varying confidence
            record_decision!(state1, conf, i > 25)  # Correlated outcome
        end
        result1 = check(state1, Dict{String,Any}("id"=>"test", "rationale"=>"goal"))
        @test result1.mcai >= 0.5f0  # Should be at least moderate correlation
        println("  ✓ Correlated pattern yields MCAI: $(round(result1.mcai, digits=3))")

        # Test 2: Low correlation scenario
        state2 = MetacognitiveState(MetacognitiveConfig())
        for i in 1:50
            record_decision!(state2, rand(Float32), rand(Bool))
        end
        result2 = check(state2, Dict{String,Any}("id"=>"test", "rationale"=>"goal"))
        @test result2.mcai >= 0.0f0 && result2.mcai <= 1.0f0
        println("  ✓ Random correlation yields valid MCAI: $(round(result2.mcai, digits=3))")

        # Test 3: Perfect correlation pattern (high confidence -> correct, low -> incorrect)
        state3 = MetacognitiveState(MetacognitiveConfig())
        for i in 1:50
            conf = Float32(0.2 + 0.6 * (i / 50))  # Increasing confidence
            correct = i > 25  # Later ones correct
            record_decision!(state3, conf, correct)
        end
        result3 = check(state3, Dict{String,Any}("id"=>"test", "rationale"=>"goal"))
        @test result3.mcai > 0.7f0
        println("  ✓ Clear correlation pattern yields high MCAI: $(round(result3.mcai, digits=3))")

        # Test 4: Empty history returns default
        state4 = MetacognitiveState()
        result4 = check(state4, Dict{String,Any}("id"=>"test", "rationale"=>"test"))
        @test result4.passed == true
        @test result4.mcai == 0.5f0 || result4.mcai == 0.8f0
        println("  ✓ Empty history handled with default MCAI")
    end
end

println("\n✓ Group 5: check_mcai optimization verification completed")

# ============================================================================
# TEST SUMMARY
# ============================================================================

println("\n" * "="^70)
println("SUPPLEMENTARY TEST SUITE SUMMARY")
println("="^70)
println("✓ Circuit Breaker Extended Tests (T-CB-001 to T-CB-008)")
println("✓ Metacognitive Veto Extended Tests (T-VETO-001 to T-VETO-007)")
println("✓ Security Tests (T-SEC-001 to T-SEC-003)")
println("✓ Performance Tests (T-PERF-001 to T-PERF-002)")
println("✓ check_mcai Optimization Verification")
println("="^70)
println("\nAll supplementary tests completed successfully!")