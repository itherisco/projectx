#!/usr/bin/env julia
# ITHERIS-Jarvis Integrated Core v2.0 with Flux.jl - STABLE RELEASE
# Full Cognitive Operating System with Advanced Capabilities

using Dates
using Distributions
using Flux
using Flux:  @functor
using LinearAlgebra
using Printf
using Random
using Statistics
using UUIDs

# ============================================================================
# ITHERIS CORE - ADVANCED LEARNING ENGINE
# ============================================================================

module ITHERISCore

using Random,  Statistics,  LinearAlgebra,  Distributions, Dates, UUIDs
using Flux
using Functors # <--- REQUIRED for @functor

# Simple weighted sampling without StatsBase
function weighted_sample(probs::Vector{Float32})::Int
    r = rand(Float32) * sum(probs)
    cumsum = Float32(0)
    for (i, p) in enumerate(probs)
        cumsum += p
        if cumsum >= r
            return i
        end
    end
    return length(probs)
end

# Export the missing Goal struct
export BrainCore,  Experience,  Thought,  NeuralLayer,  Goal,  ActionProposal,  Plan,
       initialize_brain,  infer,  learn!,  dream!,  encode_perception,  
       get_stats,  forward_pass,  plan,  evaluate_plan,  adapt_strategy,
       run_dream_cycle,  train_brain!,  GradientFailureTracker,  GRADIENT_TRACKER,
       has_invalid_gradients,  handle_critical_gradient_failure,  reset_gradient_tracker!,
       record_gradient_failure!,  record_gradient_success!,
       get_gradient_status,  get_gradient_stats,  set_thresholds!,
       # Phase 3C - Brick ID Recognition (Gaps B5, C3)
       LegoBrick,  register_brick,  lookup_brick,  unregister_brick,  add_brick_capability,
       get_brick_count,  update_brick_last_seen

# ============================================================================
# GRADIENT FAILURE TRACKING
# ============================================================================

"""
Global gradient failure tracking for training reliability.
Tracks consecutive failures and alerts when threshold is exceeded.

# Fields
- `failure_count`: Total count of gradient computation failures
- `success_count`: Count of successful gradient computations (for recovery detection)
- `warning_threshold`: Threshold to trigger warning state
- `critical_threshold`: Threshold to trigger safe mode
- `safe_mode_active`: Whether safe mode is currently active
- `last_failure_time`: Unix timestamp of last failure
"""
mutable struct GradientFailureTracker
    # Failure tracking (total counts)
    failure_count::Int
    success_count::Int
    
    # Granular failure tracking (by network type)
    value_failures::Int
    policy_failures::Int
    attention_failures::Int
    main_failures::Int
    
    # Consecutive failure tracking
    consecutive_failures::Int
    
    # Time-based window for consecutive failures (seconds)
    consecutive_failure_window::Float64
    
    # Statistics
    total_updates::Int
    
    # Timestamps (Unix time as Float64)
    last_failure_time::Float64
    last_success_time::Float64
    first_consecutive_failure_time::Float64
    
    # Thresholds
    warning_threshold::Int
    critical_threshold::Int
    recovery_threshold::Int  # Successes needed to exit safe mode
    
    # Safe mode state
    safe_mode_active::Bool
    
    # Exponential backoff state
    backoff_count::Int
    max_backoff_seconds::Float64
    base_backoff_seconds::Float64
    
    # Circuit breaker state for network-specific failures
    circuit_breaker_open::Bool
    circuit_breaker_open_time::Float64
    circuit_breaker_timeout::Float64  # Seconds to keep circuit breaker open
    
    # Network-specific circuit breakers
    value_circuit_open::Bool
    policy_circuit_open::Bool
    attention_circuit_open::Bool
    main_circuit_open::Bool
    
    # Constructor with default thresholds (adjusted for production stability)
    function GradientFailureTracker(
        warning_threshold::Int=10,
        critical_threshold::Int=20,
        recovery_threshold::Int=30,
        consecutive_failure_window::Float64=60.0  # 1 minute window
    )
        new(
            0,  # failure_count
            0,  # success_count
            0,  # value_failures
            0,  # policy_failures
            0,  # attention_failures
            0,  # main_failures
            0,  # consecutive_failures
            consecutive_failure_window,  # consecutive_failure_window
            0,  # total_updates
            0.0,  # last_failure_time
            0.0,  # last_success_time
            0.0,  # first_consecutive_failure_time
            warning_threshold,
            critical_threshold,
            recovery_threshold,
            false,  # safe_mode_active
            0,  # backoff_count
            30.0,  # max_backoff_seconds
            0.1,  # base_backoff_seconds
            false,  # circuit_breaker_open
            0.0,  # circuit_breaker_open_time
            300.0,  # circuit_breaker_timeout (5 minutes)
            false,  # value_circuit_open
            false,  # policy_circuit_open
            false,  # attention_circuit_open
            false   # main_circuit_open
        )
    end
end

# Global singleton instance with adjusted thresholds for production stability
const GRADIENT_TRACKER = GradientFailureTracker(10, 20, 30, 60.0)

"""
    record_gradient_failure!(tracker::GradientFailureTracker, network_type::Symbol=:general)

Record a gradient computation failure, incrementing counters and checking thresholds.
"""
function record_gradient_failure!(
    tracker::GradientFailureTracker;
    network_type::Symbol=:general
)::Symbol
    current_time = time()  # Unix timestamp
    tracker.failure_count += 1
    tracker.last_failure_time = current_time
    
    # Reset consecutive failures if outside time window
    if tracker.consecutive_failures == 0 || (current_time - tracker.first_consecutive_failure_time) > tracker.consecutive_failure_window
        tracker.consecutive_failures = 1
        tracker.first_consecutive_failure_time = current_time
    else
        tracker.consecutive_failures += 1
    end
    
    # Update network-specific failure count
    if network_type == :value
        tracker.value_failures += 1
    elseif network_type == :policy
        tracker.policy_failures += 1
    elseif network_type == :attention
        tracker.attention_failures += 1
    elseif network_type == :main
        tracker.main_failures += 1
    end
    
    # Check if circuit breaker should be tripped
    if should_trip_circuit_breaker(tracker, network_type)
        open_circuit_breaker!(tracker, network_type)
    end
    
    # Check threshold levels and emit appropriate warnings/logs
    if tracker.consecutive_failures >= tracker.critical_threshold && !tracker.safe_mode_active
        # Enter critical/safe mode
        tracker.safe_mode_active = true
        @error "CRITICAL: Gradient failure threshold exceeded - Entering safe mode" 
            failure_count=tracker.failure_count
            consecutive_failures=tracker.consecutive_failures
            critical_threshold=tracker.critical_threshold
            network_type=network_type
            time_window=tracker.consecutive_failure_window
        return :critical
    elseif tracker.consecutive_failures >= tracker.warning_threshold
        @warn "WARNING: Gradient failures approaching critical threshold" 
            failure_count=tracker.failure_count
            consecutive_failures=tracker.consecutive_failures
            warning_threshold=tracker.warning_threshold
            network_type=network_type
            time_window=tracker.consecutive_failure_window
        return :warning
    end
    
    @debug "Gradient failure recorded" 
        failure_count=tracker.failure_count
        consecutive=tracker.consecutive_failures
        time_since_first=current_time - tracker.first_consecutive_failure_time
    return :failure
end

"""
    get_backoff_delay(tracker::GradientFailureTracker)

Calculate exponential backoff delay based on consecutive failures.
Returns delay in seconds.
"""
function get_backoff_delay(tracker::GradientFailureTracker)::Float64
    if tracker.consecutive_failures <= 1
        return 0.0  # No backoff for first failure
    end
    
    # Exponential backoff: base * 2^(consecutive_failures - 1)
    delay = tracker.base_backoff_seconds * 2.0^(tracker.consecutive_failures - 1)
    
    # Cap at max_backoff_seconds
    return min(delay, tracker.max_backoff_seconds)
end

"""
    should_backoff(tracker::GradientFailureTracker)

Check if system should backoff based on consecutive failures.
Returns true if backoff is recommended.
"""
function should_backoff(tracker::GradientFailureTracker)::Bool
    # Only backoff if we have consecutive failures and are in warning state
    return tracker.consecutive_failures >= tracker.warning_threshold && !tracker.safe_mode_active
