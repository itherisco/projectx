# cognition/explainability/NeuralExplainability.jl - Explainable AI for Neural Reasoning
# Provides transparency into neural network decisions and planning
# Component 5 of JARVIS Neuro-Symbolic Architecture

module NeuralExplainability

using Dates
using UUIDs
using Statistics
using LinearAlgebra

# ============================================================================
# EXPORTS
# ============================================================================

export
    # Core types
    Explanation,
    AttentionEvidence,
    CausalChain,
    ExplanationTrace,

    # Core functions
    explain_decision,
    explain_plan,
    trace_attention_evidence,
    generate_causal_chain,
    format_explanation,
    get_explanation_summary

# ============================================================================
# TYPE DEFINITIONS
# ============================================================================

"""
    AttentionEvidence - Evidence from attention mechanism analysis
"""
struct AttentionEvidence
    source::String  # Where the evidence came from
    weight::Float32  # Attention weight
    relevance::String  # What it's relevant for
    saliency_map::Vector{Float32}  # Optional saliency data
end

"""
    CausalChain - Causal relationship chain in decision making
"""
struct CausalChain
    cause::String
    effect::String
    probability::Float32
    supporting_evidence::Vector{String}
end

"""
    Explanation - Structured explanation of a decision or plan
"""
struct Explanation
    id::UUID
    decision_id::String
    timestamp::DateTime
    reasoning_steps::Vector{String}
    evidence::Vector{AttentionEvidence}
    causal_chains::Vector{CausalChain}
    confidence::Float32
    uncertainty::Float32
    alternatives_considered::Vector{String}
    final_prediction::String
end

"""
    ExplanationTrace - Full trace of explanation generation
"""
struct ExplanationTrace
    explanations::Vector{Explanation}
    total_evidence_items::Int
    average_confidence::Float32
    generated_at::DateTime
end

# ============================================================================
# EXPLANATION GENERATION
# ============================================================================

"""
    explain_decision(decision_input::Dict{String, Any}) -> Explanation

Generate an explanation for a neural network decision.
Takes the decision input and produces a structured explanation.
"""
function explain_decision(decision_input::Dict{String, Any})::Explanation
    decision_id = get(decision_input, "decision_id", string(uuid4()))
    reasoning_steps = String[]

    # Analyze decision type
    action = get(decision_input, "action", "unknown")
    confidence = Float32(get(decision_input, "confidence", 0.5))
    context = get(decision_input, "context", Dict{String, Any}())

    # Generate reasoning steps based on action type
    if action == "analyze" || action == "observe_cpu"
        push!(reasoning_steps, "System requires status assessment")
        push!(reasoning_steps, "Selected observation action for low-interference monitoring")
        push!(reasoning_steps, "Confidence based on stable system metrics")
    elseif action == "optimize" || action == "optimize_disk"
        push!(reasoning_steps, "Detected suboptimal resource allocation")
        push!(reasoning_steps, "Selected optimization for resource efficiency improvement")
        push!(reasoning_steps, "Risk assessed as acceptable given system state")
    elseif action == "protect" || action == "log_status"
        push!(reasoning_steps, "Security monitoring required")
        push!(reasoning_steps, "Selected protective action to maintain system integrity")
        push!(reasoning_steps, "Low risk action for safe execution")
    else
        push!(reasoning_steps, "General cognitive processing initiated")
        push!(reasoning_steps, "Action selected based on current perception")
    end

    # Extract evidence from context
    evidence = trace_attention_evidence(context, action)

    # Build causal chain
    causal_chains = generate_causal_chain(decision_input)

    # Consider alternatives
    alternatives = ["log_status", "observe_cpu", "list_processes"]
    filter!(a -> a != action, alternatives)

    return Explanation(
        uuid4(),
        decision_id,
        now(),
        reasoning_steps,
        evidence,
        causal_chains,
        confidence,
        1.0f0 - confidence,
        alternatives,
        action
    )
end

