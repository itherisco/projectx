# FailoverHandler.jl - Error Recovery and Graceful Degradation
#
# Handles component failures and system degradation:
# - Automatic failover to degraded modes
# - Component isolation and recovery
# - Emergency shutdown procedures
# - Recovery attempt scheduling

module FailoverHandler

using Dates

# Import state module
include("OrchestratorState.jl")
using .OrchestratorState

# ============================================================================
# FAILOVER CONSTANTS
# ============================================================================

const MAX_RECOVERY_ATTEMPTS = 3
const RECOVERY_COOLDOWN_SEC = 30
const EMERGERGY_THRESHOLD = 0.15f0
const CRITICAL_ERROR_THRESHOLD = 10

# ============================================================================
# FAILOVER HANDLER STRUCTURE
# ============================================================================

mutable struct FailoverHandler
    recovery_attempts::Dict{Symbol, Int}
    last_recovery_time::Dict{Symbol, DateTime}
    degraded_components::Set{Symbol}
    recovery_callbacks::Dict{Symbol, Function}
    emergency_triggered::Bool
    emergency_start_time::Union{DateTime, Nothing}
    
    function FailoverHandler()
        new(
            Dict{Symbol, Int}(),
            Dict{Symbol, DateTime}(),
            Set{Symbol}(),
            Dict{Symbol, Function}(),
            false,
            nothing
        )
    end
end

struct ComponentError
    component::Symbol
    error_type::Symbol
    message::String
    severity::Symbol
    timestamp::DateTime
end

# ============================================================================
# PUBLIC API
# ============================================================================

function handle_error!(handler::FailoverHandler, error::Exception, state::OrchestratorState.OrchestratorState)::Symbol
    println("[FailoverHandler] Handling error: $error")
    
    component_error = classify_error(error)
    record_component_error!(handler, component_error)
    
    response = determine_response(handler, component_error, state)
    execute_response!(handler, response, state, component_error)
    
    return response.new_mode
end

function handle_slow_cycles!(handler::FailoverHandler, state::OrchestratorState.OrchestratorState)::Symbol
    println("[FailoverHandler] Handling slow cycles")
    
    component_error = ComponentError(
        :cognitive_cycle,
        :timeout,
        "Consecutive slow cycles detected",
        :degraded,
        now()
    )
    
    record_component_error!(handler, component_error)
    
    if can_attempt_recovery(handler, :cognitive_cycle)
        println("[FailoverHandler] Attempting cycle recovery...")
        if attempt_cycle_recovery!(handler, state)
            return state.mode
        end
    end
    
    response = FailoverResponse(
        :degraded,
        Set([:cognitive_cycle]),
        :reduce_frequency,
        "Reducing cognitive frequency due to slow cycles"
    )
    
    execute_response!(handler, response, state, component_error)
    return :degraded
end

function register_recovery_callback!(handler::FailoverHandler, component::Symbol, callback::Function)
    handler.recovery_callbacks[component] = callback
end

function attempt_recovery!(handler::FailoverHandler, component::Symbol, state::OrchestratorState.OrchestratorState)::Bool
    if !can_attempt_recovery(handler, component)
        println("[FailoverHandler] Cannot attempt recovery for $component")
        return false
    end
    
    println("[FailoverHandler] Attempting recovery for $component...")
    
    handler.recovery_attempts[component] = get(handler.recovery_attempts, component, 0) + 1
    handler.last_recovery_time[component] = now()
    
    if haskey(handler.recovery_callbacks, component)
        try
            success = handler.recovery_callbacks[component](state)
            if success
                println("[FailoverHandler] Recovery successful for $component")
                delete!(handler.degraded_components, component)
                return true
            else
                println("[FailoverHandler] Recovery failed for $component")
                return false
            end
        catch e
            println("[FailoverHandler] Recovery callback failed: $e")
            return false
        end
    end
    
    return default_recovery!(handler, component, state)
end

function enter_emergency_mode!(handler::FailoverHandler, state::OrchestratorState.OrchestratorState, reason::String)
    println("[FailoverHandler] ENTERING EMERGENCY MODE: $reason")
    
    handler.emergency_triggered = true
    handler.emergency_start_time = now()
    
    OrchestratorState.set_mode!(state, :emergency)
    OrchestratorState.set_failover_level!(state, 2, handler.degraded_components)
    
    for component in [:goal_engine, :planner, :dream_system, :learning]
        push!(handler.degraded_components, component)
    end
    
    println("[FailoverHandler] Emergency mode active")
end

function exit_emergency_mode!(handler::FailoverHandler, state::OrchestratorState.OrchestratorState)::Bool
    if !handler.emergency_triggered
        return true
    end
    
    println("[FailoverHandler] Attempting to exit emergency mode...")
    
    if state.energy > 0.5f0 && length(handler.degraded_components) < 3
        handler.emergency_triggered = false
        handler.emergency_start_time = nothing
        empty!(handler.degraded_components)
        OrchestratorState.set_mode!(state, :recovery)
        OrchestratorState.set_failover_level!(state, 0)
        println("[FailoverHandler] Exited emergency mode")
        return true
    else
        println("[FailoverHandler] Cannot exit emergency mode")
        return false
    end