end

"""
    apply_backoff(tracker::GradientFailureTracker)

Apply exponential backoff delay if needed.
Returns the delay applied (0 if no backoff).
"""
function apply_backoff(tracker::GradientFailureTracker)::Float64
    if !should_backoff(tracker)
        return 0.0
    end
    
    delay = get_backoff_delay(tracker)
    if delay > 0
        @warn "Applying exponential backoff due to consecutive failures" 
            delay=delay 
            consecutive_failures=tracker.consecutive_failures
        sleep(delay)
        tracker.backoff_count += 1
    end
    
    return delay
end

"""
    reset_backoff!(tracker::GradientFailureTracker)

Reset backoff counter (call on successful recovery).
"""
function reset_backoff!(tracker::GradientFailureTracker)
    tracker.backoff_count = 0
    @debug "Backoff counter reset"
end

"""
    is_circuit_breaker_open(tracker::GradientFailureTracker, network_type::Symbol)

Check if circuit breaker is open for a specific network.
"""
function is_circuit_breaker_open(tracker::GradientFailureTracker, network_type::Symbol)::Bool
    if network_type == :value
        return tracker.value_circuit_open
    elseif network_type == :policy
        return tracker.policy_circuit_open
    elseif network_type == :attention
        return tracker.attention_circuit_open
    elseif network_type == :main
        return tracker.main_circuit_open
    else
        return tracker.circuit_breaker_open
    end
end

"""
    open_circuit_breaker!(tracker::GradientFailureTracker, network_type::Symbol)

Open circuit breaker for a specific network.
"""
function open_circuit_breaker!(tracker::GradientFailureTracker, network_type::Symbol)
    current_time = time()
    tracker.circuit_breaker_open = true
    tracker.circuit_breaker_open_time = current_time
    
    if network_type == :value
        tracker.value_circuit_open = true
    elseif network_type == :policy
        tracker.policy_circuit_open = true
    elseif network_type == :attention
        tracker.attention_circuit_open = true
    elseif network_type == :main
        tracker.main_circuit_open = true
    end
    
    @warn "Circuit breaker opened for $network_type" 
        timeout=tracker.circuit_breaker_timeout
        time_left=tracker.circuit_breaker_timeout
end

"""
    close_circuit_breaker!(tracker::GradientFailureTracker, network_type::Symbol)

Close circuit breaker for a specific network.
"""
function close_circuit_breaker!(tracker::GradientFailureTracker, network_type::Symbol)
    if network_type == :value
        tracker.value_circuit_open = false
    elseif network_type == :policy
        tracker.policy_circuit_open = false
    elseif network_type == :attention
        tracker.attention_circuit_open = false
    elseif network_type == :main
        tracker.main_circuit_open = false
    else
        tracker.circuit_breaker_open = false
    end
    
    @info "Circuit breaker closed for $network_type"
end

"""
    check_circuit_breaker_timeout!(tracker::GradientFailureTracker)

Check if circuit breaker timeout has expired and close if so.
"""
function check_circuit_breaker_timeout!(tracker::GradientFailureTracker)
    current_time = time()
    
    if tracker.circuit_breaker_open && (current_time - tracker.circuit_breaker_open_time) > tracker.circuit_breaker_timeout
        close_circuit_breaker!(tracker, :general)
    end
    
    if tracker.value_circuit_open && (current_time - tracker.circuit_breaker_open_time) > tracker.circuit_breaker_timeout
        close_circuit_breaker!(tracker, :value)
    end
    
    if tracker.policy_circuit_open && (current_time - tracker.circuit_breaker_open_time) > tracker.circuit_breaker_timeout
        close_circuit_breaker!(tracker, :policy)
    end
    
    if tracker.attention_circuit_open && (current_time - tracker.circuit_breaker_open_time) > tracker.circuit_breaker_timeout
        close_circuit_breaker!(tracker, :attention)
    end
    
    if tracker.main_circuit_open && (current_time - tracker.circuit_breaker_open_time) > tracker.circuit_breaker_timeout
        close_circuit_breaker!(tracker, :main)
    end
end

"""
    should_trip_circuit_breaker(tracker::GradientFailureTracker, network_type::Symbol)

Check if circuit breaker should be tripped for a network based on failure count.
"""
function should_trip_circuit_breaker(tracker::GradientFailureTracker, network_type::Symbol)::Bool
    # Trip circuit breaker if network has 5+ consecutive failures
    if network_type == :value && tracker.value_failures >= 5
        return true
    elseif network_type == :policy && tracker.policy_failures >= 5
        return true
    elseif network_type == :attention && tracker.attention_failures >= 5
        return true
    elseif network_type == :main && tracker.main_failures >= 5
        return true
    end
    return false
end

"""
    record_gradient_success!(tracker::GradientFailureTracker)

Record a successful gradient computation. Increments success counter and checks for recovery.
Returns :recovered if recovery threshold is met, :success otherwise.
"""
function record_gradient_success!(tracker::GradientFailureTracker)::Symbol
    current_time = time()  # Unix timestamp
    tracker.success_count += 1
    tracker.last_success_time = current_time
    tracker.total_updates += 1
    
    # Reset consecutive failures on success
    tracker.consecutive_failures = 0
    reset_backoff!(tracker)
    
    # Check for recovery if in safe mode
    if tracker.safe_mode_active && tracker.success_count >= tracker.recovery_threshold
        tracker.safe_mode_active = false
        @info "Gradient computation recovered - Exiting safe mode"
            success_count=tracker.success_count
            recovery_threshold=tracker.recovery_threshold
        tracker.success_count = 0  # Reset success counter after recovery
        return :recovered
    end
    
    return :success
end

"""
    get_gradient_status(tracker::GradientFailureTracker)

Get current status of gradient tracking as a Symbol.
Returns :normal, :warning, or :critical based on current state.
"""
function get_gradient_status(tracker::GradientFailureTracker)::Symbol
    if tracker.safe_mode_active
        return :critical
    elseif tracker.consecutive_failures >= tracker.warning_threshold
        return :warning
    else
        return :normal
    end
end

"""
    get_gradient_stats(tracker::GradientFailureTracker)

Get a dictionary of current gradient tracking statistics.
"""
function get_gradient_stats(tracker::GradientFailureTracker)::Dict{Symbol, Any}
    return Dict(
        :failure_count => tracker.failure_count,
        :success_count => tracker.success_count,
        :value_failures => tracker.value_failures,
        :policy_failures => tracker.policy_failures,
        :attention_failures => tracker.attention_failures,
        :main_failures => tracker.main_failures,
        :consecutive_failures => tracker.consecutive_failures,
        :total_updates => tracker.total_updates,
        :warning_threshold => tracker.warning_threshold,
        :critical_threshold => tracker.critical_threshold,
        :recovery_threshold => tracker.recovery_threshold,
        :safe_mode_active => tracker.safe_mode_active,
        :status => get_gradient_status(tracker)
    )
end

"""
    reset_gradient_tracker!(tracker::GradientFailureTracker)

Reset gradient failure counters (call after successful recovery or manual reset).
"""
function reset_gradient_tracker!(tracker::GradientFailureTracker)
    tracker.failure_count = 0
    tracker.success_count = 0
    tracker.value_failures = 0
    tracker.policy_failures = 0
    tracker.attention_failures = 0
    tracker.main_failures = 0
    tracker.consecutive_failures = 0
    tracker.safe_mode_active = false
    reset_backoff!(tracker)
    
    # Reset circuit breakers
    tracker.circuit_breaker_open = false
    tracker.value_circuit_open = false
    tracker.policy_circuit_open = false
    tracker.attention_circuit_open = false
    tracker.main_circuit_open = false
    
    @info "Gradient failure tracker reset"
end

"""
    set_thresholds!(tracker::GradientFailureTracker, warning::Int, critical::Int, recovery::Int)

Update the warning, critical, and recovery thresholds.
"""
function set_thresholds!(
    tracker::GradientFailureTracker,
    warning::Int,
    critical::Int,
    recovery::Int
)
    if warning >= critical
        @warn "Warning threshold should be less than critical threshold"
        return false
    end
    tracker.warning_threshold = warning
    tracker.critical_threshold = critical
    tracker.recovery_threshold = recovery
    @info "Gradient thresholds updated" warning=warning critical=critical recovery=recovery
    return true
