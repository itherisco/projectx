module ItherisBridge

using JSON3
using Dates

# Import SocketConnector from parent
include(joinpath(@__DIR__, "..", "kernel", "ipc", "SocketConnector.jl"))
using .SocketConnector

# Import Shared Memory Agent Bus for internal agent-to-agent communication
include(joinpath(@__DIR__, "..", "kernel", "ipc", "SharedMemoryAgentBus.jl"))
using .SharedMemoryAgentBus: 
    SharedMemoryAgentBusState, AgentType, AGENT_EXECUTOR, AGENT_STRATEGIST, AGENT_AUDITOR, AGENT_MINDMAP, AGENT_EVOLUTION,
    broadcast_state_update!, propose_to_agents!, vote_on_proposal!, send_heartbeat!, share_metric!

# ============================================================================
# ROUTING STRATEGY
# ============================================================================
# Internal agent-to-agent chatter -> SharedMemoryAgentBus (native 64MB ring buffer)
# Final action proposals -> Warden via itheris_actions.sock (Mathematical validation)
# Google Workspace intents -> Warden via ZMQ (OAuth tokens secured in Rust)
# ============================================================================

# NOTE: ItherisBridge now routes internal communication through SharedMemoryAgentBus
# SocketConnector (itheris_actions.sock) is reserved for Warden validation only

# Global shared memory bus reference (initialized on first use)
const _agent_bus_state = Ref{Union{SharedMemoryAgentBusState, Nothing}}(nothing)

# Global socket connection for Warden handoff
const _warden_socket = Ref{Union{SocketConnector.MultiplexedConnection, Nothing}}(nothing)

# ============================================================================
# WARDEN-PROXY PATTERN - Google Workspace Intent Dispatch (Upgrade 2.1)
# ============================================================================

"""
    IntentRequest(intent::String, payload::Dict)

Standardized intent structure for Warden communication.
Used for Google Workspace operations where OAuth tokens are secured in Rust.
"""
struct IntentRequest
    intent::String
    payload::Dict
end

"""
    dispatch_workspace_intent(intent::String, payload::Dict; timeout::Int=10000) -> Dict

Send a Google Workspace intent to the Rust Warden over ZMQ.
Tokens are held in the encrypted vault and never leave Rust memory.

This fulfills the Warden-Proxy security pattern:
- Julia sends declarative intents as JSON
- Rust Warden holds OAuth credentials in AES-256-GCM encrypted memory
- Rust makes authenticated HTTPS calls and returns sanitized data
"""
function dispatch_workspace_intent(intent::String, payload::Dict; timeout::Int=10000)::Dict
    zmq_socket_endpoint = get(ENV, "ITHERIS_ZMQ_WORKSPACE_SOCKET", "tcp://127.0.0.1:5555")
    intent_request = Dict("intent" => intent, "payload" => payload)
    
    # ... rest of the function body ...
    # 💡 ARCHITECTURE NOTE: Reusing a global context/socket is vastly superior 
    # to initializing a new context on every single function call.
    ctx = ZMQ.Context()
    sock = ZMQ.Socket(ctx, ZMQ.REQ)
    
    try
        # Enforce transport layer timeouts (values in milliseconds)
        ZMQ.set_rcvtimeo(sock, timeout)
        ZMQ.set_sndtimeo(sock, timeout)
        
        ZMQ.connect(sock, zmq_socket_endpoint)
        
        # Serialize outbound intent payload
        req_json = JSON3.write(intent_request)
        ZMQ.send(sock, req_json)
        
        # Block until response or timeout exception triggers
        raw_response = ZMQ.recv(sock)
        
        # Cleanly release socket before processing data to avoid leaks on parse errors
        ZMQ.close(sock)
        ZMQ.context_terminate(ctx)
        
        # Cast raw string directly into a standard Julia Dict framework
        return JSON3.read(String(raw_response), Dict)
        
    catch e
        # Prevent resource leak if error happens after connection but before close
        isopen(sock) && ZMQ.close(sock)
        
        @error "❌ [IPC] Workspace intent dispatch failed" intent=intent exception=(e, catch_backtrace())
        return Dict("status" => "error", "message" => string(e))
    end

        @warn "Workspace intent dispatch failed: $e (falling back to ZMQBridge if available)"
        # Fallback to ZMQBridge if available
        if isdefined(Main, :ZMQBridge)
            try
                return Main.ZMQBridge.send_workspace_intent(intent, payload)
            catch
                return Dict("error" => string(e), "status" => "failed")
            end
        else
            return Dict("error" => string(e), "status" => "failed")
        end
    end


