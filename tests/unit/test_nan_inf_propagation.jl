# NaN/Inf Propagation Tests for Brain Core
# =========================================
#
# Tests for handling NaN and Inf values in perceptions, rewards, and other
# numerical data that could corrupt brain state. Addresses gap identified in
# TEST_COVERAGE_REVIEW.md.
#
# Author: QA Engineering Team
# Date: 2026-07-03

using Test
using Dates
using Statistics
using Logging
using Random

Logging.disable_logging(Logging.Warn)

println("="^70)
println("NAN/INF PROPAGATION TEST SUITE")
println("="^70)

# ============================================================================
# INCLUDE MODULES - Only MetacognitiveVetoGate (standalone)
# ============================================================================

include("../../adaptive-kernel/kernel/metacognition/MetacognitiveVetoGate.jl")

using .MetacognitiveVetoGate

# ============================================================================
# TEST GROUP 1: Perception Encoding NaN/Inf Handling
# ============================================================================

println("\n" * "="^70)
println("GROUP 1: MCAI NaN/Inf Propagation Tests")
println("="^70)

@testset "MCAI NaN/Inf Propagation" begin
    @testset "T-NAN-001: NaN in Predicted Confidence" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        # Add mixed valid and NaN predictions
        push!(history, DecisionRecord(0.9f0, true, 0))
        push!(history, DecisionRecord(NaN32, false, 0))  # NaN prediction
        push!(history, DecisionRecord(0.8f0, true, 0))
        push!(history, DecisionRecord(0.7f0, true, 0))
        push!(history, DecisionRecord(0.6f0, true, 0))
        
        mcai = check_mcai(history, config)
        
        # MCAI should produce a valid result despite NaN
        @test isfinite(mcai) || mcai in [0.5f0, 0.8f0]
        println("  ✓ NaN in predicted_confidence handled: mcai=$mcai")
    end
    
    @testset "T-NAN-002: Inf in Predicted Confidence" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        # Add mixed valid and Inf predictions
        push!(history, DecisionRecord(0.9f0, true, 0))
        push!(history, DecisionRecord(Inf32, false, 0))  # Inf prediction
        push!(history, DecisionRecord(0.8f0, true, 0))
        push!(history, DecisionRecord(0.7f0, true, 0))
        push!(history, DecisionRecord(0.6f0, true, 0))
        
        mcai = check_mcai(history, config)
        
        # Should handle gracefully without crashing
        @test isfinite(mcai) || mcai in [0.5f0, 0.8f0]
        println("  ✓ Inf in predicted_confidence handled: mcai=$mcai")
    end
    
    @testset "T-NAN-003: All NaN Predictions Edge Case" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        # All NaN predictions - should return default or handle gracefully
        for i in 1:10
            push!(history, DecisionRecord(NaN32, true, 0))
        end
        
        mcai = check_mcai(history, config)
        
        # With all NaN, should gracefully fall back to a safe value
        @test mcai >= 0.0f0 && mcai <= 1.0f0
        println("  ✓ All NaN predictions handled: mcai=$mcai")
    end
    
    @testset "T-NAN-004: Correlation Clamping Boundaries" begin
        config = MetacognitiveConfig()
        
        # Test correlation clamping to [-1, 1]
        history = CircularBuffer{DecisionRecord}(64)
        for i in 1:20
            # Perfect positive correlation
            push!(history, DecisionRecord(Float32(i/20), i > 10, 0))
        end
        mcai = check_mcai(history, config)
        @test mcai <= 1.0f0  # Clamped max
        
        # Perfect negative correlation
        history2 = CircularBuffer{DecisionRecord}(64)
        for i in 1:20
            push!(history2, DecisionRecord(Float32(i/20), i <= 10, 0))  # inverted outcome
        end
        mcai2 = check_mcai(history2, config)
        @test mcai2 >= 0.0f0  # Clamped min (correlation -1 -> MCAI 0.0)
        
        println("  ✓ Correlation clamping verified: pos=$mcai, neg=$mcai2")
    end
    
    @testset "T-NAN-005: Empty History Default Value Consistency" begin
        config = MetacognitiveConfig()
        empty_history = CircularBuffer{DecisionRecord}(64)
        
        # Multiple calls to verify consistent default
        mcai_vals = [check_mcai(empty_history, config) for _ in 1:5]
        
        # All should return the same default
        @test all(v -> v == mcai_vals[1], mcai_vals)
        @test mcai_vals[1] == 0.8f0  # Documented default
        
        println("  ✓ Empty history returns consistent default: $(mcai_vals[1])")
    end
end

println("\n✓ Group 1: MCAI NaN/Inf tests completed")

# ============================================================================
# TEST GROUP 2: Numerical Stability Edge Cases
# ============================================================================

