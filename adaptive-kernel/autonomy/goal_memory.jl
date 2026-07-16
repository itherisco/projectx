"""
# Goal Memory Module

Stores goal experiences for learning.
"""

using Dates
using UUIDs

# Memory state
mutable struct MemoryState
    episodic_memory::Vector{MemoryRecord}
    max_episodic_size::Int
    goal_success_history::Dict{Symbol, Vector{Bool}}
    average_scores::Dict{Symbol, Float64}
    strategy_records::Dict{Symbol, Vector{Tuple{UUID, Float64}}}

    MemoryState() = new(MemoryRecord[], 1000, Dict{Symbol, Vector{Bool}}(), Dict{Symbol, Float64}(), Dict{Symbol, Vector{Tuple{UUID, Float64}}}())
end

const _memory_state = MemoryState()

function store(goal::Goal, plan::Plan, result::ExecutionResult, evaluation::Evaluation)::MemoryRecord
    record = MemoryRecord(goal.id, goal.name, plan.id, result, evaluation;
        goal_context=goal.context, strategy_efficacy=evaluation.overall_score)

    push!(_memory_state.episodic_memory, record)

    if length(_memory_state.episodic_memory) > _memory_state.max_episodic_size
        popfirst!(_memory_state.episodic_memory)
    end

    _update_success_history(goal.name, result.success)
    _update_average_score(goal.name, evaluation.overall_score)
    _update_strategy_record(goal.name, plan.id, evaluation.overall_score)

    return record
end

function get_recent(limit::Int=10)::Vector{MemoryRecord}
    return _memory_state.episodic_memory[max(1, end-limit+1):end]
end

function get_by_goal_type(goal_name::Symbol, limit::Int=10)::Vector{MemoryRecord}
    filtered = filter(r -> r.goal_name == goal_name, _memory_state.episodic_memory)
    return filtered[max(1, end-limit+1):end]
end

function get_success_rate(goal_name::Symbol)::Float64
    history = get(_memory_state.goal_success_history, goal_name, Bool[])
    return isempty(history) ? 0.5 : sum(history) / length(history)
end

function get_average_score(goal_name::Symbol)::Float64
    return get(_memory_state.average_scores, goal_name, 0.5)
end

function learn()::Dict{Symbol, Any}
    learnings = Dict{Symbol, Any}()
    for (goal_name, history) in _memory_state.goal_success_history
        success_rate = get_success_rate(goal_name)
        avg_score = get_average_score(goal_name)
        if success_rate > 0.7 && avg_score > 0.6
            learnings[goal_name] = Dict("recommend" => true, "reason" => "High success rate", "success_rate" => success_rate, "avg_score" => avg_score)
        elseif success_rate < 0.3 || avg_score < 0.3
            learnings[goal_name] = Dict("recommend" => false, "reason" => "Low success rate", "success_rate" => success_rate, "avg_score" => avg_score)
        else
            learnings[goal_name] = Dict("recommend" => true, "reason" => "Neutral performance", "success_rate" => success_rate, "avg_score" => avg_score)
        end
    end
    return learnings
end

function get_stats()::Dict{String, Any}
    total = length(_memory_state.episodic_memory)
    all_success = vcat(values(_memory_state.goal_success_history)...)
    overall_success_rate = isempty(all_success) ? 0.5 : sum(all_success) / length(all_success)
    return Dict("total_episodes" => total, "overall_success_rate" => overall_success_rate)
end

function cleanup(older_than_days::Int=7)
    cutoff = now() - Hour(older_than_days * 24)
    filter!(r -> r.timestamp > cutoff, _memory_state.episodic_memory)
end

# Internal helpers
function _update_success_history(goal_name::Symbol, success::Bool)
    if !haskey(_memory_state.goal_success_history, goal_name)
        _memory_state.goal_success_history[goal_name] = Bool[]
    end
    push!(_memory_state.goal_success_history[goal_name], success)
    if length(_memory_state.goal_success_history[goal_name]) > 100
        popfirst!(_memory_state.goal_success_history[goal_name])
    end
end

function _update_average_score(goal_name::Symbol, score::Float64)
    if !haskey(_memory_state.average_scores, goal_name)
        _memory_state.average_scores[goal_name] = 0.0
    end
    current_avg = _memory_state.average_scores[goal_name]
    history_len = length(get(_memory_state.goal_success_history, goal_name, [true]))
    _memory_state.average_scores[goal_name] = (current_avg * (history_len - 1) + score) / history_len
end

function _update_strategy_record(goal_name::Symbol, plan_id::UUID, efficacy::Float64)
    if !haskey(_memory_state.strategy_records, goal_name)
        _memory_state.strategy_records[goal_name] = Tuple{UUID, Float64}[]
    end
    push!(_memory_state.strategy_records[goal_name], (plan_id, efficacy))
    if length(_memory_state.strategy_records[goal_name]) > 50
        popfirst!(_memory_state.strategy_records[goal_name])
    end
end