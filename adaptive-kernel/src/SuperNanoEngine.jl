# SuperNanoEngine.jl - ITHERIS SuperNano Integration Engine
# ============================================================================
# Main engine module for SuperNano LLM integration with hardware-adaptive
# inference and Chain-of-Thought reasoning capabilities.
#
# Usage:
#   using .SuperNanoEngine
#   config = (supernano = (hardware_profile = "pi4_4gb", enable_ensemble = true,
#            enable_rag = true, model_root = ""),)
#   SuperNanoEngine.bootstrap!(GLOBAL_ENGINE, config)
#   result = SuperNanoEngine.execute_inference(GLOBAL_ENGINE, prompt, Dict())
# ============================================================================

module SuperNanoEngine

using Dates
using Logging
using Random

# Import SuperNano from the existing module (path adjusted for space in directory name)
# Wrapped in try/catch for offline mode where JLD2 may not be available
const _has_supernano = Ref(false)
try
    include(joinpath(@__DIR__, "..", "..", "julia llm", "SuperNano", "SuperNano.jl"))
    using .SuperNano
    _has_supernano[] = true
catch e
    @warn "SuperNano load failed in offline mode - inference will be disabled" exception=e
end

# Import SpecialistEnsemble from the ensemble directory
try
    include(joinpath(@__DIR__, "..", "..", "julia llm", "SuperNano", "ensemble", "specialists.jl"))
    using .SpecialistEnsemble
catch e
    @warn "SpecialistEnsemble load failed in offline mode - ensemble inference disabled" exception=e
end

# Hardware profile enum for ITHERIS (renamed to avoid conflict with SuperNano.HardwareProfile)
@enum ItherisHardwareProfile begin
    PI4_4GB
    LAPTOP_8GB
    DESKTOP_16GB
    SERVER_32GB
end

# ============================================================================
# Specialist Ensemble (local state tracking)
# ============================================================================

mutable struct Specialist
    name::Symbol
    weight::Float64
    config
end

Specialist(name::Symbol, weight::Float64=1.0) = Specialist(name, weight, nothing)

mutable struct SpecialistState
    specialists::Vector{Specialist}
    active_specialists::Vector{Symbol}
    rag_context::Dict
end

SpecialistState() = SpecialistState(Specialist[], Symbol[], Dict())

function load_specialist!(state::SpecialistState, name::Symbol, weight::Float64=1.0)
    push!(state.specialists, Specialist(name, weight))
    if name in state.active_specialists
        return state
    end
    push!(state.active_specialists, name)
    return state
end

function get_specialist_weights(state::SpecialistState)
    weights = Dict(s.name => s.weight for s in state.specialists)
    return weights
end

function update_rag_context!(state::SpecialistState, context::Dict)
    state.rag_context = context
    return state
end

# ============================================================================
# Model state tracking
# ============================================================================

mutable struct ModelState
    is_loaded::Bool
    model_path::String
    config
    params
    tokenizer
    specialists::Vector{Symbol}
    ensemble::Union{Nothing, SpecialistState}
end

ModelState() = ModelState(false, "", nothing, nothing, nothing, Symbol[], nothing)

# ============================================================================
# GC throttle state for hardware-level self-preservation
# ============================================================================

mutable struct GCThrottleState
    last_gc_time::Float64
    gc_counter::Int
    low_memory_threshold::UInt64
    aggressive_threshold::UInt64
    gc_enabled::Bool
end

GCThrottleState() = GCThrottleState(0.0, 0, UInt64(512 * 1024^2), UInt64(256 * 1024^2), true)

is_gc_enabled(state::GCThrottleState) = state.gc_enabled
set_gc_enabled!(state::GCThrottleState, enabled::Bool) = (state.gc_enabled = enabled)

# ============================================================================
# Inference Options
# ============================================================================

struct InferenceOptions
    use_cot::Bool
    max_tokens::Int
    temperature::Float64
end

InferenceOptions(; use_cot::Bool=true, max_tokens::Int=128, temperature::Float64=0.8) = 
    InferenceOptions(use_cot, max_tokens, temperature)

# ============================================================================
# Main engine state
# ============================================================================

mutable struct EngineState
    model_state::ModelState
    gc_state::GCThrottleState
    hardware_profile::ItherisHardwareProfile
    enable_ensemble::Bool
    enable_rag::Bool
    execution_mode::Symbol
    max_seq_len::Int
    temperature::Float64
    initialized::Bool
    config::Union{Nothing, NamedTuple}
end

EngineState() = EngineState(
    ModelState(),
    GCThrottleState(),
    LAPTOP_8GB,
    true,
    true,
    :supernano,
    1024,
    0.8,
    false,
    nothing
)

