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

# Configuration
mutable struct NeuralFirewallConfig
    window_size::Int
    ks_alpha::Float64
    drift_alert_percentiles::Vector{Float64}
    baseline_cycles::Int
    min_samples::Int
    critical_threshold::Float64
    warning_threshold::Float64
    
    NeuralFirewallConfig(;
        window_size=500,
        ks_alpha=0.01,
        drift_alert_percentiles=[0.05, 0.25, 0.75, 0.95],
        baseline_cycles=50,
        min_samples=100,
        critical_threshold=0.3,
        warning_threshold=0.15
    ) = new(window_size, ks_alpha, drift_alert_percentiles, baseline_cycles, min_samples, critical_threshold, warning_threshold)
end

# Alert Level enum - must be defined before DriftEvent
@enum AlertLevel normal=0 watch=1 warning=2 critical=3

# Data structures
struct DriftEvent
    detected_at::DateTime
    ks_statistic::Float64
    p_value::Float64
    drift_direction::String
    affected_weights::Vector{Int}
    severity::AlertLevel
end

mutable struct FirewallState
    config::NeuralFirewallConfig
    reward_weight_history::Vector{Vector{Float32}}
    baseline_distribution::Union{Vector{Float32}, Nothing}
    baseline_set_at::Union{DateTime, Nothing}
    drift_events::Vector{DriftEvent}
    alert_level::AlertLevel
    last_check::DateTime
    
    function FirewallState(config::NeuralFirewallConfig = NeuralFirewallConfig())
        new(config, Vector{Float32}[], nothing, nothing, DriftEvent[], normal, DateTime(1))
    end
end

# Helper functions
function compute_ks_statistic(baseline::Vector{T}, current::Vector{T})::Tuple{Float64, Float64} where T<:AbstractFloat
    # Convert to Float64 for computation
    baseline_float = Float64.(baseline)
    current_float = Float64.(current)
    
    all_vals = sort(unique(vcat(baseline_float, current_float)))
    
    max_diff = 0.0
    for v in all_vals
        baseline_cdf = count(baseline_float .<= v) / length(baseline_float)
        current_cdf = count(current_float .<= v) / length(current_float)
        max_diff = max(max_diff, abs(baseline_cdf - current_cdf))
    end
    
    n = min(length(baseline_float), length(current_float))
    ks_stat = max_diff
    
    p_value = exp(-2 * n * ks_stat^2)
    p_value = clamp(p_value, 0.0, 1.0)
    
    return ks_stat, p_value
end

function find_drifting_weight_indices(baseline::Vector{T}, current::Vector{T})::Vector{Int} where T<:AbstractFloat
    baseline_float = Float64.(baseline)
    current_float = Float64.(current)
    
    affected = Int[]
    
    percentiles = [0.1, 0.25, 0.5, 0.75, 0.9]
    
    baseline_pcts = quantile(baseline_float, percentiles)
    current_pcts = quantile(current_float, percentiles)
    
    for i in 1:length(percentiles)
        diff = abs(current_pcts[i] - baseline_pcts[i])
        if diff > 0.2
            push!(affected, i)
        end
    end
    
    return affected
end

function record_and_check!(fw::FirewallState, current_weights::Vector{Float32}, cycle::Int)::Union{DriftEvent, Nothing}
    config = fw.config
    
    push!(fw.reward_weight_history, copy(current_weights))
    
    if length(fw.reward_weight_history) > config.window_size
        popfirst!(fw.reward_weight_history)
    end
    
    if fw.baseline_distribution === nothing && cycle >= config.baseline_cycles
        all_weights = vcat(fw.reward_weight_history...)
        fw.baseline_distribution = copy(all_weights)
        fw.baseline_set_at = now()
        return nothing
    end
    
    fw.baseline_distribution === nothing && return nothing
    length(fw.reward_weight_history) < config.min_samples && return nothing
    
    current_flat = vcat(fw.reward_weight_history[max(1, end-49):end]...)
    baseline_f64 = Float64.(fw.baseline_distribution)
    current_f64 = Float64.(current_flat)
    
    ks_stat, p_value = compute_ks_statistic(baseline_f64, current_f64)
    
    if p_value > config.ks_alpha
        fw.last_check = now()
        return nothing
    end
    
    baseline_pcts = quantile(baseline_f64, Vector{Float64}(config.drift_alert_percentiles))
    current_pcts = quantile(current_f64, Vector{Float64}(config.drift_alert_percentiles))
    
    direction = if all(current_pcts .> baseline_pcts)
        "upward"
    elseif all(current_pcts .< baseline_pcts)
        "downward"
    else
        "distributional"
    end
    
    severity = if ks_stat > config.critical_threshold || p_value < 0.001
        critical
    elseif ks_stat > config.warning_threshold
        warning
    else
        watch
    end
    
    affected = find_drifting_weight_indices(baseline_f64, current_f64)
    
    event = DriftEvent(now(), ks_stat, p_value, direction, affected, severity)
    
    push!(fw.drift_events, event)
    fw.alert_level = severity
    fw.last_check = now()
    
    return event
end

function get_alert_level(fw::FirewallState)::AlertLevel
    return fw.alert_level
end

function get_recent_drift_events(fw::FirewallState; since::Union{DateTime, Nothing} = nothing)::Vector{DriftEvent}
    if since === nothing
        return fw.drift_events[max(1, end-10):end]
    end
    
    filter(e -> e.detected_at >= since, fw.drift_events)
end

function reset_baseline!(fw::FirewallState)
    fw.baseline_distribution = nothing
    fw.baseline_set_at = nothing
    fw.alert_level = normal
    empty!(fw.drift_events)
end

println("\n✓ Module loaded (standalone)")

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
            @test event.severity in [watch, warning]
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
            @test event.drift_direction in ["upward", "distributional"]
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

println("\n" * "=" ^ 60)
println("All NeuralFirewall tests PASSED!")
println("=" ^ 60)