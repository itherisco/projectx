"""
# Goal Executor Module

Executes plans with kernel approval and error handling.
"""

using Dates
using UUIDs

# Executor state
mutable struct ExecutorState
    executing::Bool
    current_plan_id::Union{UUID, Nothing}
    total_executed::Int
    total_failed::Int
    ExecutorState() = new(false, nothing, 0, 0)
end

const _executor_state = ExecutorState()

function execute(plan::Plan, kernel_interface)::ExecutionResult
    _executor_state.executing = true
    _executor_state.current_plan_id = plan.id
    start_time = now()
    error_messages = String[]
    step_results = StepResult[]
    steps_completed = 0

    try
        for (idx, step) in enumerate(plan.steps)
            step_start = now()
            action_dict = Dict(
                "name" => step.action,
                "type" => "capability",
                "capability" => step.required_capability,
                "params" => step.params,
                "risk_level" => step.risk_level
            )

            if step.risk_level == :high || step.risk_level == :critical
                risk_score = step.risk_level == :critical ? 1.0 : 0.6
                if risk_score > MAX_RISK_THRESHOLD
                    println("[GoalExecutor] Warning: High risk step $(step.action)")
                end
            end

            approved, reason = kernel_interface.approve_action(action_dict)

            if !approved
                push!(error_messages, "Kernel rejected step $(idx): $(step.action) - $reason")
                step_result = StepResult(step.action, false, nothing; error="Blocked by kernel: $reason", duration=0.0)
                push!(step_results, step_result)
                completed_at = now()
                return ExecutionResult(plan.id, plan.goal_id, false, start_time, completed_at, 0,
                    length(plan.steps); resource_cost=0.0, step_results=step_results, error_messages=error_messages)
            end

            step_result = _execute_step(step, kernel_interface)
            step_result = StepResult(step.action, step_result["success"], step_result["result"];
                error=step_result["error"], duration=(now() - step_start).value / 1000.0)
            push!(step_results, step_result)

            if step_result.success
                steps_completed += 1
            else
                push!(error_messages, "Step $(idx) failed: $(step_result.error)")
                break
            end
        end
    catch e
        push!(error_messages, "Execution error: $(string(e))")
    end

    completed_at = now()
    total_duration = (completed_at - start_time).value / 1000.0
    _executor_state.executing = false
    _executor_state.current_plan_id = nothing

    success = steps_completed == length(plan.steps) && steps_completed > 0

    if success
        _executor_state.total_executed += 1
    else
        _executor_state.total_failed += 1
    end

    return ExecutionResult(plan.id, plan.goal_id, success, start_time, completed_at,
        steps_completed, length(plan.steps); resource_cost=total_duration * 0.1,
        step_results=step_results, error_messages=error_messages)
end

function _execute_step(step::PlanStep, kernel_interface=nothing)::Dict{String, Any}
    try
        if kernel_interface !== nothing && hasmethod(kernel_interface.execute_capability, (Symbol,))
            result = kernel_interface.execute_capability(step.required_capability, step.params)
            return Dict("action" => step.action, "capability" => step.required_capability,
                "success" => true, "result" => result, "error" => nothing)
        else
            return Dict("action" => step.action, "capability" => step.required_capability,
                "success" => true, "result" => "Simulated: $(step.expected_result)", "error" => nothing)
        end
    catch e
        return Dict("action" => step.action, "capability" => step.required_capability,
            "success" => false, "result" => nothing, "error" => string(e))
    end
end

function is_busy()::Bool
    return _executor_state.executing
end

function get_stats()::Dict{String, Any}
    return Dict(
        "executing" => _executor_state.executing,
        "total_executed" => _executor_state.total_executed,
        "total_failed" => _executor_state.total_failed
    )
end

function abort()
    if _executor_state.executing
        _executor_state.executing = false
        _executor_state.current_plan_id = nothing
    end
end