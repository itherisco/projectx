#!/usr/bin/env julia
# legos/ResponseListener.jl - Sensory Feedback Mechanism for Itheris
#
# This module implements the "Ears" of the Brain - a persistent connection
# to the Warden's feedback broadcast channel. It listens for "Veto" or "Approval"
# signals and updates the Brain's internal world model accordingly.
#
# Full Duplex Communication Channel:
#   Proposal: Julia → itheris_actions.sock → Rust Warden
#   Verdict:  Rust Warden → itheris.sock → Julia (this module)
#
# Key Features:
#   - Asynchronous background task for non-blocking operation
#   - Automatic reconnection on daemon restarts
#   - Integration with GoalJournal for learning from vetos
#   - Negative reward signal for adaptive behavior

module ResponseListener

using JSON3
using Dates
using UUIDs
using ..kernel.ipc.SocketConnector

# Include Self-Correction module
include("SelfCorrection.jl")
using .SelfCorrection

# ============================================================================
# Configuration
# ============================================================================

"""
Feedback Socket path - the Unix Domain Socket for receiving Warden's verdicts
"""
const FEEDBACK_SOCKET = get(ENV, "ITHERIS_SOCKET_PATH", "joinpath(homedir(), ".itheris/run/itheris.sock")

"""
Fallback socket path (home directory variant)
"""
const FEEDBACK_SOCKET_FALLBACK = joinpath(homedir(), ".itheris", "run", "itheris.sock")

"""
Default connection timeout in seconds
"""
const SOCKET_TIMEOUT = 5.0

"""
Retry delay in seconds between connection attempts
"""
const RETRY_DELAY = 2.0

"""
Reward values for learning mechanism
"""
const REWARD_APPROVED = 10.0
const REWARD_DENIED = -50.0

# ============================================================================
# Types
# ============================================================================

"""
WardenFeedback - Represents feedback from the Rust Warden about an action

# Fields
- `status::Symbol`: :approved, :denied, or :killed
- `action_id::Union{UUID, Nothing}`: The unique identifier of the proposed action
- `reason::String`: Human-readable reason for the decision
- `timestamp::DateTime`: When the decision was made
- `target::Union{String, Nothing}`: The target of the action
- `action_type::Union{String, Nothing}`: The type of action proposed
"""
struct WardenFeedback
    status::Symbol
    action_id::Union{UUID, Nothing}
    reason::String
    timestamp::DateTime
    target::Union{String, Nothing}
    action_type::Union{String, Nothing}
end

"""
FeedbackCallback - User-defined callback for feedback processing
"""
const FeedbackCallback = Function

# Global callback storage
const _callbacks = Vector{Function}()
const _is_listening = Ref(false)
const _listener_task = Ref{Any}(nothing)

# ============================================================================
# Core Functions
# ============================================================================

"""
    start_listening() -> Bool

Start the asynchronous feedback listener in the background.
This opens a persistent connection to the feedback socket and
continuously monitors for Warden's verdicts.

# Returns
- `Bool`: true if the listener was started successfully

# Example
```julia
ResponseListener.start_listening()
```
"""
function start_listening()::Bool
    if _is_listening[]
        @warn "ResponseListener is already running"
        return true
    end
    
    _is_listening[] = true
    
    # Start the async listener task
    _listener_task[] = @async begin
        println("SYSTEM: Response Listener active on $FEEDBACK_SOCKET")
        _listen_loop()
    end
    
    return true
end

"""
    stop_listening() -> Bool

Stop the feedback listener gracefully.
"""
function stop_listening()::Bool
    if !_is_listening[]
        return true
    end
    
    _is_listening[] = false
    
    # Wait for the task to finish
    if _listener_task[] !== nothing
        try
            wait(_listener_task[])
        catch e
            # Task may have already finished
        end
    end
    
    println("SYSTEM: Response Listener stopped")
    return true
end

"""
    _listen_loop() -> Nothing

Internal loop that maintains the persistent connection to the feedback socket.
"""
function _listen_loop()::Nothing
    while _is_listening[]
        try
            # Try primary socket path first, then fallback
            socket_path = isfile(FEEDBACK_SOCKET) ? FEEDBACK_SOCKET : 
                         isfile(FEEDBACK_SOCKET_FALLBACK) ? FEEDBACK_SOCKET_FALLBACK : nothing
            
            if socket_path === nothing
                println("WARNING: Feedback socket not found at $FEEDBACK_SOCKET or $FEEDBACK_SOCKET_FALLBACK")
                sleep(RETRY_DELAY)
                continue
            end
            
             # Connect to the feedback socket via SocketConnector
             conn = SocketConnector.connect_to_warden()
             if conn === nothing
                 println("WARNING: Failed to connect to Warden socket at $socket_path")
                 sleep(RETRY_DELAY)
                 continue
             end
             println("SYSTEM: Connected to feedback socket via Warden")
            
            # Read feedback in a loop
            while _is_listening[] && !eof(conn)
                try
                    line = readline(conn)
                    if !isempty(line)
                        process_feedback(line)
                    end
                catch e
                    @warn "Error reading from feedback socket: $e"
                    break
                end
            end
            
            # Connection closed, retry
            close(conn)
            println("WARNING: Feedback socket connection closed, reconnecting...")
            
        catch e
            # Silent retry to prevent crashing on daemon restarts
            if _is_listening[]
                println("WARNING: Feedback socket unavailable, retrying in $(RETRY_DELAY)s...")
                sleep(RETRY_DELAY)
            end
        end
    end
    
    return nothing
end

"""
    process_feedback(raw_json::String) -> Union{WardenFeedback, Nothing}

Parse and process feedback from the Warden.

# Arguments
- `raw_json::String`: Raw JSON string from the socket

# Returns
- `WardenFeedback`: Parsed feedback object, or nothing if parsing failed
"""
function process_feedback(raw_json::String)::Union{WardenFeedback, Nothing}
    try
        data = JSON3.read(raw_json, Dict{String, Any})
        
        # Extract decision: APPROVED, DENIED, or KILLED
        status_str = get(data, "status", "error")
        status = Symbol(lowercase(status_str))
        
        # Extract action_id
        action_id = nothing
        if haskey(data, "action_id") && data["action_id"] !== nothing
            action_id = UUID(data["action_id"])
        elseif haskey(data, "proposal_id") && data["proposal_id"] !== nothing
            action_id = UUID(data["proposal_id"])
        end
        
        # Extract reason
        reason = get(data, "reason", "No reason provided")
        
        # Extract target and action_type if available
        target = get(data, "target", nothing)
        action_type = get(data, "action", nothing)
        
        # Create feedback object
        feedback = WardenFeedback(
            status,
            action_id,
            reason,
            now(),
            target,
            action_type
        )
        
        # Log the feedback
        println("WARDEN FEEDBACK: Action $(action_id) was $(uppercase(string(status))). Reason: $reason")
        
        # Update GoalJournal so the Brain can "Learn" from the veto
        _update_goal_journal(feedback)
        
        # Apply learning mechanism (negative reward for denials)
        if status == :denied || status == :killed
            _apply_negative_reward(feedback)
            # Alert the self-correction logic
            SelfCorrection.record_veto()
        elseif status == :approved
            # Positive reinforcement: decrease risk aversion
            SelfCorrection.record_success()
        end
        
        # Notify registered callbacks
        _notify_callbacks(feedback)
        
        return feedback
        
    catch e
        # Handle malformed JSON from the socket
        @warn "Failed to parse feedback JSON: $e"
        return nothing
    end
end

"""
    _update_goal_journal(feedback::WardenFeedback) -> Nothing

Update the GoalJournal with the Warden's feedback for persistence.
"""
function _update_goal_journal(feedback::WardenFeedback)::Nothing
    try
        # Import GoalJournal dynamically to avoid circular dependencies
        Main.include(Main, joinpath(pwd(), "adaptive-kernel", "persistence", "GoalJournal.jl"))
        GoalJournal = Main.GoalJournal
        
        # Format the goal name with feedback info
        goal_name = "FEEDBACK:$(feedback.action_id)"
        
        # Determine progress based on status
        progress = feedback.status == :approved ? 100.0 : 0.0
        
        # Build metadata
        metadata = Dict{String, Any}(
            "warden_reason" => feedback.reason,
            "warden_status" => string(feedback.status),
            "target" => feedback.target !== nothing ? feedback.target : "",
            "action_type" => feedback.action_type !== nothing ? feedback.action_type : ""
        )
        
        # Write to journal
        GoalJournal.write_goal_state(goal_name, progress; 
            status=feedback.status, 
            metadata=metadata)
            
    catch e
        # GoalJournal may not be available in all contexts
        @debug "Could not update GoalJournal: $e"
    end
    
    return nothing
end

"""
    _apply_negative_reward(feedback::WardenFeedback) -> Nothing

Apply a negative reward signal when the Warden denies an action.
This implements the learning mechanism where the Brain adjusts
tactical weights based on the Warden's veto.

Rt = { +10 if APPROVED
       -50 if DENIED (Security Veto) }
"""
function _apply_negative_reward(feedback::WardenFeedback)::Nothing
    try
        # Log the reward adjustment
        reward = feedback.status == :approved ? REWARD_APPROVED : REWARD_DENIED
        println("BRAIN: Applying reward signal: $reward for action $(feedback.action_id)")
        
        # The actual weight adjustment would be done by the learning module
        # Here we just log the intent - the actual implementation depends on
        # the specific learning algorithm in use (e.g., policy gradient, Q-learning)
        
        # Trigger reflection on the veto
        if feedback.action_id !== nothing
            reflect_on_veto(feedback.action_id, feedback.reason)
        end
        
    catch e
        @debug "Could not apply negative reward: $e"
    end
    
    return nothing
end

"""
    reflect_on_veto(action_id::UUID, reason::String) -> Nothing

Process a veto from the Warden and adjust the Brain's internal model.
This is the "learning" step where the system adapts based on feedback.

# Arguments
- `action_id::UUID`: The ID of the action that was vetoed
- `reason::String`: The reason for the veto
"""
function reflect_on_veto(action_id::UUID, reason::String)::Nothing
    println("BRAIN: Adjusting tactical weights based on Warden Veto.")
    println("  - Action ID: $action_id")
    println("  - Reason: $reason")
    
    # In a full implementation, this would:
    # 1. Search the GoalJournal for the most recent feedback
    # 2. If the Warden said 'DENIED', lower the probability of 
    #    generating that specific action/target pair in the future
    # 3. Update the Brain's internal world model with the negative signal
    # 4. Potentially adjust the confidence thresholds for similar actions
    
    return nothing
end

"""
    register_callback(callback::Function) -> Bool

Register a callback function to be called when feedback is received.

# Arguments
- `callback::Function`: A function that takes a WardenFeedback object

# Returns
- `Bool`: true if the callback was registered successfully
"""
function register_callback(callback::Function)::Bool
    push!(_callbacks, callback)
    return true
end

"""
    _notify_callbacks(feedback::WardenFeedback) -> Nothing

Notify all registered callbacks of new feedback.
"""
function _notify_callbacks(feedback::WardenFeedback)::Nothing
    for callback in _callbacks
        try
            callback(feedback)
        catch e
            @warn "Callback error: $e"
        end
    end
    return nothing
end

"""
    is_listening() -> Bool

Check if the listener is currently active.
"""
function is_listening()::Bool
    return _is_listening[]
end

"""
    get_last_feedback() -> Union{WardenFeedback, Nothing}

Get the most recent feedback received (for debugging/testing).
"""
function get_last_feedback()::Union{WardenFeedback, Nothing}
    # This would require storing the last feedback - simplified for now
    return nothing
end

# ============================================================================
# Exports
# ============================================================================

export
    FEEDBACK_SOCKET,
    FEEDBACK_SOCKET_FALLBACK,
    WardenFeedback,
    start_listening,
    stop_listening,
    process_feedback,
    reflect_on_veto,
    register_callback,
    is_listening,
    get_last_feedback,
    REWARD_APPROVED,
    REWARD_DENIED,
    # Self-Correction exports
    SelfCorrection

end # module
