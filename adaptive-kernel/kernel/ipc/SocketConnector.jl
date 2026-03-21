# SocketConnector.jl - Unix Domain Socket Client for Rust Warden Communication
# 
# This module provides a sovereign communication channel to the Rust Warden
# via Unix Domain Socket at /run/itheris/itheris.sock
#
# SECURITY: All socket communication goes through this connector - no direct
# network or socket operations are allowed in Julia Brain
#
# ## Itheris Bridge Protocol (Action/Result Pattern)
# - Client sends: {"action": "string", "payload": "string", "lego": "optional"}
# - Server responds: {"status": "approved|denied", "result": "string", "reason": "optional"}

module SocketConnector

using JSON
using Sockets
using UUIDs

# ============================================================================
# Configuration
# ============================================================================

const SOCKET_PATH = "/run/itheris/itheris.sock"
const SOCKET_TIMEOUT = 5.0  # seconds

# ============================================================================
# Thought-to-Action Buffer
# ============================================================================

"""
Thought-to-Action buffer for Julia Brain
Translates Julia's logic into standardized JSON format for the Warden
"""
struct ThoughtBuffer
    queue::Vector{Dict{String, Any}}
    max_size::Int
end

ThoughtBuffer(max_size::Int=100) = ThoughtBuffer(Dict{String, Any}[], max_size)

"""
    enqueue_thought!(buffer::ThoughtBuffer, thought::Dict)

Add a thought/action to the buffer
"""
function enqueue_thought!(buffer::ThoughtBuffer, thought::Dict)
    if length(buffer.queue) >= buffer.max_size
        # Buffer full - remove oldest thought
        popfirst!(buffer.queue)
    end
    push!(buffer.queue, thought)
end

"""
    dequeue_action(buffer::ThoughtBuffer)::Union{Nothing, Dict}

Get the next action from the buffer in Warden-compatible format
"""
function dequeue_action(buffer::ThoughtBuffer)::Union{Nothing, Dict}
    if isempty(buffer.queue)
        return nothing
    end
    thought = popfirst!(buffer.queue)
    
    # Convert thought to Warden-compatible JSON format
    # Expected: {"action": "string", "payload": "string", ...}
    return Dict(
        "action" => get(thought, "type", "UNKNOWN"),
        "payload" => get(thought, "target", ""),
        "speak" => get(thought, "speak", false),
        "metadata" => get(thought, "metadata", Dict())
    )
end

# ============================================================================
# Fail-Shut State Management
# ============================================================================

"""
Julia Brain fail-shut state
When socket breaks, Julia enters sleep loop
"""
@enum FailShutState begin
    STATE_RUNNING = 0
    STATE_RECONNECTING = 1
    STATE_SLEEP = 2
    STATE_HALTED = 3
end

mutable struct SocketState
    state::FailShutState
    reconnect_attempts::Int
    max_reconnect_attempts::Int
    last_error::Union{Nothing, String}
end

SocketState() = SocketState(STATE_RUNNING, 0, 5, nothing)

"""
    transition_state!(socket_state::SocketState, new_state::FailShutState)

Transition to a new state with logging
"""
function transition_state!(socket_state::SocketState, new_state::FailShutState)
    old_state = socket_state.state
    socket_state.state = new_state
    
    state_name = string(new_state)
    @warn "SocketConnector state transition: $old_state -> $new_state"
end

"""
    handle_socket_error!(socket_state::SocketState, error::String)

Handle socket error - implements fail-shut logic
"""
function handle_socket_error!(socket_state::SocketState, error::String)
    socket_state.last_error = error
    socket_state.reconnect_attempts += 1
    
    if socket_state.reconnect_attempts >= socket_state.max_reconnect_attempts
        @error "Max reconnection attempts reached - entering FAIL-SHUT state"
        transition_state!(socket_state, STATE_SLEEP)
        return false
    end
    
    @warn "Socket error: $error - attempting reconnection..."
    transition_state!(socket_state, STATE_RECONNECTING)
    return true
end

"""
    check_fail_shut(socket_state::SocketState)::Bool

Check if we should remain in fail-shut state
"""
function check_fail_shut(socket_state::SocketState)::Bool
    return socket_state.state == STATE_SLEEP || socket_state.state == STATE_HALTED
end

"""
    enter_sleep_loop(socket_state::SocketState)

Enter the fail-shut sleep loop
"""
function enter_sleep_loop(socket_state::SocketState)
    transition_state!(socket_state, STATE_SLEEP)
    
    while socket_state.state == STATE_SLEEP
        @info "Julia Brain in FAIL-SHUT sleep mode - waiting for Warden reconnection..."
        sleep(30)  # Sleep for 30 seconds
        
        # Check if we should try to reconnect
        socket_state.reconnect_attempts = 0
        transition_state!(socket_state, STATE_RECONNECTING)
    end
end

# ============================================================================
# Socket Connection
# ============================================================================

"""
    connect_to_warden()::Union{Sockets.RawSocket, Nothing}

Connect to the Rust Warden Unix Domain Socket
"""
function connect_to_warden()::Union{Sockets.RawSocket, Nothing}
    try
        # Use Sockets to connect to Unix domain socket
        socket = Sockets.connect(SocketPath(SOCKET_PATH))
        return socket
    catch e
        @error "Failed to connect to Warden socket: $e"
        return nothing
    end
end

