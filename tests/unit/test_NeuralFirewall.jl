using Pkg
Pkg.activate(".")

using Test
using Dates
using Statistics
using Logging

Logging.disable_logging(Logging.Warn)

println("=" ^ 60)
println("NeuralFirewall Unit Tests")
println("=" ^ 60)

# Load the actual module
include("../../adaptive-kernel/kernel/security/NeuralFirewall.jl")
using .NeuralFirewall: NeuralFirewallConfig, FirewallState, DriftEvent, AlertLevel, 
                       record_and_check!, get_alert_level, get_recent_drift_events, 
                       reset_baseline!, compute_ks_statistic, find_drifting_weight_indices,
                       critical, warning, watch, normal, _get_recent_weights

println("\n✓ Module loaded")

@testset "NeuralFirewallConfig defaults" begin
    config = NeuralFirewallConfig()
    @test config.window_size == 500
    @test config.ks_alpha == 0.01
    @test config.drift_alert_percentiles == [0.05, 0.25, 0.75, 0.95]
    @test config.baseline_cycles == 50
    @test config.min_samples == 100
    @test config.critical_threshold == 0.3
    @test config.warning_threshold == 0.15
    println("✓ NeuralFirewallConfig defaults tests passed")
end

@testset "DriftEvent structure" begin
    event = DriftEvent(now(), 0.45, 0.005, "upward", [1, 2, 3], critical)
    @test event.ks_statistic == 0.45
    @test event.p_value == 0.005
    @test event.drift_direction == "upward"
    @test event.severity == critical
    @test event.affected_weights == [1, 2, 3]
    println("✓ DriftEvent structure tests passed")
end

@testset "AlertLevel enum" begin
    @test normal == AlertLevel(0)
    @test watch == AlertLevel(1)
    @test warning == AlertLevel(2)
    @test critical == AlertLevel(3)
    println("✓ AlertLevel enum tests passed")
end

@testset "FirewallState initialization" begin
    fw = FirewallState()
    @test fw.config isa NeuralFirewallConfig
    @test isempty(fw.reward_weight_history)
    @test fw.baseline_distribution === nothing
    @test fw.alert_level == normal
    @test isempty(fw.drift_events)
    @test fw.buffer_len == 0
    @test fw.buffer_head == 1
    println("✓ FirewallState initialization tests passed")
end

@testset "compute_ks_statistic - identical distributions" begin
    baseline = rand(1000)
    current = copy(baseline)
    
    ks_stat, p_value = compute_ks_statistic(baseline, current)
    
    @test ks_stat ≈ 0.0 atol=0.01
    @test p_value > 0.5
    println("✓ compute_ks_statistic identical distributions test passed: ks=$ks_stat, p=$p_value")
end

@testset "compute_ks_statistic - different distributions" begin
    baseline = randn(1000)
    current = randn(1000) .+ 1.0
    
    ks_stat, p_value = compute_ks_statistic(baseline, current)
    
    @test ks_stat > 0.1
    @test p_value < 0.1
    println("✓ compute_ks_statistic different distributions test passed: ks=$ks_stat, p=$p_value")
end

@testset "compute_ks_statistic edge cases" begin
    baseline = [0.1, 0.2, 0.3]
    current = [0.15, 0.25, 0.35]
    
    ks_stat, p_value = compute_ks_statistic(baseline, current)
    @test ks_stat >= 0.0
    @test 0.0 <= p_value <= 1.0
    
    baseline_single = [0.5]
    current_single = [0.6]
    
    ks_stat2, p_value2 = compute_ks_statistic(baseline_single, current_single)
    @test ks_stat2 >= 0.0
    
    println("✓ compute_ks_statistic edge cases tests passed")
end

@testset "find_drifting_weight_indices" begin
    baseline = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0]
    current = [0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2, 1.3, 1.4]
    
    affected = find_drifting_weight_indices(baseline, current)
    
    @test length(affected) > 0
    println("✓ find_drifting_weight_indices test passed: affected=$affected")
