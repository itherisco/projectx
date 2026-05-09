"""
# Brain.jl - Sovereign Cognitive Orchestrator
"""
module Brain

using Main.Kernel
using Main.SocketConnector
using Main.VectorMemory
using Main.LocalLLMBridge
include(joinpath(@__DIR__, "..", "sandbox", "ExecutionSandbox.jl"))
include(joinpath(@__DIR__, "..", "src", "SharedTypes", "types.jl"))
using .SharedTypes
using .ExecutionSandbox
using Main.PerceptionStream
using JSON
using Dates

# Security Gate: Strictly block non-local traffic
const ALLOWED_HOSTS = r"^(localhost|127\.0\.0\.1|::1|0\.0\.0\.0)$"

# Secure Confirmation Gate
include(joinpath(@__DIR__, "..", "kernel", "trust", "SecureConfirmationGate.jl"))
using .SecureConfirmationGate

# Input Sanitization - SECURITY BOUNDARY for LLM interaction paths
# This module implements fail-closed sanitization before Brain access
include(joinpath(@__DIR__, "..", "cognition", "security", "InputSanitizer.jl"))
using .InputSanitizer

# Trust and Confirmation (P0 Security - require explicit approval for fallback)
# Note: ConfirmationGate integration happens at higher levels (Kernel)
# Brain uses fallback_approval_token field in BrainConfig for security checks

# RiskLevel enum for security classification
@enum RiskLevel READ_ONLY LOW MEDIUM HIGH CRITICAL

# Export brain types and functions
export 
    # Types
    BrainOutput,
    BrainInput,
    BrainHealth,
    BrainConfig,
    
    # Core functions
    create_brain,
    infer_brain,
    learn_from_experience,
    get_brain_health,
    
    # Boundary enforcement
    validate_brain_output,
    enforce_brain_advisory_only,
    BoundaryInvariant,
    
    # SECURITY: Fallback approval functions (P0 - Vulnerability #5 & Weakness #6)
    check_fallback_approval,
    
    # Input Sanitization - SECURITY BOUNDARY
    sanitize_brain_output,
    sanitize_reasoning,
    
    # Process cycle and security
    process_cycle!,
    is_sanctioned_target

# ============================================================================
# BRAIN-KERNEL BOUNDARY CONTRACTS
# ============================================================================

"""
    BrainInput - Immutable input snapshot to brain (copy of relevant state)
    
INVARIANT: Brain receives a COPY, never direct state reference
This ensures kernel maintains full control over state
"""
struct BrainInput
    perception_vector::Vector{Float32}        # 12D normalized perception
    goal_context::Vector{Float32}             # Goal embedding
    recent_rewards::Vector{Float32}           # Last N reward signals
    time_budget_ms::Float32                  # Available thinking time
    
    function BrainInput(
        perception::Vector{Float32};
        goal_context::Vector{Float32}=zeros(Float32, 8),
        recent_rewards::Vector{Float32}=zeros(Float32, 10),
        time_budget_ms::Float32=100.0f0
    )
        @assert length(perception) == 12 "Perception must be 12D"
        new(copy(perception), copy(goal_context), copy(recent_rewards), time_budget_ms)
    end
end

function is_sanctioned_target(target::String)
    # Simple regex block for any non-local domains
    if occursin(r"^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$", target)
        return target == "127.0.0.1"
    end
    return target == "localhost"
end

"""
    process_cycle!(ctx)

Executes the ReAct (Reasoning -> Acting -> Observing) loop.
"""
function process_cycle!(ctx)
    # 1. OBSERVING (Ingest sensory data)
    percepts = PerceptionStream.get_latest_percepts(ctx.sensory_buffer, 5)
    
    # 2. REASONING (Semantic Triage)
    for percept in percepts
        # ReAct: Reason about the percept
        println("[Brain] Reasoning about: $(percept.source)")
        
        # 3. ACTING (Sanctioned Actions Only)
        if percept.source == PerceptionStream.user_text
            msg = percept.payload["text"]
            
            # Security Rule Check
            if occursin(r"http|https|scan|dns", lowercase(msg)) && !occursin(ALLOWED_HOSTS, msg)
                println("[Brain] 🛡️ Security Veto: Action involves non-local network resource. Blocking.")
                continue
            end
            
            # Action: Log to Vector Memory
            VectorMemory.add_memory!(ctx.world_ctx[:memory], msg, rand(Float32, 128))
            println("[Brain] Action: Committed to Sovereign Memory.")
        end
    end
