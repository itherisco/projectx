module ActionEmitter

using JSON
using Sockets

const ACTION_SOCKET = "/tmp/itheris_actions.sock"

"""
    emit(action_type::String, message::String; speak::Bool=false)

Sends an action payload to the Rust kernel via a Unix socket.
"""
function emit(action_type::String, message::String; speak::Bool=false)
    payload = Dict(
        "action_type" => action_type,
        "message" => message,
        "speak" => speak
    )

    try
        conn = connect(ACTION_SOCKET)
        println(conn, JSON.json(payload))
        close(conn)
    catch e
        @warn "[BRAIN] Failed to emit action to Kernel: $e"
    end
end

end # module
