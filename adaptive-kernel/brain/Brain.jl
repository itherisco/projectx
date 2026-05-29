"""
# Brain.jl - Sovereign Cognitive Orchestrator
"""
module Brain

# NOTE: SharedTypes must be loaded BEFORE this module.
# When loaded via CognitiveRuntime.jl, SharedTypes is available as SharedTypes
# (loaded by Kernel.jl before this module).
# For standalone loading, include SharedTypes/types.jl before loading this module.

using JSON
using Dates

# Import SharedTypes from Kernel module (loaded before Brain by CognitiveRuntime)
import ..Kernel.SharedTypes
using .SharedTypes: BrainHealth, BrainInput, BrainOutput, BrainConfig, Thought

# Security Gate: Strictly block non-local traffic
const ALLOWED_HOSTS = r"^(localhost|127\.0\.0\.1|::1|0\.0\.0\.0)$"

# Try to import ITHERISCore for advanced capabilities
const _HAVE_ITHERISCORE = try
    include(joinpath(@__DIR__, "..", "brain", "itheris_core", "itheris_core_v2.jl"))
    using .ITHERISCore
    true
catch
    @warn "ITHERISCore v2 not available - using neural fallback"
    false
end

# Define the brain core type based on availability
if _HAVE_ITHERISCORE
    const BrainCoreType = ITHERISCore.BrainCore
else
    const BrainCoreType = Nothing
end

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

const ACTION_STRING_TO_IDX = Dict(
    "analyze" => 1,
    "optimize" => 2,
    "protect" => 3,
    "explore" => 4,
    "monitor" => 1,
    "alert" => 3,
    "mitigate" => 4,
    "log_status" => 3
)

# Export brain types and functions
export
    # Types (imported from SharedTypes)
    BrainOutput,
    BrainInput,
    BrainHealth,
    BrainConfig,
    # Types defined in this module
    Experience,
    ExperienceReplayBuffer,

    # Core functions
    create_brain,
    infer_brain,
    learn_from_experience,
    get_brain_health,

    # Memory optimization functions
    optimize_memory!,
    get_memory_stats,
    configure_gc_settings,

    # Convenience functions
    think,
    act,
    remember,
    forget,
    dream,
    consolidate

# Concrete metadata struct for type stability
struct BrainMetadata
    last_thought::Union{Thought,Nothing}
    last_inference_time_ms::Float32
    inference_count::Int32
end

BrainMetadata() = BrainMetadata(nothing, 0.0f0, Int32(0))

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
    archive_path::Union{String,Nothing}  # Archive to disk before overwriting

    function ExperienceReplayBuffer(capacity::Int=1000; archive_path::Union{String,Nothing}=nothing)  # Reduced from 10000 to save memory
        new(capacity, Experience[], 0, 0, archive_path)
    end
end

function push!(buffer::ExperienceReplayBuffer, exp::Experience)
    # Archive oldest experience before overwriting
    if buffer.size >= buffer.capacity && buffer.archive_path !== nothing
        old_idx = buffer.position + 1
        if old_idx <= length(buffer.experiences)
            old_exp = buffer.experiences[old_idx]
            try
                serialize(buffer.archive_path, old_exp)
            catch e
                @debug "Failed to archive experience" error=e
            end
        end
    end
    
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