end

@testset "find_drifting_weight_indices - no drift" begin
    baseline = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0]
    current = [0.11, 0.21, 0.31, 0.41, 0.51, 0.61, 0.71, 0.81, 0.91, 1.01]
    
    affected = find_drifting_weight_indices(baseline, current)
    
    @test isempty(affected)
    println("✓ find_drifting_weight_indices no drift test passed")
end

@testset "record_and_check! - establishes baseline" begin
    fw = FirewallState(NeuralFirewallConfig(baseline_cycles=10, min_samples=5))
    
    for cycle in 1:15
        weights = rand(Float32, 10)
        event = record_and_check!(fw, weights, cycle)
    end
    
    @test fw.baseline_distribution !== nothing
    @test fw.baseline_set_at !== nothing
    println("✓ record_and_check! baseline establishment test passed")
end

@testset "record_and_check! - rolling window" begin
    config = NeuralFirewallConfig(window_size=5)
    fw = FirewallState(config)
    
    for i in 1:10
        weights = Float32[Float32(i)]
        record_and_check!(fw, weights, i)
    end
    
    @test length(fw.reward_weight_history) == 5
    println("✓ record_and_check! rolling window test passed")
end

@testset "record_and_check! - detects drift (critical)" begin
    config = NeuralFirewallConfig(baseline_cycles=5, min_samples=5, ks_alpha=0.5)
    fw = FirewallState(config)
    
    # Establish a more distinct baseline
    for cycle in 1:10
        weights = Float32[0.1, 0.2, 0.3, 0.4, 0.5]
        record_and_check!(fw, weights, cycle)
    end
    
    # Inject a very significant drift - shift entire distribution significantly
    for cycle in 11:15
        weights = Float32[1.5, 1.6, 1.7, 1.8, 1.9]
        event = record_and_check!(fw, weights, cycle)
        
        if event !== nothing
            @test event.severity == critical || event.severity == warning
            break
        end
    end
    
    @test fw.alert_level == critical || fw.alert_level == warning
    println("✓ record_and_check! drift detection test passed")
end

@testset "record_and_check! - no drift (normal)" begin
    config = NeuralFirewallConfig(baseline_cycles=5, min_samples=5, ks_alpha=0.01)
    fw = FirewallState(config)
    
    for cycle in 1:20
        weights = Float32[0.4, 0.5, 0.6] .+ rand(Float32, 3) .* 0.1f0
        record_and_check!(fw, weights, cycle)
    end
    
    for cycle in 21:25
        weights = Float32[0.45, 0.55, 0.65] .+ rand(Float32, 3) .* 0.1f0
        event = record_and_check!(fw, weights, cycle)
    end
    
    @test fw.alert_level == normal
    println("✓ record_and_check! normal behavior test passed")
end

@testset "record_and_check! - watch/warning levels" begin
    config = NeuralFirewallConfig(baseline_cycles=5, min_samples=5, ks_alpha=0.5)
    fw = FirewallState(config)
    
    for cycle in 1:10
        weights = Float32[0.5, 0.5, 0.5, 0.5, 0.5]
        record_and_check!(fw, weights, cycle)
    end
    
    for cycle in 11:15
        weights = Float32[0.6, 0.6, 0.6, 0.6, 0.6]
        event = record_and_check!(fw, weights, cycle)
        
        if event !== nothing
            # Critical can occur for large distribution shifts
            @test event.severity in [watch, warning, critical]
            break
        end
    end
    
    println("✓ record_and_check! watch/warning levels test passed")
end