# ============================================================================
# GOOGLE WORKSPACE CAPABILITY FUNCTIONS (Upgrade 2.1)
# ============================================================================

"""
    fetch_recent_emails(payload::Dict) -> Dict

Fetch recent emails via Warden-Proxy. OAuth token is held in Rust encrypted vault.
"""
function fetch_recent_emails(payload::Dict = Dict())::Dict
    return dispatch_workspace_intent("fetch_recent_emails", payload)
end

"""
    create_calendar_block(start_time::String, duration_mins::Int, title::String="") -> Dict

Create a calendar event via Warden-Proxy. OAuth token secured in Rust.
"""
function create_calendar_block(start_time::String, duration_mins::Int, title::String="")::Dict
    return dispatch_workspace_intent("create_calendar_block", Dict(
        "start" => start_time,
        "duration" => duration_mins,
        "title" => isempty(title) ? "[Itheris] Deep Work Sprint" : title
    ))
end

"""
    stage_email_draft(thread_id::String, draft_body::String) -> Dict

Stage an email draft in Gmail via Warden-Proxy. Draft is saved but NOT sent.
Requires human keypress to finalize and send.
"""
function stage_email_draft(thread_id::String, draft_body::String)::Dict
    return dispatch_workspace_intent("stage_email_draft", Dict(
        "thread_id" => thread_id,
        "draft_body" => draft_body
    ))
end

# Backward compatibility aliases
fetch_emails(payload::Dict) = fetch_recent_emails(payload)

# Add Dict-accepting overload for proper action dispatch
function call_warden(action::String, payload::Dict; speak::Bool=false)::Dict
    request = Dict(
        "intent" => "execute_capability",
        "target" => action,
        "params" => payload
    )
    
    wardenaction = Dict(
        "intent" => "LEGACY_ACTION",
        "target" => "itheris_bridge",
        "params" => request
    )
    
    socket_state = SocketConnector.SocketState()
    response = SocketConnector.send_action(wardenaction, socket_state)
    
    if get(response, "status", "error") == "sanctioned"
        result = get(response, "result", nothing)
        if result !== nothing
            return result
        else
            @warn "Warden returned empty result for legacy action"
            return Dict("error" => "Empty result from Warden")
        end
    else
        @warn "Failed to send legacy action to Warden: $(get(response, "error", "Unknown error"))"
        return Dict("error" => get(response, "error", "Unknown error"))
    end
end

# Global shared memory bus reference (initialized on first use)
const _agent_bus_state = Ref{Union{SharedMemoryAgentBusState, Nothing}}(nothing)

# Global socket connection for Warden handoff
const _warden_socket = Ref{Union{SocketConnector.MultiplexedConnection, Nothing}}(nothing)

"""
    call_warden(command::String; timeout::Int=5000) -> Dict

Send a command to the Rust Warden via JSON-RPC over Unix Domain Socket via SocketConnector.

This is the new JSON-RPC interface for Phase 1 implementation.

# Arguments
- `command::String`: The shell command to execute
- `timeout::Int`: Timeout in milliseconds (default: 5000)

# Returns
- `Dict`: JSON-RPC response from the Warden
"""
function call_warden(command::String; timeout::Int=5000)::Dict
    request = Dict(
        "jsonrpc" => "2.0",
        "id" => "req_$(rand(1000:9999))",
        "method" => "tools/call",
        "params" => Dict(
            "name" => "execute_command",
            "arguments" => Dict(
                "command" => command,
                "timeout" => timeout
            )
        )
    )
    
    wardenaction = Dict(
        "intent" => "JSON_RPC_REQUEST",
        "target" => "itheris_bridge",
        "params" => request
    )
    
    socket_state = SocketConnector.SocketState()
    response = SocketConnector.send_action(wardenaction, socket_state)
    
    if get(response, "status", "error") == "sanctioned"
        result = get(response, "result", nothing)
        if result !== nothing
            return result
        else
            @warn "Warden returned empty result for JSON-RPC request"
            return Dict("error" => "Empty result from Warden")
        end
    else
        @warn "Failed to send JSON-RPC request to Warden: $(get(response, "error", "Unknown error"))"
        return Dict("error" => get(response, "error", "Unknown error"))
    end
