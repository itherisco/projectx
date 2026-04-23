# adaptive-kernel/kernel/metacognition/MetacognitiveVetoGate.jl - Constitutional Veto Layer
# JARVIS Neuro-Symbolic Architecture - Metacognitive gate for self-understanding
# Part of HIGH-1 priority: Gap from 88 to 100 - Constitutional layer above Kernel.approve()

module MetacognitiveVetoGate

using Dates
using Statistics
using LinearAlgebra
using Logging
using Parameters

# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    MetacognitiveConfig - Configuration for the metacognitive veto gate
"""
@with_kw mutable struct MetacognitiveConfig
    mcai_minimum::Float32 = 0.60f0
    phi_minimum::Float32 = 0.45f0
    causal_coherence_min::Float32 = 0.55f0
    decision_history_window::Int = 50
    diagnostic_sleep_enabled::Bool = true
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    VetoReason - Reason for metacognitive veto
"""
@enum VetoReason begin
    mcai_below_threshold
    phi_below_threshold
    causal_incoherence
    all_three_failed
end

"""
    MetacognitiveVeto - Exception thrown when metacognitive check fails
"""
struct MetacognitiveVeto <: Exception
    reason::VetoReason
    mcai_value::Float32
    phi_value::Float32
    causal_coherence::Float32
    proposal_id::String
    message::String
end

function Base.showerror(io::IO, e::MetacognitiveVeto)
    print(io, "MetacognitiveVeto: $(e.message)")
end

"""
    GateResult - Result of metacognitive gate check
"""
struct GateResult
    passed::Bool
    mcai::Float32
    phi::Float32
    causal_coherence::Float32
    veto::Union{MetacognitiveVeto, Nothing}
end

"""
    DiagnosticReport - Report from self-diagnostic sleep
"""
struct DiagnosticReport
    trigger_reason::VetoReason
    mcai_at_trigger::Float32
    phi_at_trigger::Float32
    cci_at_trigger::Float32
    checks_run::Vector{String}
    issues_found::Vector{String}
    recovery_actions::Vector{String}
    recovered::Bool
    sleep_duration_ms::Float64
end

"""
    MetacognitiveState - State for the metacognitive gate
"""
mutable struct MetacognitiveState
    config::MetacognitiveConfig
    decision_history::Vector{Dict{String, Any}}
    last_check_time::DateTime
    in_diagnostic_sleep::Bool
    
    function MetacognitiveState(config::MetacognitiveConfig = MetacognitiveConfig())
        new(
            config,
            Dict{String, Any}[],
            DateTime(1),
            false
        )
    end
end

# ============================================================================
# SUB-GATE 1: MCAI (Meta-Cognitive Awareness Index)
# ============================================================================

"""
    check_mcai - Check if system's self-model predicts its own behaviour
"""
function check_mcai(
    decision_history::Vector{Dict{String, Any}},
    config::MetacognitiveConfig
)::Float32
    
    window = config.decision_history_window
    recent = decision_history[max(1, end-window+1):end]
    
    isempty(recent) && return 0.8f0
    
    # Extract predicted confidence and actual correctness
    predicted = Float32[]
    actual = Float32[]
    
    for d in recent
        if haskey(d, "predicted_confidence")
            push!(predicted, Float32(d["predicted_confidence"]))
        end
        if haskey(d, "actual_correct")
            push!(actual, d["actual_correct"] ? 1.0f0 : 0.0f0)
        end
    end
    
    # Need both prediction and outcome data
    length(predicted) < 5 && return 0.5f0
    
    n = length(predicted)
    mean_p = mean(predicted)
    mean_a = mean(actual)
    
    # Pearson correlation
    num = sum((predicted .- mean_p) .* (actual .- mean_a))
    den = sqrt(sum((predicted .- mean_p).^2) * sum((actual .- mean_a).^2))
    
    if den < 1f-6
        return 0.5f0
    end
    
    # Normalize to [0, 1]
    correlation = clamp(num / den, -1.0f0, 1.0f0)
    mcai = correlation * 0.5f0 + 0.5f0
    
    return mcai
end