"""
    send_action(action::Dict{String, Any}, socket_state::SocketState)::Dict

Send an action to the Warden and receive response
Returns: Dict with "approved" and "reason" keys
"""
function send_action(action::Dict{String, Any}, socket_state::SocketState)::Dict
    # Check fail-shut state first
    if check_fail_shut(socket_state)
        return Dict(
            "approved" => false,
            "reason" => "Julia Brain in fail-shut state - cannot send actions"
        )
    end
    
    try
        # Connect to Warden
        socket = connect_to_warden()
        if socket === nothing
            handle_socket_error!(socket_state, "Failed to connect to Warden")
            return Dict(
                "approved" => false,
                "reason" => "Failed to connect to Warden socket"
            )
        end
        
        # Serialize action to JSON
        json_payload = JSON.json(action)
        
        # Send to Warden
        write(socket, json_payload * "\n")
        
        # Wait for response
        response_line = readline(socket)
        
        # Parse response
        response = JSON.parse(response_line)
        
        # Reset reconnect attempts on success
        socket_state.reconnect_attempts = 0
        transition_state!(socket_state, STATE_RUNNING)
        
        return response
        
    catch e
        error_msg = string(e)
        can_continue = handle_socket_error!(socket_state, error_msg)
        
        if !can_continue
            # Enter sleep loop
            @error "Entering fail-shut mode due to unrecoverable socket error"
            enter_sleep_loop(socket_state)
        end
        
        return Dict(
            "approved" => false,
            "reason" => "Socket communication error: $error_msg"
        )
    end
end

# ============================================================================
# Thought-to-Action Translation
# ============================================================================

"""
    translate_thought_to_action(thought::Dict)::Dict

Translate a Julia thought/action to Warden JSON format
"""
function translate_thought_to_action(thought::Dict)::Dict
    action_type = get(thought, "type", "UNKNOWN")
    target = get(thought, "target", "")
    
    # Map Julia action types to Warden action types
    warden_action = if action_type == "shell" || action_type == "execute"
        "SHELL"
    elseif action_type == "write" || action_type == "file_write"
        "WRITE"
    elseif action_type == "http" || action_type == "request"
        "HTTP"
    else
        "UNKNOWN"
    end
    
    return Dict(
        "action" => warden_action,
        "payload" => target,
        "speak" => get(thought, "speak", false),
        "flow_token" => get(thought, "flow_token", nothing)
    )
end

# ============================================================================
# Lego Execution API
# ============================================================================

"""
Execute a Lego by name with the given payload

# Arguments
- `lego_name::String`: Name of the lego to execute
- `payload::String`: Target/payload for the lego
- `socket_state::SocketState`: Current socket state

# Returns
- `Dict` with keys: `status` (approved/denied), `result`, `reason`, `execution_id`, `timestamp`

# Example
```julia
result = execute_lego("nmap", "192.168.1.1", socket_state)
if result["status"] == "approved"
    println("Result: ", result["result"])
end
```
"""
function execute_lego(lego_name::String, payload::String, socket_state::SocketState)::Dict
    action = Dict(
        "action" => "EXECUTE_LEGO",
        "payload" => payload,
        "lego" => lego_name,
        "speak" => false
    )
    
    return send_action(action, socket_state)
end

"""
Execute a network scan using the nmap lego
"""
function network_scan(target::String, socket_state::SocketState)::Dict
    return execute_lego("nmap", target, socket_state)
end

"""
Execute a port scan using the port_scan lego
"""
function port_scan(ports::String, target::String, socket_state::SocketState)::Dict
    payload = "$ports $target"
    return execute_lego("port_scan", payload, socket_state)
end

"""
Execute a web scrape using the web_scraper lego
"""
function web_scrape(url::String, socket_state::SocketState)::Dict
    return execute_lego("web_scraper", url, socket_state)
end

"""
Read a file using the read_file lego
"""
function read_file(path::String, socket_state::SocketState)::Dict
    return execute_lego("read_file", path, socket_state)
end

"""
Check available Legos (returns list from manifest)
"""
function list_legos(socket_state::SocketState)::Vector{String}
    # This would need a specific protocol message to query available legos
    # For now, return the known legos
    return ["nmap", "port_scan", "web_scraper", "read_file", "thermometer"]
end

"""
    process_thought_buffer(buffer::ThoughtBuffer, socket_state::SocketState)::Vector{Dict}

Process all thoughts in the buffer, sending to Warden
"""
function process_thought_buffer(buffer::ThoughtBuffer, socket_state::SocketState)::Vector{Dict}
    results = Dict{String, Any}[]
    
    while true
        thought = dequeue_action(buffer)
        if thought === nothing
            break
        end
        
        # Translate to Warden format
        action = translate_thought_to_action(thought)
        
        # Send to Warden
        result = send_action(action, socket_state)
        push!(results, result)
    end
    
    return results
end

# ============================================================================
# Exports
# ============================================================================

export 
    SOCKET_PATH,
    ThoughtBuffer,
    enqueue_thought!,
    dequeue_action,
    SocketState,
    FailShutState,
    STATE_RUNNING,
    STATE_RECONNECTING,
    STATE_SLEEP,
    STATE_HALTED,
    check_fail_shut,
    enter_sleep_loop,
    send_action,
    translate_thought_to_action,
    process_thought_buffer,
    # Lego execution
    execute_lego,
    network_scan,
    port_scan,
    web_scrape,
    read_file,
    list_legos

end  # module