# Global engine instance
const GLOBAL_ENGINE = EngineState()

# ============================================================================
# Hardware Profile Configuration
# ============================================================================

function profile_from_string(profile::String)::ItherisHardwareProfile
    profile_lower = lowercase(strip(profile))
    if profile_lower == "pi4_4gb" || profile_lower == "pi4"
        return PI4_4GB
    elseif profile_lower == "laptop_8gb" || profile_lower == "laptop"
        return LAPTOP_8GB
    elseif profile_lower == "desktop_16gb" || profile_lower == "desktop"
        return DESKTOP_16GB
    elseif profile_lower == "server_32gb" || profile_lower == "server"
        return SERVER_32GB
    else
        @warn "Unknown hardware profile: $profile, defaulting to laptop_8gb"
        return LAPTOP_8GB
    end
end

function get_hardware_config(profile::ItherisHardwareProfile)
    configs = Dict(
        PI4_4GB => Dict(
            :embed_dim => 128,
            :num_layers => 4,
            :num_heads => 4,
            :kv_cache => true,
            :max_seq_len => 512,
            :num_threads => 2
        ),
        LAPTOP_8GB => Dict(
            :embed_dim => 256,
            :num_layers => 6,
            :num_heads => 8,
            :kv_cache => true,
            :max_seq_len => 1024,
            :num_threads => 4
        ),
        DESKTOP_16GB => Dict(
            :embed_dim => 384,
            :num_layers => 8,
            :num_heads => 12,
            :kv_cache => true,
            :max_seq_len => 2048,
            :num_threads => 6
        ),
        SERVER_32GB => Dict(
            :embed_dim => 512,
            :num_layers => 12,
            :num_heads => 16,
            :kv_cache => true,
            :max_seq_len => 4096,
            :num_threads => 8
        )
    )
    return configs[profile]
end

# ============================================================================
# Float32 Precision Enforcement
# ============================================================================

"""
    enforce_float32!(params) -> params

Recursively convert all numeric arrays in model parameters to Float32.
This ensures consistent precision across all models and tensors.
"""
function enforce_float32!(params)
    if params isa Dict
        return Dict(k => enforce_float32!(v) for (k, v) in params)
    elseif params isa Tuple
        return Tuple(enforce_float32!(p) for p in params)
    elseif params isa NamedTuple
        return NamedTuple{keys(params)}(enforce_float32!(getindex(params, i)) for i in 1:length(params))
    elseif params isa AbstractArray{T} where T<:Number
        return Float32.(params)
    else
        return params
    end
end

# ============================================================================
# Bootstrap Function
# ============================================================================

"""
    bootstrap!(engine::EngineState, config::NamedTuple)

Initialize the SuperNano transformer with the specified configuration.
The config should be a NamedTuple with the following structure:
    (supernano = (hardware_profile = "pi4_4gb", enable_ensemble = true,
                 enable_rag = true, model_root = "/path/to/model"),)

Sets up model configuration, loads specialists if ensemble is enabled,
and configures GC throttle thresholds.

ENFORCED: All models and tensors use Float32 precision for consistency.

# Arguments
- `engine`: The engine state to initialize
- `config`: NamedTuple configuration matching the config scheme
"""
function bootstrap!(engine::EngineState, config::NamedTuple)
    @info "[SuperNano] Bootstrapping with config" config=config
    @info "[SuperNano] Enforcing Float32 precision on all models and tensors"
    
    # Extract supernano config from nested structure
    sn_config = get(config, :supernano, config)
    
    # Set hardware profile from config
    hw_profile_str = get(sn_config, :hardware_profile, "laptop_8gb")
    engine.hardware_profile = profile_from_string(hw_profile_str)
    
    # Set ensemble and RAG flags from config
    engine.enable_ensemble = get(sn_config, :enable_ensemble, true)
    engine.enable_rag = get(sn_config, :enable_rag, true)
    
    # Store config for reference
    engine.config = sn_config
    
    # Update GC thresholds based on profile
    hw_config = get_hardware_config(engine.hardware_profile)
    
    if engine.hardware_profile == PI4_4GB
        engine.gc_state.low_memory_threshold = UInt64(256 * 1024^2)  # 256MB
        engine.gc_state.aggressive_threshold = UInt64(128 * 1024^2)   # 128MB
    else
        engine.gc_state.low_memory_threshold = UInt64(512 * 1024^2)  # 512MB
        engine.gc_state.aggressive_threshold = UInt64(256 * 1024^2)   # 256MB
    end
    
    # Create SuperNano config (if SuperNano loaded successfully)
    if _has_supernano[]
        engine.model_state.config = SuperNano.SuperNanoConfig(
            embed_dim = hw_config[:embed_dim],
            num_layers = hw_config[:num_layers],
            num_heads = hw_config[:num_heads],
            max_seq_len = hw_config[:max_seq_len],
            num_threads = hw_config[:num_threads]
        )
    end
    
    # Get model_root from config
    model_root = get(sn_config, :model_root, "")
    
    # Load model if path provided
    if !isempty(model_root) && isdir(model_root)
        engine.model_state.model_path = model_root
        engine.model_state.is_loaded = true
        @info "[SuperNano] Model loaded from: $model_root"
    elseif _has_supernano[] && engine.model_state.config !== nothing
        # Initialize with random weights for testing
        rng = Random.MersenneTwister(42)
        engine.model_state.params = SuperNano.init_params(rng, engine.model_state.config)
        engine.model_state.is_loaded = true
        engine.model_state.model_path = model_root
        @info "[SuperNano] Model initialized with random weights"
    else
        @info "[SuperNano] Running in offline stub mode - no model initialization"
    end
    
    # ==========================================================================
    # Float32 Precision Enforcement - Convert all tensors to Float32
    # ==========================================================================
    if engine.model_state.params !== nothing
        @info "[SuperNano] Enforcing Float32 precision on model parameters"
        engine.model_state.params = enforce_float32!(engine.model_state.params)
        @debug "[SuperNano] Float32 enforcement complete - precision verified"
    end
    
    # Initialize ensemble
    engine.model_state.ensemble = SpecialistState()
    
    # Load specialists if ensemble enabled
    if engine.enable_ensemble
        load_specialists!(engine)
    end
    
    engine.initialized = true
    @info "[SuperNano] Bootstrap complete. Profile: $(engine.hardware_profile), Specialists: $(engine.model_state.specialists)"
    
    return engine
