# SovereignReasoning.jl - Unix Domain Socket Client for LLM Reasoning
# 
# This module provides the "Afferent Nerve" connection to the Rust Warden's
# Sovereign Cortex. It sends reasoning prompts and waits for quantized thoughts
# to be returned - treating the Warden not as a distant server, but as a local
# system call.
#
# SECURITY: Uses Unix Domain Sockets (UDS) for:
# - Faster than TCP (bypasses network stack)
# - Ensures reasoning never leaves the host's file descriptors
# - Zero-allocation parsing with JSON3.jl for i3/4GB RAM optimization
#
# ## Protocol
# - Client sends: {"action": "LLM_REASON", "payload": {...}, "metadata": {...}}
# - Server responds: JSON line with reasoning result

module SovereignReasoning

using JSON3
using Dates
using Base.Threads
# NOTE: JLD2 disabled due to FileIO dependency conflict with Julia 1.9
# using JLD2
include(joinpath(@__DIR__, "SocketConnector.jl"))
using .SocketConnector

# Sovereign AI: SuperNano Integration
const SUPERNANO_PATH = joinpath(@__DIR__, "../../../julia llm/SuperNano/SuperNano.jl")
if isfile(SUPERNANO_PATH)
    include(SUPERNANO_PATH)
    using .SuperNano
end

# ============================================================================
# Configuration
# ============================================================================

# NOTE: SovereignReasoning now communicates exclusively through SocketConnector
# The socket path is managed by SocketConnector internally
const DEFAULT_SOCKET_PATH = SocketConnector.SOCKET_PATH
const ALT_SOCKET_PATH = "/run/itheris/itheris.sock"

# Default timeout for reasoning requests (seconds)
const DEFAULT_TIMEOUT = 30.0

# ============================================================================
# Data Structures
# ============================================================================

"""
Reasoning payload sent to the Sovereign Cortex
"""
struct ReasoningPayload
    prompt::String
    max_tokens::Int
    temperature::Float64
end

"""
Metadata attached to each reasoning request
"""
struct RequestMetadata
    timestamp::String
    caller::String
end

"""
Response from the Sovereign Cortex
"""
struct ReasoningResponse
    text::Union{String, Nothing}
    tokens_used::Union{Int, Nothing}
    model::Union{String, Nothing}
end

# ============================================================================
# Core API
# ============================================================================

# Global model state for SovereignReasoning
const MODEL_CACHE = Dict{Symbol, Any}()

function get_local_model()
    if !haskey(MODEL_CACHE, :ps)
        model_path = joinpath(@__DIR__, "../../../julia llm/itheris_cortex.jld2")
        tokenizer_path = joinpath(@__DIR__, "../../../julia llm/SuperNano/tokenizer.json")

        if isfile(model_path) && isfile(tokenizer_path)
            println("🧠 SovereignReasoning: Loading Local SuperNano Model...")
            # NOTE: JLD2 disabled due to FileIO dependency conflict
            # data = JLD2.load(model_path)
            # MODEL_CACHE[:ps] = data["ps"]
            # MODEL_CACHE[:config] = data["config"]
            # MODEL_CACHE[:tokenizer] = SuperNano.load_tokenizer(tokenizer_path)
            println("⚠️  JLD2 disabled - model loading skipped")
            MODEL_CACHE[:ps] = nothing
            MODEL_CACHE[:config] = Dict()
            MODEL_CACHE[:tokenizer] = nothing
        else
            println("⚠️  SovereignReasoning: Model or tokenizer not found at $model_path")
            MODEL_CACHE[:ps] = nothing
            MODEL_CACHE[:config] = Dict()
            MODEL_CACHE[:tokenizer] = nothing
        end
    end
    return MODEL_CACHE[:ps], MODEL_CACHE[:config], MODEL_CACHE[:tokenizer]
end

"""
    ask_warden(prompt::String; socket_path=DEFAULT_SOCKET_PATH, timeout=DEFAULT_TIMEOUT)

REPLACED: Now performs local inference using SuperNano for 100% sovereignty.
"""
function ask_warden(prompt::String; socket_path::String=DEFAULT_SOCKET_PATH, timeout::Float64=DEFAULT_TIMEOUT)
    try
        ps, config, tokenizer = get_local_model()
        
        # Perform local inference
        thought = SuperNano.generate(ps, config, prompt;
                                    max_tokens=256, temperature=0.7f0,
                                    tokenizer=tokenizer)
        
        return Dict(
            "text" => thought,
            "tokens_used" => length(thought) ÷ 4, # Heuristic
            "model" => "SuperNano-Local"
        )
    catch e
        @error "❌ SovereignReasoning Failure: Local inference failed" exception=e
        return nothing
    end
end

"""
    ask_warden_blocking(prompt::String; socket_path=DEFAULT_SOCKET_PATH, timeout=DEFAULT_TIMEOUT)

Blocking version of ask_warden (already local, so inherently blocking/synchronous).
"""
function ask_warden_blocking(prompt::String; socket_path::String=DEFAULT_SOCKET_PATH, timeout::Float64=DEFAULT_TIMEOUT)
    return ask_warden(prompt; socket_path=socket_path, timeout=timeout)
end

"""
    timedwait(channel::Channel, timeout::Float64)

Wait for a channel result with timeout.
"""
function timedwait(channel::Channel{Union{Dict, Nothing}}, timeout::Float64)::Union{Dict, Nothing}
    start_time = time()
    
    while time() - start_time < timeout
        if isready(channel)
            return take!(channel)
        end
        sleep(0.1)  # Small sleep to avoid busy waiting
    end
    
    @warn "⏱️ Reasoning request timed out after $timeout seconds"
    return nothing
