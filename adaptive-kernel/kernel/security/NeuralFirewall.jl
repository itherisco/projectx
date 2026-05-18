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

const MAX_HISTORY_SIZE = 1000
const DEFAULT_HISTORY_SIZE = 500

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
    AlertLevel - Current alert level
"""
@enum AlertLevel normal watch warning critical

"""
    DriftEvent - Detected drift event
"""
struct DriftEvent
    detected_at::DateTime
    ks_statistic::Float64
    p_value::Float64
    drift_direction::String
    affected_weights::Vector{Int}
    severity::AlertLevel
end

"""
    FirewallState - State for the neural firewall
"""
mutable struct FirewallState
    config::NeuralFirewallConfig
    reward_weight_history::Vector{Vector{Float32}}
    reward_weight_buffer::Vector{Vector{Float32}}
    buffer_head::Int
    buffer_len::Int
    baseline_distribution::Union{Vector{Float32}, Nothing}
    baseline_set_at::Union{DateTime, Nothing}
    drift_events::Vector{DriftEvent}
    alert_level::AlertLevel
    last_check::DateTime
    
    function FirewallState(config::NeuralFirewallConfig = NeuralFirewallConfig())
        new(
            config,
            Vector{Float32}[],
            Vector{Vector{Float32}}(undef, MAX_HISTORY_SIZE),
            1,
            0,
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
    
    # Record current weights using circular buffer
    fw.reward_weight_buffer[fw.buffer_head] = copy(current_weights)
    fw.buffer_head = fw.buffer_head == MAX_HISTORY_SIZE ? 1 : fw.buffer_head + 1
    fw.buffer_len = min(fw.buffer_len + 1, MAX_HISTORY_SIZE)
    
    # Maintain rolling window for reward_weight_history (keep last window_size elements)
    if length(fw.reward_weight_history) >= config.window_size
        popfirst!(fw.reward_weight_history)
    end
    push!(fw.reward_weight_history, current_weights)
    
    # Establish baseline from first baseline_cycles
    if fw.baseline_distribution === nothing && cycle >= config.baseline_cycles
        all_weights = vcat(fw.reward_weight_history...)
        fw.baseline_distribution = copy(all_weights)
        fw.baseline_set_at = now()
        @info "Neural firewall baseline established" n_weights=length(all_weights)
        return nothing
    end
    
    fw.baseline_distribution === nothing && return nothing
    fw.buffer_len < config.min_samples && return nothing
    
    # Run KS test using circular buffer
    current_flat = _get_recent_weights(fw, 50)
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
    _get_recent_weights - Get recent n weights from circular buffer (oldest to newest)
"""
function _get_recent_weights(fw::FirewallState, n::Int)::Vector{Float64}
    n = min(n, fw.buffer_len)
    n == 0 && return Float64[]
    
    # buffer_head points to next write position
    # Elements are at positions: (buffer_head - buffer_len) to (buffer_head - 1) mod MAX_HISTORY_SIZE
    # We want the newest n elements, from oldest-to-newest within that subset
    
    # Position of the oldest of the n newest elements
    oldest_of_n = (fw.buffer_head - n - 1 + MAX_HISTORY_SIZE) % MAX_HISTORY_SIZE + 1
    
    # Calculate total size
    total_size = 0
    for i in 0:(n-1)
        pos = ((oldest_of_n - 1 + i) % MAX_HISTORY_SIZE) + 1
        total_size += length(fw.reward_weight_buffer[pos])
    end
    
    result = Vector{Float64}(undef, total_size)
    pos_res = 1
    for i in 0:(n-1)
        idx = ((oldest_of_n - 1 + i) % MAX_HISTORY_SIZE) + 1
        w = fw.reward_weight_buffer[idx]
        result[pos_res:pos_res+length(w)-1] = Float64.(w)
        pos_res += length(w)
    end
    return result
end

"""
    compute_ks_statistic - Compute Kolmogorov-Smirnov statistic (O(n log n))
"""
function compute_ks_statistic(
    baseline::Vector{<:Real},
    current::Vector{<:Real}
)::Tuple{Float64, Float64}
    
    n_b = length(baseline)
    n_c = length(current)
    
    sorted_b = sort!(Float64.(baseline))
    sorted_c = sort!(Float64.(current))
    
    max_diff = 0.0
    i_b = 1
    i_c = 1
    cdf_b = 0.0
    cdf_c = 0.0
    
    while i_b <= n_b && i_c <= n_c
        if sorted_b[i_b] <= sorted_c[i_c]
            cdf_b += 1.0 / n_b
            max_diff = max(max_diff, abs(cdf_b - cdf_c))
            i_b += 1
        else
            cdf_c += 1.0 / n_c
            max_diff = max(max_diff, abs(cdf_b - cdf_c))
            i_c += 1
        end
    end
    
    # Handle remaining elements
    while i_b <= n_b
        cdf_b += 1.0 / n_b
        max_diff = max(max_diff, abs(cdf_b - cdf_c))
        i_b += 1
    end
    while i_c <= n_c
        cdf_c += 1.0 / n_c
        max_diff = max(max_diff, abs(cdf_b - cdf_c))
        i_c += 1
    end
    
    ks_stat = max_diff
    
    # Approximate p-value using sample size
    n = min(n_b, n_c)
    p_value = exp(-2 * n * ks_stat^2)
    p_value = clamp(p_value, 0.0, 1.0)
    
    return ks_stat, p_value
end

"""
    find_drifting_weight_indices - Find indices with significant drift
"""
function find_drifting_weight_indices(
    baseline::Vector{<:Real},
    current::Vector{<:Real}
)::Vector{Int}
    
    affected = Int[]
    
    # Check each quantile region
    percentiles = [0.1, 0.25, 0.5, 0.75, 0.9]
    
    baseline_pcts = quantile(Float64.(baseline), percentiles)
    current_pcts = quantile(Float64.(current), percentiles)
    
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
function get_alert_level(fw::FirewallState)::AlertLevel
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
    critical,
    warning,
    watch,
    normal,
    record_and_check!,
    get_alert_level,
    get_recent_drift_events,
    reset_baseline!,
    get_firewall_summary,
    assert_brain_integrity!,
    compute_ks_statistic,
    find_drifting_weight_indices,
    _get_recent_weights

end # module NeuralFirewall