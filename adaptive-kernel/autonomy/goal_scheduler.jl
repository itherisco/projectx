"""
# Goal Scheduler Module

Priority-based queue for goal scheduling using simple array.

Priority classes:
- CRITICAL (1): Must execute immediately
- HIGH (2): Execute soon
- NORMAL (3): Standard priority
- BACKGROUND (4): Low priority, execute when idle

Responsibilities:
- Prevent duplicate goals
- Enforce rate limits
- Select the highest-value goal
"""

module GoalScheduler

using Dates
using UUIDs

# Import shared types
include("AutonomyTypes.jl")
using .AutonomyTypes

# Re-export types
export Goal, Priority, RiskLevel, GoalStatus, ScheduledGoal

# Scheduler state with array-based priority queue
mutable struct SchedulerState
    queue::Vector{ScheduledGoal}  # Array-based priority queue
    queue_ids::Set{UUID}  # Track IDs in queue for fast lookup
    completed_ids::Set{UUID}
    rate_limits::Dict{Symbol, Int}  # goals per hour
    last_cleanup::DateTime
    daily_proposal_count::Int
    last_proposal_reset::DateTime

    SchedulerState() = new(
        ScheduledGoal[],
        Set{UUID}(),
        Set{UUID}(),
        Dict(:total => 100, :critical => 20, :high => 30),
        now(),
        0,
        today()
    )
end

const _scheduler_state = SchedulerState()

"""
Add a goal to the scheduling queue.
Returns false if goal is duplicate or rate-limited.
"""
function schedule(goal::Goal)::Bool
    # Check daily proposal limit (safety constraint)
    if _scheduler_state.daily_proposal_count >= MAX_PROPOSALS_PER_DAY
        return false
    end

    # Reset daily counter if it's a new day
    if today() != _scheduler_state.last_proposal_reset
        _scheduler_state.daily_proposal_count = 0
        _scheduler_state.last_proposal_reset = today()
    end

    # Check for duplicate
    if goal.id in _scheduler_state.completed_ids
        return false
    end

    # Check if already queued
    if goal.id in _scheduler_state.queue_ids
        return false
    end

    # Rate limiting check
    if !_check_rate_limit(goal)
        return false
    end

    # Increment daily proposal count
    _scheduler_state.daily_proposal_count += 1

    # Create scheduled goal
    scheduled = ScheduledGoal(goal; scheduled_at=now(), attempts=0, last_error=nothing)

    # Add to queue and track ID
    push!(_scheduler_state.queue, scheduled)
    push!(_scheduler_state.queue_ids, goal.id)

    # Sort by priority (lower number = higher priority)
    sort!(_scheduler_state.queue, by = s -> priority_value(s.goal.priority))

    return true
end

"""
Check rate limits for a goal.
"""
function _check_rate_limit(goal::Goal)::Bool
    # Simple implementation - could be enhanced with actual rate tracking
    # Max 50 queued goals + max 3 active goals = 53 total concurrent
    return length(_scheduler_state.queue) < 50
end

"""
Get scheduler status including rate limits.
"""
function get_status()::Dict{String, Any}
    return Dict(
        "queued_goals" => length(_scheduler_state.queue),
        "completed_count" => length(_scheduler_state.completed_ids),
        "daily_proposals" => _scheduler_state.daily_proposal_count,
        "daily_proposal_limit" => MAX_PROPOSALS_PER_DAY,
        "rate_limits" => _scheduler_state.rate_limits
    )
end

"""
Get the next goal to execute (highest priority).
"""
function next_goal()::Union{Goal, Nothing}
    if isempty(_scheduler_state.queue)
        return nothing
    end

    # Get highest priority goal (first in sorted array)
    scheduled = popfirst!(_scheduler_state.queue)
    delete!(_scheduler_state.queue_ids, scheduled.goal.id)

    # Increment attempts
    scheduled.attempts += 1

    # Re-queue if within retry limit
    if scheduled.attempts < 3
        push!(_scheduler_state.queue, scheduled)
        push!(_scheduler_state.queue_ids, scheduled.goal.id)
        # Re-sort
        sort!(_scheduler_state.queue, by = s -> priority_value(s.goal.priority))
    end

    return scheduled.goal
end

"""
Mark a goal as completed.
"""
function complete(goal_id::UUID)
    push!(_scheduler_state.completed_ids, goal_id)
end

"""
Mark a goal as failed with error.
"""
function fail(goal_id::UUID, error::String)
    # Find the goal in queue
    idx = findfirst(s -> s.goal.id == goal_id, _scheduler_state.queue)
    if idx !== nothing
        scheduled = _scheduler_state.queue[idx]
        scheduled.last_error = error
        scheduled.attempts += 1

        # Remove from current position
        deleteat!(_scheduler_state.queue, idx)

        # Re-queue with lower priority if attempts remaining
        if scheduled.attempts < 3
            current_priority_val = Int(scheduled.goal.priority)
            new_priority_val = min(current_priority_val + 1, 4)
            new_priority = new_priority_val == 1 ? CRITICAL :
                          new_priority_val == 2 ? HIGH :
                          new_priority_val == 3 ? NORMAL : BACKGROUND
            scheduled.goal = Goal(
                scheduled.goal.id,
                scheduled.goal.name,
                scheduled.goal.description,
                new_priority,
                scheduled.goal.estimated_reward,
                scheduled.goal.risk_level;
                context=scheduled.goal.context,
                status=scheduled.goal.status,
                created_at=scheduled.goal.created_at,
                created_by=scheduled.goal.created_by,
                attempts=scheduled.attempts,
                success_rate=scheduled.goal.success_rate
            )
            push!(_scheduler_state.queue, scheduled)
            # Re-sort
            sort!(_scheduler_state.queue, by = s -> priority_value(s.goal.priority))
        else
            # Max attempts reached, remove from tracking
            delete!(_scheduler_state.queue_ids, goal_id)
        end
    end
end

"""
Get all queued goals (for debugging/monitoring).
"""
function get_queued_goals()::Vector{Goal}
    return [scheduled.goal for scheduled in _scheduler_state.queue]
end

"""
Clear old completed goals from memory.
"""
function cleanup()
    # Keep only recent 1000 completed goals
    while length(_scheduler_state.completed_ids) > 1000
        popfirst!(_scheduler_state.completed_ids)
    end
    _scheduler_state.last_cleanup = now()
end

"""
Check if scheduler has pending goals.
"""
function has_pending()::Bool
    return !isempty(_scheduler_state.queue)
end

end # module