end

function get_recovery_status(handler::FailoverHandler)::Dict{String, Any}
    return Dict{String, Any}(
        "emergency_mode" => handler.emergency_triggered,
        "emergency_duration_seconds" => handler.emergency_start_time !== nothing ? 
            (now() - handler.emergency_start_time).value / 1000 : 0,
        "degraded_components" => collect(handler.degraded_components),
        "recovery_attempts" => Dict(k => v for (k, v) in handler.recovery_attempts)
    )
end

# ============================================================================
# INTERNAL FUNCTIONS
# ============================================================================

struct FailoverResponse
    new_mode::Symbol
    degraded_components::Set{Symbol}
    action::Symbol
    message::String
end

function classify_error(error::Exception)::ComponentError
    error_str = string(error)
    
    if occursin("IPC", error_str) || occursin("socket", lowercase(error_str))
        return ComponentError(:ipc, :ipc_failure, error_str, :critical, now())
    elseif occursin("memory", lowercase(error_str))
        return ComponentError(:memory, :resource_exhausted, error_str, :critical, now())
    elseif occursin("timeout", lowercase(error_str))
        return ComponentError(:cognitive_cycle, :timeout, error_str, :degraded, now())
    elseif occursin("goal", lowercase(error_str))
        return ComponentError(:goal_engine, :exception, error_str, :degraded, now())
    elseif occursin("plan", lowercase(error_str))
        return ComponentError(:planner, :exception, error_str, :degraded, now())
    else
        return ComponentError(:unknown, :exception, error_str, :warning, now())
    end
end

function determine_response(handler::FailoverHandler, error::ComponentError, state::OrchestratorState.OrchestratorState)::FailoverResponse
    if error.severity == :critical || handler.emergency_triggered ||
       state.energy < EMERGERGY_THRESHOLD || state.consecutive_errors >= CRITICAL_ERROR_THRESHOLD
        return FailoverResponse(
            :emergency,
            Set([:goal_engine, :planner, :dream_system, error.component]),
            :emergency,
            "Critical error: $(error.message)"
        )
    end
    
    if error.component in handler.degraded_components
        if get(handler.recovery_attempts, error.component, 0) >= MAX_RECOVERY_ATTEMPTS
            return FailoverResponse(
                :degraded,
                handler.degraded_components,
                :disable_component,
                "Component $(error.component) permanently degraded"
            )
        end
    end
    
    degraded = copy(handler.degraded_components)
    push!(degraded, error.component)
    
    if length(degraded) >= 4
        return FailoverResponse(
            :degraded,
            degraded,
            :reduce_frequency,
            "Multiple failures - reducing frequency"
        )
    end
    
    return FailoverResponse(
        :degraded,
        degraded,
        :retry,
        "Component $(error.component) degraded"
    )
end

function execute_response!(handler::FailoverHandler, response::FailoverResponse, state::OrchestratorState.OrchestratorState, error::ComponentError)
    println("[FailoverHandler] Executing: $(response.action) - $(response.message)")
    
    handler.degraded_components = response.degraded_components
    
    if response.action == :emergency
        enter_emergency_mode!(handler, state, response.message)
    elseif response.action == :reduce_frequency
        OrchestratorState.set_mode!(state, :recovery)
        OrchestratorState.set_failover_level!(state, 1, response.degraded_components)
    elseif response.action == :disable_component
        OrchestratorState.set_failover_level!(state, 1, response.degraded_components)
    elseif response.action == :retry
        attempt_recovery!(handler, error.component, state)
    end
end

function record_component_error!(handler::FailoverHandler, error::ComponentError)
    println("[FailoverHandler] Error from $(error.component): $(error.error_type)")
end

function can_attempt_recovery(handler::FailoverHandler, component::Symbol)::Bool
    attempts = get(handler.recovery_attempts, component, 0)
    if attempts >= MAX_RECOVERY_ATTEMPTS
        return false
    end
    
    last_time = get(handler.last_recovery_time, component, now() - Second(RECOVERY_COOLDOWN_SEC + 1))
    cooldown_remaining = RECOVERY_COOLDOWN_SEC - ((now() - last_time).value / 1000)
    
    return cooldown_remaining <= 0
end

function attempt_cycle_recovery!(handler::FailoverHandler, state::OrchestratorState.OrchestratorState)::Bool
    try
        empty!(state.sensory_buffer)
        if length(state.active_goals) > 5
            state.active_goals = state.active_goals[1:5]
        end
        empty!(state.cycle_times_history)
        return true
    catch e
        return false
    end
end

function default_recovery!(handler::FailoverHandler, component::Symbol, state::OrchestratorState.OrchestratorState)::Bool
    delete!(handler.degraded_components, component)
    return true
end

end # module
