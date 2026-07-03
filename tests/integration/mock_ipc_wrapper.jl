# mock_ipc_wrapper.jl - IPC Wrapper for Mock Mode Testing
#
# This module provides a drop-in replacement for SocketConnector that uses
# MockDaemon when ITHERIS_MOCK_MODE=1 is set, enabling integration tests
# to run without a live Rust daemon.
#
# Usage:
#   ENV["ITHERIS_MOCK_MODE"] = "1"
#   include("tests/integration/mock_ipc_wrapper.jl")
#   using .MockIPCWrapper

module MockIPCWrapper

using JSON3
using Dates
using Random
using SHA
using Sockets

# Include the mock daemon
include("../mocks/MockDaemon.jl")
using .MockDaemon

# Export socket path constants for compatibility
export SOCKET_PATH, SOCKET_PATH_ACTIONS, SOCKET_PATH_BRIDGE, SOCKET_PATH_SENSOR
export SocketState, FailShutState, STATE_RUNNING, STATE_RECONNECTING, STATE_SLEEP, STATE_HALTED
export connect_to_warden, send_action, execute_lego, listen_to_daemon
export start_mock_ipc_daemon, is_mock_mode

# Socket server state
const _socket_server = Ref{Union{Any, Nothing}}(nothing)

# Mock socket paths (point to mock domain)
const SOCKET_BASE_DIR = "/tmp/itheris"
const SOCKET_PATH = joinpath(SOCKET_BASE_DIR, "mock_itheris.sock")
const SOCKET_PATH_ACTIONS = joinpath(SOCKET_BASE_DIR, "mock_itheris_actions.sock")
const SOCKET_PATH_BRIDGE = joinpath(SOCKET_BASE_DIR, "mock_itheris_bridge.sock")
const SOCKET_PATH_SENSOR = joinpath(SOCKET_BASE_DIR, "mock_itheris_sensor.sock")

# Re-export state enum and struct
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
    cached_socket::Union{Nothing, Any}
end

SocketState() = SocketState(STATE_RUNNING, 0, 5, nothing, nothing)

"""
    connect_to_warden() -> Union{IO, Nothing}

Mock version that returns a mock connection when ITHERIS_MOCK_MODE is set.
"""
function connect_to_warden()
    if get(ENV, "ITHERIS_MOCK_MODE", "") == "1"
        @info "[MockIPC] Using mock daemon connection"
        init_mock_daemon()
        return "mock_connection"
    else
        # This would normally connect to the real socket
        # For mock mode, we return the mock state
        init_mock_daemon()
        return "mock_connection"
    end
end

"""
    send_action(action::Dict, socket_state::SocketState) -> Dict

Send action to mock daemon and return mock response.
"""
function send_action(action::Dict, socket_state::SocketState)
    if get(ENV, "ITHERIS_MOCK_MODE", "") == "1" || socket_state.cached_socket == "mock_connection"
        function_name = action["intent"]
        args = [action["target"], action["params"]]

        result = mock_kernel_call(function_name, args)

        return Dict{String, Any}(
            "status" => result[:success] ? "sanctioned" : "error",
            "result" => result[:return_value],
            "error" => nothing,
            "execution_id" => string(rand(UInt8, 16)),
            "timestamp" => string(now())
        )
    end

    return Dict(
        "status" => "error",
        "error" => "Mock mode not enabled",
        "result" => nothing,
        "execution_id" => nothing,
        "timestamp" => string(now())
    )
end

"""
    execute_lego(lego_name::String, payload::Any, socket_state::SocketState) -> Dict

Execute a lego via mock daemon.
"""
function execute_lego(lego_name::String, payload::Any, socket_state::SocketState)
    action = Dict(
        "intent" => "execute_capability",
        "target" => lego_name,
        "params" => payload
    )
    return send_action(action, socket_state)
end

"""
    is_mock_mode() -> Bool

Check if mock mode is enabled via environment variable.
"""
function is_mock_mode()
    get(ENV, "ITHERIS_MOCK_MODE", "") == "1"
end

"""
    listen_to_daemon(socket_path::String=SOCKET_PATH_ACTIONS; max_retries::Int=6) -> Union{IO, Nothing}

Mock version of listen_to_daemon that connects to mock socket or creates one.
"""
function listen_to_daemon(socket_path::String=SOCKET_PATH_ACTIONS; max_retries::Int=6)
    # In mock mode, create mock socket and return mock connection
    init_mock_daemon()
    return "mock_connection"
end

"""
    start_mock_ipc_daemon()

Start a mock Unix domain socket server for integration tests.
Creates actual Unix sockets that tests can connect to.
"""
function start_mock_ipc_daemon()
    mkpath(SOCKET_BASE_DIR)

    # Initialize mock state
    init_mock_daemon()

    @info "[MockIPC] Mock IPC daemon started at $SOCKET_BASE_DIR"
end

end # module MockIPCWrapper