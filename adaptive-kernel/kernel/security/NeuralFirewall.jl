# adaptive-kernel/kernel/security/NeuralFirewall.jl - Adversarial Drift Detection
# JARVIS Neuro-Symbolic Architecture - Neural firewall for reward drift detection
# Part of HIGH-1 priority: Gap from 88 to 100 - Adversarial defense layer

module NeuralFirewall

using Dates
using Statistics
using Logging

using Parameters
# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    NeuralFirewallConfig - Configuration for the neural firewall
"""
@with_kw mutable struct NeuralFirewallConfig
    window_size::Int = 500
    ks_alpha::Float64 = 0.01
    drift_alert_percentiles::Vector{Float64} = [0.05, 0.25, 0.75, 0.95]
    baseline_cycles::Int = 50
    min_samples::Int = 100
    critical_threshold::Float64 = 0.3
    warning_threshold::Float64 = 0.15
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    DriftEvent - Detected drift event
"""
struct DriftEvent
    detected_at::DateTime
    ks_statistic::Float64
    p_value::Float64
    drift_direction::String
    affected_weights::Vector{Int}
    severity::Symbol
end

"""
    AlertLevel - Current alert level
"""
@enum AlertLevel normal watch warning critical

"""
    FirewallState - State for the neural firewall
"""
mutable struct FirewallState
    config::NeuralFirewallConfig
    reward_weight_history::Vector{Vector{Float32}}
    baseline_distribution::Union{Vector{Float32}, Nothing}
    baseline_set_at::Union{DateTime, Nothing}
    drift_events::Vector{DriftEvent}
    alert_level::AlertLevel
    last_check::DateTime
    
    function FirewallState(config::NeuralFirewallConfig = NeuralFirewallConfig())
        new(
            config,
            Vector{Float32}[],
            nothing,
            nothing,
            DriftEvent[],
            normal,
            DateTime(1)
        )
    end
end

# ============================================================================
# DRIFT DETECTION
# ============================================================================

"""
    record_and_check! - Record current weights and check for drift
"""
function record_and_check!(
    fw::FirewallState,
    current_weights::Vector{Float32},
    cycle::Int
)::Union{DriftEvent, Nothing}
    
    config = fw.config
    
    # Record current weights
    push!(fw.reward_weight_history, copy(current_weights))
    
    # Maintain rolling window
    if length(fw.reward_weight_history) > config.window_size
        popfirst!(fw.reward_weight_history)
    end
    
    # Establish baseline from first baseline_cycles
    if fw.baseline_distribution === nothing && cycle >= config.baseline_cycles
        all_weights = vcat(fw.reward_weight_history...)
        fw.baseline_distribution = copy(all_weights)
        fw.baseline_set_at = now()
        @info "Neural firewall baseline established" n_weights=length(all_weights)
        return nothing
    end
    
    fw.baseline_distribution === nothing && return nothing
    length(fw.reward_weight_history) < config.min_samples && return nothing
    
    # Run KS test
    current_flat = vcat(fw.reward_weight_history[max(1, end-49):end]...)
    baseline_flat = fw.baseline_distribution
    
    # Simple KS approximation using quantile comparison
    ks_stat, p_value = compute_ks_statistic(baseline_flat, current_flat)
    
    # Check significance
    if p_value > config.ks_alpha
        fw.last_check = now()
        return nothing
    end
    
    # Characterize drift direction
    baseline_pcts = quantile(baseline_flat, config.drift_alert_percentiles)
    current_pcts = quantile(current_flat, config.drift_alert_percentiles)
    
    direction = if all(current_pcts .> baseline_pcts)
        "upward"
    elseif all(current_pcts .< baseline_pcts)
        "downward"
    else
        "distributional"
    end
    
    # Determine severity
    severity = if ks_stat > config.critical_threshold || p_value < 0.001
        critical
    elseif ks_stat > config.warning_threshold
        warning
    else
        watch
    end
    
    affected = find_drifting_weight_indices(baseline_flat, current_flat)
    
    event = DriftEvent(
        now(),
        ks_stat,
        p_value,
        direction,
        affected,
        severity
    )
    
    push!(fw.drift_events, event)
    fw.alert_level = severity
    fw.last_check = now()
    
    if severity == critical
        @error "NEURAL FIREWALL: Critical reward drift detected" ks=round(ks_stat, digits=3) p=round(p_value, digits=5) direction=direction
    else
        @warn "Neural firewall: drift detected" severity=severity direction=direction
    end
    
    return event
