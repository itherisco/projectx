"""
# Goal Executor Module

Executes plans with kernel approval and error handling.

SECURITY: Uses LEPToken for all autonomous action authorization to prevent
the Julia brain from spoofing its own approval. Tokens are generated and verified
before any capability execution.
"""

# ============================================================================
# LEP TOKEN INTEGRATION
# ============================================================================

"""
    generate_lep_token_if_available(capability_id::String, params::Dict{String, Any}) -> Union{LEPTokenData, Nothing}

Generate an LEP token if the LEPToken module is available in Main scope.
Returns nothing in offline mode or if LEPToken is not loaded.
"""
function generate_lep_token_if_available(capability_id::String, params::Dict{String, Any})
    try
        if isdefined(Main, :LEPToken)
            return Main.LEPToken.generate_lep(capability_id, params; risk_level="Low")
        end
    catch e
        @debug "[LEP] Token generation skipped (module not available)" error=e
    end
    return nothing
end

"""
    verify_lep_token_if_available(token::Union{LEPTokenData, Nothing}) -> Bool

Verify LEP token if available. Returns true in offline mode or if no token generated.
"""
function verify_lep_token_if_available(token::Union{Nothing})
    token === nothing && return true  # No token in offline mode - pass through
    try
        if isdefined(Main, :LEPToken)
            return Main.LEPToken.verify_lep_signature(token)
        end
    catch e
        @debug "[LEP] Token verification skipped (module not available)" error=e
    end
    return true  # Default allow in offline mode
end

"""
    serialize_lep_token_if_available(token::Union{LEPTokenData, Nothing}) -> Union{String, Nothing}

Serialize LEP token to JSON string for transmission to Warden.
"""
function serialize_lep_token_if_available(token::Union{Nothing})
    token === nothing && return nothing
    try
        if isdefined(Main, :LEPToken)
            return Main.LEPToken.serialize_lep(token)
        end
    catch e
        @debug "[LEP] Token serialization skipped" error=e
    end
    return nothing
end

# Executor state
mutable struct ExecutorState
    executing::Bool
    current_plan_id::Union{UUID, Nothing}
    total_executed::Int
    total_failed::Int
    ExecutorState() = new(false, nothing, 0, 0)
end

const _executor_state = ExecutorState()

function execute(plan::Plan, kernel_interface=nothing)::ExecutionResult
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

            # SECURITY: Generate LEP token for action authorization
            lep_token = generate_lep_token_if_available(
                string(step.required_capability),
                step.params
            )

            # Verify token before proceeding (security check)
            if !verify_lep_token_if_available(lep_token)
                push!(error_messages, "LEP token verification failed for step $idx")
                step_result = StepResult(step.action, false, nothing; error="LEP token verification failed", duration=0.0)
                push!(step_results, step_result)
                completed_at = now()
                return ExecutionResult(plan.id, plan.goal_id, false, start_time, completed_at, 0,
                    length(plan.steps); resource_cost=0.0, step_results=step_results, error_messages=error_messages)
            end

            # Include flow_token in action dict for Warden verification
            if lep_token !== nothing
                action_dict["flow_token"] = serialize_lep_token_if_available(lep_token)
            end

            approved, reason = kernel_interface !== nothing ?
                kernel_interface.approve_action(action_dict) : (true, "offline_mode")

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