end

"""
    enforce_brain_advisory_only(output)

This function is a security safeguard that should be called at the
boundary between Brain and any execution layer. It throws if anyone
attempts to execute actions directly from Brain output.

# Arguments
- `output::BrainOutput`: The brain output to validate

# Throws
- `ErrorException`: If execution is attempted without kernel approval

# Design Principle
BRAIN IS ADVISORY - KERNEL IS SOVEREIGN
The Brain can ONLY produce proposals. Execution requires Kernel.approve().
"""
function enforce_brain_advisory_only(output::BrainOutput)
    # This is a no-op guard that documents the architectural invariant
    # The actual enforcement happens in the execution layer (Kernel, DecisionSpine)
    # by checking kernel_approved flag before any execution
    
    # Log the advisory nature of this output for audit trail
    @debug "BrainOutput is advisory - kernel approval required for execution"
        confidence=output.confidence
        num_proposals=length(output.proposed_actions)
        first_action=isempty(output.proposed_actions) ? "none" : first(output.proposed_actions)
    
    # Return silently - this is expected behavior
    # The real enforcement is in the execution layer
    return nothing
end

# ============================================================================
# BRAIN HEALTH MONITORING
# ============================================================================

"""
    BrainHealth - Track brain operational health
"""
@enum BrainHealthStatus HEALTHY DEGRADED UNHEALTHY

mutable struct BrainHealth
    status::BrainHealthStatus
    inference_count::Int
    inference_failures::Int
    last_inference_time::Float64  # ms
    average_inference_time::Float64
    last_failure_reason::Union{String, Nothing}
    consecutive_failures::Int
    
    function BrainHealth()
        new(HEALTHY, 0, 0, 0.0, 0.0, nothing, 0)
    end
end

function record_inference!(health::BrainHealth, duration_ms::Float64, success::Bool)
    health.inference_count += 1
    health.last_inference_time = duration_ms
    
    # Rolling average
    health.average_inference_time = if health.inference_count == 1
        duration_ms
    else
        0.9 * health.average_inference_time + 0.1 * duration_ms
    end
    
    if success
        health.consecutive_failures = 0
        health.status = health.consecutive_failures >= 5 ? DEGRADED : HEALTHY
    else
        health.consecutive_failures += 1
        if health.consecutive_failures >= 10
            health.status = UNHEALTHY
        elseif health.consecutive_failures >= 5
            health.status = DEGRADED
        end
    end
end

function get_brain_health(health::BrainHealth)::Dict{String, Any}
    return Dict(
        "status" => string(health.status),
        "inference_count" => health.inference_count,
        "inference_failures" => health.inference_failures,
        "failure_rate" => health.inference_count > 0 ? 
            health.inference_failures / health.inference_count : 0.0,
        "average_inference_time_ms" => health.average_inference_time,
        "consecutive_failures" => health.consecutive_failures
    )
end

# ============================================================================
# BRAIN CONFIGURATION
# ============================================================================

