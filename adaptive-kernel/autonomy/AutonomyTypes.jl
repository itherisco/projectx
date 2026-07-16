"""
# AutonomyTypes Module

Shared type definitions for all autonomy components.

This module provides unified types to eliminate circular dependencies
and ensure consistent data structures across the goal engine ecosystem.

Usage:
    using .AutonomyTypes
    goal = Goal(uuid4(), :optimize_runtime, Priority.HIGH, ...)
"""

module AutonomyTypes

using Dates
using UUIDs

# ===== ENUMS =====

@enum Priority begin
    CRITICAL = 1
    HIGH = 2
    NORMAL = 3
    BACKGROUND = 4
end

@enum RiskLevel begin
    LOW = 1
    MEDIUM = 2
    HIGH_RISK = 3
    CRITICAL_RISK = 4
end

# Re-export enum values for direct use
export CRITICAL, HIGH, NORMAL, BACKGROUND
export LOW, MEDIUM, HIGH_RISK, CRITICAL_RISK

@enum GoalStatus begin
    PENDING = 1
    SCHEDULED = 2
    ACTIVE = 3
    COMPLETED = 4
    FAILED = 5
    BLOCKED = 6
end

# Re-export GoalStatus values
export PENDING, SCHEDULED, ACTIVE, COMPLETED, FAILED, BLOCKED

# ===== CORE TYPES =====

"""
    Goal

Represents an autonomous goal with priority, risk, and context.
"""
struct Goal
    id::UUID
    name::Symbol
    description::String
    priority::Priority
    estimated_reward::Float64
    risk_level::RiskLevel
    context::Dict{String, Any}
    status::GoalStatus
    created_at::DateTime
    created_by::String
    attempts::Int
    success_rate::Float64

    # Inner constructor with defaults
    function Goal(
        id::UUID,
        name::Symbol,
        description::String,
        priority::Priority,
        estimated_reward::Float64,
        risk_level::RiskLevel;
        context::Dict{String, Any}=Dict{String, Any}(),
        status::GoalStatus=PENDING,
        created_at::DateTime=now(),
        created_by::String="system",
        attempts::Int=0,
        success_rate::Float64=0.5
    )
        new(id, name, description, priority, estimated_reward, risk_level,
            context, status, created_at, created_by, attempts, success_rate)
    end
end

"""
    PlanStep

A single step in an execution plan with required capability and risk level.
"""
struct PlanStep
    action::String
    required_capability::Symbol
    expected_result::String
    risk_level::Symbol
    params::Dict{String, Any}
    estimated_duration::Float64

    function PlanStep(
        action::String,
        required_capability::Symbol,
        expected_result::String,
        risk_level::Symbol;
        params::Dict{String, Any}=Dict{String, Any}(),
        estimated_duration::Float64=10.0
    )
        new(action, required_capability, expected_result, risk_level,
            params, estimated_duration)
    end
end

"""
    Plan

Complete execution plan with steps and metadata.
"""
struct Plan
    id::UUID
    goal_id::UUID
    goal_name::Symbol
    description::String
    steps::Vector{PlanStep}
    created_at::DateTime
    estimated_duration::Float64
    status::GoalStatus

    function Plan(
        id::UUID,
        goal_id::UUID,
        goal_name::Symbol,
        description::String,
        steps::Vector{PlanStep};
        created_at::DateTime=now(),
        estimated_duration::Float64=sum(s.estimated_duration for s in steps; init=0.0),
        status::GoalStatus=PENDING
    )
        new(id, goal_id, goal_name, description, steps, created_at, estimated_duration, status)
    end
end

"""
    StepResult

Result of executing a single plan step.
"""
struct StepResult
    action::String
    success::Bool
    result::Any
    error::Union{String, Nothing}
    duration::Float64
    timestamp::DateTime

    function StepResult(
        action::String,
        success::Bool,
        result::Any;
        error::Union{String, Nothing}=nothing,
        duration::Float64=0.0,
        timestamp::DateTime=now()
    )
        new(action, success, result, error, duration, timestamp)
    end
end

"""
    ExecutionResult

Complete result of executing a plan.
"""
struct ExecutionResult
    plan_id::UUID
    goal_id::UUID
    success::Bool
    started_at::DateTime
    completed_at::DateTime
    duration::Float64
    steps_completed::Int
    total_steps::Int
    resource_cost::Float64
    step_results::Vector{StepResult}
    error_messages::Vector{String}

    function ExecutionResult(
        plan_id::UUID,
        goal_id::UUID,
        success::Bool,
        started_at::DateTime,
        completed_at::DateTime,
        steps_completed::Int,
        total_steps::Int;
        resource_cost::Float64=0.0,
        step_results::Vector{StepResult}=StepResult[],
        error_messages::Vector{String}=String[]
    )
        duration = (completed_at - started_at).value / 1000.0
        new(plan_id, goal_id, success, started_at, completed_at, duration,
            steps_completed, total_steps, resource_cost, step_results, error_messages)
    end
end

"""
    Evaluation

Evaluation of goal execution with metrics and recommendations.
"""
struct Evaluation
    goal_id::UUID
    plan_id::UUID
    timestamp::DateTime
    success::Bool
    latency_score::Float64
    efficiency_score::Float64
    improvement_score::Float64
    overall_score::Float64
    evaluation::String
    recommendations::Vector{String}

    function Evaluation(
        goal_id::UUID,
        plan_id::UUID,
        success::Bool;
        latency_score::Float64=0.5,
        efficiency_score::Float64=0.5,
        improvement_score::Float64=0.5,
        overall_score::Float64=0.5,
        evaluation::String="",
        recommendations::Vector{String}=String[]
    )
        new(goal_id, plan_id, now(), success, latency_score, efficiency_score,
            improvement_score, overall_score, evaluation, recommendations)
    end
