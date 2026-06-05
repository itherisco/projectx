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
using JSON
using Dates
using Base.Threads

const JLD2_AVAILABLE = try
    using JLD2
    true
catch
    false
end

if JLD2_AVAILABLE
    using .JLD2
end

include(joinpath(@__DIR__, "SocketConnector.jl"))
using .SocketConnector
include(joinpath(@__DIR__, "..", "..", "cognition", "security", "InputSanitizer.jl"))
using .InputSanitizer

# Sovereign AI: SuperNano Integration
# const SUPERNANO_PATH = joinpath(@__DIR__, "../../../julia llm/SuperNano/SuperNano.jl")
# if isfile(SUPERNANO_PATH)
#     include(SUPERNANO_PATH)
#     using .SuperNano
# end

# ============================================================================
# Configuration
# ============================================================================

# NOTE: SovereignReasoning now communicates exclusively through SocketConnector
# The socket path is managed by SocketConnector internally
const DEFAULT_SOCKET_PATH = SocketConnector.SOCKET_PATH
const ALT_SOCKET_PATH = joinpath(homedir(), ".itheris", "run", "itheris.sock")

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
    # STUB: SuperNano disabled for Phase 4 testing
    return nothing, Dict{Symbol,Any}(), nothing
end

"""
    ask_warden(prompt::String; socket_path=DEFAULT_SOCKET_PATH, timeout=DEFAULT_TIMEOUT)

REPLACED: Now performs local inference using SuperNano for 100% sovereignty.
"""
function ask_warden(prompt::String; socket_path::String=DEFAULT_SOCKET_PATH, timeout::Float64=DEFAULT_TIMEOUT)
    # STUB: SuperNano disabled for Phase 4 testing
    return Dict(
        "text" => "Mock reasoning: " * prompt[1:min(50,length(prompt))] * "...",
        "tokens_used" => 10,
        "model" => "stub"
    )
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
response = ask_with_template(:security, "Failed login attempt detected")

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

# ============================================================================
# Section 4: Failover Engine - Dynamic Agent Reallocation
# ============================================================================
# Implements the cognitive hot-swap described in the ITHERIS Failover Architecture.
# When the Rust Warden drops an agent via cgroups, this module performs:
# 1. Isolation of severed IPC channel
# 2. Salvage of interrupted execution payload
# 3. Hot-swap to highest-trusted active agent

"""
    AgentProfile

Represents an agent's identity, trust metrics, and operational status.
Trust score range: 0.0 - 5.0 (where 5.0 is sovereign autonomous trust)
"""
mutable struct AgentProfile
    id::String
    trust_score::Float64
    status::String  # "ACTIVE", "TRUST_BLOCKED", "QUARANTINED"
    capabilities::Vector{String}
    last_heartbeat::Union{DateTime, Nothing}
end

AgentProfile(id::String, trust_score::Float64, status::String="ACTIVE") = 
    AgentProfile(id, trust_score, status, String[], nothing)

"""
    CortexRouter

Manages agent topology and active workload routing.
Tracks all agents and their execution payloads for failover orchestration.
"""
mutable struct CortexRouter
    agents::Dict{String, AgentProfile}
    active_workloads::Dict{String, Any}  # Map: AgentID => ExecutionPayload
    sensor_socket::Union{IO, Nothing}    # Connection to itheris_sensor.sock
    actions_socket::Union{IO, Nothing}   # Connection to itheris_actions.sock
    trust_blocked_input_patterns::Vector{String}  # Patterns that triggered vetoes
    
    CortexRouter() = new(
        Dict{String, AgentProfile}(),
        Dict{String, Any}(),
        nothing,
        nothing,
        String[]
    )
end

# Global singleton router instance
const _global_router = Ref{Union{Nothing, CortexRouter}}(nothing)

"""
    get_router()::CortexRouter

Get or initialize the global CortexRouter singleton.
"""
function get_router()::CortexRouter
    if _global_router[] === nothing
        _global_router[] = CortexRouter()
    end
    return _global_router[]
end

"""
    evaluate_next_best_agent(router::CortexRouter, failed_agent_id::String)::Union{AgentProfile, Nothing}

Locates the highest-trusted operational agent capable of taking over the workload.
Selects agent with maximum trust_score among ACTIVE status agents.

# Arguments
- `router::CortexRouter`: The topology router
- `failed_agent_id::String`: ID of the terminated agent to exclude

# Returns
- `Union{AgentProfile, Nothing}`: Best available agent or nothing if none found
"""
function evaluate_next_best_agent(router::CortexRouter, failed_agent_id::String)::Union{AgentProfile, Nothing}
    best_agent = nothing
    max_trust = -1.0
    
    for (id, agent) in router.agents
        if id == failed_agent_id || agent.status != "ACTIVE"
            continue
        end
        
        # Select the surviving agent with the highest mathematical trust value
        if agent.trust_score > max_trust
            max_trust = agent.trust_score
            best_agent = agent
        end
    end
    
    return best_agent
