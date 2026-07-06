# MockDaemon.jl - Mock infrastructure for testing without Rust kernel
#
# This module provides mock implementations for the IPC layer to enable
# testing of Julia components without requiring a running Rust daemon.
#
# Usage:
#   include("tests/mocks/MockDaemon.jl")
#   using .MockDaemon
#   
#   mock = MockDaemon.init_mock_daemon()
#   result = mock.kernel_call("init_kernel", [])

module MockDaemon

using Dates
using Random
using SHA
using UUIDs

# Export mock types and functions
export MockDaemonState, init_mock_daemon, mock_kernel_call, is_mock_active,
       mock_init_rust_ipc, mock_is_brain_available, get_mock_state,
       mock_sign_message, mock_verify_message, mock_generate_keypair_ed25519,
       shutdown_mock_daemon, heartbeat, MockSocketServer, MockIPCChannel,
       start_mock_socket_server, stop_mock_socket_server,
       write, read, available, close,
       with_mock_daemon

# ============================================================================
# Live Daemon Controller Types
# ============================================================================

"""
    LiveDaemonController

Controller for managing live daemon lifecycle and chaos injection.
"""
mutable struct LiveDaemonController
    socket_path::String
    pid::Union{Int, Nothing}
    chaos_injections::Vector{Dict{String, Any}}
    running::Bool
end

LiveDaemonController() = LiveDaemonController(
    joinpath(homedir(), ".itheris", "run", "itheris.sock"),
    nothing,
    Vector{Dict{String, Any}}(),
    false
)

export LiveDaemonController, start_live_daemon, inject_daemon_chaos

"""
    start_live_daemon(socket_dir::String=".itheris/run"; no_tui::Bool=true)

Start the ITHERIS daemon process for integration testing.
Returns a LiveDaemonController on success, throws on failure.
"""
function start_live_daemon(socket_dir::String=joinpath(homedir(), ".itheris", "run"); no_tui::Bool=true)
    mkpath(socket_dir)
    
    cmd_str = no_tui ? "run_itheris.sh --no-tui" : "run_itheris.sh"
    
    try
        proc = run(pipeline(`sh -c "../$cmd_str"`), stdout="daemon_chaos.log", stderr="daemon_chaos.log")
        controller = LiveDaemonController()
        controller.socket_path = joinpath(socket_dir, "itheris.sock")
        
        deadline = time() + 10.0
        while !isfile(controller.socket_path) && time() < deadline
            sleep(0.1)
        end
        
        controller.running = true
        @info "[MockDaemon] Live daemon started, socket: $(controller.socket_path)"
        return controller
    catch e
        @error "[MockDaemon] Failed to start live daemon: $e"
        rethrow(e)
    end
end

"""
    inject_daemon_chaos(controller::LiveDaemonController, chaos_type::Symbol, intensity::Float64)

Inject chaos into the live daemon for resilience testing.
Note: Actual implementation depends on daemon chaos control interface.
"""
function inject_daemon_chaos(controller::LiveDaemonController, chaos_type::Symbol, intensity::Float64)
    injection = Dict{String, Any}(
        "type" => string(chaos_type),
        "intensity" => intensity,
        "timestamp" => now(),
        "applied" => false
    )
    push!(controller.chaos_injections, injection)
    
    if controller.running
        @info "[MockDaemon] Chaos injection requested: $chaos_type (intensity: $intensity)"
        injection["applied"] = true
    end
    return injection
end

# ============================================================================
# Mock Types
# ============================================================================

"""
    MockDaemonState

Mutable state container for the mock daemon that simulates Rust kernel behavior.
"""
mutable struct MockDaemonState
    kernel_initialized::Bool
    panic_in_progress::Bool
    message_count::Int
    last_result::Dict{Symbol, Any}
    signature_key::Vector{UInt8}
    response_delay::Float64  # Simulate network latency
end

"""
    MockDaemonState()

Create a new mock daemon state.
"""
MockDaemonState() = MockDaemonState(
    false,     # kernel_initialized
    false,     # panic_in_progress
    0,         # message_count
    Dict{String, Any}(),  # last_result
    Vector{UInt8}(undef, 32),  # signature_key
    0.001,     # response_delay (1ms)
)

# ============================================================================
# Global Mock State
# ============================================================================

const _global_mock_state = Ref{Union{MockDaemonState, Nothing}}(nothing)

"""
    init_mock_daemon()

Initialize the mock daemon for testing. Returns the mock state.
"""
function init_mock_daemon()
    state = MockDaemonState()
    rand!(state.signature_key)  # Initialize random key
    _global_mock_state[] = state
    @info "[MockDaemon] Mock daemon initialized"
    return state
