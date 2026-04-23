# WardenSocket.jl - Unix Socket IPC to Rust Warden
#
# Communicates with the Rust Warden IPC server via SocketConnector
# Commands follow Berth.md specification:
#   - ExecuteSandbox: Run scripts in sandboxed subprocess
#   - LoadPlugin: Load dynamic libraries
#   - Search: Web search
#   - GetLocation: GPS location
#   - Notify: Send notification via ntfy.sh

module WardenSocket

using JSON
using ..SocketConnector

export execute_sandbox, load_plugin, search, get_location, notify
export is_warden_available, WardenResponse

# ============================================================================
# Types
# ============================================================================

struct WardenResponse
    success::Bool
    data::Union{Nothing, String}
    error::Union{Nothing, String}
end

# ============================================================================
# Connection
# ============================================================================

"""
    is_warden_available()::Bool

    Check if the Warden socket is available via SocketConnector.
"""
function is_warden_available()::Bool
    try
        # Test connection via SocketConnector
        socket_state = SocketConnector.SocketState()
        test_cmd = Dict(
            "intent" => "PING",
            "target" => "warden_health",
            "params" => Dict("timestamp" => string(now()))
        )
        response = SocketConnector.send_action(test_cmd, socket_state)
        return get(response, "status", "error") == "sanctioned"
    catch e
        return false
    end
end

"""
    connect_to_warden()::Union{PipeEndpoint, Nothing}

    Connect to the Warden Unix socket via SocketConnector.
    Returns nothing if connection fails.
"""
function connect_to_warden()::Union{PipeEndpoint, Nothing}
    # This function is kept for API compatibility but always returns nothing
    # since we now use SocketConnector for all communication
    nothing
end

"""
    send_command(command::Dict{String, Any})::WardenResponse

    Send a command to the Warden and return the response via SocketConnector.
"""
function send_command(command::Dict{String, Any})::WardenResponse
    try
        # Format command for Warden SocketConnector: {"intent": "string", "target": "string", "params": object}
        # Map WardenSocket command format to SocketConnector format
        wardenaction = Dict(
            "intent" => "WARDEN_SOCKET_COMMAND",
            "target" => "warden_socket",
            "params" => Dict(
                "command" => command,
                "source" => "julia_brain"
            )
        )
        
        # Create a temporary SocketState for this operation
        socket_state = SocketConnector.SocketState()
        
        # Send via SocketConnector
        response = SocketConnector.send_action(wardenaction, socket_state)
        
        # Convert response to WardenResponse format
        if get(response, "status", "error") == "sanctioned"
            result = get(response, "result", nothing)
            if result !== nothing && haskey(result, "success")
                # Assuming Warden returns a dict compatible with WardenResponse
                return WardenResponse(
                    get(result, "success", false),
                    get(result, "data", nothing),
                    get(result, "error", nothing)
                )
            else
                return WardenResponse(true, result, nothing)
            end
        else
            return WardenResponse(false, nothing, get(response, "error", "Unknown error"))
        end
    catch e
        return WardenResponse(false, nothing, "Communication error: $(string(e))")
    end
end

# ============================================================================
# Commands
# ============================================================================

"""
    execute_sandbox(path::String, language::String)::WardenResponse

Execute a script in the Warden sandbox.
"""
function execute_sandbox(path::String, language::String)::WardenResponse
    command = Dict{String, Any}(
        "ExecuteSandbox" => Dict{String, Any}(
            "path" => path,
            "language" => language
        )
    )
    send_command(command)
end

"""
    load_plugin(path::String)::WardenResponse

Load a dynamic library plugin.
"""
function load_plugin(path::String)::WardenResponse
    command = Dict{String, Any}(
        "LoadPlugin" => Dict{String, Any}(
            "path" => path
        )
    )
    send_command(command)
end

"""
    search(query::String)::WardenResponse

Perform a web search.
"""
function search(query::String)::WardenResponse
    command = Dict{String, Any}(
        "Search" => Dict{String, Any}(
            "query" => query
        )
    )
    send_command(command)
end

"""
    get_location()::WardenResponse

Get the current GPS location.
"""
function get_location()::WardenResponse
    command = Dict{String, Any}(
        "GetLocation" => nothing
    )
    send_command(command)
end

"""
    notify(message::String)::WardenResponse

Send a notification via ntfy.sh.
"""
function notify(message::String)::WardenResponse
    command = Dict{String, Any}(
        "Notify" => Dict{String, Any}(
            "message" => message
        )
    )
    send_command(command)
end

end # module