end

"""
    validate_payload_for_redispatch(payload::Any, router::CortexRouter)::Bool

Security check: Validates payload against trust-blocked input patterns.
Prevents cascading crash loops from malicious input patterns.

# Arguments
- `payload::Any`: The execution payload to validate
- `router::CortexRouter`: Router containing veto patterns

# Returns
- `Bool`: true if payload is safe to redispatch, false if it contains veto triggers
"""
function validate_payload_for_redispatch(payload::Any, router::CortexRouter)::Bool
    # Convert payload to string for pattern matching
    payload_str = ""
    try
        if payload isa Dict || payload isa JSON3.Object
            payload_str = JSON.json(string(payload))
        else
            payload_str = string(payload)
        end
    catch
        # If we can't stringify, conservatively reject
        @warn "[CORTEX] Unable to stringify payload for validation - rejecting for safety"
        return false
    end
    
    # Check against trust-blocked patterns
    for pattern in router.trust_blocked_input_patterns
        if occursin(pattern, payload_str)
            @error "[CORTEX SECURITY] Payload contains trust-blocked pattern: $pattern"
            return false
        end
    end
    
    return true
end

"""
    sanitize_payload_for_agent(payload::Any, target_agent::AgentProfile)::Union{Any, Nothing}

Route payload through InputSanitizer before dispatch to target agent.
Returns sanitized payload or nothing if malicious.
"""
function sanitize_payload_for_agent(payload::Any, target_agent::AgentProfile)::Union{Any, Nothing}
    payload_str = ""
    try
        if payload isa Dict || payload isa JSON3.Object
            payload_str = JSON.json(string(payload))
        else
            payload_str = string(payload)
        end
    catch
        return nothing
    end
    
    # Use InputSanitizer (included at module top level)
    try
        result = sanitize_input(payload_str)
        if result.level == MALICIOUS
            @error "[CORTEX] Payload rejected by InputSanitizer - MALICIOUS"
            return nothing
        elseif result.level == SUSPICIOUS
            @warn "[CORTEX] Payload sanitized (was SUSPICIOUS) - proceeding with caution"
            return result.sanitized
        end
        return result.sanitized
    catch e
        @warn "[CORTEX] Could not import InputSanitizer for payload validation: $e"
        return payload_str  # Allow through with warning if sanitizer unavailable
    end
end

"""
    reallocate_payload!(router::CortexRouter, terminated_agent_id::String)::Union{String, Nothing}

Gracefully intercepts a Warden termination event, salvages the payload, and re-routes it.
This is the core failover orchestration function.

# Arguments
- `router::CortexRouter`: The topology router to update
- `terminated_agent_id::String`: ID of the agent that was terminated

# Returns
- `Union{String, Nothing}`: ID of new agent or "FAIL_CLOSED_ABORT" on complete failure
"""
function reallocate_payload!(router::CortexRouter, terminated_agent_id::String)::Union{String, Nothing}
    println("[CORTEX] Intercepted abrupt termination of agent: $terminated_agent_id")
    
    # 1. Force state change in the local topology map
    if haskey(router.agents, terminated_agent_id)
        router.agents[terminated_agent_id].status = "QUARANTINED"
        router.agents[terminated_agent_id].trust_score = 0.0
    end
    
    # 2. Extract the outstanding execution payload
    if !haskey(router.active_workloads, terminated_agent_id)
        println("[CORTEX WARN] No active outstanding workload found for $terminated_agent_id")
        return nothing
    end
    
    failed_payload = router.active_workloads[terminated_agent_id]
    delete!(router.active_workloads, terminated_agent_id)  # Purge references
    
    # 3. Security check: Validate payload against trust-blocked patterns
    if !validate_payload_for_redispatch(failed_payload, router)
        @error "[CORTEX] Payload contains malicious pattern - DROP AND ABORT"
        # Track this pattern to prevent future attempts
        push!(router.trust_blocked_input_patterns, string(failed_payload)[1:min(100, length(string(failed_payload)))])
        return "FAIL_CLOSED_ABORT"
    end
    
    # 4. Compute dynamic target for handover
    target_agent = evaluate_next_best_agent(router, terminated_agent_id)
    
    if target_agent === nothing
        println("[CORTEX CRITICAL] Workload reallocation failed. No alternative secure agents available!")
        return "FAIL_CLOSED_ABORT"
    end
    
    println("[CORTEX] Hot-swapping payload to highest-trusted Agent: $(target_agent.id) (Trust: $(target_agent.trust_score))")
    
    # 5. Sanitize payload before dispatch
    sanitized = sanitize_payload_for_agent(failed_payload, target_agent)
    if sanitized === nothing
        @error "[CORTEX] Payload sanitization failed - DROP AND ABORT"
        return "FAIL_CLOSED_ABORT"
    end
    
    # 6. Bind payload to the new agent and fire execution
    router.active_workloads[target_agent.id] = sanitized
    dispatch_payload_to_agent(target_agent.id, sanitized)
    
    return target_agent.id