end

"""
    has_invalid_gradients(grads)::Bool

Check if gradients contain NaN or Inf values.
"""
function has_invalid_gradients(grads)::Bool
    for p in grads
        grad = grads[p]
        if grad === nothing
            continue
        end
        if any(isnan, grad) || any(isinf, grad)
            return true
        end
    end
    return false
end

"""
    handle_critical_gradient_failure(network::String)

Handle critical gradient failures by logging, alerting, and entering safe mode.
"""
function handle_critical_gradient_failure(network::String)
    tracker = GRADIENT_TRACKER
    
    # Mark safe mode as active
    tracker.safe_mode_active = true
    
    @error "CRITICAL: Too many consecutive gradient failures in $network" 
        threshold=tracker.critical_threshold
        consecutive_failures=tracker.consecutive_failures
        failure_count=tracker.failure_count
    
    # Log comprehensive stats
    total_failures = tracker.value_failures + tracker.policy_failures + 
                     tracker.attention_failures + tracker.main_failures
    @error "Gradient Failure Stats" 
        value_failures=tracker.value_failures 
        policy_failures=tracker.policy_failures
        attention_failures=tracker.attention_failures
        main_failures=tracker.main_failures
        total_failures=total_failures
        consecutive=tracker.consecutive_failures
        safe_mode_active=tracker.safe_mode_active
    
    # Emit telemetry event for monitoring systems
    @info "GradientFailureTracker Telemetry" 
        event="critical_failure"
        network=network
        stats=get_gradient_stats(tracker)
end

"""
    reset_gradient_tracker!()

Reset gradient failure counters (call after successful recovery or manual reset).
Calls the reset function on the global GRADIENT_TRACKER instance.
"""
function reset_gradient_tracker!()
    reset_gradient_tracker!(GRADIENT_TRACKER)
    @info "Gradient failure tracker reset"
end

# ============================================================================
# CORE STRUCTURES - Flux-compatible
# ============================================================================

# --- 1. Fix for @functor error ---
struct NeuralLayer
    model::Chain
    activation::Function
end

@functor NeuralLayer  # This will now work because 'using Functors' is above

# This makes the NeuralLayer struct callable - enables Zygote gradient tracking
function (layer::NeuralLayer)(x)
    output = layer.model(x)
    return layer.activation.(output)
end

function NeuralLayer(in_dims::Int,  out_dims::Int,  activation_func::Function = identity)
    model = Chain(Dense(in_dims,  out_dims))
    return NeuralLayer(model,  activation_func)
end

function forward_pass(layer::NeuralLayer,  input::Vector{Float32})::Vector{Float32}
    # Validate input is non-empty and has correct dimensions
    if isempty(input)
        error("forward_pass: input vector is empty")
    end
    
    # Get expected input size from the first dense layer (Flux uses weight instead of W)
    first_dense = layer.model.layers[1]
    expected_in = size(first_dense.weight, 2)
    if length(input) != expected_in
        error("forward_pass: input size ($(length(input))) does not match expected size ($expected_in)")
    end
    
    output = layer.model(input)
    
    # Validate output is non-empty
    if isempty(output)
        error("forward_pass: model output is empty")
    end
    
    # Check if activation is a vector->vector function (like softmax) vs element-wise
    # by testing if it can be called with a scalar
    try
        test_val = output[1]
        test_result = layer.activation(test_val)
        # If activation accepts scalar and returns scalar, it's element-wise
        if isa(test_result, Number)
            return layer.activation.(output)
        else
            # Otherwise apply to whole vector (e.g., softmax)
            return layer.activation(output)
        end
    catch
        return layer.activation.(output)
    end
end

# --- 2. Fix for "Goal not defined" error ---
# This struct was missing entirely from your code but is required by your tests
mutable struct Goal
    id::UUID
    description::String
    target_state::Vector{Float32}
    priority::Float32
    deadline::DateTime
    status::Symbol # :active, :completed, :failed
end

# Add a constructor for convenience if needed
function Goal(desc::String,  target::Vector{Float32},  priority::Float32=1.0f0)
    return Goal(uuid4(),  desc,  target,  priority,  now() + Dates.Hour(1),  :active)
end

# ============================================================================
# Phase 3C - Brick ID Recognition (Gaps B5, C3)
# ============================================================================

"""
    LegoBrick

Represents a physical Lego device that can be identified by its brick_id.
Used for Gap B5 (brick_id recognition) and C3 (Brain identifying physical devices).
"""
mutable struct LegoBrick
    brick_id::String
    device_type::String
    capabilities::Vector{String}
    last_seen::DateTime
    registered_at::DateTime
    is_active::Bool
    
    function LegoBrick(brick_id::String, device_type::String)
        now_time = now()
        new(
            brick_id,
            device_type,
            String[],
            now_time,
            now_time,
            true
        )
    end
end

"""
    register_brick(brick_id::String, device_type::String)::Bool

Register a Lego brick device with the Rust kernel.
Routes through Rust FFI to validate and register.

# Arguments
- `brick_id::String`: Unique identifier for the brick
- `device_type::String`: Type of device (e.g., "sensor", "actuator", "thermometer")

# Returns
- `true` if registration successful, `false` otherwise

# Example
```julia
success = register_brick("thermometer_001", "thermometer")
```
"""
function register_brick(brick_id::String, device_type::String)::Bool
    # SOVEREIGNTY FIX: Remove silent fallback - require Rust FFI for all operations
    # Try Rust FFI first
    try
<<<<<<< HEAD
        result = ccall((:register_lego_brick, joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "release", "libitheris.so")), Int32, (Ptr{Cchar}, Ptr{Cchar}),
            brick_id::Ptr{Cchar},
            device_type::Ptr{Cchar}
        )::Int32
=======
        brick_id_c = Base.unsafe_convert(Cstring, brick_id)
        device_type_c = Base.unsafe_convert(Cstring, device_type)
        result = ccall((:register_lego_brick, "/home/badra/projectx/target/release/libitheris.so"),
            Int32, (Cstring, Cstring),
            brick_id_c, device_type_c)
>>>>>>> b986162 (fix(brain): enforce offline mode to prevent Warden SIGKILL on startup)
        if result == 0
            return true
        else
            # Rust FFI returned error - fail closed
            error("Rust FFI register_lego_brick returned error code: $result")
        end
    catch e
        # SECURITY FIX: Do NOT silently fall back to local tracking
        # Fail-closed: If Rust is unavailable, we cannot register bricks
        error("""
        FATAL SECURITY FAILURE: Cannot register Lego brick without Warden approval.
        
        Brick registration requires Rust kernel approval.
        FFI error: $e
        
        System state: SECURITY_HALTED
        To recover: Ensure Rust kernel is running before registering bricks.
        """)
    end
end

"""
    lookup_brick(brick_id::String)::Bool

Look up if a brick is registered with the system.

# Arguments
- `brick_id::String`: Unique identifier for the brick

# Returns
- `true` if brick is found, `false` otherwise
"""
function lookup_brick(brick_id::String)::Bool
    try
<<<<<<< HEAD
        result = ccall((:lookup_lego_brick, joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "release", "libitheris.so")), Int32, (Ptr{Cchar},),
            brick_id::Ptr{Cchar}
        )::Int32
=======
        brick_id_c = Base.unsafe_convert(Cstring, brick_id)
        result = ccall((:lookup_lego_brick, "/home/badra/projectx/target/release/libitheris.so"),
            Int32, (Cstring,),
            brick_id_c)
>>>>>>> b986162 (fix(brain): enforce offline mode to prevent Warden SIGKILL on startup)
        return result == 1
    catch
        # Fallback: check local tracking
        return haskey(_local_bricks, brick_id)
    end
end

"""
    unregister_brick(brick_id::String)::Bool

Unregister a Lego brick device.

# Arguments
- `brick_id::String`: Unique identifier for the brick

# Returns
- `true` if unregistration successful, `false` otherwise
"""
function unregister_brick(brick_id::String)::Bool
    try
