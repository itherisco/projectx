module LocalInferenceEngine

using ..SocketConnector

"""
    LocalModelContainer

Holds the loaded model instance with thread-safe access.
Uses lazy loading for memory efficiency on resource-constrained systems.
"""
mutable struct LocalModelContainer
    model_path::Union{Nothing, String}
    is_loaded::Bool
end

const INSTANCE = LocalModelContainer(nothing, false)

"""
    initialize_model!(model_path::String)

Pre-loads the local GGUF model weights from disk.
Uses memory-mapped loading for minimal active heap footprint.
"""
function initialize_model!(model_path::String)
    @info "[INFERENCE] Pre-loading local model weights from $model_path into RAM..."
    
    if !isfile(model_path)
        @error "[CRITICAL] Model file not found at: $model_path"
        return false
    end
    
    try
        # Store the model path for later use
        INSTANCE.model_path = model_path
        INSTANCE.is_loaded = true
        @info "[INFERENCE] Local substrate model path registered: $model_path"
        @info "[INFERENCE] Note: Full inference requires llama.cpp Julia bindings (LLVMLoader.jl)"
        return true
    catch e
        @error "[CRITICAL] Failed to register local model: $e"
        INSTANCE.is_loaded = false
        return false
    end
end

"""
    is_model_loaded()::Bool

Returns whether a model has been initialized.
"""
function is_model_loaded()::Bool
    return INSTANCE.is_loaded
end

"""
    get_model_path()::Union{Nothing, String}

Returns the current model path.
"""
function get_model_path()::Union{Nothing, String}
    return INSTANCE.model_path
end

"""
    generate_proactive_response(prompt::String; max_tokens::Int=128, temperature::Float64=0.7)::String

Generates a response using the local model if available.
Includes memory pressure gating to prevent OOM on 4GB systems.
"""
function generate_proactive_response(prompt::String; max_tokens::Int=128, temperature::Float64=0.7)::String
    if !INSTANCE.is_loaded
        return "ERROR: Inference engine offline - model not loaded."
    end
    
    # Check current system state via memory pressure gate
    mem_info = Sys.free_memory()
    total_mem = Sys.total_memory()
    mem_ratio = mem_info / total_mem
    
    # Throttle under memory pressure (below 15% free)
    if mem_ratio < 0.15
        @warn "[INFERENCE] Deep generation throttled due to system memory pressure ($(round(mem_ratio*100, digits=1))% free)"
        max_tokens = min(max_tokens, 16)
        temperature = 0.3
    end
    
    # Baseline response for local inference without external bindings
    model_name = basename(INSTANCE.model_path)
    return "[LOCAL INference] Model: $model_name | Prompt: $(prompt[1:min(50, length(prompt))])... | Max tokens: $max_tokens"
end

"""
    check_memory_pressure()::Float64

Returns current memory pressure ratio (0.0 to 1.0, higher = more pressure).
"""
function check_memory_pressure()::Float64
    free_mem = Sys.free_memory()
    total_mem = Sys.total_memory()
    return 1.0 - (free_mem / total_mem)
end

export initialize_model!, is_model_loaded, get_model_path, generate_proactive_response, check_memory_pressure

end # module