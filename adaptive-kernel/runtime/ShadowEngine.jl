# ShadowEngine.jl - Canary Deployment Shadow Runtime
# ============================================================================
# Thread-safe shadow execution with Channel-based async logging.
# Manual promotion only - no automatic hot-swap for kernel safety.
# ============================================================================

module ShadowEngine

using JSON, Dates, Logging, Random, LinearAlgebra
using Base.Threads

export ShadowRuntime, init_shadow_engine!, predict_shadow, log_divergence_async,
       SHADOW_ENABLED, SHADOW_FAILURES, SHADOW_LOG_CHANNEL, SHADOW_CYCLE_COUNT,
       SHADOW_AGREEMENT_COUNT,
       start_divergence_logger!, stop_divergence_logger!,
       check_promotion_criteria, reset_promotion_counters!, cognitive_cycle_shadow,
       evaluate_cycle, is_active

# Global shadow configuration (thread-safe)
const SHADOW_ENABLED = Ref(true)
const SHADOW_FAILURES = Atomic{Int}(0)
const SHADOW_FAILURE_THRESHOLD = 3

# Promotion tracking (manual promotion criteria)
const SHADOW_AGREEMENT_COUNT = Atomic{Int}(0)
const SHADOW_CYCLE_COUNT = Atomic{Int}(0)
const SHADOW_LATENCY_SUM = Ref{Float64}(0.0)
const SHADOW_LATENCY_LOCK = Base.ReentrantLock()  # Thread-safe latency accumulator
const SHADOW_CONSECUTIVE_HIGH_LATENCY = Atomic{Int}(0)  # Track consecutive slow cycles
const PROMOTION_THRESHOLD_CYCLES = 100
const PROMOTION_THRESHOLD_AGREEMENT = 0.95
const MAX_LATENCY_MS = 1.0  # Latency stability threshold for promotion

# Channel for non-blocking log writes
const SHADOW_LOG_CHANNEL = Channel{Dict}(1000)
const SHADOW_LOGGER_TASK = Ref{Union{Task, Nothing}}(nothing)

# Shadow runtime state
mutable struct ShadowRuntime
    policy_weights::Matrix{Float32}
    policy_bias::Vector{Float32}
    initialized::Bool
    divergence_log_path::String
    max_divergences::Int
end

ShadowRuntime() = ShadowRuntime(
    zeros(Float32, 4, 25),
    zeros(Float32, 4),
    false,
    "assets/checkpoints/v1_0_0_stable/divergence_log.json",
    1000
)

const GLOBAL_SHADOW = Ref{ShadowRuntime}(ShadowRuntime())

function init_shadow_engine!(path::String="assets/checkpoints/v1_0_0_stable/")
    shadow = GLOBAL_SHADOW[]
    
    checkpoint_file = joinpath(path, "best_brain.json")
    if !isfile(checkpoint_file)
        @warn "[Shadow] Checkpoint not found at $checkpoint_file"
        return false
    end
    
    try
        data = JSON.parsefile(checkpoint_file)
        
        function to_float32_matrix(arr)
            if arr isa Vector && all(x -> x isa Vector, arr)
                return Float32.(hcat([Float32.(row) for row in arr]...))
            else
                return Float32.(arr)
            end
        end
        
        shadow.policy_weights = deepcopy(to_float32_matrix(get(data, "policy_weights", [[0.0, 0.0, 0.0, 0.0] for _ in 1:25])))
        shadow.policy_bias = deepcopy(to_float32_matrix(get(data, "policy_bias", [0.0, 0.0, 0.0, 0.0])))
        shadow.divergence_log_path = joinpath(path, "divergence_log.json")
        shadow.initialized = true
        write(shadow.divergence_log_path, "[]")
        start_divergence_logger!(shadow)
        
        @info "[Shadow] Shadow engine initialized from $checkpoint_file (deep copy)"
        return true
    catch e
        @error "[Shadow] Failed to initialize shadow engine" error=e
        atomic_add!(SHADOW_FAILURES, 1)
        return false
    end
