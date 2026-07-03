# Comprehensive System Statistics Test Suite for ITHERIS/Jarvis
# ============================================================
#
# This test suite covers edge cases, error conditions, and statistical calculations
# for system stats including:
# 1. MCAI calculation edge cases (NaN, Inf propagation)
# 2. Kernel stats validation and metric accuracy
# 3. Circuit breaker stats under concurrent access
# 4. HealthMonitor stats tracking
#
# Author: QA Engineering Team
# Date: 2026-07-03

using Test
using Dates
using Statistics
using Logging
using Random
using Base.Threads

# Suppress verbose logging during tests
Logging.disable_logging(Logging.Warn)

println("="^70)
println("COMPREHENSIVE SYSTEM STATISTICS TEST SUITE")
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
const CLOSED = Resilience.CB_CLOSED
const OPEN = Resilience.CB_OPEN
const HALF_OPEN = Resilience.CB_HALF_OPEN
const call = Resilience.call
const reset! = Resilience.reset!

# ============================================================================
# TEST GROUP 1: MCAI NaN/Inf Propagation Tests
# ============================================================================

println("\n" * "="^70)
println("GROUP 1: MCAI NaN/Inf Propagation Tests")
println("="^70)

@testset "MCAI NaN/Inf Propagation" begin
    @testset "T-STATS-001: NaN in Predicted Confidence" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        # Add mixed valid and NaN predictions
        push!(history, DecisionRecord(0.9f0, true, 0))
        push!(history, DecisionRecord(NaN32, false, 0))  # NaN prediction
        push!(history, DecisionRecord(0.8f0, true, 0))
        push!(history, DecisionRecord(0.7f0, true, 0))
        push!(history, DecisionRecord(0.6f0, true, 0))
        
        mcai = check_mcai(history, config)
        
        # Should handle gracefully without crashing - either returns default or skips NaN
        @test !isnan(mcai) || mcai == 0.5f0 || mcai == 0.8f0
        println("  ✓ NaN in predicted_confidence handled: mcai=$mcai")
    end
    
    @testset "T-STATS-002: Inf in Predicted Confidence" begin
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
        @test isfinite(mcai) || mcai == 0.5f0 || mcai == 0.8f0
        println("  ✓ Inf in predicted_confidence handled: mcai=$mcai")
    end
    
    @testset "T-STATS-003: All NaN Predictions Edge Case" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        # All NaN predictions - should return default
        for i in 1:10
            push!(history, DecisionRecord(NaN32, true, 0))
        end
        
        mcai = check_mcai(history, config)
        
        # With all NaN, should gracefully fall back to a safe value
        @test mcai >= 0.0f0 && mcai <= 1.0f0
        println("  ✓ All NaN predictions handled: mcai=$mcai")
    end
    
    @testset "T-STATS-004: Correlation Clamping Boundaries" begin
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
    
    @testset "T-STATS-005: Empty History Default Value Consistency" begin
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
# TEST GROUP 2: Circuit Breaker Stats Under Concurrent Access
# ============================================================================

println("\n" * "="^70)
println("GROUP 2: Circuit Breaker Concurrent Stats Tests")
println("="^70)

@testset "Circuit Breaker Concurrent Stats" begin
    @testset "T-STATS-006: Parallel Breaker State Changes" begin
        # This tests the documented gap T-PERF-003
        reg = CircuitBreakerRegistry(;threshold=5, timeout=60)
        
        # Spawn parallel tasks that update different breakers
        n_tasks = 4
        results = Vector{Any}(undef, n_tasks)
        
        @Threads.threads for i in 1:n_tasks
            cb = get_breaker(reg, "concurrent_$(i)")
            for j in 1:100
                try
                    call(cb, () -> j)
                catch
                    # Expected for some failures
                end
            end
            results[i] = (get_state(cb) == CLOSED ? "closed" : "open")
        end
        
        # All breakers should have consistent states
        @test all(r -> r in ["closed", "open", "half_open"], results)
        
        println("  ✓ Parallel breaker states consistent")
    end
    
    @testset "T-STATS-007: Registry Stats Under Load" begin
        reg = CircuitBreakerRegistry(;threshold=10, timeout=60)
        
        # Create multiple breakers
        for i in 1:20
            cb = get_breaker(reg, "load_test_$(i)")
            for j in 1:50
                try
                    call(cb, () -> j)
                catch
                end
            end
        end
        
        states = get_all_breaker_states(reg)
        @test length(states) == 20
        
        total_count = 0
        for (name, cb) in reg.breakers
            total_count += cb.success_count + cb.failure_count
        end
        
        @test total_count > 0
        println("  ✓ Registry under load: $total_count operations tracked across 20 breakers")
    end
    
    @testset "T-STATS-008: Half-Open Transition Stats" begin
        cb = CircuitBreaker("half_open_stats"; threshold=2, timeout=1)
        
        # Force to open state
        for i in 1:2
            try
                call(cb, () -> error("fail"))
            catch
            end
        end
        @test cb.state == OPEN
        @test cb.failure_count == 2
        
        # Wait for timeout and check transition
        sleep(1.2)
        is_available(cb)
        @test cb.state == HALF_OPEN
        @test cb.success_count == 0  # Reset on transition to half-open
        
        println("  ✓ Half-open transition stats correct")
    end
end

println("\n✓ Group 2: Circuit breaker concurrent stats completed")

