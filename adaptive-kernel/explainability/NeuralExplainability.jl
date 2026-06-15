# explainability/NeuralExplainability.jl - Neural-symbolic explainability layer
# Provides traceability and natural language explanations for decisions

module NeuralExplainability

using JSON3
using Dates

export DecisionTrace, Explanation, NeuralExplainer,
       trace_decision, explain_neural_output, generate_narrative,
       explain_symbolic_veto, get_explanation_chain

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    DecisionTrace - Records the full decision process
"""
mutable struct DecisionTrace
    cycle::Int
    perception::Dict{String, Any}
    neural_output::String
    neural_confidence::Float32
    symbolic_rules::Vector{Dict{String, Any}}
    action_proposal::Dict{String, Any}
    kernel_decision::String  # APPROVED, DENIED, STOPPED
    decision_factors::Dict{String, Any}
    timestamp::DateTime
end

DecisionTrace(cycle::Int) = DecisionTrace(
    cycle, Dict{String, Any}(), "", 0.0f0, Dict{String, Any}[], 
    Dict{String, Any}(), "UNKNOWN", Dict{String, Any}(), now()
)

"""
    Explanation - Human-readable explanation of a decision
"""
struct Explanation
    decision_id::String
    textual::String
    factors::Vector{String}
    confidence_factors::Dict{String, Float32}
    alternatives_considered::Vector{Dict{String, Any}}
    final_reasoning::String
end

# ============================================================================
# EXPLAINABILITY ENGINE
# ============================================================================

mutable struct NeuralExplainer
    traces::Vector{DecisionTrace}
    max_traces::Int
    explanation_cache::Dict{String, Explanation}
end

NeuralExplainer() = NeuralExplainer(DecisionTrace[], 1000, Dict{String, Explanation}())

# ============================================================================
# DECISION TRACING
# ============================================================================

"""
    trace_decision(explainer::NeuralExplainer, cycle::Int, perception::Dict,
                   neural_output::String, symbolic_rules::Vector, 
                   action_proposal::Dict, kernel_decision::String)::DecisionTrace
Record a decision trace.
"""
function trace_decision(explainer::NeuralExplainer, cycle::Int, perception::Dict{String, Any},
                        neural_output::String, symbolic_rules::Vector{Dict{String, Any}},
                        action_proposal::Dict{String, Any}, kernel_decision::String)::DecisionTrace
    trace = DecisionTrace(cycle)
    trace.perception = perception
    trace.neural_output = neural_output
    trace.symbolic_rules = symbolic_rules
    trace.action_proposal = action_proposal
    trace.kernel_decision = kernel_decision
    
    # Extract factors
    trace.decision_factors = Dict{String, Any}(
        "neural_confidence" => get(action_proposal, "confidence", 0.5),
        "predicted_reward" => get(action_proposal, "predicted_reward", 0.5),
        "risk_level" => get(action_proposal, "risk", 0.3),
        "priority" => get(action_proposal, "priority", 0.5)
    )
    
    push!(explainer.traces, trace)
    
    # Trim if needed
    if length(explainer.traces) > explainer.max_traces
        explainer.traces = explainer.traces[(end - explainer.max_traces + 1):end]
    end
    
    return trace
end

# ============================================================================
# EXPLANATION GENERATION
# ============================================================================

"""
    explain_neural_output(neural_output::String, context::Dict{String, Any})::Explanation
Generate explanation for neural output.
"""
function explain_neural_output(neural_output::String, context::Dict{String, Any})::Explanation
    decision_id = string(hash(neural_output), "_", Dates.value(now()))
    
    # Parse neural output for JSON action
    action_data = Dict{String, Any}()
    try
        action_data = JSON3.read(neural_output)
    catch
        action_data = Dict("action" => "unknown", "reasoning" => neural_output)
    end
    
    action = get(action_data, "action", "unknown")
    reasoning = get(action_data, "reasoning", "No reasoning provided")
    
    factors = String[]
    confidence_factors = Dict{String, Float32}()
    
    # Build factors from context
    if haskey(context, "cpu_load")
        push!(factors, "CPU load: $(context["cpu_load"])")
        confidence_factors["cpu_load"] = get(context, "energy_level", 1.0)
    end
    
    if haskey(context, "memory_usage")
        push!(factors, "Memory usage: $(context["memory_usage"])")
        confidence_factors["memory_usage"] = 1.0f0 - context["memory_usage"]
    end
    
    textual = """
    Neural decision for action '$action':
    - Reasoning: $reasoning
    - Context factors: $(join(factors, ", "))
    """
    
    return Explanation(decision_id, textual, factors, confidence_factors, Dict{String, Any}[], reasoning)
end

"""
    explain_symbolic_veto(trace::DecisionTrace, veto_reason::String)::Explanation
Explain why a symbolic veto occurred.
"""
function explain_symbolic_veto(trace::DecisionTrace, veto_reason::String)::Explanation
    decision_id = "veto_$(trace.cycle)"
    
    factors = String[]
    
    # Analyze the veto
    action = get(trace.action_proposal, "action", "unknown")
    risk = get(trace.action_proposal, "risk", 0.5)
    
    push!(factors, "Action '$action' vetoed: $veto_reason")
    
    if risk > 0.7
        push!(factors, "High risk level ($(risk)) triggered safety override")
    end
    
    # Check perception for contributing factors
    if get(trace.perception, "memory_usage", 0.0) > 0.85
        push!(factors, "System memory critically high ($(trace.perception["memory_usage"]))")
    end
    
    textual = """
    Symbolic veto explanation:
    $(join(factors, "\n"))
    """
    
    confidence_factors = Dict{String, Float32}(
        "risk_veto" => Float32(risk)
    )
    
    return Explanation(decision_id, textual, factors, confidence_factors, Dict{String, Any}[], veto_reason)
end

"""
    generate_narrative(explainer::NeuralExplainer; hours::Int=24)::String
Generate narrative of recent decisions.
"""
function generate_narrative(explainer::NeuralExplainer; hours::Int=24)::String
    cutoff = now() - Dates.Hour(hours)
    
    recent_traces = filter(t -> t.timestamp > cutoff, explainer.traces)
    
    events = String[]
    for trace in recent_traces
        action = get(trace.action_proposal, "action", "unknown")
        status = trace.kernel_decision
        confidence = get(trace.decision_factors, "neural_confidence", 0.0)
        
        push!(events, "[$(trace.timestamp)] Action '$action' -> $status (confidence: $((round(confidence * 100)))%)")
    end
    
    return join(events, "\n")
end

"""
    get_explanation_chain(explainer::NeuralExplainer, cycle::Int)::DecisionTrace
Get explanation chain for a specific cycle.
"""
function get_explanation_chain(explainer::NeuralExplainer, cycle::Int)::Union{DecisionTrace, Nothing}
    for trace in explainer.traces
        if trace.cycle == cycle
            return trace
        end
    end
    return nothing
end

# ============================================================================
# COUNTERFACTUAL ANALYSIS
# ============================================================================

"""
    generate_counterfactual(trace::DecisionTrace, alternative_action::String)::Dict{String, Any}
Generate counterfactual analysis for an alternative action.
"""
function generate_counterfactual(trace::DecisionTrace, alternative_action::String)::Dict{String, Any}
    return Dict{String, Any}(
        "alternative_action" => alternative_action,
        "original_action" => get(trace.action_proposal, "action", "unknown"),
        "original_decision" => trace.kernel_decision,
        "estimated_outcome" => "unknown without execution",
        "confidence_change" => "potential improvement if original was vetoed"
    )
end

end # module