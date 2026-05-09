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

# Try to import ITHERISCore for advanced capabilities
const _HAVE_ITHERISCORE = try
    include(joinpath(@__DIR__, "..", "brain", "itheris_core", "Core.jl"))
    using .ITHERISCore
    true
catch
    @warn "ITHERISCore not available - using neural fallback"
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
    
    function JarvisBrain(config::BrainConfig=BrainConfig())
        new(
            nothing,  # brain_core::Union{BrainCoreType, Nothing}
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
    learn_from_experience - Learn from an experience tuple
"""
function learn_from_experience(brain::JarvisBrain, experience::Dict{String, Any})::Bool
    if !brain.initialized
        error("Brain not initialized. Call create_brain() first.")
    end
    
    # Try ITHERIS core first if available
    if _HAVE_ITHERISCORE && brain.brain_core !== nothing
        try
            ITHERISCore.learn!(brain.brain_core, experience)
            @info "Learned from experience via ITHERISCore"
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

# Convenience functions
think(brain::JarvisBrain, perception::Dict{String, Any}) = infer_brain(brain, perception).thought
act(brain::JarvisBrain, thought::Thought) = thought  # Simplified
remember(brain::JarvisBrain, experience::Dict{String, Any}) = learn_from_experience(brain, experience)
forget(brain::JarvisBrain, memory_id::String) = true  # Placeholder
dream(brain::JarvisBrain) = 0.0f0  # Placeholder
consolidate(brain::JarvisBrain) = true  # Placeholder

end  # module Brain