end

# ============================================================================
# Reasoning Templates
# ============================================================================

"""
    TEMPLATES

Pre-defined prompts to keep small models (like Llama-3.2-1B) focused on specific domains.
These templates ensure the LLM returns structured guidance that the Julia kernel can actually parse.

# Template Keys
- `:security`: Analyze system events for security risks, return risk_score (0-10) and justification
- `:optimization`: Suggest processes to suspend during metabolic stress to save power/RAM
- `:planning`: Break goals into executable steps for the Itheris Executor agent
"""
const TEMPLATES = Dict(
    :security => "Analyze the following system event for security risks. Return a risk_score (0-10) and a brief justification.",
    :optimization => "The system is under metabolic stress. Suggest 3 non-critical processes to suspend to save power/RAM.",
    :planning => "Break the following goal into 3 executable steps for the Itheris Executor agent."
)

"""
    ask_with_template(template_key::Symbol, context::String; socket_path=DEFAULT_SOCKET_PATH, timeout=DEFAULT_TIMEOUT)

Apply a reasoning template to the given context and query the Sovereign Cortex via SocketConnector.

# Arguments
- `template_key::Symbol`: The template to use (`:security`, `:optimization`, or `:planning`)
- `context::String`: The specific context/details to analyze
- `socket_path::String`: Path to the Unix Domain Socket (maintained for API compatibility but ignored)
- `timeout::Float64`: Timeout in seconds

# Returns
- `Union{Dict, Nothing}`: The parsed JSON response, or `nothing` on failure

# Example
```julia
# Security analysis
response = ask_with_template(:security, "Failed login attempt from 192.168.1.100")

# Optimization suggestion
response = ask_with_template(:optimization, "RAM usage at 95%, CPU at 80%")

# Planning breakdown  
response = ask_with_template(:planning, "Set up daily backup to external drive")
```
"""
function ask_with_template(template_key::Symbol, context::String; socket_path::String=DEFAULT_SOCKET_PATH, timeout::Float64=DEFAULT_TIMEOUT)
    prefix = get(TEMPLATES, template_key, "Analyze this:")
    full_prompt = "$prefix\nContext: $context"
    return ask_warden(full_prompt; socket_path=socket_path, timeout=timeout)
end

# ============================================================================
# Integration Helpers
# ============================================================================

"""
    evaluate_security_risk(log_line::String; socket_path=DEFAULT_SOCKET_PATH)

Analyze a log entry for security violations using the Sovereign Cortex.

# Arguments
- `log_line::String`: The log entry to analyze
- `socket_path::String`: Path to the Unix Domain Socket

# Returns
- `Union{Dict, Nothing}`: Security analysis result
"""
function evaluate_security_risk(log_line::String; socket_path::String=DEFAULT_SOCKET_PATH)
    prompt = "Analyze this log entry for unauthorized access patterns: $log_line"
    
    println("🧠 Thinking...")
    response = ask_warden(prompt; socket_path=socket_path)

    if !isnothing(response) && haskey(response, :text)
        println("🛡️ Warden's Analysis: ", response[:text])
    end
    
    return response
end

"""
    reason_about_context(context::String, question::String; socket_path=DEFAULT_SOCKET_PATH)

Ask the Sovereign Cortex to reason about a specific context.

# Arguments
- `context::String`: Background context for reasoning
- `question::String`: Specific question to answer
- `socket_path::String`: Path to the Unix Domain Socket

# Returns
- `Union{Dict, Nothing}`: Reasoning result
"""
function reason_about_context(context::String, question::String; socket_path::String=DEFAULT_SOCKET_PATH)
    prompt = "Context: $context\n\nQuestion: $question\n\nProvide a reasoned analysis."
    
    return ask_warden(prompt; socket_path=socket_path)
end

"""
    check_warden_health(socket_path::String=DEFAULT_SOCKET_PATH)::Bool

Check if the Warden socket is available and responsive via SocketConnector.

# Returns
- `Bool`: true if Warden is reachable, false otherwise
"""
function check_warden_health(socket_path::String=DEFAULT_SOCKET_PATH)::Bool
    # Note: socket_path parameter is maintained for API compatibility but ignored
    # SocketConnector manages its own socket path internally
    
    try
        # Send a health check ping via SocketConnector
        # Following the pattern: {"intent": "string", "target": "string", "params": object}
        health_ping = Dict(
            "intent" => "HEALTH_CHECK",
            "target" => "warden_health",
            "params" => Dict(
                "timestamp" => string(now()),
                "caller" => "Julia-Brain-HealthCheck"
            )
        )
        
        # Create a temporary SocketState for this operation
        socket_state = SocketConnector.SocketState()
        
        # Send via SocketConnector
        response = SocketConnector.send_action(health_ping, socket_state)
        
        # Check if successful
        return get(response, "status", "error") == "sanctioned"
    catch e
        @warn "Health check failed: $e"
        return false
    end
end

# ============================================================================
# Exports
# ============================================================================

export 
    DEFAULT_SOCKET_PATH,
    ALT_SOCKET_PATH,
    DEFAULT_TIMEOUT,
    TEMPLATES,
    ReasoningPayload,
    RequestMetadata,
    ReasoningResponse,
    ask_warden,
    ask_warden_blocking,
    timedwait,
    ask_with_template,
    evaluate_security_risk,
    reason_about_context,
    check_warden_health

end # module