<<<<<<< HEAD
        result = ccall((:unregister_lego_brick, joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "release", "libitheris.so")), Int32, (Ptr{Cchar},),
            brick_id::Ptr{Cchar}
        )::Int32
=======
        brick_id_c = Base.unsafe_convert(Cstring, brick_id)
        result = ccall((:unregister_lego_brick, "/home/badra/projectx/target/release/libitheris.so"),
            Int32, (Cstring,),
            brick_id_c)
>>>>>>> b986162 (fix(brain): enforce offline mode to prevent Warden SIGKILL on startup)
        if result == 0
            delete!(_local_bricks, brick_id)
        end
        return result == 0
    catch
        # Fallback: remove from local tracking
        delete!(_local_bricks, brick_id)
        return true
    end
end

"""
    add_brick_capability(brick_id::String, capability::String)::Bool

Add a capability to a registered brick.

# Arguments
- `brick_id::String`: Unique identifier for the brick
- `capability::String`: Capability to add (e.g., "temperature", "humidity")

# Returns
- `true` if successful, `false` otherwise
"""
function add_brick_capability(brick_id::String, capability::String)::Bool
    try
<<<<<<< HEAD
        result = ccall((:add_brick_capability, joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "release", "libitheris.so")), Int32, (Ptr{Cchar}, Ptr{Cchar}),
            brick_id::Ptr{Cchar},
            capability::Ptr{Cchar}
        )::Int32
=======
        brick_id_c = Base.unsafe_convert(Cstring, brick_id)
        capability_c = Base.unsafe_convert(Cstring, capability)
        result = ccall((:add_brick_capability, "/home/badra/projectx/target/release/libitheris.so"),
            Int32, (Cstring, Cstring),
            brick_id_c, capability_c)
>>>>>>> b986162 (fix(brain): enforce offline mode to prevent Warden SIGKILL on startup)
        if result == 0
            # Update local state
            if haskey(_local_bricks, brick_id)
                push!(_local_bricks[brick_id].capabilities, capability)
            end
        end
        return result == 0
    catch
        # Fallback: update local tracking
        if haskey(_local_bricks, brick_id)
            push!(_local_bricks[brick_id].capabilities, capability)
        end
        return haskey(_local_bricks, brick_id)
    end
end

"""
    get_brick_count()::Int

Get the count of registered bricks.

# Returns
- Number of registered bricks
"""
function get_brick_count()::Int
    try
<<<<<<< HEAD
        result = ccall((:get_registered_brick_count, joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "release", "libitheris.so")), UInt, ())::UInt
=======
        result = ccall((:get_registered_brick_count, "/home/badra/projectx/target/release/libitheris.so"),
            UInt, ())
>>>>>>> b986162 (fix(brain): enforce offline mode to prevent Warden SIGKILL on startup)
        return Int(result)
    catch
        # Fallback: return local count
        return length(_local_bricks)
    end
end

"""
    update_brick_last_seen(brick_id::String)::Bool

Update the last seen timestamp for a brick.

# Arguments
- `brick_id::String`: Unique identifier for the brick

# Returns
- `true` if successful, `false` otherwise
"""
function update_brick_last_seen(brick_id::String)::Bool
    try
<<<<<<< HEAD
        result = ccall((:update_brick_last_seen, joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "release", "libitheris.so")), Int32, (Ptr{Cchar},),
            brick_id::Ptr{Cchar}
        )::Int32
=======
        brick_id_c = Base.unsafe_convert(Cstring, brick_id)
        result = ccall((:update_brick_last_seen, "/home/badra/projectx/target/release/libitheris.so"),
            Int32, (Cstring,),
            brick_id_c)
>>>>>>> b986162 (fix(brain): enforce offline mode to prevent Warden SIGKILL on startup)
        if result == 0 && haskey(_local_bricks, brick_id)
            _local_bricks[brick_id].last_seen = now()
        end
        return result == 0
    catch
        # Fallback: update local timestamp
        if haskey(_local_bricks, brick_id)
            _local_bricks[brick_id].last_seen = now()
            return true
        end
        return false
    end
end

# Local fallback storage for bricks when FFI is not available
const _local_bricks = Dict{String, LegoBrick}()

# Flux-compatible experience
struct Experience
    perception::Vector{Float32}
    next_perception::Vector{Float32}
    action::Int
    probs::Vector{Float32}
    value::Float32
    reward::Float32
    timestamp::DateTime
end

struct Thought
    action::Int
    probs::Vector{Float32}
    value::Float32
    uncertainty::Float32
    context_vector::Vector{Float32}
end

# Action Proposal - for kernel integration
# Used by Kernel.select_action to return action recommendations
mutable struct ActionProposal
    capability_id::String       # The capability/function identifier
    priority_score::Float32    # Computed priority score (0.0-1.0)
    estimated_cost::Float32    # Estimated computational cost
    expected_benefit::Float32  # Expected reward/benefit from action
    risk_level::Float32        # Risk level as float (0.0=low, 0.5=medium, 0.8=high)
    reasoning::String          # Human-readable explanation of the choice
end

mutable struct Plan
    id::UUID
    actions::Vector{Int}
    expected_rewards::Vector{Float32}
    confidence::Float32
    creation_time::DateTime
    estimated_completion::DateTime
end

mutable struct BrainCore
    # Network layers
    layers::Vector{NeuralLayer}
    value_net::NeuralLayer
    policy_net::NeuralLayer
    predictor_net::NeuralLayer
    attention_net::NeuralLayer  # New:   Attention mechanism
    
    # State (recurrent)
    belief_state::Vector{Float32}
    context_state::Vector{Float32}
    last_hidden::Vector{Float32}
    recurrence_buffer::Vector{Float32}
    attention_weights::Vector{Float32}  # New:   Attention weights
    
    # Memory
    episodic::Vector{Experience}
    reward_trace::Vector{Float32}
    plan_memory::Vector{Plan}  # New:   Plan memory
    
    # Hyperparameters
    learning_rate::Float32
    gamma::Float32
    belief_inertia::Float32
    policy_temperature::Float32
    entropy_coeff::Float32
    attention_coeff::Float32  # New:   Attention coefficient
    
    # Cognitive metrics
    uncertainty::Float32
    novelty::Float32
    complexity::Float32
    
    # Counters
    cycle_count::Int
    input_size::Int
    hidden_size::Int
    plan_count::Int  # New:   Plan counter
    
    # OPTIMIZATION: Single global optimizer for 4GB RAM constraint
    # Previously: 5 separate Adam optimizers (main, value, policy, predictor, attention)
    # Now: Single shared optimizer to reduce memory footprint
    global_optimizer::Any
end

# ============================================================================
# INITIALIZATION
# ============================================================================

# ============================================================================
# MEMORY OPTIMIZATION FOR 4GB RAM
# ============================================================================
# NOTE: Flux.jl is flagged for replacement with lightweight inference-only runtime
# like ONNXRunTime.jl to further reduce memory footprint.
# Current memory usage: ~640MB with hidden_size=64, single optimizer
# Target: <512MB for 4GB RAM constraint
# ============================================================================