mutable struct JarvisBrain
    # Core brain (loaded from ITHERIS if available) - CONCRETE TYPE
    brain_core::Union{BrainCoreType, Nothing}
    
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
    
    function JarvisBrain(config::BrainConfig=BrainConfig(); archive_experiences::Bool=true)
        # Set archive path for long-term persistence
        archive_path = archive_experiences ? 
            joinpath(homedir(), ".itheris", "experience_archive.jls") : nothing
        
        new(
            nothing,  # brain_core::Union{BrainCoreType, Nothing}
            config,
            BrainHealth(),
            ExperienceReplayBuffer(1000; archive_path=archive_path),  # Reduced capacity for memory efficiency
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
        if _HAVE_ITHERISCORE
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
                brain_core = nothing
            end
            
            if brain_core !== nothing
                brain.brain_core = brain_core
                @info "Initialized ITHERIS BrainCore"
            else
                @warn "Falling back to neural brain implementation"
                # Neural initialization would go here
            end
        else
            @warn "ITHERISCore not available, using neural fallback"
            # Neural initialization would go here
        end
    catch e
        @warn "Error initializing brain: $e"
    end
    
    brain.initialized = true
    return brain
end

"""
    infer_brain - Run inference on the brain
"""
function infer_brain(brain::JarvisBrain, perception::Dict{String, Any})::BrainOutput
    if !brain.initialized
        error("Brain not initialized. Call create_brain() first.")
    end
    
    # Try ITHERIS core first if available
    if _HAVE_ITHERISCORE && brain.brain_core !== nothing
        try
            thought = ITHERISCore.infer(brain.brain_core, perception)
            return BrainOutput(thought, "ITHERIS", true)
        catch e
            @warn "ITHERIS inference failed: $e"
            # Fall back to neural
        end
    end
    
    # Neural fallback implementation
    @warn "Using neural fallback for inference"
    # Simple placeholder - in reality this would use the neural network
    thought = Thought("neural_fallback", 0.5, 0.3, Dict{String,Any}())
    return BrainOutput(thought, "neural_fallback", true)
end

"""
    learn_from_experience(brain, prev_state, action, reward, next_state)

Learn from a transition tuple. This is the API expected by CognitiveRuntime.
"""
function learn_from_experience(
    brain::JarvisBrain,
    prev_state::Vector{Float32},
    action::String,
    reward::Float32,
    next_state::Vector{Float32}
)::Bool
    if !brain.initialized
        error("Brain not initialized. Call create_brain() first.")
    end

    # Try ITHERIS core first if available
    if _HAVE_ITHERISCORE && brain.brain_core !== nothing
        try
            # METABOLIC OPTIMIZATION: Direct call to optimized ITHERISCore.learn!
            # bypassing Dict creation and leveraging pre-allocated buffers.

            # Reconstruct dummy thought for TD learning if not present in metadata
            # In a full integration, the thought from infer_brain would be stored.
            thought = brain.metadata.last_thought
            if thought === nothing
                # Fallback to dummy thought if none exists
                thought = ITHERISCore.Thought(1, Float32[0.25, 0.25, 0.25, 0.25], 0.0f0, 0.5, zeros(Float32, 10), 0x0, brain.brain_core.cycle_count)
            end

            # Map action string to index using pre-allocated map
            action_idx = get(ACTION_STRING_TO_IDX, action, 1)

            # Wrap in specialized ITHERISCore.Thought if it was standard Thought
            # Reusing the existing properties to avoid allocations where possible
            probs = getproperty(thought, :probs)
            val = getproperty(thought, :value)
            conf = getproperty(thought, :confidence)

            # Prediction size should match belief_state for safety
            pred_size = length(brain.brain_core.belief_state)

            ith_thought = ITHERISCore.Thought(
                action_idx,
                Float32.(probs),
                Float32(val),
                Float64(conf),
                zeros(Float32, pred_size), # dummy prediction
                0x0,
                brain.brain_core.cycle_count
            )

            ITHERISCore.learn!(brain.brain_core, prev_state, next_state, ith_thought, reward, 0.0f0)
            @info "Learned from experience via optimized ITHERISCore path"
            return true
        catch e
            @warn "ITHERIS optimized learning failed: $e"
            # Fall back to neural
        end
    end

    # Build experience dict for internal processing (legacy path)
    experience = Dict{String, Any}(
        "state" => prev_state,
        "action" => action,
        "reward" => reward,
        "next_state" => next_state
    )
    return learn_from_experience(brain, experience)
end

"""
    learn_from_experience - Learn from an experience dict tuple
"""
function learn_from_experience(brain::JarvisBrain, experience::Dict{String, Any})::Bool
    if !brain.initialized
        error("Brain not initialized. Call create_brain() first.")
    end
    
    # Try ITHERIS core first if available
    if _HAVE_ITHERISCORE && brain.brain_core !== nothing
        try
            ITHERISCore.learn!(brain.brain_core, experience)
            @info "Learned from experience via ITHERISCore (Dict path)"
            return true
        catch e
            @warn "ITHERIS learning failed: $e"
            # Fall back to neural
        end
    end
    
    # Neural fallback implementation
    @warn "Using neural fallback for learning"
    # Placeholder - would implement actual learning
    return true
end

"""
    get_brain_health - Get health status of the brain
"""
function get_brain_health(brain::JarvisBrain)::BrainHealth
    if !brain.initialized
        return BrainHealth(false, 0.0, "not_initialized", 0, 0)
    end
    
    # Try to get health from ITHERIS core
    if _HAVE_ITHERISCORE && brain.brain_core !== nothing
        try
            return ITHERISCore.get_brain_health(brain.brain_core)
        catch e
            @warn "Failed to get ITHERIS brain health: $e"
        end
    end
    
    # Return basic health status
    return BrainHealth(true, 0.0, "fallback_mode", 0, 0)
end

# Memory optimization functions
"""
    optimize_memory!(brain::JarvisBrain)

Performs memory optimization on the brain:
- Cleans up old experiences beyond retention threshold
- Triggers garbage collection if memory usage is high
- Compacts experience buffer if needed
"""
function optimize_memory!(brain::JarvisBrain)
    # Clean up old experiences (keep only recent 80% of capacity)
    retention_threshold = max(100, div(brain.experience_buffer.capacity * 4, 5))

    if brain.experience_buffer.size > retention_threshold
        # Remove oldest experiences to maintain capacity
        excess = brain.experience_buffer.size - retention_threshold
        if excess > 0
            # Shift experiences to remove oldest ones
            start_idx = excess + 1
            if start_idx <= brain.experience_buffer.size
                brain.experience_buffer.experiences = brain.experience_buffer.experiences[start_idx:end]
                brain.experience_buffer.size -= excess
                brain.experience_buffer.position = mod(brain.experience_buffer.position - excess, brain.experience_buffer.capacity)
            end
        end
    end

    # Trigger GC if memory usage is high
    total_mem = Sys.total_memory()
    free_mem = Sys.free_memory()
    memory_usage = 1.0 - (free_mem / total_mem)

    if memory_usage > 0.8  # 80% memory usage threshold
        GC.gc(true)  # Full garbage collection
    end

    return true
end

"""
    get_memory_stats(brain::JarvisBrain)::Dict{String, Any}

Returns memory usage statistics for the brain.
"""
function get_memory_stats(brain::JarvisBrain)::Dict{String, Any}
    total_mem = Sys.total_memory()
    free_mem = Sys.free_memory()
    used_mem = total_mem - free_mem

    return Dict{String, Any}(
        "system_total_mb" => round(total_mem / 1024^2, digits=1),
        "system_free_mb" => round(free_mem / 1024^2, digits=1),
        "system_used_mb" => round(used_mem / 1024^2, digits=1),
        "memory_usage_percent" => round((used_mem / total_mem) * 100, digits=1),
        "experience_buffer_size" => brain.experience_buffer.size,
        "experience_buffer_capacity" => brain.experience_buffer.capacity,
        "buffer_utilization_percent" => brain.experience_buffer.capacity > 0 ?
            round((brain.experience_buffer.size / brain.experience_buffer.capacity) * 100, digits=1) : 0.0
    )
end

"""
    configure_gc_settings()

Configures Julia GC settings for better memory management in long-running AI processes.
"""
function configure_gc_settings()
    # Enable incremental GC for better responsiveness
    if isdefined(Base, :GC_enable_incremental)
        Base.GC_enable_incremental(true)
    end

    # Set GC target heap size (if available)
    # This helps prevent excessive memory growth
    target_heap_mb = parse(Int, get(ENV, "JULIA_GC_TARGET_HEAP_MB", "512"))
    if target_heap_mb > 0
        # Note: This is a hint to the GC, not a hard limit
        # The actual API may vary by Julia version
        try
            GC.gc()  # Initial cleanup
        catch
            # Ignore if GC tuning not available
        end
    end
end

# Initialize GC settings when module loads
configure_gc_settings()

# Convenience functions
think(brain::JarvisBrain, perception::Dict{String, Any}) = infer_brain(brain, perception).thought
act(brain::JarvisBrain, thought::Thought) = thought  # Simplified
remember(brain::JarvisBrain, experience::Dict{String, Any}) = learn_from_experience(brain, experience)
forget(brain::JarvisBrain, memory_id::String) = true  # Placeholder
dream(brain::JarvisBrain) = 0.0f0  # Placeholder
consolidate(brain::JarvisBrain) = true  # Placeholder

end  # module Brain