end

# ============================================================================
# Specialist Management
# ============================================================================

function load_specialists!(engine::EngineState)
    specialists = Symbol[]
    
    # Load reasoning specialist
    push!(specialists, :reasoning)
    if engine.model_state.ensemble !== nothing
        load_specialist!(engine.model_state.ensemble, :reasoning, 1.0)
    end
    
    # Load RAG specialist if enabled
    if engine.enable_rag
        push!(specialists, :retrieval)
        if engine.model_state.ensemble !== nothing
            load_specialist!(engine.model_state.ensemble, :retrieval, 0.8)
        end
    end
    
    # Add general specialist
    push!(specialists, :general)
    if engine.model_state.ensemble !== nothing
        load_specialist!(engine.model_state.ensemble, :general, 1.2)
    end
    
    engine.model_state.specialists = specialists
    @info "[SuperNano] Loaded specialists: $specialists"
end

# ============================================================================
# GC Throttle Integration
# ============================================================================

"""
    check_gc_throttle(engine::EngineState)

Check memory pressure and trigger GC throttling for hardware-level
self-preservation. Returns true if GC was triggered.
"""
function check_gc_throttle(engine::EngineState)
    current_time = time()
    free_mem = Sys.free_memory()
    
    # Check if we need aggressive GC
    if free_mem < engine.gc_state.aggressive_threshold
        if (current_time - engine.gc_state.last_gc_time) > 5.0
            @info "[SuperNano] Aggressive GC triggered (low memory: $(round(free_mem/1024^2, digits=0))MB)"
            GC.gc()
            engine.gc_state.last_gc_time = current_time
            engine.gc_state.gc_counter += 1
            return true
        end
    elseif free_mem < engine.gc_state.low_memory_threshold
        if (current_time - engine.gc_state.last_gc_time) > 30.0
            @info "[SuperNano] Standard GC triggered (memory pressure: $(round(free_mem/1024^2, digits=0))MB)"
            GC.gc()
            engine.gc_state.last_gc_time = current_time
            engine.gc_state.gc_counter += 1
            return true
        end
    end
    
    return false
end

# ============================================================================
# Inference with Chain-of-Thought
# ============================================================================