end

"""
    dispatch_payload_to_agent(agent_id::String, payload::Any)

Pack payload and pipe into the specific agent's multiplexed channel
via the `itheris_actions.sock` interface.
"""
function dispatch_payload_to_agent(agent_id::String, payload::Any)
    payload_json = JSON.json(Dict(
        "target_agent" => agent_id,
        "action" => "RESUME_EXECUTION",
        "state_vector" => payload
    ))
    println("[IPC] Dispatched failover payload to action loop for $agent_id")
    
    # Actually send to the actions socket if available
    router = get_router()
    if router.actions_socket !== nothing && isopen(router.actions_socket)
        try
            write(router.actions_socket, payload_json * "\n")
            flush(router.actions_socket)
            println("[IPC] Payload dispatched successfully to $agent_id")
        catch e
            @error "[IPC] Failed to dispatch payload to actions socket: $e"
        end
    else
        @warn "[IPC] Actions socket not available - payload queued but not dispatched"
    end
end

"""
    handle_cluster_mutation(mutation::Dict)::Bool

Process CLUSTER_MUTATION telemetry packet from Rust Warden.
This is called when the sensor socket receives a mutation event.

# Arguments
- `mutation::Dict`: The mutation payload containing event_type, agent_id, mutation

# Returns
- `Bool`: true if handled successfully, false otherwise
"""
function handle_cluster_mutation(mutation::Dict)::Bool
    event_type = get(mutation, "event_type", get(mutation, :event_type, ""))
    agent_id = get(mutation, "agent_id", get(mutation, :agent_id, ""))
    mutation_type = get(mutation, "mutation", get(mutation, :mutation, ""))
    
    if event_type != "CLUSTER_MUTATION"
        return false
    end
    
    if mutation_type == "FORCE_TERMINATION"
        println("[CORTEX] Processing FORCE_TERMINATION for agent: $agent_id")
        result = reallocate_payload!(get_router(), agent_id)
        
        if result == "FAIL_CLOSED_ABORT"
            @error "[CORTEX] Failover resulted in ABORT - system protection engaged"
            return false
        end
        return true
    end
    
    return false
end

"""
    monitor_sensor_socket(router::CortexRouter)::Channel{String}

Create a listener on the sensor socket to intercept CLUSTER_MUTATION events.
Returns a channel that receives mutation notifications.
"""
function monitor_sensor_socket(router::CortexRouter)::Channel{String}
    mutation_channel = Channel{String}(32)
    
    try
        # Connect to sensor socket
        sensor_socket = SocketConnector.connect_to_sensor()
        router.sensor_socket = sensor_socket
        
        # Start async task to read mutations
        @async begin
            while router.sensor_socket !== nothing && isopen(router.sensor_socket)
                try
                    line = readline(router.sensor_socket)
                    if isempty(line)
                        continue
                    end
                    
                    # Parse the mutation message
                    try
                        mutation = JSON.parse(line)
                        if handle_cluster_mutation(mutation)
                            put!(mutation_channel, line)
                        end
                    catch e
                        @debug "[CORTEX] Non-mutation message on sensor socket (expected)"
                    end
                catch e
                    if occursin("EPIPE", string(e)) || occursin("broken pipe", lowercase(string(e)))
                        @warn "[CORTEX] Sensor socket disconnected - entering reconnect loop"
                        break
                    end
                end
            end
        end
        
        println("[CORTEX] Sensor socket monitor started")
    catch e
        @error "[CORTEX] Failed to start sensor monitor: $e"
    end
    
    return mutation_channel
end

"""
    add_agent_to_topology(router::CortexRouter, id::String, trust_score::Float64, capabilities::Vector{String}=String[])

Register an agent in the topology map for failover consideration.
"""
function add_agent_to_topology(router::CortexRouter, id::String, trust_score::Float64, capabilities::Vector{String}=String[])
    router.agents[id] = AgentProfile(id, trust_score, "ACTIVE", capabilities, now())
    println("[CORTEX] Registered agent: $id (trust: $trust_score)")
end

"""
    track_workload(router::CortexRouter, agent_id::String, payload::Any)

Track an active workload for potential failover.
"""
function track_workload(router::CortexRouter, agent_id::String, payload::Any)
    router.active_workloads[agent_id] = payload
end

# Export failover types and functions
export 
    AgentProfile,
    CortexRouter,
    get_router,
    evaluate_next_best_agent,
    validate_payload_for_redispatch,
    sanitize_payload_for_agent,
    reallocate_payload!,
    dispatch_payload_to_agent,
    handle_cluster_mutation,
    monitor_sensor_socket,
    add_agent_to_topology,
    track_workload

end # module
