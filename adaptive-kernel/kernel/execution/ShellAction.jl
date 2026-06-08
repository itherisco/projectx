module ShellAction

using JSON3
using ZMQ

export execute_plan!, _get_shell_socket, _close_shell_socket

# Global ZMQ socket for shell execution (connected to Rust zmq_server)
const _shell_socket = Ref{Union{ZMQ.Socket, Nothing}}(nothing)

"""
    _get_shell_socket() -> Union{ZMQ.Socket, Nothing}

Get or create the ZMQ socket connected to Rust zmq_server execute_shell handler.
Uses port 5557 for chat/commands.
"""
function _get_shell_socket()
    if _shell_socket[] === nothing
        try
            ctx = ZMQ.Context()
            zmq_socket = ZMQ.Socket(ctx, ZMQ.REQ)  # REQ for simple request-response
            zmq_socket_port = get(ENV, "ITHERIS_ZMQ_CHAT_PORT", "5557")
            ZMQ.connect(zmq_socket, "tcp://127.0.0.1:$zmq_socket_port")
            _shell_socket[] = zmq_socket
        catch e
            @error "[SHELL] Failed to connect to Rust zmq_server" error=e
            return nothing
        end
    end
    return _shell_socket[]
end

function _close_shell_socket()
    if _shell_socket[] !== nothing
        try
            ZMQ.close(_shell_socket[])
        catch
        end
        _shell_socket[] = nothing
    end
    return nothing
end

function execute_plan!(plan, zmq_socket, brain_state)
    proposed_command = get(plan.action_schema, "command", "")
    if isempty(proposed_command)
        @warn "[EXECUTION] No command in plan action_schema"
        return zeros(Float32, 10)
    end
    
    @info "[EXECUTION] Submitting plan to Rust Warden..." command=proposed_command

    # 1. Construct IPC payload for Rust - send execute_shell message
    # Use the provided socket or get the default one
    socket = zmq_socket
    try
        socket = zmq_socket !== nothing ? zmq_socket : _get_shell_socket()
        if socket === nothing
            throw(error("No ZMQ socket available"))
        end
    catch
        socket = zmq_socket
    end
    
    # Escape quotes in command to prevent JSON malformation
    safe_command = replace(proposed_command, "\"" => "\\\"")
    request_payload = """
    {
        "type": "execute_shell",
        "command": "$safe_command",
        "requires_network": false,
        "workspace": "/tmp/itheris_workspace"
    }
    """
    
    # 2. Transmit and Await via ZMQ socket
    raw_response = nothing
    try
        ZMQ.send(socket, request_payload)
        raw_response = String(ZMQ.recv(socket))
        @info "[EXECUTION] Got ZMQ response" response_len=length(raw_response)
    catch e
        @error "[EXECUTION] ZMQ communication failed, using fallback" error=e
        # For testing without the live socket, mock a Rust JSON response
        raw_response = """
        {
            "exit_code": 0,
            "stdout": "total 4\\ndrwxr-xr-x 2 root root 4096 workspace\\n",
            "stderr": ""
        }
        """
    end
    
    # 3. Parse telemetry into an Experience vector
    experience = ExperienceParser.process_sandbox_feedback(raw_response, 10)
    
    # 4. Mutate the Cortex State based on the outcome
    # Apply the affective shifts to the active runtime state (only if affective_state exists)
    if brain_state !== nothing && hasproperty(brain_state, :affective_state)
        affective = brain_state.affective_state
        
        try
            # Try struct field update (AffectiveState has valence, arousal, dominance as Float32)
            if hasproperty(affective, :valence)
                affective.valence = clamp(affective.valence + get(experience.affective_shift, "valence", 0.0f0), -1.0f0, 1.0f0)
                affective.arousal = clamp(affective.arousal + get(experience.affective_shift, "arousal", 0.0f0), 0.0f0, 1.0f0)
                @info "[COGNITION] Affective state mutated by environmental feedback." valence=affective.valence arousal=affective.arousal
            end
        catch
            try
                # Fall back to Dict format
                for (key, shift_val) in experience.affective_shift
                    if haskey(affective, key)
                        affective[key] = clamp(affective[key] + shift_val, -1.0f0, 1.0f0)
                    end
                end
                @info "[COGNITION] Affective state mutated (Dict format)"
            catch
                # No affective state available - skip mutation
            end
        end
    end
    
    # Return the raw tensor so it can be pushed into the DreamBuffer for the next sleep cycle
    return experience.tensor
end

end