module ItherisBridge

using JSON3
using ..kernel.ipc.SocketConnector

# NOTE: ItherisBridge now communicates exclusively through SocketConnector
# Socket configuration is handled internally by SocketConnector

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
    # Create JSON-RPC request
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
    
    # Format for Warden SocketConnector: {"intent": "string", "target": "string", "params": object}
    wardenaction = Dict(
        "intent" => "JSON_RPC_REQUEST",
        "target" => "itheris_bridge",
        "params" => request
    )
    
    # Create a temporary SocketState for this operation
    socket_state = SocketConnector.SocketState()
    
    # Send via SocketConnector
    response = SocketConnector.send_action(wardenaction, socket_state)
    
    # Check if successful and extract result
    if get(response, "status", "error") == "sanctioned"
        result = get(response, "result", nothing)
        if result !== nothing
            # The result should be the JSON-RPC response from the Warden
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

# Arguments
- `action::String`: Action type (SHELL, HTTP, WRITE, etc.)
- `payload::String`: Action payload (command, URL, file path)
- `speak::Bool`: Whether to speak the result (default: false)

# Returns
- `Dict`: Parsed response from the Warden
"""
function call_warden(action::String, payload::String; speak::Bool=false)::Dict
    request = Dict(
        "intent" => "execute_capability",
        "target" => action,
        "params" => Dict("command" => payload, "speak" => speak)
    )
    
    # Format for Warden SocketConnector: {"intent": "string", "target": "string", "params": object}
    wardenaction = Dict(
        "intent" => "LEGACY_ACTION",
        "target" => "itheris_bridge",
        "params" => request
    )
    
    # Create a temporary SocketState for this operation
    socket_state = SocketConnector.SocketState()
    
    # Send via SocketConnector
    response = SocketConnector.send_action(wardenaction, socket_state)
    
    # Check if successful and extract result
    if get(response, "status", "error") == "sanctioned"
        result = get(response, "result", nothing)
        if result !== nothing
            # The result should be the parsed response from the Warden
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
    
    # Arguments
    - `cmd::String`: The shell command to execute
    - `timeout::Int`: Timeout in milliseconds (default: 5000)
    
    # Returns
    - `Dict`: Response from the Warden containing status, output, etc.
"""
function execute_command(cmd::String; timeout::Int=5000)::Dict
    return call_warden(cmd; timeout=timeout)
end

"""
    safe_execute_command(cmd::String; timeout::Int=5000) -> Dict

    Execute a shell command with pre-filtering via ReasoningGate blocklist.
    Provides defense-in-depth: blocks dangerous commands in Julia before socket.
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
        # Send a simple ping to check if daemon is available
        # Following the pattern: {"intent": "string", "target": "string", "params": object}
        ping_action = Dict(
            "intent" => "PING",
            "target" => "daemon_health",
            "params" => Dict("timestamp" => string(now()))
        )
        
        # Create a temporary SocketState for this operation
        socket_state = SocketConnector.SocketState()
        
        # Send via SocketConnector
        response = SocketConnector.send_action(ping_action, socket_state)
        
        # Check if successful
        return get(response, "status", "error") == "sanctioned"
    catch
        return false
    end
end

# Exports
export call_warden, execute_command, http_request, is_daemon_available, safe_execute_command

end  # module