end

"""
    MemoryRecord

Stored record of goal execution for learning.
"""
struct MemoryRecord
    goal_id::UUID
    goal_name::Symbol
    plan_id::UUID
    execution_result::ExecutionResult
    evaluation::Evaluation
    timestamp::DateTime
    goal_context::Dict{String, Any}
    strategy_efficacy::Float64

    function MemoryRecord(
        goal_id::UUID,
        goal_name::Symbol,
        plan_id::UUID,
        execution_result::ExecutionResult,
        evaluation::Evaluation;
        goal_context::Dict{String, Any}=Dict{String, Any}(),
        strategy_efficacy::Float64=evaluation.overall_score
    )
        new(goal_id, goal_name, plan_id, execution_result, evaluation,
            now(), goal_context, strategy_efficacy)
    end
end

"""
    ScheduledGoal

Goal wrapped with scheduling metadata.
"""
mutable struct ScheduledGoal
    goal::Goal
    scheduled_at::DateTime
    attempts::Int
    last_error::Union{String, Nothing}

    ScheduledGoal(goal::Goal; scheduled_at::DateTime=now(), attempts::Int=0, last_error::Union{String, Nothing}=nothing) =
        new(goal, scheduled_at, attempts, last_error)
end

"""
    SystemState

Snapshot of system state for goal generation.
"""
struct SystemState
    timestamp::DateTime
    uptime_seconds::Int
    cpu_load::Float64
    memory_usage::Float64
    memory_free_gb::Float64
    kernel_stats::Dict{String, Any}
    recent_events::Vector{Dict{String, Any}}

    SystemState(;
        timestamp::DateTime=now(),
        uptime_seconds::Int=0,
        cpu_load::Float64=0.0,
        memory_usage::Float64=0.0,
        memory_free_gb::Float64=0.0,
        kernel_stats::Dict{String, Any}=Dict{String, Any}(),
        recent_events::Vector{Dict{String, Any}}=Dict{String, Any}[]
    ) = new(timestamp, uptime_seconds, cpu_load, memory_usage, memory_free_gb, kernel_stats, recent_events)
end

"""
    Mission

Long-term strategic mission with progress tracking.
"""
struct Mission
    id::UUID
    objective::String
    description::String
    horizon::Int  # cycles until completion expected
    priority::Float64
    progress::Float64
    success_metric::Float64
    created_at::DateTime

    Mission(;
        id::UUID=uuid4(),
        objective::String="",
        description::String="",
        horizon::Int=1000,
        priority::Float64=0.5,
        progress::Float64=0.0,
        success_metric::Float64=0.8,
        created_at::DateTime=now()
    ) = new(id, objective, description, horizon, priority, progress, success_metric, created_at)
end

# ===== CONSTANTS =====

"Priority weights for queue ordering (lower = higher priority)"
const PRIORITY_VALUES = Dict(CRITICAL => 1, HIGH => 2, NORMAL => 3, BACKGROUND => 4)

"Risk weights for evaluation"
const RISK_VALUES = Dict(LOW => 0.1, MEDIUM => 0.3, HIGH_RISK => 0.6, CRITICAL_RISK => 1.0)

"Safety thresholds"
const MAX_ACTIVE_GOALS = 3
const MAX_PROPOSALS_PER_DAY = 50
const MIN_CONFIDENCE = 0.85
const MAX_RISK_THRESHOLD = 0.01

"Evaluation weights"
const LATENCY_WEIGHT = 0.3
const EFFICIENCY_WEIGHT = 0.3
const IMPROVEMENT_WEIGHT = 0.4

# ===== HELPER FUNCTIONS =====

"""
    priority_value(p::Priority) -> Int

Get numeric value for priority (lower = higher priority).
"""
priority_value(p::Priority) = PRIORITY_VALUES[p]

"""
    risk_value(r::RiskLevel) -> Float64

Get numeric risk factor (0.0-1.0).
"""
risk_value(r::RiskLevel) = RISK_VALUES[r]

"""
    priority_string(p::Priority) -> String

Convert priority to human-readable string.
"""
function priority_string(p::Priority)::String
    return string(p)
end

"""
    risk_string(r::RiskLevel) -> String

Convert risk level to human-readable string.
"""
function risk_string(r::RiskLevel)::String
    return string(r)
end

"""
    status_string(s::GoalStatus) -> String

Convert goal status to human-readable string.
"""
function status_string(s::GoalStatus)::String
    return string(s)
end

"""
    compute_economic_value(goal::Goal, cost::Float64, risk::Float64) -> Float64

Calculate goal value using economic formula: (reward - cost) × (1 - risk)
"""
function compute_economic_value(goal::Goal, cost::Float64, risk::Float64)::Float64
    return (goal.estimated_reward - cost) * (1.0 - risk)
end

"""
    compute_overall_score(latency::Float64, efficiency::Float64, improvement::Float64) -> Float64

Calculate weighted overall score from component scores.
"""
function compute_overall_score(latency::Float64, efficiency::Float64, improvement::Float64)::Float64
    return latency * LATENCY_WEIGHT + efficiency * EFFICIENCY_WEIGHT + improvement * IMPROVEMENT_WEIGHT
end

# Export all public types and functions
export Priority, RiskLevel, GoalStatus
export Goal, PlanStep, Plan, StepResult, ExecutionResult, Evaluation, MemoryRecord
export ScheduledGoal, SystemState, Mission
export priority_value, risk_value, priority_string, risk_string, status_string
export compute_economic_value, compute_overall_score
export MAX_ACTIVE_GOALS, MAX_PROPOSALS_PER_DAY, MIN_CONFIDENCE, MAX_RISK_THRESHOLD

end # module
