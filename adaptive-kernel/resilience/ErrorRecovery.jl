"""
ErrorRecovery — Circuit breakers, retry logic, and fault tolerance for Itheris

Provides:
- Circuit breaker pattern
- Exponential backoff retry
- Fallback strategies
- Human escalation pathways
- Comprehensive error logging
"""

module ErrorRecovery

using Dates
using Logging
using Random

export
    # Types
    CircuitBreaker, RetryConfig, ErrorContext, RecoveryStrategy,
    # Circuit breaker
    CircuitState, circuit_call, reset_circuit!, get_circuit_status,
    # Retry
    with_retry, exponential_backoff, fixed_backoff,
    # Recovery
    with_fallback, with_recovery, escalate_to_human,
    # Monitoring
    ErrorMetrics, record_error, get_error_stats, reset_metrics,
    # Strategies
    default_recovery_strategy, conservative_recovery_strategy

@enum CircuitState closed open half_open

mutable struct CircuitBreaker
    name::String
    state::CircuitState
    failure_count::Int
    success_count::Int
    last_failure_time::Union{DateTime,Nothing}
    threshold::Int
    timeout_seconds::Float64
    half_open_max_calls::Int
    half_open_calls::Int
    cooldown_seconds::Float64
    on_state_change::Union{Function,Nothing}
end

mutable struct RetryConfig
    max_attempts::Int
    base_delay_seconds::Float64
    max_delay_seconds::Float64
    backoff_multiplier::Float64
    jitter::Bool
    retryable_exceptions::Vector{Type{<:Exception}}
    on_retry::Union{Function,Nothing}
end

struct ErrorContext
    operation::String
    timestamp::DateTime
    exception::Union{Exception,Nothing}
    stacktrace::Union{String,Nothing}
    context::Dict{String,Any}
    user_id::Union{UUID,Nothing}
    severity::Symbol  # :low, :medium, :high, :critical
end

struct RecoveryStrategy
    name::String
    retry_config::RetryConfig
    circuit_breaker::Union{CircuitBreaker,Nothing}
    fallback::Union{Function,Nothing}
    escalation_threshold::Int
    on_escalation::Union{Function,Nothing}
end

mutable struct ErrorMetrics
    total_errors::Int
    errors_by_type::Dict{String,Int}
    errors_by_operation::Dict{String,Int}
    circuit_breaks::Int
    retries_attempted::Int
    retries_succeeded::Int
    escalations::Int
    last_error_time::Union{DateTime,Nothing}
end

# ============================================================================
# CIRCUIT BREAKER
# ============================================================================

function CircuitBreaker(name::String; 
                     threshold::Int=5,
                     timeout_seconds::Float64=30.0,
                     cooldown_seconds::Float64=60.0,
                     half_open_max_calls::Int=3,
                     on_state_change::Union{Function,Nothing}=nothing)::CircuitBreaker
    CircuitBreaker(
        name,
        closed,
        0,
        0,
        nothing,
        threshold,
        timeout_seconds,
        half_open_max_calls,
        0,
        cooldown_seconds,
        on_state_change
    )
end

function circuit_call(cb::CircuitBreaker, operation::Function; 
                     args::Tuple=(), kwargs::NamedTuple=NamedTuple())
    
    # Check if circuit is open
    if cb.state == open
        if cb.last_failure_time !== nothing
            elapsed = Dates.value(now() - cb.last_failure_time) / 1000
            
            if elapsed < cb.cooldown_seconds
                error("Circuit breaker '$(cb.name)' is OPEN - service unavailable")
            else
                # Transition to half-open
                transition_state!(cb, half_open)
                cb.half_open_calls = 0
            end
        end
    end
    
    if cb.state == half_open
        cb.half_open_calls += 1
        if cb.half_open_calls > cb.half_open_max_calls
            error("Circuit breaker '$(cb.name)' - too many half-open calls")
        end
    end
    
    # Execute operation
    try
        result = operation(args...; kwargs...)
        
        # Record success
        record_success!(cb)
        
        return result
        
    catch e
        # Record failure
        record_failure!(cb)
        rethrow(e)
    end
end

function record_success!(cb::CircuitBreaker)
    cb.success_count += 1
    
    if cb.state == half_open
        # After successful calls in half-open, close the circuit
        if cb.half_open_calls >= cb.half_open_max_calls ÷ 2
            transition_state!(cb, closed)
        end
    end
    
    # Reset failure count on success
    cb.failure_count = 0
end

function record_failure!(cb::CircuitBreaker)
    cb.failure_count += 1
    cb.last_failure_time = now()
    
    if cb.state == closed && cb.failure_count >= cb.threshold
        transition_state!(cb, open)
    elseif cb.state == half_open
        # Any failure in half-open goes back to open
        transition_state!(cb, open)
    end
end