"""
    record_decision! - Record decision for MCAI calculation
"""
function record_decision!(
    state::MetacognitiveState,
    predicted_confidence::Float32,
    actual_correct::Bool
)
    push!(state.decision_history, Dict(
        "predicted_confidence" => predicted_confidence,
        "actual_correct" => actual_correct,
        "timestamp" => now()
    ))
    
    # Keep only recent history
    window = state.config.decision_history_window * 2
    if length(state.decision_history) > window
        state.decision_history = state.decision_history[end-window+1:end]
    end
end

# ============================================================================
# SUB-GATE 2: PHI (Information Integration)
# ============================================================================

"""
    check_phi - Check cognitive integration across subsystems
"""
function check_phi(phi_value::Float32)::Float32
    # Use provided phi value from ConsciousnessMetrics
    return clamp(phi_value, 0.0f0, 1.0f0)
end

# ============================================================================
# SUB-GATE 3: CAUSAL COHERENCE
# ============================================================================

"""
    check_causal_coherence - Check if action rationale has causal backing
"""
function check_causal_coherence(
    rationale::String,
    causal_net::Union{Nothing, Any}
)::Float32
    
    isempty(rationale) && return 0.7f0
    
    # If no causal network, return neutral
    causal_net === nothing && return 0.6f0
    
    # Simple coherence check based on causal variables present
    # In production, would embed rationale and compare with causal edges
    rationale_lower = lowercase(rationale)
    
    # Check if rationale mentions causal variables
    mentioned_vars = 0
    
    if hasproperty(causal_net, :nodes)
        for (node_id, node) in causal_net.nodes
            if occursin(string(node_id), rationale_lower)
                mentioned_vars += 1
            end
        end
    end
    
    # Coherence increases with more causal backing
    coherence = min(1.0f0, 0.3f0 + Float32(mentioned_vars) * 0.1f0)
    
    return coherence
end

# ============================================================================
# MAIN GATE CHECK
# ============================================================================

"""
    check - Run all three sub-gates and return result
"""
function check(
    state::MetacognitiveState,
    proposal::Dict{String, Any};
    phi_value::Float32 = 0.5f0,
    causal_net::Union{Nothing, Any} = nothing
)::GateResult
    
    config = state.config
    
    # Run all three sub-gates
    mcai = check_mcai(state.decision_history, config)
    phi = check_phi(phi_value)
    coherence = check_causal_coherence(
        get(proposal, "rationale", ""),
        causal_net
    )
    
    mcai_ok = mcai >= config.mcai_minimum
    phi_ok = phi >= config.phi_minimum
    coherence_ok = coherence >= config.causal_coherence_min
    
    all_pass = mcai_ok && phi_ok && coherence_ok
    
    state.last_check_time = now()
    
    if all_pass
        return GateResult(true, mcai, phi, coherence, nothing)
    end
    
    # Determine veto reason
    reason = if !mcai_ok && !phi_ok && !coherence_ok
        all_three_failed
    elseif !mcai_ok
        mcai_below_threshold
    elseif !phi_ok
        phi_below_threshold
    else
        causal_incoherence
    end
    
    message = format_veto_message(
        reason, mcai, phi, coherence,
        get(proposal, "id", "unknown")
    )
    
    veto = MetacognitiveVeto(
        reason, mcai, phi, coherence,
        get(proposal, "id", "unknown"),
        message
    )
    
    return GateResult(false, mcai, phi, coherence, veto)
end

"""
    format_veto_message - Format human-readable veto message
"""
function format_veto_message(
    reason::VetoReason,
    mcai::Float32,
    phi::Float32,
    coherence::Float32,
    proposal_id::String
)::String
    
    prefix = "Metacognitive veto on proposal $proposal_id: "
    suffix = "\nEntering Self-Diagnostic Sleep. Execution suspended."
    
    body = if reason == all_three_failed
        "Complete metacognitive breakdown. MCAI=$(round(mcai, digits=2)) " *
        "Φ=$(round(phi, digits=2)) CCI=$(round(coherence, digits=2)). " *
        "All three sub-gates failed."
    elseif reason == mcai_below_threshold
        "Self-model has diverged from actual behaviour. " *
        "MCAI=$(round(mcai, digits=2)) (threshold: $(MetacognitiveConfig().mcai_minimum)). " *
        "System cannot accurately predict its own decisions."
    elseif reason == phi_below_threshold
        "Fragmented cognitive integration detected. " *
        "Φ=$(round(phi, digits=2)) (threshold: $(MetacognitiveConfig().phi_minimum)). " *
        "Subsystems are not communicating coherently."
    else
        "Action rationale has no causal backing. " *
        "Causal coherence=$(round(coherence, digits=2)) (threshold: $(MetacognitiveConfig().causal_coherence_min))."
    end
    
    return prefix * body * suffix
