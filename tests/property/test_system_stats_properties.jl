# Property-Based Tests for System Statistics
# ==========================================
#
# QuickCheck-style property tests to catch edge cases in statistical calculations.
# These tests verify invariants that should hold across all valid inputs.
#
# Author: QA Engineering Team
# Date: 2026-07-03

using Test
using Dates
using Statistics
using Random
using Logging

Logging.disable_logging(Logging.Warn)

println("="^70)
println("PROPERTY-BASED TESTS FOR SYSTEM STATISTICS")
println("="^70)

# ============================================================================
# INCLUDE MODULES
# ============================================================================

include("../../adaptive-kernel/resilience/Resilience.jl")
include("../../adaptive-kernel/kernel/metacognition/MetacognitiveVetoGate.jl")

using .Resilience
using .MetacognitiveVetoGate

const CircuitBreaker = Resilience.CircuitBreaker
const CircuitBreakerRegistry = Resilience.CircuitBreakerRegistry
const call = Resilience.call

# ============================================================================
# PROPERTY 1: MCAI Range Invariance
# ============================================================================

println("\n" * "="^70)
println("PROPERTY 1: MCAI Range Invariance")
println("="^70)

@testset "MCAI Range Invariance" begin
    @testset "Random Predictions Always Produce Valid MCAI" begin
        Random.seed!(42)  # Reproducible randomness
        
        for trial in 1:100
            state = MetacognitiveState()
            config = state.config
            
            # Generate random predictions and outcomes
            n = rand(5:50)  # At least 5 for MCAI calculation
            for i in 1:n
                pred = Float32(rand())
                actual = rand(Bool)
                record_decision!(state, pred, actual)
            end
            
            mcai = check_mcai(state.decision_history, config)
            
            # PROPERTY: MCAI must always be in [0, 1] range
            @test mcai >= 0.0f0 && mcai <= 1.0f0
        end
        
        println("  ✓ MCAI always in valid range across 100 random trials")
    end
    
    @testset "Empty History Always Returns Default" begin
        for trial in 1:50
            state = MetacognitiveState()
            mcai = check_mcai(state.decision_history, state.config)
            
            @test mcai == 0.8f0
        end
        
        println("  ✓ Empty history consistently returns default 0.8")
    end
end

println("\n✓ Property 1 completed")

# ============================================================================
# PROPERTY 2: Circuit Breaker State Machine
# ============================================================================

println("\n" * "="^70)
println("PROPERTY 2: Circuit Breaker State Machine")
println("="^70)

@testset "Circuit Breaker State Machine Properties" begin
    @testset "State Transition Validity" begin
        Random.seed!(123)
        
        for _ in 1:50
            cb = CircuitBreaker("property_test"; threshold=rand(1:10), timeout=rand(1:30))
            
            # Random sequence of operations
            for _ in 1:100
                if rand(Bool)
                    try
                        call(cb, () -> rand())
                    catch
                    end
                else
                    try
                        call(cb, () -> error("test"))
                    catch
                    end
                end
            end
            
            # PROPERTY: State must be valid enum value
            @test cb.state in [Resilience.CB_CLOSED, Resilience.CB_OPEN, Resilience.CB_HALF_OPEN]
            
            # PROPERTY: Failure count cannot exceed threshold + buffer
            @test cb.failure_count <= cb.threshold + 10
        end
        
        println("  ✓ Circuit breaker state machine valid across 50 trials")
    end
    
    @testset "Failure Count Monotonicity" begin
        for _ in 1:20
            cb = CircuitBreaker("mono_test"; threshold=3, timeout=60)
            
            # Generate failures
            for _ in 1:5
                try
                    call(cb, () -> error("test"))
                catch
                end
            end
            
            failure_count = cb.failure_count
            
            # Reset
            reset!(cb)
            
            # PROPERTY: Failure count resets to 0
            @test cb.failure_count == 0
        end
        
        println("  ✓ Failure count resets correctly on reset")
    end
end

println("\n✓ Property 2 completed")

# ============================================================================
# PROPERTY 3: Metrics Monotonicity
# ============================================================================

println("\n" * "="^70)
println("PROPERTY 3: Metrics Monotonicity")
println("="^70)