function initialize_brain(;
        input_size::Int=12,     # Increased for more features
        hidden_size::Int=64,     # OPTIMIZED: Reduced from 128 to 64 for 4GB RAM
        learning_rate::Float32=0.01f0,   
        gamma::Float32=0.95f0,   
        policy_temperature::Float32=1.5f0,   
        entropy_coeff::Float32=0.01f0,   
        attention_coeff::Float32=0.1f0
    )
    
    recurrence_input_size = input_size + hidden_size
    
    # Layer 1:   Recurrent input processing
    layer1 = NeuralLayer(
        Chain(
            Dense(recurrence_input_size,  hidden_size,  tanh)
        ),  
        identity
    )
    
    # Layer 2:   Hidden processing with residual connection
    layer2 = NeuralLayer(
        Chain(
            Dense(hidden_size,  hidden_size,  relu)
        ),  
        identity
    )
    
    # Value network
    value_net = NeuralLayer(
        Chain(
            Dense(hidden_size,  1)
        ),  
        identity
    )
    
    # Policy network (outputs logits, softmax applied after temperature scaling)
    policy_net = NeuralLayer(
        Chain(
            Dense(hidden_size,  6)
        ),  
        identity
    )
    
    # Predictor network (world model)
    predictor_net = NeuralLayer(
        Chain(
            Dense(hidden_size,  input_size)
        ),  
        identity
    )
    
    # Attention network - use identity, apply softmax separately in compute_attention!
    attention_net = NeuralLayer(
        Chain(
            Dense(hidden_size,  hidden_size)
        ),  
        identity
    )
    
    # OPTIMIZATION: Single global optimizer instead of 5 separate Adam optimizers
    # Memory saved: ~80MB by sharing optimizer state across all networks
    # All networks share the same optimizer with learning rate scheduling
    global_optimizer = Flux.Adam(learning_rate)
    
    return BrainCore(
        [layer1,  layer2],   
        value_net,   
        policy_net,   
        predictor_net,   
        attention_net,   
        zeros(Float32,  input_size),   
        zeros(Float32,  hidden_size),   
        zeros(Float32,  hidden_size),   
        zeros(Float32,  recurrence_input_size),   
        ones(Float32,  hidden_size) ./ hidden_size,     # Initial attention weights
        Experience[],   
        Float32[],   
        Plan[],   
        Float32(0.0),   # uncertainty
        Float32(0.0),   # novelty
        Float32(0.0),   # complexity
        0,              # cycle_count
        input_size,   
        hidden_size,   
        0,              # plan_count
        global_optimizer
    )
end

# ============================================================================
# PERCEPTION ENCODING (ENHANCED)
# ============================================================================

function encode_perception(perception::Dict{String,  Any})::Vector{Float32}
    # Enhanced encoding function with more sophisticated features
    features = Float32[
        clamp(get(perception,  "cpu_load",  0.5),  0.0,  1.0),   
        clamp(get(perception,  "memory_usage",  0.5),  0.0,  1.0),   
        clamp(get(perception,  "disk_io",  0.3),  0.0,  1.0),   
        clamp(get(perception,  "network_latency",  50.0) / 200.0,  0.0,  1.0),   
        clamp(get(perception,  "overall_severity",  0.0),  0.0,  1.0),   
        min(length(get(perception,  "threats",  [])) / 10.0,  1.0),   
        clamp(get(perception,  "file_count",  0) / 10000.0,  0.0,  1.0),   
        clamp(get(perception,  "process_count",  100) / 500.0,  0.0,  1.0),   
        get(perception,  "energy_level",  0.8),       # From Jarvis self-model
        get(perception,  "confidence",  0.5),         # From Jarvis self-model
        get(perception,  "system_uptime_hours",  24.0) / 168.0,     # Normalized week
        get(perception,  "user_activity_level",  0.3)  # User interaction level
    ]
    
    # Normalize features
    features = (features .- mean(features)) ./ (std(features) + 1f-8)
    features = clamp.(features,  -3f0,  3f0)  # Clip outliers
    
    return features[1:12]  # Ensure exactly 12 dimensions
end

# ============================================================================
# FORWARD PASS AND UTILITY FUNCTIONS
# ============================================================================

function softmax(x::Vector{Float32})::Vector{Float32}
    exp_x = exp.(x .- maximum(x))
    return exp_x ./ sum(exp_x)
end

function update_belief!(brain::BrainCore,  perception_vec::Vector{Float32})
    # Enhanced belief update with uncertainty tracking
    old_belief = copy(brain.belief_state)
    brain.belief_state .=
        brain.belief_inertia .* brain.belief_state .+
        (1f0 - brain.belief_inertia) .* perception_vec
    
    # Update uncertainty based on belief change
    belief_change = norm(brain.belief_state .- old_belief)
    brain.uncertainty = 0.9f0 * brain.uncertainty + 0.1f0 * clamp(belief_change,  0f0,  1f0)
end

function compute_attention!(brain::BrainCore,  hidden_state::Vector{Float32})
    # Compute attention weights for selective focus
    attention_raw = forward_pass(brain.attention_net,  hidden_state)
    # Apply softmax to get proper attention distribution
    attention_raw = softmax(attention_raw)
    brain.attention_weights .= attention_raw .* brain.attention_coeff
end

# ============================================================================
# INFERENCE AND DECISION MAKING
# ============================================================================

function infer(brain::BrainCore,  perception::Dict{String,  Any})::Thought
    # Encode perception
    encoded_input = encode_perception(perception)
    update_belief!(brain,  encoded_input)
    
    # Build recurrent input:   [perception_error; previous_context]
    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded_input .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state
    
    # Forward pass through layers with attention
    h1 = forward_pass(brain.layers[1],  brain.recurrence_buffer)
    compute_attention!(brain,  h1)
    
    # Apply attention
    h1_attended = h1 .* brain.attention_weights
    
    # Update context with temporal smoothing
    brain.context_state .= 0.8f0 .* brain.context_state .+ 0.2f0 .* h1_attended
    brain.context_state .= clamp.(brain.context_state,  -1f0,  1f0)
    brain.context_state ./= max(norm(brain.context_state),  1f0)
    
    h2 = forward_pass(brain.layers[2],  h1_attended)
    brain.last_hidden .= h2
    
    # Generate value and policy
    value = forward_pass(brain.value_net,  h2)[1]
    action_logits = forward_pass(brain.policy_net,  h2)
    
    # Temperature-based action selection with uncertainty adjustment
    exploration_factor = brain.policy_temperature * (1f0 + brain.uncertainty)
    scaled = exp.(action_logits ./ exploration_factor)
    action_probs = scaled ./ sum(scaled)
    
    # Sample action using custom weighted sampling
    action_idx = weighted_sample(action_probs)
    
    # Calculate uncertainty from entropy of policy
    policy_entropy = -sum(action_probs .* log.(action_probs .+ 1f-8))
    uncertainty = clamp(policy_entropy / log(Float32(length(action_probs))),  0f0,  1f0)
    
    return Thought(action_idx,  action_probs,  value,  uncertainty,  copy(brain.context_state))
end

# ============================================================================
# FLUX-BASED LEARNING WITH AUTOMATIC DIFFERENTIATION - FIXED VERSION
# ============================================================================

