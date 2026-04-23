using JSON
using Dates
using SHA
using LinearAlgebra  # For BLAS-accelerated matrix operations

# Import Kernel for sovereignty enforcement
include(joinpath("adaptive-kernel", "kernel", "Kernel.jl"))
using .Kernel

# =============================================================================
# OPTIMIZED BRAIN MODULE - LRU Cache + BLAS Acceleration
# =============================================================================

module OptimizedBrain
    using LinearAlgebra
    
    # LRU Cache for decision memoization
    mutable struct LRUCache{K, V}
        capacity::Int
        cache::Dict{K, V}
        order::Vector{K}
        hits::Int
        misses::Int
        
        function LRUCache{K, V}(capacity::Int=128) where {K, V}
            new(capacity, Dict{K, V}(), Vector{K}(), 0, 0)
        end
    end
    
    function get!(cache::LRUCache{K, V}, key::K, default_fn) where {K, V}
        if haskey(cache.cache, key)
            # Move to front (most recently used)
            idx = findfirst(==(key), cache.order)
            if idx !== nothing
                deleteat!(cache.order, idx)
                push!(cache.order, key)
            end
            cache.hits += 1
            return cache.cache[key]
        else
            cache.misses += 1
            value = default_fn()
            # Evict oldest if at capacity
            if length(cache.order) >= cache.capacity
                oldest = popfirst!(cache.order)
                delete!(cache.cache, oldest)
            end
            cache.cache[key] = value
            push!(cache.order, key)
            return value
        end
    end
    
    cache_hit_rate(cache::LRUCache) = cache.hits / (cache.hits + cache.misses)
    
    # Pre-allocated working buffers
    const STATE_BUFFER = Vector{Float32}(undef, 25)
    const LOGITS_BUFFER = Vector{Float32}(undef, 8)
    
    # Quantize features for cache key generation
    function quantize_features(features::Vector{Float32}, precision::Int=3)
        # Round to N decimal places for cache similarity
        return [round(f, digits=precision) for f in features]
    end
    
    # BLAS-accelerated matrix multiplication
    function fast_forward(weights::Matrix{Float32}, state::Vector{Float32}, bias::Vector{Float32})
        # Use BLAS for matrix-vector multiplication
        mul!(LOGITS_BUFFER, weights, state)
        @. LOGITS_BUFFER += bias
        return LOGITS_BUFFER
    end
    
    # Optimized softmax using in-place operations
    function fast_softmax!(x::Vector{Float32})
        mx = maximum(x)
        @. x = exp(x - mx)
        total = sum(x)
        @. x = x / total
        return x
    end
end

using .OptimizedBrain

# Import ActionEmitter for secure unified dispatch
include(joinpath("adaptive-kernel", "cognition", "ActionEmitter.jl"))
using .ActionEmitter

# ItherisCore.jl - The "Brain" (Pure Thought)
# This module consolidates logic from the adaptive-kernel and handles Warden IPC.

# Standardized communication with the Nervous System (Rust)
# ---------------------------------------------------------

"""
    handle_system_event(raw_input)
Central dispatcher for events coming from the Rust Warden.
Format: ITH_EVENT|type|data
"""
function handle_system_event(raw_input)
    parts = split(raw_input, "|")
    if length(parts) < 3
        return
    end

    type, data = parts[2], parts[3]

    if type == "SYSTEM" && data == "READY"
        println("🧠 Brain: System Ready. Initializing logic...")
    elseif type == "LEGO_EVENT"
        analyze_lego_event(data)
    elseif type == "SHELL_RESULT"
        handle_shell_result(data)
    else
        println("🧠 Brain: Received event of type: $type")
    end
end