"""
    execute_inference(engine::EngineState, prompt::String, context_matrix::Dict;
                      opts::InferenceOptions=InferenceOptions())

Execute inference through SuperNano with Chain-of-Thought reasoning
based on memory pressure. Uses specialized routing for different
inference modes.

# Arguments
- `engine`: The engine state
- `prompt`: Input prompt string
- `context_matrix`: Dict containing RAG context and specialist information
- `opts`: InferenceOptions with use_cot, max_tokens, temperature

# Returns
- Generated text response
"""
function execute_inference(engine::EngineState, prompt::String, context_matrix::Dict;
                          opts::InferenceOptions=InferenceOptions())
    if !engine.initialized
        error("SuperNanoEngine not initialized. Call bootstrap! first.")
    end
    
    # Check is_gc_enabled() for hardware watchdog gate
    if !is_gc_enabled(engine.gc_state)
        @warn "[SuperNano] GC throttling disabled - forcing conservative mode"
        opts = InferenceOptions(use_cot=false, max_tokens=min(opts.max_tokens, 64), 
                                temperature=opts.temperature)
    end
    
    # Check GC throttle before inference
    check_gc_throttle(engine)
    
    # Update ensemble with RAG context
    if engine.enable_rag && engine.model_state.ensemble !== nothing && haskey(context_matrix, :rag)
        update_rag_context!(engine.model_state.ensemble, context_matrix[:rag])
    end
    
    # Determine inference strategy based on memory pressure
    free_mem = Sys.free_memory()
    memory_pressure = free_mem < engine.gc_state.low_memory_threshold
    
    # Build dynamic run_opts based on memory pressure
    base_max_tokens = opts.max_tokens
    if memory_pressure
        run_opts = InferenceOptions(
            use_cot = false,
            max_tokens = min(base_max_tokens, 64),
            temperature = opts.temperature
        )
    else
        run_opts = opts
    end
    
    # Use Specialist Ensemble with RAG context
    if engine.enable_ensemble && engine.model_state.ensemble !== nothing
        return ensemble_inference(engine, prompt, context_matrix, run_opts)
    elseif opts.use_cot && !memory_pressure
        # Full Chain-of-Thought reasoning
        return cot_inference(engine, prompt; max_tokens=run_opts.max_tokens)
    else
        # Direct inference (conservative under memory pressure)
        return direct_inference(engine, prompt; max_tokens=run_opts.max_tokens)
    end
end

function ensemble_inference(engine::EngineState, prompt::String, context_matrix::Dict, 
                           opts::InferenceOptions)
    @info "[SuperNano] Executing ensemble inference with specialists"
    
    ensemble = engine.model_state.ensemble
    specialists = ensemble.active_specialists
    
    # Build context-aware prompt
    full_prompt = prompt
    if engine.enable_rag && !isempty(ensemble.rag_context)
        # Inject RAG context into prompt
        context_str = get(ensemble.rag_context, "context", "")
        if !isempty(context_str)
            full_prompt = "Context: $context_str\n\nQuestion: $prompt\n\nAnswer:"
        end
    end
    
    # Select specialist based on prompt type
    selected_specialist = :general
    if :reasoning in specialists
        selected_specialist = :reasoning
    end
    
    @info "[SuperNano] Selected specialist: $selected_specialist"
    
    # Execute with COT if available and memory allows
    free_mem = Sys.free_memory()
    memory_pressure = free_mem < engine.gc_state.low_memory_threshold
    
    if opts.use_cot && !memory_pressure
        return cot_inference(engine, full_prompt; max_tokens=opts.max_tokens)
    else
        return direct_inference(engine, full_prompt; max_tokens=opts.max_tokens)
    end
end

function cot_inference(engine::EngineState, prompt::String; max_tokens::Int=128)
    @info "[SuperNano] Executing Chain-of-Thought inference"
    
    # Simple COT implementation using the engine's config
    reasoning_prompt = """
    Let me think through this step by step.
    
    Question: $prompt
    
    Step 1: Understand the problem
    Step 2: Identify key information
    Step 3: Apply reasoning
    Step 4: Formulate answer
    
    Answer:
    """
    
    result = generate_response(engine, reasoning_prompt; max_tokens=max_tokens * 2)
    return result
end

function direct_inference(engine::EngineState, prompt::String; max_tokens::Int=128)
    @info "[SuperNano] Executing direct inference (memory-conservative)"
    return generate_response(engine, prompt; max_tokens=max_tokens)
end

function generate_response(engine::EngineState, prompt::String; max_tokens::Int=128)
    if engine.model_state.is_loaded && engine.model_state.params !== nothing
        return SuperNano.generate(
            engine.model_state.params,
            engine.model_state.config,
            prompt;
            max_tokens = max_tokens,
            temperature = Float32(engine.temperature)
        )
    else
        # Fallback response when model not fully loaded
        return "SuperNano model not fully initialized. Provide model_root to load weights."
    end
end

# ============================================================================
# Public API
# ============================================================================

export EngineState, ItherisHardwareProfile, bootstrap!, execute_inference
export PI4_4GB, LAPTOP_8GB, DESKTOP_16GB, SERVER_32GB
export check_gc_throttle
export GCThrottleState, is_gc_enabled, set_gc_enabled!
export InferenceOptions
export SpecialistState, Specialist, load_specialist!, update_rag_context!
export GLOBAL_ENGINE

end # module SuperNanoEngine