end

function predict_shadow(input::Vector{Float32})
    shadow = GLOBAL_SHADOW[]
    
    if !shadow.initialized
        return (0, zeros(Float32, 4))
    end
    
    input_copy = deepcopy(input)
    
    input_padded = length(input_copy) >= size(shadow.policy_weights, 2) ? 
                   input_copy[1:size(shadow.policy_weights, 2)] : 
                   vcat(input_copy, zeros(Float32, size(shadow.policy_weights, 2) - length(input_copy)))
    
    logits = shadow.policy_weights * input_padded .+ shadow.policy_bias
    probs = exp.(logits) ./ sum(exp.(logits))
    
    return (argmax(probs), vec(deepcopy(probs)))
end

function log_divergence_async(entry::Dict)
    if SHADOW_ENABLED[]
        try
            put!(SHADOW_LOG_CHANNEL, entry)
        catch e
            @debug "[Shadow] Log channel full, dropping entry"
        end
    end
end

function start_divergence_logger!(shadow::ShadowRuntime)
    if SHADOW_LOGGER_TASK[] !== nothing && istaskstarted(SHADOW_LOGGER_TASK[])
        SHADOW_LOGGER_TASK[] = nothing
    end
    
    SHADOW_LOGGER_TASK[] = Threads.@spawn begin
        divergences = Dict[]
        
        while SHADOW_ENABLED[]
            try
                entry = take!(SHADOW_LOG_CHANNEL)
                push!(divergences, entry)
                
                if length(divergences) >= shadow.max_divergences
                    write(shadow.divergence_log_path, JSON.json(divergences[end-99:end], 4))
                    divergences = divergences[end-99:end]
                else
                    write(shadow.divergence_log_path, JSON.json(divergences, 4))
                end
            catch e
                if !SHADOW_ENABLED[]
                    break
                end
            end
        end
    end
end

function stop_divergence_logger!()
    SHADOW_ENABLED[] = false
    # Don't wait for task - avoid blocking on channel in daemon-managed environment
end

"""
    check_promotion_criteria()
    
Check if shadow has reached promotion criteria.
Returns (ready_for_promotion, agreement_rate, cycle_count, avg_latency_ms).
Latency stability is REQUIRED for promotion on laptop_8gb profile.
"""
function check_promotion_criteria()
    cycles = SHADOW_CYCLE_COUNT[]
    agreements = SHADOW_AGREEMENT_COUNT[]
    latency_sum = SHADOW_LATENCY_SUM[]
    
    if cycles < PROMOTION_THRESHOLD_CYCLES
        return (false, 0.0, cycles, 0.0)
    end
    
    agreement_rate = agreements / cycles
    avg_latency_ms = latency_sum / cycles
    
    # Latency stability is mandatory - no promotion if >1ms average
    latency_stable = avg_latency_ms <= MAX_LATENCY_MS
    
    ready = agreement_rate >= PROMOTION_THRESHOLD_AGREEMENT && latency_stable
    
    return (ready, agreement_rate, cycles, avg_latency_ms)
end

function reset_promotion_counters!()
    atomic_xchg!(SHADOW_AGREEMENT_COUNT, 0)
    atomic_xchg!(SHADOW_CYCLE_COUNT, 0)
end