end

"""
    compute_ks_statistic - Compute Kolmogorov-Smirnov statistic
"""
function compute_ks_statistic(
    baseline::Vector{Float64},
    current::Vector{Float64}
)::Tuple{Float64, Float64}
    
    # Simple KS approximation using max difference in ECDFs
    all_vals = sort(unique(vcat(baseline, current)))
    
    max_diff = 0.0
    for v in all_vals
        baseline_cdf = count(baseline .<= v) / length(baseline)
        current_cdf = count(current .<= v) / length(current)
        max_diff = max(max_diff, abs(baseline_cdf - current_cdf))
    end
    
    # Approximate p-value using sample size
    n = min(length(baseline), length(current))
    ks_stat = max_diff
    
    # Simple approximation of p-value
    # In production, would use exact KS distribution
    p_value = exp(-2 * n * ks_stat^2)
    p_value = clamp(p_value, 0.0, 1.0)
    
    return ks_stat, p_value
end

"""
    find_drifting_weight_indices - Find indices with significant drift
"""
function find_drifting_weight_indices(
    baseline::Vector{Float64},
    current::Vector{Float64}
)::Vector{Int}
    
    affected = Int[]
    
    # Check each quantile region
    percentiles = [0.1, 0.25, 0.5, 0.75, 0.9]
    
    baseline_pcts = quantile(baseline, percentiles)
    current_pcts = quantile(current, percentiles)
    
    for i in 1:length(percentiles)
        diff = abs(current_pcts[i] - baseline_pcts[i])
        if diff > 0.2  # 20% difference threshold
            push!(affected, i)
        end
    end
    
    return affected
end

"""
    get_alert_level - Get current alert level
"""
function get_alert_level(fw::FirewallState)::Symbol
    return fw.alert_level
end

"""
    get_recent_drift_events - Get recent drift events
"""
function get_recent_drift_events(
    fw::FirewallState;
    since::Union{DateTime, Nothing} = nothing
)::Vector{DriftEvent}
    
    if since === nothing
        return fw.drift_events[max(1, end-10):end]
    end
    
    filter(e -> e.detected_at >= since, fw.drift_events)
end

"""
    reset_baseline! - Reset the baseline distribution
"""
function reset_baseline!(fw::FirewallState)
    fw.baseline_distribution = nothing
    fw.baseline_set_at = nothing
    fw.alert_level = normal
    empty!(fw.drift_events)
    @info "Neural firewall baseline reset"
end

"""
    get_firewall_summary - Get summary of firewall state
"""
function get_firewall_summary(fw::FirewallState)::Dict{String, Any}
    return Dict(
        "alert_level" => string(fw.alert_level),
        "baseline_set" => fw.baseline_distribution !== nothing,
        "baseline_set_at" => fw.baseline_set_at !== nothing ? string(fw.baseline_set_at) : nothing,
        "total_drift_events" => length(fw.drift_events),
        "recent_events" => length(get_recent_drift_events(fw)),
        "history_size" => length(fw.reward_weight_history),
        "last_check" => string(fw.last_check)
    )
end

# ============================================================================
# SOVEREIGNTY INTEGRATION
# ============================================================================

"""
    assert_brain_integrity! - Assert brain hasn't been manipulated
"""
function assert_brain_integrity!(
    fw::FirewallState,
    proposal_id::String
)
    if fw.alert_level == critical
        # Import Kernel types
        include(joinpath(@__DIR__, "..", "Kernel.jl"))
        
        error("SovereigntyViolation: Neural firewall detected critical reward drift. " *
              "Blocking execution until manual review. Proposal: $proposal_id")
    end
end

# ============================================================================
# EXPORTS
# ============================================================================

export
    NeuralFirewallConfig,
    FirewallState,
    DriftEvent,
    AlertLevel,
    record_and_check!,
    get_alert_level,
    get_recent_drift_events,
    reset_baseline!,
    get_firewall_summary,
    assert_brain_integrity!

end # module NeuralFirewall