"""
    dispatch_to_hand(action_type, data)
Sends an action request to the Rust Warden.
Format: ITH_ACTION|type|data

SECURITY: Mandatory Kernel approval before dispatch.
"""
function dispatch_to_hand(action_type, data)
    # 1. Create action proposal
    proposal = ActionProposal(
        action_type,
        0.8f0, # Confidence
        0.1f0, # Cost
        0.7f0, # Reward
        0.3f0, # Risk
        "Brain automated dispatch: $data"
    )

    # 2. Request Kernel approval (Standalone approve call)
    try
        # Using the hardened checkpoint variant of approve
        # This will throw SovereigntyViolation if risk > threshold
        token = Kernel.approve(proposal)

        # 3. If approved, dispatch via the ActionEmitter (Unix socket)
        # This ensures we use the unified production path

        # Compute params_hash (SHA256 of data)
        params_hash = bytes2hex(sha256(data))

        # Map risk_score to risk_level string for Rust
        risk_level = if token.risk_score > 0.8f0
            "critical"
        elseif token.risk_score > 0.6f0
            "high"
        elseif token.risk_score > 0.3f0
            "medium"
        else
            "low"
        end

        token_data = Dict(
            "token_id" => string(token.token_id),
            "capability_id" => token.capability_id,
            "params_hash" => params_hash,
            "cycle_number" => token.cycle,
            "created_at" => round(Int, datetime2unix(token.issued_at)),
            "expires_at" => round(Int, datetime2unix(token.expires_at)),
            "hmac_hex" => bytes2hex(token.kernel_signature),
            "risk_level" => risk_level
        )

        ActionEmitter.emit(action_type, data; flow_token=token_data)

        # Also print to STDOUT for legacy logging (prefixed as LOG)
        println("ITH_EVENT|BRAIN_DISPATCH|Approved action $action_type sent via emitter")
    catch e
        if e isa SovereigntyViolation
            @error "🛑 [SOVEREIGNTY VETO] Action blocked by Kernel" action=action_type reason=e.message
        else
            @error "🧠 [BRAIN ERROR] Kernel approval failed" error=string(e)
        end
    end
end

# Lego Registry System
# --------------------

function load_legos(path="./legos/")
    legos = Dict{String, Any}()
    if !isdir(path)
        mkdir(path)
    end

    for file in readdir(path)
        if endswith(file, ".json")
            try
                lego_data = JSON.parsefile(joinpath(path, file))
                name = get(lego_data, "name", "unnamed_lego")
                legos[name] = lego_data
                println("🧩 Loaded Lego: $name")
            catch e
                @warn "Failed to load Lego from $file: $e"
            end
        end
    end
    return legos
end

const LEGO_REGISTRY = load_legos()

# Analysis Logic
# --------------

function analyze_lego_event(data)
    try
        payload = JSON.parse(data)
        brick_id = get(payload, "brick_id", "unknown")
        category = get(payload, "category", "system")

        println("🧠 Thinking about $brick_id in category $category...")

        # Consolidation point for logic from adaptive-kernel:
        # - Plant growth analysis (Agrotech)
        # - Vulnerability assessment (Cyber)
        # - Security alerts (Vision)

        if category == "vision"
            # Vision logic migrated here
        elseif category == "agrotech"
            # IoT/Sensor logic migrated here
        end
    catch e
        @warn "Brain failed to analyze event: $e"
    end
end

function handle_shell_result(data)
    try
        result = JSON.parse(data)
        cmd = get(result, "command", "unknown")
        status = get(result, "status", -1)
        println("🧠 Analyzed shell result for '$cmd' (Status: $status)")
        # Brain can now react to command results
    catch e
        @warn "Brain failed to parse shell result: $e"
    end
end

# ============================================================================
# TRAINED BRAIN INTEGRATION
# ============================================================================
# Load and use the trained system tasks model

const BRAIN_LOADED = Ref(false)
const POLICY_WEIGHTS = Ref{Matrix{Float32}}(zeros(Float32, 8, 25))
const POLICY_BIAS = Ref{Vector{Float32}}(zeros(Float32, 8))

function load_trained_brain()
    model_paths = [
        "itheris_system_tasks_improved.json",
        "itheris_enhanced_trained.json",
        "itheris_continuous_trained.json"
    ]
    
    for path in model_paths
        full_path = joinpath(dirname(@__FILE__), path)
        if isfile(full_path)
            try
                data = JSON.parsefile(full_path)
                POLICY_WEIGHTS[] = convert.(Float32, hcat(data["policy_weights"]...))
                POLICY_BIAS[] = convert.(Float32, data["policy_bias"])
                BRAIN_LOADED[] = true
                println("🧠 Trained brain loaded from: $path")
                return true
            catch e
                @warn "Failed to load $path: $e"
            end
        end
    end
    println("🧠 No trained model found, using default logic")
    return false
end

# Softmax function (legacy - kept for compatibility)
function softmax(x::Vector{Float32})
    mx = maximum(x)
    ex = exp.(x .- mx)
    return ex ./ sum(ex)
end

# Global decision cache - 128 entry LRU cache
const DECISION_CACHE = OptimizedBrain.LRUCache{Vector{Float32}, Tuple{Int, Float32}}(128)

"""
    brain_decide(state_features::Vector{Float32}, num_actions::Int=5)

Optimized brain decision function with LRU caching and BLAS acceleration.
Cache key is quantized state features for near-miss similarity.
"""
function brain_decide(state_features::Vector{Float32}, num_actions::Int=5)
    if !BRAIN_LOADED[]
        return rand(1:num_actions), 0.5f0
    end
    
    # Create cache key from quantized features
    cache_key = OptimizedBrain.quantize_features(state_features, 2)
    
    # Check cache first
    return OptimizedBrain.get!(DECISION_CACHE, cache_key) do
        # Cache miss - compute decision
        compute_brain_decision(state_features, num_actions)
    end