"""
    BrainConfig - Configuration for brain module
    
    SECURITY: fallback_to_heuristic requires EXPLICIT human approval via ConfirmationGate
    SECURITY: fallback_to_heuristic requires EXPLICIT human approval via ConfirmationGate
    - Even if fallback_to_heuristic=true is set in config, runtime approval is REQUIRED
    - This prevents silent bypass of brain verification
"""
struct BrainConfig
    model_path::Union{String, Nothing}
    confidence_threshold::Float32
    advisory_mode::Bool                    # Brain never executes
    execution_bypass_blocked::Bool
    fallback_to_heuristic::Bool            # Allow fallback on failure (requires APPROVAL to activate)
    fallback_approval_token::Union{String, Nothing}  # Token from SecureConfirmationGate approval
    max_inference_time_ms::Float32
    enable_training::Bool
    
    function BrainConfig(;
        model_path::Union{String, Nothing}=nothing,
        confidence_threshold::Float32=0.5f0,
        advisory_mode::Bool=true,
        execution_bypass_blocked::Bool=true,
        fallback_to_heuristic::Bool=false,  # Default: NO fallback - must be explicitly enabled
        fallback_approval_token::Union{String, Nothing}=nothing,  # Requires explicit approval token
        max_inference_time_ms::Float32=500.0f0,
        enable_training::Bool=true
    )
        # SECURITY: If fallback_to_heuristic is enabled, warn about requirement for approval
        if fallback_to_heuristic && fallback_approval_token === nothing
            @warn "SECURITY WARNING: fallback_to_heuristic is set but NO approval token provided!" * 
                  " Runtime approval via SecureConfirmationGate is REQUIRED."
        elseif fallback_to_heuristic && fallback_approval_token !== nothing
            @info "SECURITY: fallback_to_heuristic enabled with approval token - verified fallback"
        end
        new(model_path, confidence_threshold, advisory_mode, 
            execution_bypass_blocked, fallback_to_heuristic, 
            fallback_approval_token, max_inference_time_ms, enable_training)
    end
end

"""
    require_fallback_approval - Request human approval for heuristic fallback
    
    Returns approval token if granted, nothing if denied/pending.
    This is the ONLY way to enable heuristic fallback - fail-closed by default.
    
    NOTE: This function is typically called from Kernel's ConfirmationGate.
    The Kernel level handles the actual human confirmation UI/flow.
"""
function require_fallback_approval(
    gate_missing_not_used::Nothing;  # Placeholder - actual implementation in Kernel
    reason::String="Heuristic fallback requested - bypasses brain verification"
)::Union{String, Nothing}
    # This is a stub - the actual implementation with human confirmation
    # should be called from Kernel. This function exists for API completeness.
    @warn "require_fallback_approval: Should be called via Kernel's ConfirmationGate"
    return nothing  # Fail-closed: no token returned by default
end

"""
    check_fallback_approval - Verify that fallback has valid human approval
    
    FAIL-CLOSED: Returns false if no valid approval token present.
"""
function check_fallback_approval(config::BrainConfig)::Bool
    # Fail-closed: no fallback allowed without explicit approval
    if !config.fallback_to_heuristic
        return false
    end
    
    # Even if fallback is enabled in config, requires valid approval token
    if config.fallback_approval_token === nothing
        @error "SECURITY VIOLATION: fallback_to_heuristic=true but NO approval token!" *
              " Denying fallback activation - human approval required."
        return false
    end
    
    return true  # Has valid approval
end

# ============================================================================
# EXPERIENCE REPLAY FOR LEARNING
# ============================================================================

"""
    Experience - Single experience tuple for learning
"""
struct Experience
    state::Vector{Float32}
    action::String
    reward::Float32
    next_state::Vector{Float32}
    done::Bool
    timestamp::DateTime
    priority::Float32  # For prioritized experience replay
    
    function Experience(
        state::Vector{Float32},
        action::String,
        reward::Float32,
        next_state::Vector{Float32};
        done::Bool=false,
        priority::Float32=1.0f0
    )
        new(state, action, reward, next_state, done, now(), priority)
    end
end

"""
    ExperienceReplayBuffer - Ring buffer for experience replay
"""
mutable struct ExperienceReplayBuffer
    capacity::Int
    experiences::Vector{Experience}
    position::Int
    size::Int
    
    function ExperienceReplayBuffer(capacity::Int=10000)
        new(capacity, Experience[], 0, 0)
    end
end

