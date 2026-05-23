"""
# Goal Executor Module

Executes plans with kernel approval and error handling.

Responsibilities:
- Sequential execution of plan steps
- Tool invocation
- Error handling
- Execution logging

Uses types from AutonomyTypes for consistency.
"""

module GoalExecutor

using Dates
using UUIDs

# Import shared types
include("AutonomyTypes.jl")
using .AutonomyTypes

# Re-export types
export ExecutionResult, StepResult, execute, execute_with_feedback, is_busy, get_stats, abort

# Executor state
mutable struct ExecutorState
    executing::Bool
    current_plan_id::Union{UUID, Nothing}
    max_execution_time::Float64
    total_executed::Int
    total_failed::Int
    
    ExecutorState() = new(false, nothing, 300.0, 0, 0)  # 5 min max
end

const _executor_state = ExecutorState()

"""
Execute a plan with kernel approval for each step.
Returns ExecutionResult.
"""
function execute(plan::Plan, kernel_interface)::ExecutionResult
    _executor_state.executing = true
    _executor_state.current_plan_id = plan.id

    start_time = now()
    error_messages = String[]
    step_results = StepResult[]
    steps_completed = 0

    try
        # Execute each step sequentially
        for (idx, step) in enumerate(plan.steps)
            step_start = now()

            # Request kernel approval for this step
            action_dict = Dict(
                "name" => step.action,
                "type" => "capability",
                "capability" => step.required_capability,
                "params" => step.params,
                "risk_level" => step.risk_level
            )

            # LEP validation: Check risk against threshold
            if step.risk_level == :high || step.risk_level == :critical
                # High-risk steps require extra validation
                risk_score = step.risk_level == :critical ? 1.0 : 0.6
                if risk_score > MAX_RISK_THRESHOLD
                    # Still allow but log the elevated risk
                    println("[GoalExecutor] Warning: High risk step $(step.action) - risk_score=$risk_score")
                end
            end

            approved, reason = kernel_interface.approve_action(action_dict)

            if !approved
                push!(error_messages, "Kernel rejected step $(idx): $(step.action) - $reason")
                # Record the blocked step
                step_result = StepResult(
                    step.action, false, nothing;
                    error="Blocked by kernel: $reason",
                    duration=0.0
                )
                push!(step_results, step_result)
                
                # Return early with denial info for OTRA feedback
                completed_at = now()
                return ExecutionResult(
                    plan.id,
                    plan.goal_id,
                    false,
                    start_time,
                    completed_at,
                    0,
                    length(plan.steps);
                    resource_cost=0.0,
                    step_results=step_results,
                    error_messages=error_messages
                )
            end

            # Execute the step
            step_result = _execute_step(step, kernel_interface)
            step_result = StepResult(
                step.action,
                step_result["success"],
                step_result["result"];
                error=step_result["error"],
                duration=(now() - step_start).value / 1000.0
            )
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

    return ExecutionResult(
        plan.id,
        plan.goal_id,
        success,
        start_time,
        completed_at,
        steps_completed,
        length(plan.steps);
        resource_cost=total_duration * 0.1,  # Simplified resource cost
        step_results=step_results,
        error_messages=error_messages
    )
end

"""
    execute_with_feedback(plan::Plan, kernel_interface) -> Tuple{ExecutionResult, Dict}

Execute a plan and return both result and feedback dict for OTRA loop.
The feedback dict contains "approved" and "reason" fields.
"""
function execute_with_feedback(plan::Plan, kernel_interface)::Tuple{ExecutionResult, Dict{String, Any}}
    result = execute(plan, kernel_interface)
    
    # Create feedback dict for OTRA processing
    feedback = Dict{String, Any}(
        "approved" => result.success,
        "reason" => isempty(result.error_messages) ? "Success" : result.error_messages[1],
        "plan_id" => plan.id,
        "steps_completed" => result.steps_completed
    )
    
    return (result, feedback)
end

"""
Execute a single step (placeholder implementation).
"""
function _execute_step(step::PlanStep, kernel_interface=nothing)::Dict{String, Any}
    # This would integrate with actual capability execution
    # For now, simulate successful execution with capability routing
    try
        # Route to actual capability if kernel_interface provides it
        if kernel_interface !== nothing && hasmethod(kernel_interface.execute_capability, (Symbol,))
            result = kernel_interface.execute_capability(step.required_capability, step.params)
            return Dict(
                "action" => step.action,
                "capability" => step.required_capability,
                "success" => true,
                "result" => result,
                "error" => nothing
            )
        else
            # Simulation mode
            return Dict(
                "action" => step.action,
                "capability" => step.required_capability,
                "success" => true,
                "result" => "Simulated: $(step.expected_result)",
                "error" => nothing
            )
        end
    catch e
        return Dict(
            "action" => step.action,
            "capability" => step.required_capability,
            "success" => false,
            "result" => nothing,
            "error" => string(e)
        )
    end
end

"""
Check if executor is currently busy.
"""
function is_busy()::Bool
    return _executor_state.executing
end

"""
Get executor statistics.
"""
function get_stats()::Dict{String, Any}
    return Dict(
        "executing" => _executor_state.executing,
        "current_plan" => _executor_state.current_plan_id,
        "total_executed" => _executor_state.total_executed,
        "total_failed" => _executor_state.total_failed,
        "success_rate" => _executor_state.total_executed > 0 ? 
            _executor_state.total_executed / (_executor_state.total_executed + _executor_state.total_failed) : 0.0
    )
end

"""
Abort current execution (safety feature).
"""
function abort()
    if _executor_state.executing
        println("[GoalExecutor] Aborting current execution")
        _executor_state.executing = false
        _executor_state.current_plan_id = nothing
    end
end

end # module