function transition_state!(cb::CircuitBreaker, new_state::CircuitState)
    old_state = cb.state
    cb.state = new_state
    
    if cb.on_state_change !== nothing
        try
            cb.on_state_change(cb.name, old_state, new_state)
        catch
            # Don't let callback errors break the circuit
        end
    end
    
    @warn "Circuit breaker state changed" name=cb.name from=old_state to=new_state
end

function reset_circuit!(cb::CircuitBreaker)
    cb.state = closed
    cb.failure_count = 0
    cb.success_count = 0
    cb.half_open_calls = 0
    cb.last_failure_time = nothing
end

function get_circuit_status(cb::CircuitBreaker)::Dict{String,Any}
    Dict(
        "name" => cb.name,
        "state" => cb.state,
        "failure_count" => cb.failure_count,
        "success_count" => cb.success_count,
        "threshold" => cb.threshold,
        "last_failure" => cb.last_failure_time === nothing ? nothing : string(cb.last_failure_time)
    )
end

# ============================================================================
# RETRY LOGIC
# ============================================================================

function RetryConfig(; max_attempts::Int=3,
                     base_delay_seconds::Float64=1.0,
                     max_delay_seconds::Float64=60.0,
                     backoff_multiplier::Float64=2.0,
                     jitter::Bool=true,
                     retryable_exceptions::Vector{Type{<:Exception}}=[Exception],
                     on_retry::Union{Function,Nothing}=nothing)::RetryConfig
    RetryConfig(
        max_attempts,
        base_delay_seconds,
        max_delay_seconds,
        backoff_multiplier,
        jitter,
        retryable_exceptions,
        on_retry
    )
end

function with_retry(operation::Function, config::RetryConfig; 
                   context::String="")::Any
    
    last_exception = nothing
    
    for attempt in 1:config.max_attempts
        try
            return operation()
            
        catch e
            last_exception = e
            
            # Check if exception is retryable
            is_retryable = any(t -> isa(e, t), config.retryable_exceptions)
            
            if !is_retryable
                @debug "Non-retryable exception" exception=e
                rethrow(e)
            end
            
            # Don't retry on last attempt
            if attempt == config.max_attempts
                @warn "Max retry attempts reached" context=context attempts=config.max_attempts
                rethrow(e)
            end
            
            # Calculate delay
            delay = exponential_backoff(
                attempt,
                config.base_delay_seconds,
                config.max_delay_seconds,
                config.backoff_multiplier,
                config.jitter
            )
            
            @info "Retrying after error" attempt=attempt context=context delay=delay exception=summary(e)
            
            # Call retry callback
            if config.on_retry !== nothing
                try
                    config.on_retry(attempt, e, delay)
                catch
                end
            end
            
            sleep(delay)
        end
    end
    
    # Should never reach here
    rethrow(last_exception)
end

function exponential_backoff(attempt::Int, 
                            base_delay::Float64,
                            max_delay::Float64,
                            multiplier::Float64,
                            jitter::Bool)::Float64
    
    # Calculate base delay with exponential increase
    delay = base_delay * (multiplier ^ (attempt - 1))
    
    # Cap at max delay
    delay = min(delay, max_delay)
    
    # Add jitter to avoid thundering herd
    if jitter
        delay = delay * (0.5 + rand())  # 50-150% of calculated delay
    end
    
    delay
end

function fixed_backoff(attempt::Int, fixed_delay::Float64; jitter::Bool=true)::Float64
    delay = fixed_delay
    if jitter
        delay = delay * (0.5 + rand())
    end
    delay
end

# ============================================================================
# RECOVERY STRATEGIES
# ============================================================================

function with_fallback(operation::Function, fallback::Function; 
                      fallback_exceptions::Vector{Type{<:Exception}}=[Exception])::Any
    try
        return operation()
    catch e
        if any(t -> isa(e, t), fallback_exceptions)
            @info "Using fallback due to error" exception=summary(e)
            return fallback()
        else
            rethrow(e)
        end
    end
end

function with_recovery(operation::Function, 
                      strategy::RecoveryStrategy;
                      context::ErrorContext=nothing)::Any
    
    # First, try with circuit breaker if available
    wrapped_operation = if strategy.circuit_breaker !== nothing
        () -> circuit_call(strategy.circuit_breaker, operation)
    else
        operation
    end
    
    # Then, try with retry
    try
        return with_retry(wrapped_operation, strategy.retry_config; 
                        context=context.operation)
    catch e
        # Retry exhausted, try fallback
        if strategy.fallback !== nothing
            @info "Using fallback after retries exhausted" context=context.operation
            return strategy.fallback()
        end
        
        # Check if we should escalate
        if strategy.escalation_threshold > 0
            escalate_to_human(context, strategy.on_escalation)
        end
        
        rethrow(e)
    end
end

function default_recovery_strategy(name::String="default")::RecoveryStrategy
    cb = CircuitBreaker(name; threshold=5, cooldown_seconds=30.0)
    retry = RetryConfig(; max_attempts=3, base_delay_seconds=1.0)
    
    RecoveryStrategy(
        name,
        retry,
        cb,
        nothing,
        3,
        nothing
    )