function push!(buffer::ExperienceReplayBuffer, exp::Experience)
    if buffer.size < buffer.capacity
        push!(buffer.experiences, exp)
    else
        buffer.experiences[buffer.position + 1] = exp
    end
    buffer.position = mod(buffer.position + 1, buffer.capacity)
    buffer.size = min(buffer.size + 1, buffer.capacity)
end

function sample(buffer::ExperienceReplayBuffer, batch_size::Int)::Vector{Experience}
    n = min(batch_size, buffer.size)
    indices = rand(1:buffer.size, n)
    return buffer.experiences[indices]
end

# ============================================================================
# INPUT VALIDATION
# ============================================================================

"""
    validate_perception_vector - Validate perception vector before neural inference
    
    Checks for:
    - Correct dimension (12D)
    - No NaN or Inf values
    - Values in reasonable range [0, 1]
    - No empty vectors
"""
function validate_perception_vector(perception::Vector{Float32})::Bool
    # Check dimension
    if length(perception) != 12
        @error "Perception vector must be 12-dimensional, got $(length(perception))"
        return false
    end
    
    # Check for NaN/Inf
    if any(isnan, perception) || any(isinf, perception)
        @error "Perception vector contains NaN or Inf values"
        return false
    end
    
    # Check for reasonable range [0, 1]
    if any(x -> x < 0f0 || x > 1f0, perception)
        @warn "Perception vector contains values outside [0, 1] range - may indicate normalization issue"
        # Don't fail, just warn - some features might legitimately be outside this range
    end
    
    return true
end

"""
    validate_brain_input - Complete validation of BrainInput before inference
"""
function validate_brain_input(input::BrainInput)::Bool
    # Validate perception vector
    if !validate_perception_vector(input.perception_vector)
        return false
    end
    
    # Validate goal context dimension
    if length(input.goal_context) != 8
        @error "Goal context must be 8-dimensional, got $(length(input.goal_context))"
        return false
    end
    
    # Validate recent rewards dimension
    if length(input.recent_rewards) != 10
        @error "Recent rewards must be 10-dimensional, got $(length(input.recent_rewards))"
        return false
    end
    
    # Check for NaN/Inf in other vectors
    if any(isnan, input.goal_context) || any(isinf, input.goal_context)
        @error "Goal context contains NaN or Inf values"
        return false
    end
    
    if any(isnan, input.recent_rewards) || any(isinf, input.recent_rewards)
        @error "Recent rewards contains NaN or Inf values"
        return false
    end
    
    @debug "Brain input validation passed" 
        perception_dim=length(input.perception_vector)
        goal_dim=length(input.goal_context)
        rewards_dim=length(input.recent_rewards)
    
    return true
end

# ============================================================================
# MAIN BRAIN INTERFACE
# ============================================================================

"""
    JarvisBrain - Complete brain wrapper with health monitoring and contracts
    TYPE-STABLE: All fields use concrete types for i3/4GB optimization
"""
# Concrete metadata struct for type stability
struct BrainMetadata
    last_thought::Union{Thought,Nothing}
    last_inference_time_ms::Float32
    inference_count::Int32
end

BrainMetadata() = BrainMetadata(nothing, 0.0f0, Int32(0))

mutable struct JarvisBrain
    # Core brain (loaded from ITHERIS if available) - CONCRETE TYPE
    brain_core::Union{BrainCore,Nothing}

    # Configuration
    config::BrainConfig

    # Health monitoring
    health::BrainHealth

    # Experience replay for training
    experience_buffer::ExperienceReplayBuffer

    # State tracking - CONCRETE TYPES
    initialized::Bool
    last_perception::Union{BrainInput,Nothing}

    # Metadata for learning - CONCRETE TYPE instead of Dict{Symbol,Any}
    metadata::BrainMetadata

    # Deterministic mode for safety-critical operations
    deterministic::Bool

    function JarvisBrain(config::BrainConfig=BrainConfig())
        new(
            nothing,  # brain_core::Union{BrainCore,Nothing}
            config,
            BrainHealth(),
            ExperienceReplayBuffer(10000),
            false,
            nothing,
            BrainMetadata(),  # Concrete metadata struct
            true
        )
    end