end

"""
    compute_brain_decision(state_features::Vector{Float32}, num_actions::Int)

Internal computation using BLAS-accelerated matrix operations.
"""
function compute_brain_decision(state_features::Vector{Float32}, num_actions::Int)
    # Use pre-allocated buffer, fill with zeros first
    state = OptimizedBrain.STATE_BUFFER
    fill!(state, 0.0f0)
    n = min(length(state_features), 25)
    @inbounds for i in 1:n
        state[i] = state_features[i]
    end
    
    # BLAS-accelerated forward pass
    logits = OptimizedBrain.fast_forward(POLICY_WEIGHTS[], state, POLICY_BIAS[])
    
    # In-place softmax for efficiency
    probs = OptimizedBrain.fast_softmax!(logits)
    
    # Select best action from valid range
    valid_probs = view(probs, 1:num_actions)
    action = argmax(valid_probs)
    confidence = valid_probs[action]
    
    return (action, Float32(confidence))
end

"""
    get_brain_cache_stats()

Return cache performance statistics for monitoring.
"""
function get_brain_cache_stats()
    hits = DECISION_CACHE.hits
    misses = DECISION_CACHE.misses
    total = hits + misses
    hit_rate = total > 0 ? hits / total : 0.0
    return Dict(
        "hits" => hits,
        "misses" => misses,
        "hit_rate" => round(hit_rate, digits=4),
        "capacity" => DECISION_CACHE.capacity,
        "entries" => length(DECISION_CACHE.order)
    )
end

# Task-specific decision wrappers
function decide_file_action(size_mb::Real, age_days::Real, file_type::String, permissions::String)
    vec = zeros(Float32, 5)
    vec[1] = Float32(size_mb / 1000.0)
    vec[2] = Float32(age_days / 365.0)
    vec[3] = file_type == "text" ? 0.25f0 : file_type == "binary" ? 0.5f0 : file_type == "log" ? 0.75f0 : 1.0f0
    vec[4] = permissions == "none" ? 1.0f0 : permissions == "ro" ? 0.0f0 : 0.5f0
    vec[5] = 1.0f0
    
    action, conf = brain_decide(vec, 5)
    actions = ["read", "write", "delete", "ignore", "archive"]
    return actions[action], conf
end

function decide_shell_command(task_id::Int, system_load::Real, urgency::Real)
    vec = zeros(Float32, 8)
    vec[6] = Float32(task_id / 8.0)
    vec[7] = Float32(system_load)
    vec[8] = Float32(urgency)
    
    action, conf = brain_decide(vec, 8)
    actions = ["cmd_1", "cmd_2", "cmd_3", "cmd_4", "cmd_5", "cmd_6", "cmd_7", "cmd_8"]
    return actions[action], conf
end

function decide_code_priority(complexity::Real, has_bugs::Bool, is_critical::Bool, lines::Int)
    vec = zeros(Float32, 10)
    vec[9] = Float32(complexity / 10.0)
    vec[10] = has_bugs ? 1.0f0 : 0.0f0
    vec[11] = is_critical ? 1.0f0 : 0.0f0
    vec[12] = Float32(lines / 1000.0)
    
    action, conf = brain_decide(vec, 5)
    actions = ["high_priority", "medium_priority", "low_priority", "skip", "deep_analyze"]
    return actions[action], conf
end

function decide_resource_action(cpu_percent::Real, mem_percent::Real, queue_depth::Int)
    vec = zeros(Float32, 8)
    vec[16] = Float32(cpu_percent / 100.0)
    vec[17] = Float32(mem_percent / 100.0)
    vec[18] = Float32(queue_depth / 20.0)
    vec[19] = 1.0f0
    
    action, conf = brain_decide(vec, 5)
    actions = ["execute_now", "queue", "defer", "parallelize", "reject"]
    return actions[action], conf
end

# ============================================================================
# Main Execution Loop
# -------------------

function main_loop()
    println("🧠 ITHERIS Cortex (Brain) Online.")
    
    # Load trained brain
    load_trained_brain()
    
    println("🧠 Brain decision functions ready:")
    println("   - decide_file_action() - File operation decisions")
    println("   - decide_shell_command() - Command selection")
    println("   - decide_code_priority() - Analysis prioritization")
    println("   - decide_resource_action() - Resource scheduling")
    
    while true
        line = readline()
        if isempty(line) && eof(stdin)
            break
        end

        if startswith(line, "ITH_EVENT|")
            handle_system_event(line)
        end
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main_loop()
end
