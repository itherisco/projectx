# MockIPC.jl - Mock IPC layer implementations for testing
#
# This module provides mock implementations of IPC functions that can be
# used to test components without requiring the Rust daemon.

module MockIPC

using SHA
using Random
using Dates

# ============================================================================
# Mock Types
# ============================================================================

"""
    MockIPCConnection

Mock connection state for IPC testing.
"""
mutable struct MockIPCConnection
    connected::Bool
    shm_path::String
    shm_fd::Int
    mapped_addr::Ptr{Cvoid}
    message_queue::Vector{Dict{String, Any}}
    signature_key::Vector{UInt8}
    last_sequence::UInt64
end

MockIPCConnection() = MockIPCConnection(
    false,
    "/dev/shm/mock_ipc_test",
    -1,
    C_NULL,
    Dict{String, Any}[],
    Vector{UInt8}(undef, 32),
    0,
)

# Global mock state
const _mock_conn = Ref{Union{MockIPCConnection, Nothing}}(nothing)

# ============================================================================
# Connection Functions
# ============================================================================

"""
    mock_connect_ipc()

Initialize mock IPC connection.
"""
function mock_connect_ipc()
    conn = MockIPCConnection()
    rand!(conn.signature_key)
    _mock_conn[] = conn
    conn.connected = true
    @info "[MockIPC] Mock IPC connection established"
    return conn
end

"""
    mock_disconnect_ipc()

Close mock IPC connection.
"""
function mock_disconnect_ipc()
    if _mock_conn[] !== nothing
        _mock_conn[][].connected = false
    end
    _mock_conn[] = nothing
    @info "[MockIPC] Mock IPC connection closed"
end

"""
    mock_is_ipc_connected()::Bool

Check if mock IPC is connected.
"""
function mock_is_ipc_connected()::Bool
    _mock_conn[] !== nothing && _mock_conn[][].connected
end

# ============================================================================
# Message Functions
# ============================================================================

"""
    mock_send_message(msg_type::Int, payload::Vector{UInt8})::Bool

Send a mock IPC message.
"""
function mock_send_message(msg_type::Int, payload::Vector{UInt8})::Bool
    conn = _mock_conn[]
    if conn === nothing || !conn.connected
        return false
    end
    
    push!(conn.message_queue, Dict(
        :type => msg_type,
        :payload => payload,
        :timestamp => now(),
        :sequence => conn.last_sequence += 1,
    ))
    return true
end

"""
    mock_receive_message()::Union{Dict{String, Any}, Nothing}

Receive a mock IPC message.
"""
function mock_receive_message()::Union{Dict{String, Any}, Nothing}
    conn = _mock_conn[]
    if conn === nothing || !conn.connected || isempty(conn.message_queue)
        return nothing
    end
    return popfirst!(conn.message_queue)
end

"""
    mock_get_message_count()::Int

Get count of queued messages.
"""
function mock_get_message_count()::Int
    conn = _mock_conn[]
    return conn === nothing ? 0 : length(conn.message_queue)
end

# ============================================================================
# Signature Functions (Mock)
# ============================================================================

"""
    mock_sign_data(data::Vector{UInt8})::Vector{UInt8}

Mock signing function.
"""
function mock_sign_data(data::Vector{UInt8})::Vector{UInt8}
    conn = _mock_conn[]
    if conn === nothing
        return Vector{UInt8}(undef, 0)
    end
    # Simple mock: hash-based signature
    signature = sha256(vcat(conn.signature_key, data, reinterpret(UInt8, [conn.last_sequence])))
    return vcat(signature, zeros(UInt8, 32))  # Pad to 64 bytes
end

"""
    mock_verify_signature(data::Vector{UInt8}, signature::Vector{UInt8})::Bool

Mock verification function.
"""
function mock_verify_signature(data::Vector{UInt8}, signature::Vector{UInt8})::Bool
    # In mock mode, accept the signature
    return length(signature) == 64
end

# ============================================================================
# Shared Memory Functions (Mock)
# ============================================================================

"""
    mock_get_shm_info()::Dict{Symbol, Any}

Get mock shared memory info.
"""
function mock_get_shm_info()::Dict{Symbol, Any}
    return Dict(
        :path => "/dev/shm/mock_ipc",
        :size => 0x0400_0000,  # 64MB
        :entries => 1024,
        :available => mock_is_ipc_connected(),
    )
end

"""
    mock_read_shm(offset::Int, size::Int)::Vector{UInt8}

Mock shared memory read.
"""
function mock_read_shm(offset::Int, size::Int)::Vector{UInt8}
    return rand(UInt8, size)  # Random data for testing
end

"""
    mock_write_shm(offset::Int, data::Vector{UInt8})::Bool

Mock shared memory write.
"""
function mock_write_shm(offset::Int, data::Vector{UInt8})::Bool
    return mock_is_ipc_connected()
end

# ============================================================================
# Kernel Status Functions (Mock)
# ============================================================================

"""
    mock_kernel_init()::Bool

Mock kernel initialization.
"""
function mock_kernel_init()::Bool
    conn = _mock_conn[]
    if conn === nothing
        mock_connect_ipc()
        conn = _mock_conn[]
    end
    conn.connected = true
    return true
end

"""
    mock_kernel_ready()::Bool

Check if mock kernel is ready.
"""
function mock_kernel_ready()::Bool
    return mock_is_ipc_connected()
end

"""
    mock_kernel_status()::String

Get mock kernel status string.
"""
function mock_kernel_status()::String
    return mock_is_ipc_connected() ? "running" : "uninitialized"
end

# ============================================================================
# Cleanup
# ============================================================================

"""
    mock_cleanup()

Reset all mock state.
"""
function mock_cleanup()
    mock_disconnect_ipc()
end

# Export mock IPC functions
export MockIPCConnection, mock_connect_ipc, mock_disconnect_ipc, mock_is_ipc_connected,
       mock_send_message, mock_receive_message, mock_get_message_count,
       mock_sign_data, mock_verify_signature, mock_get_shm_info,
       mock_read_shm, mock_write_shm, mock_kernel_init, mock_kernel_ready,
       mock_kernel_status, mock_cleanup

end # module MockIPC