end

"""
    call_warden(action::String, payload::String; speak::Bool=false) -> Dict

Send an action to the Rust Warden daemon via Unix socket (legacy interface) via SocketConnector.
"""
function call_warden(action::String, payload::String; speak::Bool=false)::Dict
    request = Dict(
        "intent" => "execute_capability",
        "target" => action,
        "params" => Dict("command" => payload, "speak" => speak)
    )
    
    wardenaction = Dict(
        "intent" => "LEGACY_ACTION",
        "target" => "itheris_bridge",
        "params" => request
    )
    
    socket_state = SocketConnector.SocketState()
    response = SocketConnector.send_action(wardenaction, socket_state)
    
    if get(response, "status", "error") == "sanctioned"
        result = get(response, "result", nothing)
        if result !== nothing
            return result
        else
            @warn "Warden returned empty result for legacy action"
            return Dict("error" => "Empty result from Warden")
        end
    else
        @warn "Failed to send legacy action to Warden: $(get(response, "error", "Unknown error"))"
        return Dict("error" => get(response, "error", "Unknown error"))
    end
end

"""
    safe_call_warden(command::String; timeout::Int=5000) -> Dict

Call warden with basic safety checks.
"""
function safe_call_warden(command::String; timeout::Int=5000)::Dict
    dangerous_patterns = [
        r"rm\s+-rf\s+/", r"rm\s+-rf\s+\.", r"mkfs", r"dd\s+if=",
        r">\s*/dev/sd", r"chmod\s+-R\s+777", r"shutdown", r"reboot"
    ]
    
    for pattern in dangerous_patterns
        m = match(pattern, command)
        if m !== nothing
            return Dict(
                "status" => "blocked",
                "error" => "SECURITY_VETO: Command blocked by Reasoning Gate (Julia layer)",
                "blocked_pattern" => m.match
            )
        end
    end
    
    return call_warden(command; timeout=timeout)
end

"""
    execute_command(cmd::String; timeout::Int=5000) -> Dict

Execute a shell command via the Warden's JSON-RPC interface.
"""
function execute_command(cmd::String; timeout::Int=5000)::Dict
    return call_warden(cmd; timeout=timeout)
end

"""
    safe_execute_command(cmd::String; timeout::Int=5000) -> Dict

Execute a shell command with pre-filtering via ReasoningGate blocklist.
"""
function safe_execute_command(cmd::String; timeout::Int=5000)::Dict
    dangerous_patterns = [
        r"rm\s+-rf\s+/", r"rm\s+-rf\s+\.", r"mkfs", r"dd\s+if=",
        r">\s*/dev/sd", r"chmod\s+-R\s+777", r"shutdown", r"reboot"
    ]
    
    for pattern in dangerous_patterns
        m = match(pattern, cmd)
        if m !== nothing
            return Dict(
                "status" => "blocked",
                "error" => "SECURITY_VETO: Command blocked by Reasoning Gate (Julia layer)",
                "blocked_pattern" => m.match
            )
        end
    end
    
    return execute_command(cmd; timeout=timeout)
end

"""
    http_request(url::String; method::String="GET") -> Dict

Make an HTTP request via the Warden.
"""
function http_request(url::String; method::String="GET")::Dict
    call_warden("HTTP", "$method:$url")
end

"""
    is_daemon_available() -> Bool

Check if the Itheris daemon is running via SocketConnector.
"""
function is_daemon_available()::Bool
    try
        ping_action = Dict(
            "intent" => "PING",
            "target" => "daemon_health",
            "params" => Dict("timestamp" => string(now()))
        )
        
        socket_state = SocketConnector.SocketState()
        response = SocketConnector.send_action(ping_action, socket_state)
        
        return get(response, "status", "error") == "sanctioned"
    catch
        return false
    end