end

"""
    is_mock_active()

Check if the mock daemon is currently active.
"""
function is_mock_active()
    _global_mock_state[] !== nothing
end

"""
    get_mock_state()

Get the current mock daemon state or initialize one if needed.
"""
function get_mock_state()
    if _global_mock_state[] === nothing
        init_mock_daemon()
    end
    return _global_mock_state[]
end

"""
    mock_kernel_call(function_name::String, args::Vector{Any})

Simulate a kernel call with mock behavior.
"""
function mock_kernel_call(function_name::String, args::Vector{Any})
    state = get_mock_state()
    
    # Simulate network delay
    sleep(state.response_delay)
    
    state.message_count += 1
    
    result = Dict{Symbol, Any}()  # Will be converted to String keys in test
    
    # Handle specific function mocks
    if function_name == "kernel_init"
        state.kernel_initialized = true
        result[:success] = true
        result[:return_value] = 0
    elseif function_name == "kernel_ready"
        result[:success] = true
        result[:return_value] = state.kernel_initialized ? 1 : 0
    elseif function_name == "panic_in_progress"
        result[:success] = true
        result[:return_value] = state.panic_in_progress
    elseif function_name == "get_message_count"
        result[:success] = true
        result[:return_value] = state.message_count
    elseif function_name == "get_secure_random"
        # Generate mock random bytes
        n = args[2]
        result[:success] = true
        result[:return_value] = rand(UInt8, n)
    elseif function_name == "sign_message"
        # Mock signature generation
        result[:success] = true
        result[:return_value] = rand(UInt8, 64)
    elseif function_name == "verify_message"
        # Always verify successfully in mock
        result[:success] = true
        result[:return_value] = 0
    else
        # Default behavior for unknown functions
        result[:success] = true
        result[:return_value] = nothing
    end
    
    state.last_result = result
    return result
end

"""
    mock_init_rust_ipc()

Mock version of init_rust_ipc that uses the mock daemon.
"""
function mock_init_rust_ipc()
    state = get_mock_state()
    mock_kernel_call("kernel_init", [])
    @info "[MockDaemon] Mock Rust IPC initialized"
    return true
end

"""
    mock_is_brain_available()

Mock version of is_brain_available.
"""
function mock_is_brain_available()
    state = get_mock_state()
    return state.kernel_initialized && !state.panic_in_progress
end

# ============================================================================
# FFI Mock Functions
# ============================================================================

"""
    mock_ccall(mock_symbol::String, mock_return::Any)

Create a mock ccall that returns the specified value.
Usage in tests:
    mock_ccall("sign_message", 0)
"""
macro mock_ccall(mock_symbol, mock_return)
    quote
        # In mock mode, just return the mock value
        $mock_return
    end
end

# ============================================================================
# Signature Mock Functions
# ============================================================================

"""
    mock_sign_message(key::Vector{UInt8}, msg::Vector{UInt8})::Vector{UInt8}

Mock Ed25519 signing function.
"""
function mock_sign_message(key::Vector{UInt8}, msg::Vector{UInt8})::Vector{UInt8}
    # Return a deterministic but fake signature based on the message hash
    hash_input = vcat(key, msg)
    fake_sig = sha256(hash_input)
    # Pad to 64 bytes
    vcat(fake_sig, zeros(UInt8, 32))
end

"""
    mock_verify_message(public_key::Vector{UInt8}, msg::Vector{UInt8}, sig::Vector{UInt8})::Bool

Mock Ed25519 verification function.
"""
function mock_verify_message(public_key::Vector{UInt8}, msg::Vector{UInt8}, sig::Vector{UInt8})::Bool
    # In mock mode, accept all signatures
    length(sig) == 64
end

"""
    mock_generate_keypair_ed25519()::Tuple{Vector{UInt8}, Vector{UInt8}}

Mock keypair generation.
"""
function mock_generate_keypair_ed25519()::Tuple{Vector{UInt8}, Vector{UInt8}}
    seed = rand(UInt8, 32)
    public = sha256(seed)
    # Private key includes the seed + public key (64 bytes total)
    private = vcat(seed, public)
    return (public, private)
end

# ============================================================================
# Heartbeat Function
# ============================================================================

"""
    heartbeat()::Dict{String, Any}

Return mock daemon status for health checks.
"""
function heartbeat()::Dict{String, Any}
    state = get_mock_state()
    return Dict{String, Any}(
        "status" => state.kernel_initialized ? "healthy" : "initializing",
        "message_count" => state.message_count,
        "response_delay" => state.response_delay,
        "uptime" => string(now()),
        "panic_in_progress" => state.panic_in_progress
    )