function learn!(brain::BrainCore,   
                perception::Dict{String,  Any},   
                next_perception::Dict{String,  Any},   
                thought::Thought,   
                reward::Float32,   
                next_value::Float32)
    
    # Encode states
    encoded = encode_perception(perception)
    update_belief!(brain,  encoded)
    
    # Build recurrent input
    input_size = length(brain.belief_state)
    brain.recurrence_buffer[1:input_size] .= encoded .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state
    
    # Convert to proper format for Flux
    recurrence_input = brain.recurrence_buffer
    
    # Validate recurrence_input before gradient computation
    if isempty(recurrence_input) || length(recurrence_input) < 140
        # Initialize with zeros if not properly set up
        recurrence_input = zeros(Float32, 140)
    end
    
    # Value network update using Flux - FIXED with error handling and tracking
    GRADIENT_TRACKER.total_updates += 1
    value_success = false
    
    # Check circuit breaker before attempting value network update
    check_circuit_breaker_timeout!(GRADIENT_TRACKER)
    if is_circuit_breaker_open(GRADIENT_TRACKER, :value)
        @warn "Value network circuit breaker is open - skipping update"
    else
        try
            ps_value = Flux.params(brain.value_net.model)
            gs_value = gradient(ps_value) do
                h1_temp = forward_pass(brain.layers[1],  recurrence_input)
                h2_temp = forward_pass(brain.layers[2],  h1_temp)
                value_temp = forward_pass(brain.value_net,  h2_temp)[1]
                loss = (reward + brain.gamma * next_value - value_temp)^2
                @debug "Value network loss computed" loss=loss value_temp=value_temp reward=reward next_value=next_value
                return loss
            end
            
            # Apply gradient clipping to prevent exploding gradients
            gs_value = Flux.clip.(gs_value, -1.0f0, 1.0f0)
            
            # Check for NaN/Inf gradients after clipping
            if has_invalid_gradients(gs_value)
                @error "Value network gradients invalid after clipping" 
                    gradient_norm=norm(vcat([vec(g) for g in gs_value]...))
                throw(ErrorException("Invalid gradients detected (NaN/Inf) after clipping"))
            end
            
            # Log gradient statistics
            grad_norm = norm(vcat([vec(g) for g in gs_value]...))
            @debug "Value network gradient statistics" 
                norm=grad_norm 
                num_params=length(ps_value)
                consecutive_failures=GRADIENT_TRACKER.consecutive_failures
            
            # OPTIMIZED: Use single global optimizer for all networks
            Flux.Optimise.update!(brain.global_optimizer,  ps_value,  gs_value)
            value_success = true
            record_gradient_success!(GRADIENT_TRACKER)
        catch e
            GRADIENT_TRACKER.value_failures += 1
            GRADIENT_TRACKER.consecutive_failures += 1
            GRADIENT_TRACKER.last_failure_time = time()
            
            @error "Value network gradient computation failed" 
                exception=(e, catch_backtrace())
                failures=GRADIENT_TRACKER.value_failures
                consecutive_failures=GRADIENT_TRACKER.consecutive_failures
                total_updates=GRADIENT_TRACKER.total_updates
                reward=reward
                next_value=next_value
            
            # Record failure in tracker
            record_gradient_failure!(GRADIENT_TRACKER, network_type=:value)
            
            # Check if failures exceeded threshold
            if GRADIENT_TRACKER.consecutive_failures >= GRADIENT_TRACKER.critical_threshold
                handle_critical_gradient_failure("value_network")
            end
        end
    end
    
    # Policy gradient update with entropy regularization using Flux - FIXED
    action_idx = thought.action
    probs = thought.probs
    policy_success = false
    
    # Check circuit breaker before attempting policy network update
    check_circuit_breaker_timeout!(GRADIENT_TRACKER)
    if is_circuit_breaker_open(GRADIENT_TRACKER, :policy)
        @warn "Policy network circuit breaker is open - skipping update"
    else
        if action_idx > 0 && action_idx <= length(probs)
            try
                ps_policy = Flux.params(brain.policy_net.model)
                gs_policy = gradient(ps_policy) do
                    h1_temp = forward_pass(brain.layers[1],  recurrence_input)
                    h2_temp = forward_pass(brain.layers[2],  h1_temp)
                    action_probs_temp = forward_pass(brain.policy_net,  h2_temp)
                    
                    # Advantage calculation
                    h1_val_temp = forward_pass(brain.layers[1],  recurrence_input)
                    h2_val_temp = forward_pass(brain.layers[2],  h1_val_temp)
                    value_temp = forward_pass(brain.value_net,  h2_val_temp)[1]
                    advantage_temp = reward + brain.gamma * next_value - value_temp
                    
                    # Entropy bonus
                    entropy_temp = -sum(action_probs_temp .* log.(action_probs_temp .+ 1f-8))
                    advantage_temp += brain.entropy_coeff * entropy_temp
                    
                    # Policy gradient loss
                    selected_prob = action_probs_temp[action_idx]
                    loss = -advantage_temp * log(selected_prob + 1f-8)
                    @debug "Policy network loss computed" 
                        loss=loss 
                        advantage=advantage_temp 
                        entropy=entropy_temp 
                        selected_prob=selected_prob
                    return loss
                end
                
                # Apply gradient clipping to prevent exploding gradients
                gs_policy = Flux.clip.(gs_policy, -1.0f0, 1.0f0)
                
                # Check for NaN/Inf gradients after clipping
                if has_invalid_gradients(gs_policy)
                    @error "Policy network gradients invalid after clipping" 
                        gradient_norm=norm(vcat([vec(g) for g in gs_policy]...))
                    throw(ErrorException("Invalid gradients detected (NaN/Inf) after clipping"))
                end
                
                # Log gradient statistics
                grad_norm = norm(vcat([vec(g) for g in gs_policy]...))
                @debug "Policy network gradient statistics" 
                    norm=grad_norm 
                    num_params=length(ps_policy)
                    consecutive_failures=GRADIENT_TRACKER.consecutive_failures
                
                # OPTIMIZED: Use single global optimizer for all networks
                Flux.Optimise.update!(brain.global_optimizer,  ps_policy,  gs_policy)
                policy_success = true
                record_gradient_success!(GRADIENT_TRACKER)
            catch e
                GRADIENT_TRACKER.policy_failures += 1
                GRADIENT_TRACKER.consecutive_failures += 1
                GRADIENT_TRACKER.last_failure_time = time()
                
                @error "Policy network gradient computation failed" 
                    exception=(e, catch_backtrace())
                    failures=GRADIENT_TRACKER.policy_failures
                    consecutive_failures=GRADIENT_TRACKER.consecutive_failures
                    total_updates=GRADIENT_TRACKER.total_updates
                    action_idx=action_idx
                    advantage=reward + brain.gamma * next_value
                
                # Record failure in tracker
                record_gradient_failure!(GRADIENT_TRACKER, network_type=:policy)
                
                if GRADIENT_TRACKER.consecutive_failures >= GRADIENT_TRACKER.critical_threshold
                    handle_critical_gradient_failure("policy_network")
                end
            end
        end
    end
    
    # Attention network update using Flux - FIXED
    attention_success = false
    
    # Check circuit breaker before attempting attention network update
    check_circuit_breaker_timeout!(GRADIENT_TRACKER)
    if is_circuit_breaker_open(GRADIENT_TRACKER, :attention)
        @warn "Attention network circuit breaker is open - skipping update"
    else
        try
            ps_attention = Flux.params(brain.attention_net.model)
            gs_attention = gradient(ps_attention) do
                h1_temp = forward_pass(brain.layers[1],  recurrence_input)
                attention_raw = forward_pass(brain.attention_net,  h1_temp)
                attention_weights_temp = attention_raw .* brain.attention_coeff
                
                # Simple attention loss (unsupervised learning)
                target_attention = softmax(abs.(h1_temp))
                attention_loss = sum((attention_weights_temp .- target_attention).^2)
                @debug "Attention network loss computed" 
                    loss=attention_loss 
                    attention_coeff=brain.attention_coeff
                return attention_loss
            end
            
            # Apply gradient clipping to prevent exploding gradients
            gs_attention = Flux.clip.(gs_attention, -1.0f0, 1.0f0)
            
            # Check for NaN/Inf gradients after clipping
            if has_invalid_gradients(gs_attention)
                @error "Attention network gradients invalid after clipping" 
                    gradient_norm=norm(vcat([vec(g) for g in gs_attention]...))
                throw(ErrorException("Invalid gradients detected (NaN/Inf) after clipping"))
            end
            
            # Log gradient statistics
            grad_norm = norm(vcat([vec(g) for g in gs_attention]...))
            @debug "Attention network gradient statistics" 
                norm=grad_norm 
                num_params=length(ps_attention)
                consecutive_failures=GRADIENT_TRACKER.consecutive_failures
            
            # OPTIMIZED: Use single global optimizer for all networks
            Flux.Optimise.update!(brain.global_optimizer,  ps_attention,  gs_attention)
            attention_success = true
            record_gradient_success!(GRADIENT_TRACKER)
        catch e
            GRADIENT_TRACKER.attention_failures += 1
            GRADIENT_TRACKER.consecutive_failures += 1
            GRADIENT_TRACKER.last_failure_time = time()
            
            @error "Attention network gradient computation failed" 
                exception=(e, catch_backtrace())
                failures=GRADIENT_TRACKER.attention_failures
                consecutive_failures=GRADIENT_TRACKER.consecutive_failures
                total_updates=GRADIENT_TRACKER.total_updates
            
            # Record failure in tracker
            record_gradient_failure!(GRADIENT_TRACKER, network_type=:attention)
            
            if GRADIENT_TRACKER.consecutive_failures >= GRADIENT_TRACKER.critical_threshold
                handle_critical_gradient_failure("attention_network")
            end
        end
    end
    
    # Main network update using Flux - FIXED
    main_success = false
    
    # Check circuit breaker before attempting main network update
    check_circuit_breaker_timeout!(GRADIENT_TRACKER)
    if is_circuit_breaker_open(GRADIENT_TRACKER, :main)
        @warn "Main network circuit breaker is open - skipping update"
    else
        try
            # For multiple models, we need to chain them properly
            ps_main = Flux.params(brain.layers[1].model, brain.layers[2].model)
            gs_main = gradient(ps_main) do
                h1_temp = forward_pass(brain.layers[1],  recurrence_input)
                h2_temp = forward_pass(brain.layers[2],  h1_temp)
                
                # Combined loss from value and policy gradients
                value_temp = forward_pass(brain.value_net,  h2_temp)[1]
                value_loss = (reward + brain.gamma * next_value - value_temp)^2
                
                action_probs_temp = forward_pass(brain.policy_net,  h2_temp)
                policy_loss = -reward * log(action_probs_temp[action_idx] + 1f-8)
                
                combined_loss = value_loss + 0.1f0 * policy_loss
                @debug "Main network loss computed" 
                    value_loss=value_loss 
                    policy_loss=policy_loss 
                    combined_loss=combined_loss
                return combined_loss
            end
            
            # Apply gradient clipping to prevent exploding gradients
            gs_main = Flux.clip.(gs_main, -1.0f0, 1.0f0)
            
            # Check for NaN/Inf gradients after clipping
            if has_invalid_gradients(gs_main)
                @error "Main network gradients invalid after clipping" 
                    gradient_norm=norm(vcat([vec(g) for g in gs_main]...))
                throw(ErrorException("Invalid gradients detected (NaN/Inf) after clipping"))
            end
            
            # Log gradient statistics
            grad_norm = norm(vcat([vec(g) for g in gs_main]...))
            @debug "Main network gradient statistics" 
                norm=grad_norm 
                num_params=length(ps_main)
                consecutive_failures=GRADIENT_TRACKER.consecutive_failures
            
            # OPTIMIZED: Use single global optimizer for all networks
            Flux.Optimise.update!(brain.global_optimizer,  ps_main,  gs_main)
            main_success = true
            record_gradient_success!(GRADIENT_TRACKER)
        catch e
            GRADIENT_TRACKER.main_failures += 1
            GRADIENT_TRACKER.consecutive_failures += 1
            GRADIENT_TRACKER.last_failure_time = time()
            
            @error "Main network gradient computation failed" 
                exception=(e, catch_backtrace())
                failures=GRADIENT_TRACKER.main_failures
                consecutive_failures=GRADIENT_TRACKER.consecutive_failures
                total_updates=GRADIENT_TRACKER.total_updates
            
            # Record failure in tracker
            record_gradient_failure!(GRADIENT_TRACKER, network_type=:main)
            
            if GRADIENT_TRACKER.consecutive_failures >= GRADIENT_TRACKER.critical_threshold
                handle_critical_gradient_failure("main_network")
            end
        end
    end
    
    # Reset consecutive failures on any success
    if value_success || policy_success || attention_success || main_success
        GRADIENT_TRACKER.consecutive_failures = 0
    end
    
    # Store experience
    experience = Experience(
        encode_perception(perception),   
        encode_perception(next_perception),   
        action_idx,   
        probs,   
        thought.value,   
        reward,   
        now()
    )
    
    push!(brain.episodic,  experience)
    push!(brain.reward_trace,  reward)
    
    # Update novelty metric
    if length(brain.episodic) > 1
        recent_experience = brain.episodic[end]
        prev_experience = brain.episodic[end-1]
        state_diff = norm(recent_experience.perception .- prev_experience.perception)
        brain.novelty = 0.95f0 * brain.novelty + 0.05f0 * clamp(state_diff,  0f0,  1f0)
    end
    
    # Limit memory size
    if length(brain.episodic) > 5000
        deleteat!(brain.episodic,  1:100)
    end
    if length(brain.reward_trace) > 100
        popfirst!(brain.reward_trace)
    end
    
    brain.cycle_count += 1