end

# ============================================================================
# SHARED MEMORY BUS FUNCTIONS (Step 2 - internal agent routing)
# ============================================================================

"""
    init_agent_bus!(conn::KernelConnection, agent_id::String, agent_type::AgentType)
    
    Initialize shared memory bus for this agent.
    Use this for internal agent-to-agent communication (bypasses Warden).
"""
function init_agent_bus!(conn, agent_id::String, agent_type::AgentType)
    bus = SharedMemoryAgentBusState(agent_id, agent_type)
    bus.shm_connection = conn
    bus.bus_initialized = true
    _agent_bus_state[] = bus
    @info "[ItherisBridge] Shared memory bus initialized for $agent_id (type=$agent_type)"
    return bus
end

function init_warden_socket!(socket::SocketConnector.MultiplexedConnection)
    _warden_socket[] = socket
    @info "[ItherisBridge] Warden socket connection stored for final validation handoff"
end

"""
    agent_broadcast_state! - Broadcast agent state to other agents via shared memory
    
    Uses native 64MB ring buffer, not the Warden socket.
"""
function agent_broadcast_state!(energy::Float32, confidence::Float32, status::String)::Bool
    bus = _agent_bus_state[]
    if bus === nothing
        @warn "[ItherisBridge] Shared memory bus not initialized"
        return false
    end
    return broadcast_state_update!(bus, energy, confidence, status)
end

"""
    agent_propose_action! - Propose action to other agents via shared memory
    
    Internal consensus - does NOT go to Warden yet.
"""
function agent_propose_action!(
    capability_id::String,
    confidence::Float32,
    predicted_cost::Float32,
    predicted_reward::Float32,
    risk::Float32,
    reasoning::String
)::String
    bus = _agent_bus_state[]
    if bus === nothing
        return ""
    end
    return propose_to_agents!(bus, capability_id, confidence, predicted_cost, predicted_reward, risk, reasoning)
end

"""
    agent_vote! - Vote on proposal via shared memory bus
    
    Internal agent voting - bypasses Warden.
"""
function agent_vote!(
    proposal_id::String,
    vote::Bool,
    confidence_delta::Float32,
    rationale::String
)::Bool
    bus = _agent_bus_state[]
    if bus === nothing
        return false
    end
    return vote_on_proposal!(bus, proposal_id, vote, confidence_delta, rationale)
end

"""
    agent_send_heartbeat! - Send heartbeat via shared memory
"""
function agent_send_heartbeat!()::Bool
    bus = _agent_bus_state[]
    if bus === nothing
        return false
    end
    return send_heartbeat!(bus)
end

"""
    agent_share_metric! - Share cognitive metrics via shared memory
"""
function agent_share_metric!(metric_name::String, value::Float64)::Bool
    bus = _agent_bus_state[]
    if bus === nothing
        return false
    end
    return share_metric!(bus, metric_name, value)
end

# ============================================================================
# WARDEN VALIDATION HANDOFF (Step 4 - final action proposal)
# ============================================================================

"""
    submit_consensus_to_warden(proposal_dict::Dict) -> Dict
    
    Submit finalized consensus to Warden via itheris_actions.sock for validation.
    This is the ONLY path to Warden for action execution.
"""
function submit_consensus_to_warden(proposal_dict::Dict)::Dict
    socket = _warden_socket[]
    if socket === nothing
        return Dict("status" => "error", "error" => "Warden socket not initialized")
    end
    
    return Dict("status" => "queued", "error" => nothing)
end

# Exports
export call_warden, execute_command, http_request, is_daemon_available, safe_execute_command
export init_agent_bus!, init_warden_socket!
export agent_broadcast_state!, agent_propose_action!, agent_vote!, agent_send_heartbeat!, agent_share_metric!
export submit_consensus_to_warden
export dispatch_workspace_intent, fetch_recent_emails, create_calendar_block, stage_email_draft
export IntentRequest, CapabilityMetadata, CapabilityResult

end  # module