println("\n" * "="^70)
println("GROUP 2: Numerical Stability Edge Cases")
println("="^70)

@testset "Numerical Stability Edge Cases" begin
    @testset "T-NAN-006: Very Small Values (Subnormal Floats)" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        # Subnormal value
        tiny = Float32(1e-40)
        
        for i in 1:10
            push!(history, DecisionRecord(tiny, true, 0))
        end
        
        mcai = check_mcai(history, config)
        
        # Should handle subnormals gracefully
        @test isfinite(mcai) || mcai in [0.5f0, 0.8f0]
        
        println("  ✓ Subnormal values handled: tiny=$(tiny)")
    end
    
    @testset "T-NAN-007: Zero Variance Protection" begin
        # Test MCAI calculation when denominator would be zero
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        # All predictions and outcomes identical - zero variance
        for i in 1:10
            push!(history, DecisionRecord(0.5f0, true, 0))
            push!(history, DecisionRecord(0.5f0, true, 0))
        end
        
        mcai = check_mcai(history, config)
        
        # Should not crash or return NaN/Inf
        @test !isnan(mcai) && !isinf(mcai)
        @test mcai >= 0.0f0 && mcai <= 1.0f0
        
        println("  ✓ Zero variance protected: mcai=$mcai")
    end
    
    @testset "T-NAN-008: Correlation Extremes" begin
        config = MetacognitiveConfig()
        
        # Perfect positive correlation
        history_pos = CircularBuffer{DecisionRecord}(64)
        for i in 1:20
            pred = Float32(i/20)
            act = pred > 0.5  # Perfectly correlated
            push!(history_pos, DecisionRecord(pred, act, 0))
        end
        mcai = check_mcai(history_pos, config)
        @test mcai <= 1.0f0  # Clamped max
        
        # Perfect negative correlation
        history_neg = CircularBuffer{DecisionRecord}(64)
        for i in 1:20
            pred = Float32(i/20)
            act = pred < 0.5  # Inversely correlated
            push!(history_neg, DecisionRecord(pred, act, 0))
        end
        mcai2 = check_mcai(history_neg, config)
        @test mcai2 >= 0.0f0  # Clamped min (correlation -1 -> MCAI 0.0)
        
        println("  ✓ Correlation extremes: pos=$mcai, neg=$mcai2")
    end
end

println("\n✓ Group 2: Numerical stability tests completed")

# ============================================================================
# TEST GROUP 3: Phi Value Clamping
# ============================================================================

println("\n" * "="^70)
println("GROUP 3: Phi Value Clamping Tests")
println("="^70)

@testset "Phi Value Clamping" begin
    @testset "T-NAN-009: Phi Boundary Clamping" begin
        for value in [-2.0f0, -1.0f0, -0.5f0, 0.0f0, 0.5f0, 1.0f0, 1.5f0, 2.0f0]
            phi = check_phi(value)
            @test phi >= 0.0f0 && phi <= 1.0f0
        end
        
        println("  ✓ Phi values clamped to [0, 1] for all edge inputs")
    end
    
    @testset "T-NAN-010: Causal Coherence Range" begin
        # Test various rationale lengths and null causal net
        for len in [0, 10, 100, 1000]
            rationale = repeat("word ", len)
            coherence = check_causal_coherence(rationale, nothing)
            @test coherence >= 0.0f0 && coherence <= 1.0f0
        end
        
        println("  ✓ Causal coherence in valid range for all rationale lengths")
    end
    
    @testset "T-NAN-011: Threshold Boundary Precision" begin
        # Test floating point boundary handling
        state = MetacognitiveState(MetacognitiveConfig(
            mcai_minimum=0.7f0,
            phi_minimum=0.45f0,
            causal_coherence_min=0.55f0
        ))
        
        # Add decisions that yield exactly threshold MCAI
        for i in 1:20
            push!(state.decision_history, DecisionRecord(Float32(0.5 + i * 0.025), i > 10, 0))
        end
        
        proposal = Dict{String, Any}("id" => "test", "rationale" => "action goal")
        result = check(state, proposal; phi_value=0.5f0)
        
        # MCAI should be deterministically computable
        @test isfinite(result.mcai)
        
        println("  ✓ Threshold boundary precision maintained")
    end
end

println("\n✓ Group 3: Phi clamping tests completed")

# ============================================================================
# TEST SUMMARY
# ============================================================================

println("\n" * "="^70)
println("NAN/INF PROPAGATION TEST SUMMARY")
println("="^70)
println("✓ Perception NaN/Inf Handling (T-NAN-001 to T-NAN-005)")
println("✓ Numerical Stability Edge Cases (T-NAN-006 to T-NAN-008)")
println("✓ Phi Value Clamping (T-NAN-009 to T-NAN-011)")
println("="^70)
println("\nAll NaN/Inf propagation tests completed!")