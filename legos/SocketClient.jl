# legos/SocketClient.jl - Unix Domain Socket Client for Action Proposals to Rust Warden
# 
# REFACTOR: Option A - Multiplexed Socket Architecture
# Uses itheris_actions.sock for action proposals requiring Warden sanction.
# 
# Socket Paths (Option A):
#   - itheris_actions.sock   - Action proposals requiring sanction
#   - itheris_bridge.sock    - TUI and reasoning logs  
#   - itheris_sensor.sock    - Real-time telemetry subscription
#
# SECURITY: This is the SOLE gateway for Julia Brain to propose actions to the Warden.
# No direct network or socket operations are allowed in Julia Brain without passing
# through this connector.

module SocketClient

using JSON3
using Dates
using UUIDs
using ..kernel.ipc.SocketConnector

# ============================================================================
# Configuration (Option A - Multiplexed Sockets)
# ============================================================================

"""
Action Socket path - the Unix Domain Socket for sending action proposals to Warden
REFACTOR: Changed from monolithic itheris.sock to multiplexed itheris_actions.sock
"""
const ACTION_SOCKET = get(ENV, "ITHERIS_ACTION_SOCKET", 
    joinpath("/tmp", "itheris", "itheris_actions.sock"))

"""
Default connection timeout in seconds
"""
const SOCKET_TIMEOUT = 5.0

"""
Maximum retry attempts for socket connection
"""
const MAX_RETRIES = 3

"""
Retry delay in seconds between connection attempts
"""
const RETRY_DELAY = 0.5

# ============================================================================
# Types
# ============================================================================

"""
ActionProposal - Represents an action to be proposed to the Warden

# Fields
- `action::String`: The action type (e.g., "autonomous_recon", "shell_exec")
- `target::String`: The target of the action (e.g., IP address, file path)
- `priority::Int`: Priority level (1-5, higher = more urgent)
- `metadata::Dict`: Additional metadata about the action
- `timestamp::DateTime`: When the proposal was created
- `proposal_id::UUID`: Unique identifier for this proposal
"""
struct ActionProposal
    action::String
    target::String
    priority::Int
    metadata::Dict{String, Any}
    timestamp::DateTime
    proposal_id::UUID
    
    function ActionProposal(
        action::String, 
        target::String; 
        priority::Int=3, 
        metadata::Dict=Dict{String, Any}()
    )
        new(action, target, priority, metadata, now(), uuid4())
    end
end

"""
WardenResponse - Response from the Rust Warden after evaluating an action proposal

# Fields
- `status::Symbol`: :approved, :denied, or :error
- `reason::String`: Human-readable reason for the decision
- `decision_id::Union{UUID, Nothing}`: Unique identifier for this decision
- `timestamp::DateTime`: When the decision was made
"""
struct WardenResponse
    status::Symbol
    reason::String
    decision_id::Union{UUID, Nothing}
    timestamp::DateTime
end

# ============================================================================
# Core Functions
# ============================================================================

"""
    propose_action(action::String, target::String; priority::Int=3, metadata::Dict=Dict()) -> Bool

Propose an action to the Warden for safety validation.

# Arguments
- `action::String`: The action type (e.g., "autonomous_recon", "shell_exec", "http_request")
- `target::String`: The target of the action (e.g., IP address, file path, URL)
- `priority::Int`: Priority level (1-5, default 3)
- `metadata::Dict`: Additional metadata about the action

# Returns
- `Bool`: true if the proposal was successfully delivered to the Warden

# Example
```julia
# Target read from ITHERIS_RECON_TARGET environment variable (LEP token pattern)
target = get(ENV, "ITHERIS_RECON_TARGET", "localhost")
success = SocketClient.propose_action(
    "autonomous_recon", 
    target,
    priority=5, 
    metadata=Dict("reason" => "initial_discovery")
)
```
"""
function propose_action(
    action::String, 
    target::String; 
    priority::Int=3, 
    metadata::Dict=Dict{String, Any}()
)::Bool
    # Create the proposal
    proposal = ActionProposal(action, target; priority=priority, metadata=metadata)
    
    # Build the JSON payload (BrainRequest format)
    payload = Dict(
        "intent" => proposal.action,
        "target" => proposal.target,
        "params" => merge(metadata, Dict("priority" => proposal.priority))
    )
    
    return _send_proposal(payload)
end

"""
    _send_proposal(payload::Dict) -> Bool

Internal function to send the proposal to the Warden with retry logic.
Uses multiplexed Actions socket (itheris_actions.sock).
"""
function _send_proposal(payload::Dict)::Bool
    retries = 0
    
    while retries < MAX_RETRIES
        try
            # Connect to the Rust Warden's Action Socket via SocketConnector
            conn = SocketConnector.connect_to_warden()
            if conn === nothing
                error("Failed to connect to Warden Actions socket")
            end
            
            # Serialize and send the JSON payload
            json_payload = JSON3.write(payload)
            write(conn, json_payload)
            write(conn, "\n")  # Ensure newline for line-buffered readers
            
            # Flush to ensure data is sent
            flush(conn)
            
            # Close connection (Request/Response pattern)
            close(conn)
            
            return true
            
        catch e
            retries += 1
            if retries < MAX_RETRIES
                @warn "WARNING: Failed to reach Warden at $ACTION_SOCKET (attempt $retries/$MAX_RETRIES). Error: $e"
                sleep(RETRY_DELAY * retries)  # Exponential backoff
            else
                @error "CRITICAL: Failed to reach Warden at $ACTION_SOCKET after $MAX_RETRIES attempts. Ensure Rust daemon is running with multiplexed sockets."
                return false
            end
        end
    end
    
    return false
end