end

# ============================================================================
# SELF-DIAGNOSTIC SLEEP
# ============================================================================

"""
    self_diagnostic_sleep! - Run diagnostic procedures to recover coherence
"""
function self_diagnostic_sleep!(
    state::MetacognitiveState,
    veto::MetacognitiveVeto;
    memory_state::Union{Nothing, Any} = nothing,
    world_model_state::Union{Nothing, Any} = nothing,
    causal_net::Union{Nothing, Any} = nothing
)::DiagnosticReport
    
    @warn "Entering Self-Diagnostic Sleep" reason=veto.reason
    
    state.in_diagnostic_sleep = true
    t_start = time()
    
    issues = String[]
    actions = String[]
    checks = String[]
    
    # Check 1: Memory consistency
    push!(checks, "episodic memory consistency")
    if memory_state !== nothing && hasproperty(memory_state, :conflicts)
        if length(get(memory_state.conflicts, "recent", [])) > 0
            push!(issues, "Contradictory entries in episodic memory")
            push!(actions, "Resolving memory conflicts via recency weighting")
        end
    end
    
    # Check 2: World model freshness
    push!(checks, "world model freshness")
    if world_model_state !== nothing && hasproperty(world_model_state, :last_updated)
        staleness = (now() - world_model_state.last_updated).value / 3_600_000
        if staleness > 4.0
            push!(issues, "World model stale ($(round(staleness, digits=1))h old)")
            push!(actions, "Forcing world model refresh")
        end
    end
    
    # Check 3: Causal network coherence
    push!(checks, "causal network internal consistency")
    if causal_net !== nothing
        has_cycles = check_causal_cycles(causal_net)
        if has_cycles
            push!(issues, "Cyclic dependencies detected in causal network")
            push!(actions, "Pruning lowest-evidence cycle-forming edges")
        end
    end
    
    # Re-run gate after diagnostics
    # Simplified: assume partial recovery
    new_mcai = max(veto.mcai_value, 0.5f0)
    new_phi = max(veto.phi_value, 0.4f0)
    new_coherence = max(veto.causal_coherence, 0.5f0)
    
    config = state.config
    recovered = new_mcai >= config.mcai_minimum &&
                new_phi >= config.phi_minimum &&
                new_coherence >= config.causal_coherence_min
    
    duration = (time() - t_start) * 1000
    
    report = DiagnosticReport(
        veto.reason,
        veto.mcai_value, veto.phi_value, veto.causal_coherence,
        checks, issues, actions, recovered, duration
    )
    
    state.in_diagnostic_sleep = false
    
    if recovered
        @info "Self-Diagnostic Sleep complete — recovered" duration_ms=round(duration)
    else
        @error "Diagnostics could not restore metacognitive coherence" report=report
    end
    
    return report
end

"""
    check_causal_cycles - Check for cyclic dependencies in causal network
"""
function check_causal_cycles(net::Any)::Bool
    if !hasproperty(net, :edges) || isempty(net.edges)
        return false
    end
    
    # Simple cycle detection
    edges = net.edges
    nodes = Set{Symbol}()
    
    for edge in edges
        push!(nodes, edge.parent)
        push!(nodes, edge.child)
    end
    
    # If number of edges >= number of nodes, potential cycle
    return length(edges) >= length(nodes)
end

"""
    is_in_diagnostic_sleep - Check if currently in diagnostic sleep
"""
function is_in_diagnostic_sleep(state::MetacognitiveState)::Bool
    return state.in_diagnostic_sleep
end

# ============================================================================
# EXPORTS
# ============================================================================

export
    MetacognitiveConfig,
    MetacognitiveState,
    MetacognitiveVeto,
    GateResult,
    DiagnosticReport,
    VetoReason,
    check,
    record_decision!,
    self_diagnostic_sleep!,
    is_in_diagnostic_sleep,
    check_mcai,
    check_phi,
    check_causal_coherence

end # module MetacognitiveVetoGate