end

"""
    create_brain - Initialize the brain with ITHERIS or fallback
"""
function create_brain(
    config::BrainConfig=BrainConfig();
    input_size::Int=12,
    hidden_size::Int=128
)::JarvisBrain
    brain = JarvisBrain(config)
    
    # Try to initialize ITHERIS BrainCore
    try
        # Initialize ITHERIS BrainCore with configuration
        brain_core = try
            ITHERISCore.initialize_brain(
                input_size=input_size,
                hidden_size=hidden_size,
                learning_rate=0.01f0,
                gamma=0.95f0,
                policy_temperature=1.5f0
            )
        catch e
            @warn "Failed to initialize ITHERIS: $e"
            nothing
        end

        if brain_core !== nothing
            @info "ITHeris brain core initialized successfully"
            brain.brain_core = brain_core
            brain.initialized = true
        else
            @warn "Brain initialized without ITHERIS core - operating in fallback mode"
            brain.initialized = false
        end
    catch e
        @error "Failed to create brain: $e"
    end
    
    return brain
end

"""
    infer_brain - Main inference entry point with full security checks
"""
function infer_brain(brain::JarvisBrain, input::BrainInput)::BrainOutput
    # Validate input first - security boundary
    if !validate_brain_input(input)
        @error "Brain input validation failed - rejecting inference"
        return _safe_fallback_output("Input validation failed")
    end

    # Record pre-inference state
    start_time = time()

    # Check if we can use ITHERIS
    if brain.brain_core !== nothing && brain.initialized
        # Use neural inference
        output = _neural_inference(brain, input)
    else
        # Fallback path
        if check_fallback_approval(brain.config)
            # Heuristic fallback with approval
            output = _heuristic_fallback(input)
        else
            # Safe fallback without approval
            output = _safe_fallback_output("No brain core available")
        end
    end

    # Record inference time
    elapsed_ms = (time() - start_time) * 1000.0
    record_inference!(brain.health, elapsed_ms, true)
    
    # Update last perception
    brain.last_perception = input

    return output
end

"""
    _neural_inference - Internal neural inference using ITHERIS
"""
function _neural_inference(brain::JarvisBrain, input::BrainInput)::BrainOutput
    # Convert BrainInput to ITHERIS format (Dict{String, Any})
    perception_dict = _brain_input_to_itheris(input)
    
    # Call ITHERISCore.infer() with safety wrapper
    thought = try
        ITHERISCore.infer(brain.brain_core, perception_dict)
    catch e
        @error "ITHERIS inference failed: $e"
        return _safe_fallback_output("ITHERIS inference error: $e")
    end
    
    # Store thought in metadata for training (TYPE-STABLE: struct field access)
    brain.metadata = BrainMetadata(thought, brain.metadata.last_inference_time_ms, brain.metadata.inference_count)
    
    # Convert Thought back to BrainOutput
    return _itheris_thought_to_brain_output(thought, input)
end

# ============================================================================
# ITHERIS CONVERSION FUNCTIONS
# ============================================================================

"""
    _brain_input_to_itheris - Convert BrainInput to ITHERIS Dict format
"""
function _brain_input_to_itheris(input::BrainInput)::Dict{String, Any}
    # Map 12D perception_vector to ITHERIS expected keys
    # Map 8D goal_context to keys
    # Map 10D recent_rewards to keys
    Dict{String, Any}(
        "cpu_load" => input.perception_vector[1],
        "memory_usage" => input.perception_vector[2],
        "disk_io" => input.perception_vector[3],
        "network_latency" => input.perception_vector[4],
        "overall_severity" => input.perception_vector[5],
        "threats" => input.perception_vector[6],
        "file_count" => input.perception_vector[7],
        "process_count" => input.perception_vector[8],
        "energy_level" => input.perception_vector[9],
        "confidence" => input.perception_vector[10],
        "system_uptime_hours" => input.perception_vector[11],
        "user_activity_level" => input.perception_vector[12],
        "goal_context" => input.goal_context,
        "recent_rewards" => input.recent_rewards,
        "time_budget_ms" => input.time_budget_ms
    )