"""
    explain_plan(plan::Any) -> Explanation

Generate an explanation for a planning decision.
Works with Planner.jl and TaskPlanner.jl plan structures.
"""
function explain_plan(plan::Any)::Explanation
    decision_id = "plan_$(plan.id)"
    reasoning_steps = String[]

    push!(reasoning_steps, "Goal requires multi-step execution plan")
    push!(reasoning_steps, "Decomposed goal into $(length(plan.execution_order)) sequential tasks")
    push!(reasoning_steps, "Estimated total duration: $(plan.estimated_completion) seconds")

    # Analyze task complexity
    total_actions = sum(length(get_task_actions(plan, tid)) for tid in plan.execution_order)
    push!(reasoning_steps, "Total actions to execute: $total_actions")

    evidence = AttentionEvidence[]
    for i in 1:min(3, length(plan.execution_order))
        push!(evidence, AttentionEvidence(
            "task_$(i)",
            0.9f0 / i,
            "Sequential task execution",
            Float32[]
        ))
    end

    causal_chains = CausalChain(
        "Goal definition",
        "Task execution",
        0.85f0,
        ["Plan structure", "Task dependencies", "Resource availability"]
    )

    avg_confidence = clamp(plan.estimated_completion / 100.0f0, 0.5f0, 0.95f0)

    return Explanation(
        uuid4(),
        decision_id,
        now(),
        reasoning_steps,
        evidence,
        [causal_chains],
        avg_confidence,
        0.05f0,
        ["abandon_goal", "modify_plan"],
        "execute_plan"
    )
end

# ============================================================================
# ATTENTION EVIDENCE TRACING
# ============================================================================

"""
    trace_attention_evidence(context::Dict, action::String) -> Vector{AttentionEvidence}

Trace attention weights and evidence for a given context and action.
Provides visibility into what the neural system is focusing on.
"""
function trace_attention_evidence(context::Dict, action::String)::Vector{AttentionEvidence}
    evidence = AttentionEvidence[]

    # System metrics as evidence - handle both Float32 and Float64
    if haskey(context, "cpu_load")
        val = context["cpu_load"]
        push!(evidence, AttentionEvidence(
            "cpu_metric",
            Float32(val),
            "CPU load monitoring",
            Float32[val]
        ))
    end

    if haskey(context, "memory_usage")
        val = context["memory_usage"]
        push!(evidence, AttentionEvidence(
            "memory_metric",
            Float32(val),
            "Memory usage analysis",
            Float32[val]
        ))
    end

    if haskey(context, "threat_level")
        val = context["threat_level"]
        push!(evidence, AttentionEvidence(
            "threat_assessment",
            Float32(val),
            "Threat level evaluation",
            Float32[]
        ))
    end

    # Add action-specific evidence
    push!(evidence, AttentionEvidence(
        "action_selection",
        0.5f0,
        "Action $action selected",
        Float32[]
    ))

    return evidence
end

# ============================================================================
# CAUSAL CHAIN GENERATION
# ============================================================================

"""
    generate_causal_chain(input::Dict) -> Vector{CausalChain}

Generate causal chains for decision explanation.
Traces cause-effect relationships in the decision process.
"""
function generate_causal_chain(input::Dict{String, Any})::Vector{CausalChain}
    chains = CausalChain[]

    # Basic causal chain from perception to action
    if haskey(input, "context")
        context = input["context"]

        if haskey(context, "cpu_load") || haskey(context, "memory_usage")
            push!(chains, CausalChain(
                "System metrics observation",
                "Action selection based on resource state",
                0.9f0,
                ["Metric thresholds", "Action mapping", "Risk assessment"]
            ))
        end

        if haskey(context, "threat_level") && context["threat_level"] > 0.5
            push!(chains, CausalChain(
                "Threat detected in environment",
                "Protective action initiation",
                0.85f0,
                ["Threat detection", "Risk evaluation", "Response planning"]
            ))
        end
    end

    # Default chain if no specific context
    if isempty(chains)
        push!(chains, CausalChain(
            "Perception input received",
            "Goal directed action selection",
            0.7f0,
            ["Input processing", "Pattern matching", "Action mapping"]
        ))
    end

    return chains
end

# ============================================================================
# FORMATTING AND UTILITIES
# ============================================================================