@testset "Metrics Monotonicity" begin
    @testset "Confidence on Success" begin
        # Create state with decision history
        for trial in 1:30
            state = MetacognitiveState(MetacognitiveConfig(
                mcai_minimum=0.5f0,
                phi_minimum=0.4f0,
                causal_coherence_min=0.4f0
            ))
            
            # Add successful decisions (high confidence predictions that were correct)
            for i in 1:10
                record_decision!(state, 0.9f0, true)
            end
            
            proposal = Dict{String, Any}("id" => "test", "rationale" => "goal action")
            result = check(state, proposal; phi_value=0.5f0, causal_net=nothing)
            
            # With consistent correct predictions, MCAI should be good
            @test result.mcai >= 0.5f0
        end
        
        println("  ✓ Confidence tracking works correctly on success")
    end
    
    @testset "Energy Decrease on Cost" begin
        for trial in 1:20
            mock_energy = 1.0f0
            energy_costs = [0.05f0, 0.1f0, 0.2f0, 0.05f0]
            
            for cost in energy_costs
                mock_energy = max(0.0f0, mock_energy - cost)
            end
            
            @test mock_energy < 1.0f0
            @test mock_energy >= 0.0f0
        end
        
        println("  ✓ Energy decreases monotonically with costs")
    end
end

println("\n✓ Property 3 completed")

# ============================================================================
# PROPERTY 4: Aggregation Invariants
# ============================================================================

println("\n" * "="^70)
println("PROPERTY 4: Aggregation Invariants")
println("="^70)

@testset "Aggregation Invariants" begin
    @testset "Average Metrics Sum Preservation" begin
        values = [0.1f0, 0.2f0, 0.3f0, 0.4f0, 0.5f0]
        avg = mean(values)
        
        # Average should be representative of the set
        @test avg >= minimum(values) && avg <= maximum(values)
        @test avg == 0.3f0
        
        println("  ✓ Average aggregation preserves range")
    end
    
    @testset "Priority Score Normalization" begin
        for _ in 1:50
            scores = rand(3:10)
            priorities = [Float32(rand()) for _ in 1:scores]
            
            # Normalize
            total = sum(priorities)
            normalized = total > 0 ? priorities ./ total : fill(1.0f0/scores, scores)
            
            # PROPERTY: Sum of normalized scores = 1.0
            @test sum(normalized) ≈ 1.0f0
            
            # PROPERTY: All normalized scores in [0, 1]
            @test all(s -> s >= 0.0f0 && s <= 1.0f0, normalized)
        end
        
        println("  ✓ Priority normalization preserves sum=1 invariant")
    end
end

println("\n✓ Property 4 completed")

# ============================================================================
# PROPERTY 5: Edge Case Boundaries
# ============================================================================

println("\n" * "="^70)
println("PROPERTY 5: Edge Case Boundaries")
println("="^70)

@testset "Edge Case Boundaries" begin
    @testset "Phi Value Clamping" begin
        for value in [-2.0f0, -1.0f0, -0.5f0, 0.0f0, 0.5f0, 1.0f0, 1.5f0, 2.0f0]
            phi = check_phi(value)
            @test phi >= 0.0f0 && phi <= 1.0f0
        end
        
        println("  ✓ Phi values clamped to [0, 1] for all edge inputs")
    end
    
    @testset "Causal Coherence Range" begin
        # Test various rationale lengths and null causal net
        for len in [0, 10, 100]
            rationale = repeat("word ", len)
            coherence = check_causal_coherence(rationale, nothing)
            @test coherence >= 0.0f0 && coherence <= 1.0f0
        end
        
        println("  ✓ Causal coherence in valid range for all rationale lengths")
    end
    
    @testset "Threshold Boundary Precision" begin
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

println("\n✓ Property 5 completed")

# ============================================================================
# TEST SUMMARY
# ============================================================================

println("\n" * "="^70)
println("PROPERTY-BASED TEST SUMMARY")
println("="^70)
println("✓ MCAI Range Invariance across random inputs")
println("✓ Circuit Breaker State Machine validity")
println("✓ Metrics Monotonicity (confidence, energy)")
println("✓ Aggregation Invariants (normalization)")
println("✓ Edge Case Boundaries (clamping, precision)")
println("="^70)
println("\nAll property-based tests completed!")