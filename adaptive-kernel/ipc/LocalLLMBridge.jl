# LocalLLMBridge.jl - SuperNano-Only Inference Backend
# 
# This module provides local LLM inference using SuperNano only.
# Ollama support has been removed for simplified offline-first operation.

module LocalLLMBridge

using Base.Threads
using Random

# SuperNano lazy-loader state
const _has_supernano_local = Ref(false)
const _supernano_module = Ref{Union{Module, Nothing}}(nothing)
const _llm_state = Ref{Any}(nothing)
const _llm_config = Ref{Any}(nothing)
const _tokenizer = Ref{Any}(nothing)

const DEFAULT_MAX_TOKENS = 256
const DEFAULT_TEMPERATURE = 0.7f0
const DEFAULT_TOP_P = 0.9f0

"""
     _load_supernano() -> Bool
 Load SuperNano on-demand for inference.
 """
function _load_supernano()::Bool
     if !_has_supernano_local[]
         # Path resolution: ipc/ -> adaptive-kernel/ -> projectx/ -> julia llm/SuperNano/
         supernano_path = joinpath(@__DIR__, "..", "..", "julia llm", "SuperNano", "SuperNano.jl")
         @debug "[LocalLLMBridge] Attempting SuperNano load from: $supernano_path"
         if isfile(supernano_path)
            try
                include(supernano_path)
                _supernano_module[] = SuperNano
                _has_supernano_local[] = true
                @info "[LocalLLMBridge] SuperNano loaded for local inference"
            catch e
                @warn "[LocalLLMBridge] Failed to load SuperNano" exception=string(e)
            end
         else
            @warn "[LocalLLMBridge] SuperNano path not found: $supernano_path"
         end
     end
     return _has_supernano_local[]
 end

"""
    is_available() -> Bool
Check if SuperNano is available for local inference.
"""
function is_available()::Bool
    return _has_supernano_local[]
end

"""
    _init_local_inference() -> Bool
Initialize SuperNano on first use.
"""
function _init_local_inference()::Bool
    if !_has_supernano_local[]
        !_load_supernano() && return false
    end
    
    if _llm_state[] !== nothing && _llm_config[] !== nothing
        return true
    end
    
    try
        hw = SuperNano.HardwareProfile(8.0, 4, false, 0.0, 4)  # Default profile
        config = _supernano_module[].adaptive_config(hw)
        _llm_config[] = config
        
        rng = Random.MersenneTwister(42)
        params = _supernano_module[].init_params(rng, config)
        _llm_state[] = params
        
# Load tokenizer from default path
         tokenizer_path = joinpath(@__DIR__, "..", "..", "julia llm", "SuperNano", "tokenizer.json")
        if isfile(tokenizer_path)
            _tokenizer[] = _supernano_module[].load_tokenizer(tokenizer_path)
            vocab_size = _tokenizer[] !== nothing ? length(_tokenizer[].vocab) : 0
            @info "[LocalLLMBridge] Tokenizer loaded: vocab_size=$vocab_size"
        else
            @warn "[LocalLLMBridge] Tokenizer not found at $tokenizer_path, using fallback"
            _tokenizer[] = nothing
        end
        
        @info "[LocalLLMBridge] SuperNano inference initialized"
        return true
    catch e
        @error "[LocalLLMBridge] Failed to initialize inference" exception=string(e)
        return false
    end
end

"""
    query(prompt::String; system::String="", max_tokens::Int=DEFAULT_MAX_TOKENS, temperature::Float32=DEFAULT_TEMPERATURE)::String
Generate response using SuperNano local inference.
"""
function query(prompt::String; system::String="", max_tokens::Int=DEFAULT_MAX_TOKENS, temperature::Float32=DEFAULT_TEMPERATURE)::String
    if !_has_supernano_local[]
        return "LLM unavailable: SuperNano not loaded"
    end
    
    if _llm_state[] === nothing && !_init_local_inference()
        return "LLM unavailable: SuperNano not initialized"
    end
    
    try
        state = _llm_state[]
        cfg = _llm_config[]
        tok = _tokenizer[]
        response = _supernano_module[].generate_with_tokenizer(state, cfg, tok, prompt; max_tokens=max_tokens, temperature=temperature, top_p=DEFAULT_TOP_P)
        return response
    catch e
        @error "[LocalLLMBridge] Query failed" exception=string(e)
        return "ERROR: INFERENCE_FAILED"
    end
end

"""
    speak(text::String)::Nothing
Text-to-speech (stub - logs to console).
"""
function speak(text::String)::Nothing
    println("[ITHERIS]: $text")
    nothing
end

"""
    embed(text::String)::Vector{Float32}
Return embedding (stub - returns empty for now).
"""
function embed(text::String)::Vector{Float32}
    return Float32[]
end

export query, speak, embed, is_available, _load_supernano, _init_local_inference

end # module