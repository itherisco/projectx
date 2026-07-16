"""
# Goal Evaluator Module

Evaluates goal execution results.
"""

using Dates
using UUIDs

function evaluate(
    goal::Goal,
    plan::Plan,
    result::ExecutionResult,
    state_before::Union{SystemState, Dict{String, Any}},
    state_after::Union{SystemState, Dict{String, Any}}
)::Evaluation
    # Convert SystemState to Dict if needed
    if state_before isa SystemState
        state_before = Dict("cpu_load" => state_before.cpu_load, "memory_usage" => state_before.memory_usage)
    end
    if state_after isa SystemState
        state_after = Dict("cpu_load" => state_after.cpu_load, "memory_usage" => state_after.memory_usage)
    end
    
    # Ensure we have Any values
    state_before = Dict{String, Any}(state_before)
    state_after = Dict{String, Any}(state_after)
    
    latency_score = _calculate_latency_score(result.duration, plan.estimated_duration)
    efficiency_score = _calculate_efficiency_score(result)
    improvement_score = _calculate_improvement_score(state_before, state_after)
    overall_score = compute_overall_score(latency_score, efficiency_score, improvement_score)
    eval_text = _generate_evaluation(goal, result, overall_score)
    recommendations = _generate_recommendations(goal, result, overall_score)

    return Evaluation(
        goal.id,
        plan.id,
        result.success;
        latency_score=latency_score,
        efficiency_score=efficiency_score,
        improvement_score=improvement_score,
        overall_score=overall_score,
        evaluation=eval_text,
        recommendations=recommendations
    )
end

function _calculate_latency_score(actual_duration::Float64, estimated_duration::Float64)::Float64
    ratio = actual_duration / max(estimated_duration, 1.0)
    return clamp(1.0 - (ratio - 1.0), 0.0, 1.0)
end

function _calculate_efficiency_score(result::ExecutionResult)::Float64
    return clamp(1.0 - (result.resource_cost / 100.0), 0.0, 1.0)
end

function _calculate_improvement_score(state_before::Dict{String, Any}, state_after::Dict{String, Any})::Float64
    cpu_before = get(state_before, "cpu_load", 50.0)
    cpu_after = get(state_after, "cpu_load", 50.0)
    mem_before = get(state_before, "memory_usage", 50.0)
    mem_after = get(state_after, "memory_usage", 50.0)
    cpu_improvement = (cpu_before - cpu_after) / max(cpu_before, 1.0)
    mem_improvement = (mem_before - mem_after) / max(mem_before, 1.0)
    improvement = (cpu_improvement + mem_improvement) / 2.0
    return clamp(0.5 + improvement, 0.0, 1.0)
end

function _generate_evaluation(goal::Goal, result::ExecutionResult, score::Float64)::String
    if result.success && score > 0.7
        return "Excellent: Goal '$(goal.name)' completed successfully."
    elseif result.success && score > 0.4
        return "Good: Goal '$(goal.name)' completed with acceptable performance."
    elseif result.success
        return "Marginal: Goal '$(goal.name)' completed but with low efficiency."
    else
        return "Failed: Goal '$(goal.name)' did not complete successfully."
    end
end

function _generate_recommendations(goal::Goal, result::ExecutionResult, score::Float64)::Vector{String}
    recommendations = String[]
    if !result.success
        push!(recommendations, "Review error messages and fix implementation")
    end
    if score < 0.5
        push!(recommendations, "Low overall score - review goal parameters")
    end
    if isempty(recommendations)
        push!(recommendations, "No specific recommendations")
    end
    return recommendations
end

function get_performance_summary(evaluations::Vector{Evaluation})::Dict{String, Any}
    if isempty(evaluations)
        return Dict("total_goals" => 0, "success_rate" => 0.0, "average_score" => 0.0)
    end
    total = length(evaluations)
    successes = count(e -> e.success, evaluations)
    avg_score = sum(e.overall_score for e in evaluations) / total
    return Dict("total_goals" => total, "success_rate" => successes / total, "average_score" => avg_score)
end