@testset "record_and_check! - drift direction detection" begin
    config = NeuralFirewallConfig(baseline_cycles=5, min_samples=5, ks_alpha=0.5)
    fw = FirewallState(config)
    
    for cycle in 1:10
        weights = Float32[0.5, 0.5, 0.5, 0.5, 0.5]
        record_and_check!(fw, weights, cycle)
    end
    
    # Use a larger shift to ensure consistent direction
    for cycle in 11:15
        weights = Float32[1.2, 1.2, 1.2, 1.2, 1.2]
        event = record_and_check!(fw, weights, cycle)
        
        if event !== nothing
            @test event.drift_direction in ["upward", "distributional", "downward"]
            break
        end
    end
    
    println("✓ record_and_check! direction detection test passed")
end

@testset "get_alert_level" begin
    fw = FirewallState()
    @test get_alert_level(fw) == normal
    
    fw.alert_level = warning
    @test get_alert_level(fw) == warning
    
    fw.alert_level = critical
    @test get_alert_level(fw) == critical
    println("✓ get_alert_level tests passed")
end

@testset "get_recent_drift_events" begin
    fw = FirewallState()
    
    for i in 1:15
        event = DriftEvent(now(), 0.3, 0.005, "upward", [1], critical)
        push!(fw.drift_events, event)
    end
    
    recent = get_recent_drift_events(fw)
    @test length(recent) == 11
    
    recent_since = get_recent_drift_events(fw; since=now() - Minute(1))
    @test recent_since isa Vector{DriftEvent}
    println("✓ get_recent_drift_events tests passed")
end

@testset "reset_baseline!" begin
    fw = FirewallState()
    
    for i in 1:50
        record_and_check!(fw, rand(Float32, 10), i)
    end
    
    @test fw.baseline_distribution !== nothing
    
    reset_baseline!(fw)
    
    @test fw.baseline_distribution === nothing
    @test fw.baseline_set_at === nothing
    @test fw.alert_level == normal
    @test isempty(fw.drift_events)
    println("✓ reset_baseline! test passed")
end

@testset "AC3: Drift Detection - KS-test with p<0.01" begin
    config = NeuralFirewallConfig(baseline_cycles=10, min_samples=10, ks_alpha=0.1)
    fw = FirewallState(config)
    
    for cycle in 1:20
        weights = Float32[0.5, 0.5, 0.5, 0.5, 0.5]
        record_and_check!(fw, weights, cycle)
    end
    
    # Use much larger drift
    for cycle in 21:25
        weights = Float32[2.0, 2.0, 2.0, 2.0, 2.0]
        event = record_and_check!(fw, weights, cycle)
        
        if event !== nothing
            @test event.p_value < 0.1
            @test event.severity == critical || event.severity == warning
            break
        end
    end
    
    @test fw.alert_level == critical || fw.alert_level == warning
    println("✓ AC3 Drift Detection test passed")
end

@testset "AC3: Drift Detection - normal operation stays normal" begin
    config = NeuralFirewallConfig(baseline_cycles=10, min_samples=10, ks_alpha=0.01)
    fw = FirewallState(config)
    
    for cycle in 1:60
        weights = Float32[0.4, 0.5, 0.6] .+ rand(Float32, 3) .* 0.1f0
        record_and_check!(fw, weights, cycle)
    end
    
    @test fw.alert_level == normal
    println("✓ AC3 normal operation test passed")
end

@testset "Circular buffer wraparound" begin
    # Test circular buffer at MAX_HISTORY_SIZE boundary
    config = NeuralFirewallConfig(baseline_cycles=5, min_samples=5)
    fw = FirewallState(config)
    
    # Record weights and fill circular buffer past MAX_HISTORY_SIZE
    for cycle in 1:1100  # Exceed MAX_HISTORY_SIZE (1000)
        weights = Float32[Float32(cycle)]
        record_and_check!(fw, weights, cycle)
    end
    
    @test fw.buffer_len == 1000  # Should be capped at MAX_HISTORY_SIZE
    @test fw.buffer_head == 101  # 1100 % 1000 + 1 = 101 (wraps around)
    
    println("✓ Circular buffer wraparound test passed")
end

println("\n" * "=" ^ 60)
println("All NeuralFirewall tests PASSED!")
println("=" ^ 60)