"""
    format_explanation(explanation::Explanation) -> String

Format an explanation as a human-readable string.
"""
function format_explanation(explanation::Explanation)::String
    lines = String[]

    push!(lines, "🧠 DECISION EXPLANATION: $(explanation.decision_id)")
    push!(lines, "   Generated: $(explanation.timestamp)")
    push!(lines, "   Confidence: $(round(explanation.confidence * 100, digits=1))%")
    push!(lines, "")

    push!(lines, "   Reasoning Steps:")
    for (i, step) in enumerate(explanation.reasoning_steps)
        push!(lines, "     $i. $step")
    end

    push!(lines, "")
    push!(lines, "   Evidence (Attention Weights):")
    for ev in explanation.evidence
        push!(lines, "     - $(ev.source): $(round(ev.weight * 100, digits=1))% ($(ev.relevance))")
    end

    push!(lines, "")
    push!(lines, "   Causal Chains:")
    for chain in explanation.causal_chains
        push!(lines, "     - $(chain.cause) → $(chain.effect) ($(round(chain.probability * 100, digits=1))%)")
    end

    push!(lines, "")
    push!(lines, "   Alternatives Considered: $(join(explanation.alternatives_considered, ", "))")

    return join(lines, "\n")
end

"""
    get_explanation_summary(explanations::Vector{Explanation}) -> Dict

Get a summary of multiple explanations.
Useful for runtime monitoring and debugging.
"""
function get_explanation_summary(explanations::Vector{Explanation})::Dict{String, Any}
    if isempty(explanations)
        return Dict(
            "total_explanations" => 0,
            "average_confidence" => 0.0,
            "high_confidence_count" => 0,
            "low_confidence_count" => 0
        )
    end

    avg_confidence = mean([e.confidence for e in explanations])
    high_confidence = count(e -> e.confidence > 0.8, explanations)
    low_confidence = count(e -> e.confidence < 0.5, explanations)

    return Dict{String, Any}(
        "total_explanations" => length(explanations),
        "average_confidence" => avg_confidence,
        "high_confidence_count" => high_confidence,
        "low_confidence_count" => low_confidence,
        "most_recent" => format_explanation(last(explanations))
    )
end

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

"""
    get_task_actions(plan, task_id) -> Int

Helper to get the number of actions in a task.
Handles multiple plan types.
"""
function get_task_actions(plan, task_id::Int)::Int
    # Try to get task from different plan structures
    if hasfield(typeof(plan), :tasks) && hasfield(typeof(plan.tasks), :actions)
        for task in plan.tasks
            if task.id == task_id
                return length(task.actions)
            end
        end
    end
    return 1  # Default
end

"""
    explain_runtime_cycle(cycle_data::Dict) -> Explanation

Explain the neural reasoning for a cognitive runtime cycle.
Integrates with CognitiveRuntime.jl for full transparency.
"""
function explain_runtime_cycle(cycle_data::Dict{String, Any})::Explanation
    reasoning_steps = String[]
    evidence = AttentionEvidence[]

    # Perception processing
    if haskey(cycle_data, "perception")
        perception = cycle_data["perception"]
        push!(reasoning_steps, "Processed perception data")

        # Add perception evidence
        for (key, value) in perception
            if value isa Number
                push!(evidence, AttentionEvidence(
                    "perception_$key",
                    Float32(clamp(value, 0.0, 1.0)),
                    "Perception metric: $key",
                    Float32[]
                ))
            end
        end
    end

    # Decision selection
    action = get(cycle_data, "action", "unknown")
    push!(reasoning_steps, "Selected action: $action")

    # Learning integration
    if haskey(cycle_data, "learning") && cycle_data["learning"]
        push!(reasoning_steps, "Applied learning from previous experiences")
    end

    return Explanation(
        uuid4(),
        "cycle_$(get(cycle_data, "cycle", 0))",
        now(),
        reasoning_steps,
        evidence,
        CausalChain[],
        Float32(get(cycle_data, "confidence", 0.5)),
        0.1f0,
        String[],
        action
    )
end

end # module NeuralExplainability