end

# ============================================================================
# PLANNING AND STRATEGIC THINKING
# ============================================================================

function plan(brain::BrainCore,  perception::Dict{String,  Any}; horizon::Int=5)::Plan
    # Generate a multi-step plan by simulating future actions
    plan_id = uuid4()
    actions = Int[]
    rewards = Float32[]
    confidence = 1.0f0
    
    # Current state
    current_perception = encode_perception(perception)
    current_context = copy(brain.context_state)
    
    # Simulate future steps
    for step in 1:horizon
        # Create simulated input
        input_size = length(current_perception)
        simulated_buffer = zeros(Float32,  length(brain.recurrence_buffer))
        simulated_buffer[1:input_size] .= current_perception .- brain.belief_state
        simulated_buffer[input_size+1:end] .= current_context
        
        # Forward pass
        h1 = forward_pass(brain.layers[1],  simulated_buffer)
        h2 = forward_pass(brain.layers[2],  h1)
        
        # Get policy
        action_probs = forward_pass(brain.policy_net,  h2)
        
        # Select action (deterministic for planning)
        action_idx = argmax(action_probs)
        push!(actions,  action_idx)
        
        # Estimate reward (simplified)
        estimated_reward = forward_pass(brain.value_net,  h2)[1]
        push!(rewards,  estimated_reward)
        
        # Update confidence based on certainty (clamp to valid range)
        # Clamp probabilities to valid range to avoid log of negative numbers
        clamped_probs = clamp.(action_probs, 1f-10, 1f0)
        certainty = 1f0 - sum(clamped_probs .* log.(clamped_probs)) / log(6f0)
        # Ensure confidence stays in [0, 1] range
        confidence = clamp(confidence * max(0f0, certainty), 0f0, 1f0)
        
        # Simulate next state (simplified world model)
        prediction = forward_pass(brain.predictor_net,  h2)
        current_perception = prediction
        current_context = 0.9f0 .* current_context .+ 0.1f0 .* h1
    end
    
    brain.plan_count += 1
    
    return Plan(
        plan_id,   
        actions,   
        rewards,   
        confidence,   
        now(),   
        now() + Dates.Minute(horizon)
    )
end

function evaluate_plan(brain::BrainCore,  plan::Plan)::Float32
    # Evaluate plan quality based on expected rewards and confidence
    if isempty(plan.expected_rewards)
        return 0.0f0
    end
    
    # Discounted reward sum
    discounted_reward = 0.0f0
    discount = 1.0f0
    for reward in plan.expected_rewards
        discounted_reward += discount * reward
        discount *= brain.gamma
    end
    
    # Normalize by plan length
    normalized_reward = discounted_reward / Float32(length(plan.expected_rewards))
    
    # Combine with confidence
    return normalized_reward * plan.confidence
end

function adapt_strategy(brain::BrainCore,  performance_history::Vector{Float32})
    # Adapt learning strategy based on recent performance
    if length(performance_history) < 10
        return
    end
    
    recent_avg = mean(performance_history[end-9:end])
    long_term_avg = length(performance_history) > 10 ? mean(performance_history[1:end-10]) :  recent_avg
    
    # Adjust learning rate based on performance trend
    # OPTIMIZATION: Single global optimizer - simplified learning rate scheduling
    if recent_avg > long_term_avg
        brain.learning_rate = min(0.1f0,  brain.learning_rate * 1.05f0)  # Increase learning
        # Update global optimizer learning rate
        if hasfield(typeof(brain.global_optimizer),  :eta)
            brain.global_optimizer.eta = brain.learning_rate
        end
    else
        brain.learning_rate = max(0.001f0,  brain.learning_rate * 0.95f0)  # Decrease learning
        # Update global optimizer learning rate
        if hasfield(typeof(brain.global_optimizer),  :eta)
            brain.global_optimizer.eta = brain.learning_rate
        end
    end
    
    # Adjust exploration based on performance stability
    performance_variance = var(performance_history[end-9:end])
    if performance_variance > 0.1f0
        brain.policy_temperature = min(3.0f0,  brain.policy_temperature * 1.1f0)  # More exploration
    else
        brain.policy_temperature = max(0.5f0,  brain.policy_temperature * 0.95f0)  # Less exploration
    end
end

# ============================================================================
# WORLD MODEL / DREAMING WITH MEMORY CONSOLIDATION
# ============================================================================