end

# ============================================================================
# Mock Socket Server - Simulates IPC communication
# ============================================================================

"""
    MockSocketServer

Mock socket server for simulating IPC communication.
"""
mutable struct MockSocketServer
    running::Bool
    port::Int
    connected_clients::Vector{Dict{String, Any}}
    message_handlers::Dict{Symbol, Function}
    server_thread::Union{Task, Nothing}
end

MockSocketServer() = MockSocketServer(
    false,      # running
    9999,       # port
    Dict{String, Any}[],  # connected_clients
    Dict{Symbol, Function}(),  # message_handlers
    nothing     # server_thread
)

const _socket_server = Ref{Union{MockSocketServer, Nothing}}(nothing)

"""
    start_mock_socket_server(port::Int = 9999)

Start the mock socket server.
"""
function start_mock_socket_server(port::Int = 9999)
    server = MockSocketServer()
    server.port = port
    server.running = true
    _socket_server[] = server
    @info "[MockDaemon] Mock socket server started on port $port"
    return server
end

"""
    stop_mock_socket_server()

Stop the mock socket server.
"""
function stop_mock_socket_server()
    if _socket_server[] !== nothing
        _socket_server[][].running = false
    end
    _socket_server[] = nothing
    @info "[MockDaemon] Mock socket server stopped"
end

"""
    is_socket_server_running()::Bool

Check if mock socket server is running.
"""
function is_socket_server_running()::Bool
    _socket_server[] !== nothing && _socket_server[][].running
end

# ============================================================================
# Mock IPC Channel for Integration Testing
# ============================================================================

"""
    MockIPCChannel

Mock IPC channel that simulates bidirectional communication.
"""
mutable struct MockIPCChannel
    id::String
    buffer::Vector{Dict{String, Any}}
    max_size::Int
    closed::Bool
    read_position::Int
    write_position::Int
end

MockIPCChannel(id::String = string(uuid4()); max_size::Int = 1000) = MockIPCChannel(
    id,
    Dict{String, Any}[],
    max_size,
    false,
    1,
    1
)

"""
    MockIPCChannel.write(channel::MockIPCChannel, message::Dict{String, Any})::Bool

Write a message to the channel.
"""
function write(channel::MockIPCChannel, message::Dict{String, Any})::Bool
    if channel.closed || length(channel.buffer) >= channel.max_size
        return false
    end
    push!(channel.buffer, merge(Dict{String, Any}(message), Dict{String, Any}("timestamp" => string(now()))))
    return true
end

"""
    MockIPCChannel.read(channel::MockIPCChannel)::Union{Dict{String, Any}, Nothing}

Read a message from the channel.
"""
function read(channel::MockIPCChannel)::Union{Dict{String, Any}, Nothing}
    if channel.closed || isempty(channel.buffer)
        return nothing
    end
    msg = popfirst!(channel.buffer)
    return msg
end

"""
    MockIPCChannel.peek(channel::MockIPCChannel)::Union{Dict{String, Any}, Nothing}

Peek at next message without removing it.
"""
function peek(channel::MockIPCChannel)::Union{Dict{String, Any}, Nothing}
    if isempty(channel.buffer)
        return nothing
    end
    return copy(channel.buffer[1])
end

"""
    MockIPCChannel.close(channel::MockIPCChannel)

Close the channel.
"""
function close(channel::MockIPCChannel)
    channel.closed = true
    empty!(channel.buffer)
end

"""
    MockIPCChannel.available(channel::MockIPCChannel)::Int

Return number of messages available to read.
"""
function available(channel::MockIPCChannel)::Int
    return length(channel.buffer)
end

# ============================================================================
# Context Manager for Mock Tests
# ============================================================================

"""
    with_mock_daemon(fn::Function)

Execute a function with mock daemon initialized.
Usage:
    with_mock_daemon() do
        mock_kernel_call("kernel_init", [])
    end
"""
function with_mock_daemon(fn::Function)
    init_mock_daemon()
    try
        fn()
    finally
        shutdown_mock_daemon()
    end
end

# Export with_mock_daemon
export with_mock_daemon

# ============================================================================
# Cleanup
# ============================================================================

"""
    shutdown_mock_daemon()

Shutdown the mock daemon and clear state.
"""
function shutdown_mock_daemon()
    if _global_mock_state[] !== nothing
        state = _global_mock_state[]
        state.kernel_initialized = false
        state.panic_in_progress = false
        state.message_count = 0
        empty!(state.last_result)
    end
    _global_mock_state[] = nothing
    stop_mock_socket_server()
    @info "[MockDaemon] Mock daemon shutdown"
end

end # module MockDaemon