"""
# Goal Scheduler Module
"""

using Dates
using UUIDs

mutable struct SchedulerState
    queue::Vector{ScheduledGoal}
    queue_ids::Set{UUID}
    completed_ids::Set{UUID}
    rate_limits::Dict{Symbol, Int}
    last_cleanup::DateTime
    daily_proposal_count::Int
    last_proposal_reset::DateTime

    SchedulerState() = new(ScheduledGoal[], Set{UUID}(), Set{UUID}(),
        Dict(:total => 100, :critical => 20, :high => 30),
        now(), 0, today())
end

const _scheduler_state = SchedulerState()

function schedule(goal::Goal)::Bool
    if _scheduler_state.daily_proposal_count >= MAX_PROPOSALS_PER_DAY
        return false
    end
    if today() != _scheduler_state.last_proposal_reset
        _scheduler_state.daily_proposal_count = 0
        _scheduler_state.last_proposal_reset = today()
    end
    if goal.id in _scheduler_state.completed_ids || goal.id in _scheduler_state.queue_ids
        return false
    end
    if !_check_rate_limit(goal)
        return false
    end
    _scheduler_state.daily_proposal_count += 1
    scheduled = ScheduledGoal(goal; scheduled_at=now(), attempts=0, last_error=nothing)
    push!(_scheduler_state.queue, scheduled)
    push!(_scheduler_state.queue_ids, goal.id)
    sort!(_scheduler_state.queue, by = s -> priority_value(s.goal.priority))
    return true
end

function _check_rate_limit(goal::Goal)::Bool
    return length(_scheduler_state.queue) < 50
end

function get_status()::Dict{String, Any}
    return Dict(
        "queued_goals" => length(_scheduler_state.queue),
        "completed_count" => length(_scheduler_state.completed_ids),
        "daily_proposals" => _scheduler_state.daily_proposal_count,
        "daily_proposal_limit" => MAX_PROPOSALS_PER_DAY
    )
end

function next_goal()::Union{Goal, Nothing}
    if isempty(_scheduler_state.queue)
        return nothing
    end
    scheduled = popfirst!(_scheduler_state.queue)
    delete!(_scheduler_state.queue_ids, scheduled.goal.id)
    scheduled.attempts += 1
    if scheduled.attempts < 3
        push!(_scheduler_state.queue, scheduled)
        push!(_scheduler_state.queue_ids, scheduled.goal.id)
        sort!(_scheduler_state.queue, by = s -> priority_value(s.goal.priority))
    end
    return scheduled.goal
end

function complete(goal_id::UUID)
    push!(_scheduler_state.completed_ids, goal_id)
end