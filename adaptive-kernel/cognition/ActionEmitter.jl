module ActionEmitter

using JSON
# SOVEREIGNTY: Sockets.jl removed - all socket communication must go through Rust via FFI

const ACTION_SOCKET = "/run/itheris/itheris_actions.sock"

"""
    emit(action_type::String, message::String; speak::Bool=false, flow_token::Union{Dict, Nothing}=nothing)

Sends an action payload to the Rust kernel via a Unix socket.

SECURITY: Mandatory FlowIntegrity token enforcement.
"""
function emit(action_type::String, message::String; speak::Bool=false, flow_token::Union{Dict, Nothing}=nothing)
    # FAIL-CLOSED: Refuse to emit without a flow token in production
    if flow_token === nothing
        @error "🛑 [SECURITY] Attempted to emit action without FlowToken - BLOCKED" action=action_type
        return
    end

    payload = Dict(
        "action_type" => action_type,
        "message" => message,
        "speak" => speak,
        "flow_token" => flow_token
    )

    try
        conn = connect(ACTION_SOCKET)
        println(conn, JSON.json(payload))
        close(conn)
        @info "✅ Action emitted with FlowToken" action=action_type
    catch e
        @warn "[BRAIN] Failed to emit action to Kernel: $e"
    end
end

end # module