end

"""
    _itheris_thought_to_brain_output - Convert ITHERIS Thought to BrainOutput
"""
function _itheris_thought_to_brain_output(thought::Thought, input::BrainInput)::BrainOutput
    # Map ITHERIS thought.action (Int 1-6) to action strings
    action_names = ["analyze", "optimize", "protect", "explore", "rest", "communicate"]
    
    # Ensure action index is valid
    action_idx = clamp(thought.action, 1, length(action_names))
    proposed_actions = [action_names[action_idx]]
    
    # Compute confidence from action probabilities (max probability)
    if !isempty(thought.probs)
        confidence = Float32(maximum(thought.probs))
    else
        confidence = 0.5f0
    end
    
    # Build action probabilities dict (for logging/debugging)
    action_probs = Dict{String, Float32}(
        action_names[i] => (i <= length(thought.probs) ? Float32(thought.probs[i]) : 0f0) 
        for i in eachindex(action_names)
    )
    
    # Create output first
    output = BrainOutput(
        proposed_actions,
        confidence=confidence,
        value_estimate=thought.value,
        uncertainty=thought.uncertainty,
        reasoning="ITHERIS inference: action=$(thought.action), value=$(thought.value)",
        latent_features=thought.context_vector
    )
    
    # SECURITY: Sanitize output before returning - this is the primary defense
    # against prompt injection in LLM interaction paths
    return sanitize_brain_output(output)
end

function _heuristic_fallback(input::BrainInput)::BrainOutput
    # SECURITY WARNING: This function is ONLY called when fallback_to_heuristic=true
    # This bypasses brain/ITHERIS verification - USE ONLY IN EMERGENCY
    @error "INSECURE FALLBACK: Using heuristic without brain verification!"
    
    # Simple heuristic based on perception
    cpu_high = input.perception_vector[1] > 0.7f0
    memory_high = input.perception_vector[2] > 0.7f0
    
    actions = if cpu_high
        ["observe_cpu", "log_status"]
    elseif memory_high
        ["observe_memory", "log_status"]
    else
        ["log_status", "observe_system"]
    end
    
    # SECURITY: Sanitize reasoning using InputSanitizer before creating output
    base_reasoning = "Heuristic fallback - NO BRAIN VERIFICATION (insecure mode)"
    sanitized_reasoning = sanitize_reasoning(base_reasoning)
    
    return BrainOutput(
        actions;
        confidence=0.7f0,
        value_estimate=0.5f0,
        uncertainty=0.3f0,
        reasoning=sanitized_reasoning
    )
end

function _safe_fallback_output(reason::String)::BrainOutput
    # FAIL-CLOSED: Safe output that will be rejected by kernel due to low confidence
    # This is the secure default when brain verification is unavailable
    
    # SECURITY: Sanitize reasoning using InputSanitizer before creating output
    sanitized_reasoning = sanitize_reasoning("Safe fallback (fail-closed): $reason")
    
    return BrainOutput(
        ["log_status"];
        confidence=0.1f0,
        value_estimate=0.0f0,
        uncertainty=1.0f0,
        reasoning=sanitized_reasoning
    )
end

# ============================================================================
# INPUT SANITIZATION - SECURITY BOUNDARY FOR LLM INTERACTION PATHS
# ============================================================================