end

function conservative_recovery_strategy(name::String="conservative")::RecoveryStrategy
    cb = CircuitBreaker(name; threshold=3, cooldown_seconds=120.0)
    retry = RetryConfig(; 
        max_attempts=5, 
        base_delay_seconds=2.0,
        max_delay_seconds=300.0,
        backoff_multiplier=2.0
    )
    
    RecoveryStrategy(
        name,
        retry,
        cb,
        nothing,
        5,
        nothing
    )
end

# ============================================================================
# HUMAN ESCALATION
# ============================================================================

function escalate_to_human(context::ErrorContext, 
                        callback::Union{Function,Nothing}=nothing)::Bool
    
    escalation_msg = """
    ESCALATION REQUIRED
    
    Operation: $(context.operation)
    Time: $(context.timestamp)
    User: $(context.user_id !== nothing ? string(context.user_id) : "system")
    Severity: $(context.severity)
    
    Exception: $(context.exception !== nothing ? string(context.exception) : "unknown")
    
    Context:
    $(join(["  $k: $v" for (k,v) in context.context], "\n"))
    """
    
    @error escalation_msg
    
    # Call escalation callback
    if callback !== nothing
        try
            callback(context)
            return true
        catch e
            @error "Escalation callback failed" error=e
            return false
        end
    end
    
    # Default: write to escalation log
    escalation_log = joinpath(@__DIR__, "..", "logs", "escalations.log")
    mkpath(dirname(escalation_log))
    
    open(escalation_log, "a") do f
        println(f, "=== Escalation at $(now()) ===")
        println(f, escalation_msg)
        println(f, "")
    end
    
    true
end

function summary(e::Exception)::String
    "$(typeof(e)): $(string(e))"
end

# ============================================================================
# ERROR METRICS
# ============================================================================

function ErrorMetrics()::ErrorMetrics
    ErrorMetrics(
        0,
        Dict{String,Int}(),
        Dict{String,Int}(),
        0,
        0,
        0,
        0,
        nothing
    )
end

function record_error(metrics::ErrorMetrics, ctx::ErrorContext)
    metrics.total_errors += 1
    metrics.last_error_time = ctx.timestamp
    
    error_type = ctx.exception !== nothing ? string(typeof(ctx.exception)) : "unknown"
    metrics.errors_by_type[error_type] = get(metrics.errors_by_type, error_type, 0) + 1
    
    metrics.errors_by_operation[ctx.operation] = get(metrics.errors_by_operation, ctx.operation, 0) + 1
end

function get_error_stats(metrics::ErrorMetrics)::Dict{String,Any}
    Dict(
        "total_errors" => metrics.total_errors,
        "errors_by_type" => metrics.errors_by_type,
        "errors_by_operation" => metrics.errors_by_operation,
        "circuit_breaks" => metrics.circuit_breaks,
        "retries_attempted" => metrics.retries_attempted,
        "retries_succeeded" => metrics.retries_succeeded,
        "escalations" => metrics.escalations,
        "last_error" => metrics.last_error_time === nothing ? nothing : string(metrics.last_error_time)
    )
end

function reset_metrics(metrics::ErrorMetrics)
    metrics.total_errors = 0
    empty!(metrics.errors_by_type)
    empty!(metrics.errors_by_operation)
    metrics.circuit_breaks = 0
    metrics.retries_attempted = 0
    metrics.retries_succeeded = 0
    metrics.escalations = 0
    metrics.last_error_time = nothing
end

# ============================================================================
# BATCH OPERATIONS WITH RECOVERY
# ============================================================================

function batch_with_recovery(items::Vector{Any}, operation::Function,
                           strategy::RecoveryStrategy;
                           continue_on_error::Bool=true,
                           error_handler::Union{Function,Nothing}=nothing)::Vector{Any}
    
    results = Any[]
    errors = Dict{Int,Exception}()
    
    for (i, item) in enumerate(items)
        try
            result = with_recovery(() -> operation(item), strategy)
            push!(results, result)
        catch e
            if !continue_on_error
                rethrow(e)
            end
            
            errors[i] = e
            push!(results, nothing)
            
            if error_handler !== nothing
                try
                    error_handler(i, item, e)
                catch
                end
            end
        end
    end
    
    if !isempty(errors)
        @warn "Batch operation had errors" error_count=length(errors) total=length(items)
    end
    
    results
end

# ============================================================================
# HEALTH CHECKS
# ============================================================================

function health_check(operation::Function; 
                     timeout_seconds::Float64=5.0,
                     healthy_threshold::Int=2,
                     unhealthy_threshold::Int=3)::Symbol
    
    # Simple health check
    try
        # Would use timeout mechanism in practice
        operation()
        return :healthy
    catch e
        @warn "Health check failed" error=e
        return :unhealthy
    end
end

end # module ErrorRecovery