function cognitive_cycle_shadow(input_vector::Vector{Float32}, primary_action::Int, 
                                 primary_probs::Vector{Float32})
    atomic_add!(SHADOW_CYCLE_COUNT, 1)
    
    if SHADOW_ENABLED[] && GLOBAL_SHADOW[].initialized
        Threads.@spawn begin
            try
                start_time = time()
                shadow_action, shadow_probs = predict_shadow(deepcopy(input_vector))
                end_time = time()
                latency_ms = (end_time - start_time) * 1000
                
                # Thread-safe latency accumulation
                lock(SHADOW_LATENCY_LOCK)
                SHADOW_LATENCY_SUM[] += latency_ms
                unlock(SHADOW_LATENCY_LOCK)
                
                if shadow_action == primary_action
                    atomic_add!(SHADOW_AGREEMENT_COUNT, 1)
                end
                
                if shadow_action != primary_action
                    divergence_entry = Dict(
                        "timestamp" => string(now()),
                        "cycle" => SHADOW_CYCLE_COUNT[],
                        "primary_action" => primary_action,
                        "shadow_action" => shadow_action,
                        "match" => false,
                        "latency_ms" => latency_ms,
                        "input_preview" => input_vector[1:min(10, length(input_vector))],
                        "primary_entropy" => -sum(p * log(p + 1e-10) for p in primary_probs if p > 0),
                        "shadow_entropy" => -sum(p * log(p + 1e-10) for p in shadow_probs if p > 0)
                    )
                    log_divergence_async(divergence_entry)
                end
            catch e
                @error "[Shadow] Shadow prediction failed" error=e
                atomic_add!(SHADOW_FAILURES, 1)
            end
        end
    end
    
    if SHADOW_FAILURES[] >= SHADOW_FAILURE_THRESHOLD
        @warn "[Shadow] Failure threshold exceeded, disabling shadow engine"
        SHADOW_ENABLED[] = false
    end
    
    return primary_action
end

"""
    is_active() -> Bool

Check if the shadow engine is enabled and initialized.
Thread-safe check for shadow engine availability.
"""
function is_active()::Bool
    return SHADOW_ENABLED[] && GLOBAL_SHADOW[].initialized
end

"""
    evaluate_cycle(input_signal::Vector{Float32}, primary_decision::Int, primary_latency_ms::Float64)

Evaluate a cognitive cycle in the shadow engine with full isolation.
Calculates shadow action, tracks agreement, and logs divergence asynchronously.
Designed to be called within Threads.@spawn context.

# Arguments
- `input_signal::Vector{Float32}`: The input perception vector
- `primary_decision::Int`: The primary action index for comparison
- `primary_latency_ms::Float64`: The primary inference latency in milliseconds
"""
function evaluate_cycle(input_signal::Vector{Float32}, primary_decision::Int, primary_latency_ms::Float64)
    if !SHADOW_ENABLED[] || !GLOBAL_SHADOW[].initialized
        return nothing
    end

    try
        atomic_add!(SHADOW_CYCLE_COUNT, 1)
        
        shadow_action, shadow_probs = predict_shadow(deepcopy(input_signal))
        
        if shadow_action == primary_decision
            atomic_add!(SHADOW_AGREEMENT_COUNT, 1)
        end
        
        lock(SHADOW_LATENCY_LOCK)
        SHADOW_LATENCY_SUM[] += primary_latency_ms
        unlock(SHADOW_LATENCY_LOCK)
        
        if shadow_action != primary_decision
            divergence_entry = Dict(
                "timestamp" => string(now()),
                "cycle" => SHADOW_CYCLE_COUNT[],
                "primary_action" => primary_decision,
                "shadow_action" => shadow_action,
                "match" => false,
                "latency_ms" => primary_latency_ms,
                "input_preview" => input_signal[1:min(10, length(input_signal))],
                "primary_entropy" => 0.0,  # Will be updated by caller if needed
                "shadow_entropy" => -sum(p * log(p + 1e-10) for p in shadow_probs if p > 0)
            )
            log_divergence_async(divergence_entry)
        end
    catch e
        @error "[ShadowEngine] Async thread panic" exception=(e, catch_backtrace())
        atomic_add!(SHADOW_FAILURES, 1)
    end
    
    # Check failure threshold after catch (outside try block to avoid nested try issues)
    if SHADOW_FAILURES[] >= SHADOW_FAILURE_THRESHOLD
        @warn "[ShadowEngine] Failure threshold exceeded, disabling shadow engine"
        SHADOW_ENABLED[] = false
    end
    
    return nothing
end

end # module