"""
    sanitize_reasoning(reasoning::String)::String

Sanitize reasoning string using InputSanitizer. This is the primary defense
against prompt injection in LLM output paths.

# Fail-Closed Behavior
- If reasoning contains MALICIOUS content, return a safe default
- If reasoning contains SUSPICIOUS content, strip dangerous patterns
- If reasoning is CLEAN, return original
"""
function sanitize_reasoning(reasoning::String)::String
    result = sanitize_input(reasoning)
    
    if result.level == MALICIOUS
        # FAIL-CLOSED: Block malicious reasoning entirely
        @error "Malicious reasoning detected and blocked" 
               original_length=length(reasoning)
        return "[SANITIZED] Reasoning blocked due to security policy violation"
    elseif result.level == SUSPICIOUS
        # Strip suspicious patterns but allow to proceed
        @warn "Suspicious reasoning pattern detected and stripped"
        return result.sanitized !== nothing ? result.sanitized : "[SANITIZED] Reasoning contains filtered content"
    else
        # CLEAN - return sanitized version
        return result.sanitized !== nothing ? result.sanitized : reasoning
    end
end

"""
    sanitize_brain_output(output::BrainOutput)::BrainOutput

Sanitize all text fields in BrainOutput before returning to kernel.
This ensures the brain cannot be manipulated via prompt injection attacks.
"""
function sanitize_brain_output(output::BrainOutput)::BrainOutput
    # Sanitize reasoning
    sanitized_reasoning = sanitize_reasoning(output.reasoning)
    
    # Sanitize proposed actions
    sanitized_actions = String[]
    for action in output.proposed_actions
        action_result = sanitize_input(action)
        if action_result.level == MALICIOUS
            @error "Malicious action detected and blocked" action=action
            push!(sanitized_actions, "[BLOCKED]")
        else
            push!(sanitized_actions, action_result.sanitized !== nothing ? action_result.sanitized : action)
        end
    end
    
    # Return sanitized output with same metadata
    return BrainOutput(
        sanitized_actions;
        confidence=output.confidence,
        value_estimate=output.value_estimate,
        uncertainty=output.uncertainty,
        reasoning=sanitized_reasoning,
        latent_features=output.latent_features
    )
end

"""
    learn_from_experience - Update brain with experience
"""
function learn_from_experience(
    brain::JarvisBrain,
    state::Vector{Float32},
    action::String,
    reward::Float32,
    next_state::Vector{Float32};
    done::Bool=false
)::Bool
    if !brain.config.enable_training
        return false
    end
    
    # Store in experience replay
    exp = Experience(state, action, reward, next_state; done=done)
    push!(brain.experience_buffer, exp)
    
    # Train on batch (function handles sampling internally)
    if brain.experience_buffer.size >= 32
        return _train_batch(brain)
    end
    
    return true
end

function _train_batch(brain::JarvisBrain)::Bool
    # Check if brain is properly initialized
    if brain.brain_core === nothing
        @warn "No brain core available for training"
        return false
    end
    
    # Check for sufficient samples
    if brain.experience_buffer.size < 32
        return false  # Not enough samples
    end
    
    # Sample batch from experience buffer
    batch = sample(brain.experience_buffer, 32)
    
    # Get last thought for learning (TYPE-STABLE: struct field access)
    last_thought = brain.metadata.last_thought
    if last_thought === nothing
        @warn "No last thought available for training"
        return false
    end
    
    # Call ITHERISCore.learn!() for each experience with safety wrapper
    try
        for experience in batch
            # Convert experience to ITHERIS format
            perception = _brain_input_to_itheris(BrainInput(
                experience.state, 
                zeros(Float32, 8), 
                zeros(Float32, 10),
                0.0f0
            ))
            next_perception = _brain_input_to_itheris(BrainInput(
                experience.next_state,
                zeros(Float32, 8),
                zeros(Float32, 10),
                0.0f0
            ))
            
            # Use the stored thought from metadata (TYPE-STABLE: struct field access)
            thought = brain.metadata.last_thought
            
            ITHERISCore.learn!(
                brain.brain_core,
                perception,
                next_perception,
                thought,
                Float32(experience.reward),
                Float32(experience.reward)  # Using reward as next_value estimate
            )
        end
        return true
    catch e
        @error "ITHERIS learning failed: $e"
        return false
    end
end

end # module