"""
    propose_action_with_response(action::String, target::String; priority::Int=3, metadata::Dict=Dict()) -> Union{WardenResponse, Nothing}

Propose an action to the Warden and wait for a response.

# Arguments
- `action::String`: The action type
- `target::String`: The target of the action
- `priority::Int`: Priority level (1-5, default 3)
- `metadata::Dict`: Additional metadata

# Returns
- `WardenResponse`: The Warden's response if successful, nothing otherwise
"""
function propose_action_with_response(
    action::String, 
    target::String; 
    priority::Int=3, 
    metadata::Dict=Dict{String, Any}()
)::Union{WardenResponse, Nothing}
    # Create the proposal
    proposal = ActionProposal(action, target; priority=priority, metadata=metadata)
    
    # Build the JSON payload (BrainRequest format)
    payload = Dict(
        "intent" => proposal.action,
        "target" => proposal.target,
        "params" => merge(metadata, Dict("priority" => proposal.priority))
    )
    
    return _send_and_receive(payload)
end

"""
    _send_and_receive(payload::Dict) -> Union{WardenResponse, Nothing}

Internal function to send proposal and receive response from Warden.
Uses multiplexed Actions socket with proper handshake verification.
"""
function _send_and_receive(payload::Dict)::Union{WardenResponse, Nothing}
    retries = 0
    
    while retries < MAX_RETRIES
        try
            # Connect to the Rust Warden's Action Socket via SocketConnector
            conn = SocketConnector.connect_to_warden()
            if conn === nothing
                error("Failed to connect to Warden Actions socket")
            end
            
            # Serialize and send the JSON payload
            json_payload = JSON3.write(payload)
            write(conn, json_payload)
            write(conn, "\n")
            flush(conn)
            
            # Wait for response (with timeout)
            # Note: In production, you'd want proper timeout handling
            response_line = readline(conn)
            
            # Parse response
            response_dict = JSON3.read(response_line, Dict{String, Any})
            
            close(conn)
            
            # Parse into WardenResponse
            status = get(response_dict, "status", "error") == "sanctioned" ? :approved : 
                     get(response_dict, "status", "error") == "vetoed" ? :denied : :error
            
            reason = get(response_dict, "result", get(response_dict, "error", "Unknown error"))
            
            decision_id = nothing
            if haskey(response_dict, "decision_id") && response_dict["decision_id"] !== nothing
                decision_id = UUID(response_dict["decision_id"])
            end
            
            return WardenResponse(status, reason, decision_id, now())
            
        catch e
            retries += 1
            if retries < MAX_RETRIES
                @warn "WARNING: Communication error with Warden at $ACTION_SOCKET (attempt $retries/$MAX_RETRIES). Error: $e"
                sleep(RETRY_DELAY * retries)
            else
                @error "CRITICAL: Failed to communicate with Warden after $MAX_RETRIES attempts. Ensure Rust daemon is running with multiplexed sockets."
                return nothing
            end
        end
    end
    
    return nothing
end

# ============================================================================
# Convenience Functions
# ============================================================================

"""
    propose_recon(target::String; priority::Int=3) -> Bool

Propose a reconnaissance action to the Warden.
"""
function propose_recon(target::String; priority::Int=3)::Bool
    return propose_action("autonomous_recon", target; priority=priority, metadata=Dict("type" => "reconnaissance"))
end

"""
    propose_shell(command::String; priority::Int=3) -> Bool

Propose a shell execution action to the Warden.
"""
function propose_shell(command::String; priority::Int=3)::Bool
    return propose_action("shell_exec", command; priority=priority, metadata=Dict("type" => "shell"))
end

"""
    propose_http(url::String; priority::Int=3) -> Bool

Propose an HTTP request action to the Warden.
"""
function propose_http(url::String; priority::Int=3)::Bool
    return propose_action("http_request", url; priority=priority, metadata=Dict("type" => "http"))
end

"""
    propose_file_write(path::String; priority::Int=3) -> Bool

Propose a file write action to the Warden.
"""
function propose_file_write(path::String; priority::Int=3)::Bool
    return propose_action("file_write", path; priority=priority, metadata=Dict("type" => "file_operation"))
end

"""
    check_warden_available() -> Bool

Check if the Warden is available to receive proposals via the Actions socket.
Verifies the multiplexed itheris_actions.sock exists and is connectable.
"""
function check_warden_available()::Bool
    try
        conn = SocketConnector.connect_to_warden()
        if conn === nothing
            return false
        end
        close(conn)
        return true
    catch e
        return false
    end
end

"""
    check_multiplexed_sockets() -> Dict{Symbol, Bool}

Verify all three multiplexed sockets are available.
Returns a Dict with socket availability status for each domain.
"""
function check_multiplexed_sockets()::Dict{Symbol, Bool}
    status = Dict{Symbol, Bool}()
    
    # Check Actions socket
    actions_path = SocketConnector.SOCKET_PATH_ACTIONS
    status[:actions] = ispath(actions_path) && SocketConnector.connect_to_warden() !== nothing
    
    # Check Bridge socket
    bridge_path = SocketConnector.SOCKET_PATH_BRIDGE
    status[:bridge] = ispath(bridge_path)
    
    # Check Sensor socket
    sensor_path = SocketConnector.SOCKET_PATH_SENSOR
    status[:sensor] = ispath(sensor_path)
    
    return status
end

# ============================================================================
# Exports
# ============================================================================

export
    ACTION_SOCKET,
    ActionProposal,
    WardenResponse,
    propose_action,
    propose_action_with_response,
    propose_recon,
    propose_shell,
    propose_http,
    propose_file_write,
    check_warden_available,
    check_multiplexed_sockets

end  # module