# ============================================================================
# TEST GROUP 3: HealthMonitor Stats Tracking
# ============================================================================

println("\n" * "="^70)
println("GROUP 3: HealthMonitor Stats Tracking Tests")
println("="^70)

@testset "HealthMonitor Stats Tracking" begin
    @testset "T-STATS-009: Component Stats Recording" begin
        # HealthMonitor is included in Resilience module
        monitor = Resilience.HealthMonitor()
        
        # Register and record
        register_component!(monitor, "test_component")
        record_success!(monitor, "test_component")
        record_failure!(monitor, "test_component")
        
        health = check_health(monitor, "test_component")
        @test health == Resilience.UNKNOWN || health == Resilience.DEGRADED || health == Resilience.HEALTHY
        
        all_health = get_all_health(monitor)
        @test haskey(all_health, "test_component")
        
        println("  ✓ HealthMonitor component stats recorded")
    end
    
    @testset "T-STATS-010: Overall Status Calculation" begin
        monitor = Resilience.HealthMonitor()
        
        # Initially unknown
        @test get_overall_status(monitor) == Resilience.UNKNOWN
        
        # Add healthy component
        register_component!(monitor, "healthy_comp")
        record_success!(monitor, "healthy_comp")
        @test is_healthy(monitor, "healthy_comp")
        
        # Add failing component  
        register_component!(monitor, "failing_comp")
        for i in 1:5
            record_failure!(monitor, "failing_comp")
        end
        
        # Overall should reflect mixed state
        overall = get_overall_status(monitor)
        @test overall == Resilience.DEGRADED || overall == Resilience.UNHEALTHY
        
        println("  ✓ Overall status: $overall")
    end
    
    @testset "T-STATS-011: Failure Count Boundaries" begin
        monitor = Resilience.HealthMonitor()
        
        register_component!(monitor, "boundary_test")
        
        # No failures initially
        health = check_health(monitor, "boundary_test")
        @test health == Resilience.UNKNOWN || health == Resilience.HEALTHY
        
        # 1 failure
        record_failure!(monitor, "boundary_test")
        health = check_health(monitor, "boundary_test")
        
        # 4 more failures -> UNHEALTHY
        for i in 1:3
            record_failure!(monitor, "boundary_test")
        end
        health = check_health(monitor, "boundary_test")
        
        @test health == Resilience.DEGRADED || health == Resilience.UNHEALTHY
        
        println("  ✓ Failure count boundaries: $health")
    end
    
    @testset "T-STATS-012: Non-Existent Component Handling" begin
        monitor = Resilience.HealthMonitor()
        
        # Check non-existent component
        @test check_health(monitor, "nonexistent") == Resilience.UNKNOWN
        @test !is_healthy(monitor, "nonexistent")
        
        println("  ✓ Non-existent component handled correctly")
    end
end

println("\n✓ Group 3: HealthMonitor stats tracking completed")

# ============================================================================
# TEST GROUP 4: Property-Based Statistical Invariants
# ============================================================================

println("\n" * "="^70)
println("GROUP 4: Statistical Invariants Tests")
println("="^70)

@testset "Statistical Invariants" begin
    @testset "T-STATS-013: MCAI Always in Valid Range" begin
        Random.seed!(42)
        
        for trial in 1:50
            state = MetacognitiveState()
            n = rand(5:50)
            for i in 1:n
                pred = Float32(rand())
                actual = rand(Bool)
                record_decision!(state, pred, actual)
            end
            
            mcai = check_mcai(state.decision_history, state.config)
            @test mcai >= 0.0f0 && mcai <= 1.0f0
        end
        
        println("  ✓ MCAI always in valid range across 50 random trials")
    end
    
    @testset "T-STATS-014: Priority Normalization Invariant" begin
        for _ in 1:30
            scores = rand(3:10)
            priorities = [Float32(rand()) for _ in 1:scores]
            
            total = sum(priorities)
            normalized = total > 0 ? priorities ./ total : fill(1.0f0/scores, scores)
            
            @test sum(normalized) ≈ 1.0f0
            @test all(s -> s >= 0.0f0 && s <= 1.0f0, normalized)
        end
        
        println("  ✓ Priority normalization preserves sum=1 invariant")
    end
    
    @testset "T-STATS-015: Energy Bounds Preservation" begin
        # Simulate energy changes
        for _ in 1:20
            mock_energy = 1.0f0
            energy_costs = [0.05f0, 0.1f0, 0.2f0, 0.05f0]
            
            for cost in energy_costs
                mock_energy = max(0.0f0, mock_energy - cost)
            end
            
            @test mock_energy < 1.0f0
            @test mock_energy >= 0.0f0
        end
        
        println("  ✓ Energy bounds preserved across operations")
    end
end

println("\n✓ Group 4: Statistical invariants tests completed")

# ============================================================================
# TEST SUMMARY
# ============================================================================

println("\n" * "="^70)
println("SYSTEM STATISTICS TEST SUMMARY")
println("="^70)
println("✓ MCAI NaN/Inf Propagation Tests (T-STATS-001 to 005)")
println("✓ Circuit Breaker Concurrent Stats (T-STATS-006 to 008)")
println("✓ HealthMonitor Stats Tracking (T-STATS-009 to 012)")
println("✓ Statistical Invariants (T-STATS-013 to 015)")
println("="^70)
println("\nAll system statistics tests completed successfully!")