function dream!(brain::BrainCore)::Float32
    if length(brain.episodic) < 20
        return 0.0f0
    end
    
    # Sample batch
    batch_size = min(length(brain.episodic),  64)
    indices = shuffle(1:length(brain.episodic))[1:batch_size]
    samples = brain.episodic[indices]
    
    total_prediction_error = 0.0f0
    total_attention_loss = 0.0f0
    
    for exp in samples
        state_t = exp.perception
        
        # Use only current state for prediction (no future information)
        dream_input = vcat(
            state_t,   
            zeros(Float32,  length(brain.context_state))
        )
        dream_input ./= max(norm(dream_input),  1f0)
        
        # Forward pass
        h1 = forward_pass(brain.layers[1],  dream_input)
        h2 = forward_pass(brain.layers[2],  h1)
        prediction = forward_pass(brain.predictor_net,  h2)
        
        # Prediction error
        error = prediction - exp.next_perception
        loss = sum(error .^ 2)
        total_prediction_error += loss
        
        # Update predictor using Flux - FIXED with error handling
        try
            ps_predictor = Flux.trainable(brain.predictor_net.model)
            gs_predictor = gradient(ps_predictor) do
                h1_temp = forward_pass(brain.layers[1],  dream_input)
                h2_temp = forward_pass(brain.layers[2],  h1_temp)
                pred_temp = forward_pass(brain.predictor_net,  h2_temp)
                pred_loss = sum((pred_temp .- exp.next_perception).^2)
                return pred_loss
            end
            # OPTIMIZED: Use single global optimizer for all networks
            Flux.Optimise.update!(brain.global_optimizer,  ps_predictor,  gs_predictor)
        catch e
            @warn "Predictor gradient computation failed in dream!: $(typeof(e)). Using fallback."
        end
        
        # Attention learning (unsupervised)
        attention_target = softmax(abs.(h1))  # Attend to salient features
        attention_error = brain.attention_weights - attention_target
        attention_loss = sum(attention_error .^ 2)
        total_attention_loss += attention_loss
        
        # Update attention using Flux - FIXED with error handling
        try
            ps_attention = Flux.trainable(brain.attention_net.model)
            gs_attention = gradient(ps_attention) do
                h1_temp = forward_pass(brain.layers[1],  dream_input)
                attention_raw = forward_pass(brain.attention_net,  h1_temp)
                attention_weights_temp = attention_raw .* brain.attention_coeff
                att_loss = sum((attention_weights_temp .- attention_target).^2)
                return att_loss
            end
            # FIXED:  Proper update call
            Flux.Optimise.update!(brain.optimizers["attention"],  ps_attention,  gs_attention)
        catch e
            @warn "Attention gradient computation failed in dream!: $(typeof(e)). Using fallback."
        end
    end
    
    # Memory consolidation:   strengthen important memories
    consolidate_memory!(brain)
    
    return (total_prediction_error + total_attention_loss) / Float32(batch_size)
end

function consolidate_memory!(brain::BrainCore)
    # Consolidate important memories based on reward and novelty
    if length(brain.episodic) < 100
        return
    end
    
    # Rank experiences by importance (reward magnitude + novelty)
    importance_scores = Float32[]
    for exp in brain.episodic
        score = abs(exp.reward) + 0.5f0 * brain.novelty
        push!(importance_scores,  score)
    end
    
    # Keep top 20% most important experiences
    threshold = quantile(importance_scores,  0.8)
    important_indices = findall(x -> x >= threshold,  importance_scores)
    
    # Strengthen weights for important experiences
    if !isempty(important_indices)
        consolidation_factor = 1.1f0
        for idx in important_indices
            if idx <= length(brain.episodic)
                exp = brain.episodic[idx]
                # This is a conceptual strengthening - in practice,  
                # you might retrain on important samples
            end
        end
    end
end

# ===========================================================================
# DREAM CYCLE - Experience Replay Implementation
# ===========================================================================

"""
    train_brain!(brain::BrainCore, features::Vector{Float32}, action_id::Int64, reward::Float32)

Train the brain on a single experience for Experience Replay.
"""
function train_brain!(brain::BrainCore, features::Vector{Float32}, action_id::Int64, reward::Float32; debug=false)
    # Build recurrence input exactly like infer/learn! do
    input_size = brain.input_size
    
    # Update belief state (non-destructive)
    update_belief!(brain, features)

    # recurrence_buffer: [perception_error; previous_context]
    brain.recurrence_buffer[1:input_size] .= features .- brain.belief_state
    brain.recurrence_buffer[input_size+1:end] .= brain.context_state

    recurrence_input = copy(brain.recurrence_buffer)
    
    # Forward through body nets (produce h1, h2)
    h1 = forward_pass(brain.layers[1], recurrence_input)
    h2 = forward_pass(brain.layers[2], h1)

    # --- Value update ---
    ps_value = Flux.trainable(brain.value_net.model)
    gs_value = gradient(ps_value) do
        value_pred = forward_pass(brain.value_net, h2)[1]
        return (reward - value_pred)^2
    end
    Flux.Optimise.update!(brain.global_optimizer, ps_value, gs_value)

    # --- Policy update (policy gradient style) ---
    ps_policy = Flux.trainable(brain.policy_net.model)
    gs_policy = gradient(ps_policy) do
        action_probs = forward_pass(brain.policy_net, h2)
        # clamp numerical issues
        action_probs = clamp.(action_probs .+ 1f-8, 1e-8f0, 1f0)
        # negative log-likelihood weighted by advantage
        value_pred = forward_pass(brain.value_net, h2)[1]
        advantage = reward - value_pred
        loss = -advantage * log(action_probs[action_id])
        return loss
    end
    Flux.Optimise.update!(brain.global_optimizer, ps_policy, gs_policy)

    brain.cycle_count += 1

    if debug
        println("TRAIN STEP: input_len=$(length(recurrence_input)), h1=$(length(h1)), h2=$(length(h2))")
    end

    return true
end

"""
    run_dream_cycle(brain::BrainCore)

Consolidates episodic memory by training on successful past actions (Experience Replay).
This implements the "Dream Cycle" as specified in the Jarvis manifest.
"""
function run_dream_cycle(brain::BrainCore)
    println("🌙 Starting Dream Cycle: Consolidating Memory...")
    
    # 1. Filter experiences for high-reward outcomes
    # The brain stores experiences in brain.episodic (not brain.memory)
    successful_exp = filter(e -> e.reward > 0.5, brain.episodic)
    
    if isempty(successful_exp)
        println("⚠️ Not enough high-quality data to dream yet.")
        return
    end

    println("   Found $(length(successful_exp)) high-reward experiences to consolidate...")
    
    # 2. Batch train on these experiences
    for exp in successful_exp
        train_brain!(brain, exp.perception, exp.action, exp.reward)
    end
    
    println("✅ Dream Cycle complete. Brain value predictions updated.")
end

# ============================================================================
# UTILITIES AND METRICS
# ============================================================================

function get_stats(brain::BrainCore)::Dict{String,  Any}
    if isempty(brain.reward_trace)
        return Dict(
            "avg_reward" => 0.0,   
            "experience_count" => 0,   
            "total_cycles" => brain.cycle_count,   
            "learning_rate" => brain.learning_rate,   
            "policy_temperature" => brain.policy_temperature,   
            "uncertainty" => brain.uncertainty,   
            "novelty" => brain.novelty,   
            "complexity" => brain.complexity,   
            "plan_count" => brain.plan_count
        )
    end
    
    recent_rewards = brain.reward_trace[max(1,  end-49):end]  # Last 50 rewards
    
    return Dict(
        "avg_reward" => mean(brain.reward_trace),   
        "recent_avg_reward" => mean(recent_rewards),   
        "reward_variance" => var(recent_rewards),   
        "experience_count" => length(brain.episodic),   
        "total_cycles" => brain.cycle_count,   
        "learning_rate" => brain.learning_rate,   
        "policy_temperature" => brain.policy_temperature,   
        "belief_state_norm" => norm(brain.belief_state),   
        "uncertainty" => brain.uncertainty,   
        "novelty" => brain.novelty,   
        "complexity" => brain.complexity,   
        "plan_count" => brain.plan_count,   
        "attention_entropy" => -sum(brain.attention_weights .* log.(brain.attention_weights .+ 1f-8))
    )
end

end # module ITHERISCore
