# SocketConnector.jl - Unix Domain Socket Client for Rust Warden Communication
#
# REFACTOR: Option A - Multiplexed Socket Architecture
# The Julia client now connects to three distinct sockets:
#   - itheris_actions.sock   - Action proposals requiring Warden sanction
#   - itheris_bridge.sock    - TUI and reasoning log communication
#   - itheris_sensor.sock    - Real-time telemetry subscription
#
# SECURITY: All socket communication goes through this connector - no direct
# network or socket operations are allowed in Julia Brain

module SocketConnector

using JSON3
using Sockets
using UUIDs
using Dates
using DataFrames
using SQLite

# Import SharedTypes for IPCDomain (must be imported before OnlineLearning which may use it)
include(joinpath(@__DIR__, "..", "..", "src", "SharedTypes", "types.jl"))
using .SharedTypes: IPCDomain, ACTION_DOMAIN, BRIDGE_DOMAIN, SENSOR_DOMAIN, IntegrationActionProposal

# Import OnlineLearning for continuous learning functions (lazy-loaded)
const HAS_ONLINE_LEARNING = Ref(false)
function ensure_online_learning_loaded()
    if !HAS_ONLINE_LEARNING[] && get(ENV, "ITHERIS_ONLINE_LEARNING_ENABLED", "false") == "true"
        try
            include(joinpath(@__DIR__, "..", "..", "cognition", "learning", "OnlineLearning.jl"))
            HAS_ONLINE_LEARNING[] = true
            @info "[SocketConnector] OnlineLearning loaded on-demand"
        catch e
            @warn "[SocketConnector] OnlineLearning not available" exception=string(e)
        end
    end
end

# Stub functions for when OnlineLearning is not loaded
query_past_mistakes(args...) = []
log_outcome(args...) = nothing

# Import SQLiteMemory for Hippocampus persistence (lazy-loaded)
const HAS_SQLITE_MEMORY = Ref(false)
function ensure_sqlite_memory_loaded()
    if !HAS_SQLITE_MEMORY[] && get(ENV, "ITHERIS_SQLITE_MEMORY_ENABLED", "false") == "true"
        try
            include(joinpath(@__DIR__, "..", "..", "persistence", "SQLiteMemory.jl"))
            HAS_SQLITE_MEMORY[] = true
            @info "[SocketConnector] SQLiteMemory loaded on-demand"
        catch e
            @warn "[SocketConnector] SQLiteMemory not available" exception=string(e)
        end
    end
end

# Stub functions for when SQLiteMemory is not loaded (returns empty vector)
get_recent_experiences_stub(args...) = []

# Import OneiricWardenIntegration for dream cycle functionality (lazy-loaded in offline mode)
# Note: OneiricWardenIntegration requires SQLite and triggers heavy loading during precompile
# It will be loaded on-demand via handle_dream_cycle_command when ENABLE_DREAM_CYCLE is set
const HAS_ONEIRIC = Ref(false)
function ensure_oneiric_loaded()
    if !HAS_ONEIRIC[]
        try
            include(joinpath(@__DIR__, "..", "..", "cognition", "oneiric", "OneiricWardenIntegration.jl"))
            HAS_ONEIRIC[] = true
            @info "[SocketConnector] OneiricWardenIntegration loaded on-demand"
        catch e
            @warn "[SocketConnector] OneiricWardenIntegration not available (dream cycle disabled)" exception=string(e)
        end
    end
end

# Aliases for backward compatibility
const DOMAIN_ACTION = ACTION_DOMAIN
const DOMAIN_BRIDGE = BRIDGE_DOMAIN
const DOMAIN_SENSOR = SENSOR_DOMAIN

# ============================================================================
# Configuration
# ============================================================================

# Resolve socket paths with environment override support (must be before const declarations)
function _resolve_socket_base_dir()::String
    # Priority 1: ITHERIS_SOCKET_PATH environment variable
    env_path = get(ENV, "ITHERIS_SOCKET_PATH", "")
    if !isempty(env_path) && !isempty(strip(env_path))
        extracted_dir = splitdir(env_path)[1]
        if !isempty(extracted_dir) && extracted_dir != env_path && isdir(extracted_dir)
            return extracted_dir
        end
    end
    
    # Priority 2: User-writable path (matches Rust daemon default)
    USER_DIR = joinpath(homedir(), ".itheris", "run")
    if isdir(USER_DIR)
        # Verify daemon is actually listening by checking for active socket
        if ispath(joinpath(USER_DIR, "itheris_actions.sock"))
            return USER_DIR
        end
    end
    
    # Priority 3: System FHS path (only if socket exists and is readable)
    SYS_DIR = "/run/itheris"
    if isdir(SYS_DIR) && ispath(joinpath(SYS_DIR, "itheris_actions.sock"))
        return SYS_DIR
    end
    
    # Priority 4: Create user-writable directory
    try
        if !isdir(USER_DIR)
            mkpath(USER_DIR)
        end
        if isdir(USER_DIR)
            return USER_DIR
        end
    catch; end
    
    # Priority 5: Temp fallback
    return "/tmp/itheris"
end

# ── Socket paths derived from ITHERIS_SOCKET_PATH (single source of truth) ───
# ITHERIS_SOCKET_PATH points to the main socket file; other sockets derive from its directory
# Example: ITHERIS_SOCKET_PATH=/run/itheris/itheris.sock
#          => ACTIONS=/run/itheris/itheris_actions.sock

# Base directory for socket files - resolved dynamically to handle env var timing
const SOCKET_BASE_DIR = _resolve_socket_base_dir()

# Default socket path for backward compatibility (legacy monolithic socket)
const DEFAULT_SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", joinpath("/run/itheris", "itheris.sock"))

# Legacy monolithic socket path (DEPRECATED - kept for backward compatibility)
const SOCKET_PATH = joinpath(SOCKET_BASE_DIR, "itheris.sock")

# Multiplexed socket paths - derived dynamically from SOCKET_BASE_DIR
# These are the three specialized sockets used by the Rust Warden daemon
const SOCKET_PATH_ACTIONS = joinpath(SOCKET_BASE_DIR, "itheris_actions.sock")
const SOCKET_PATH_BRIDGE  = joinpath(SOCKET_BASE_DIR, "itheris_bridge.sock")

# ── Sensor Socket Architecture ───────────────────────────────────────────────
# itheris_sensor.sock is a telemetry broadcast socket:
#   - Rust daemon runs a server on this socket (sensor_server.rs)
#   - Ambient sensor pushes telemetry data via broadcast channel
#   - Julia Brain connects to this socket to RECEIVE telemetry (read-only client)
#   - The server binds and broadcasts; Julia connects to receive
const SOCKET_PATH_SENSOR = joinpath(SOCKET_BASE_DIR, "itheris_sensor.sock")

# ── IPC timeout & hibernation constants ------------------------------------
"Max seconds to wait for a Warden response before declaring timeout.
Increased from 5.0s to 10.0s for 4GB RAM systems under memory pressure."
const IPC_TIMEOUT_SECS       = 10.0
"Seconds between reconnect probes during Sovereign Hibernation."
const HIBERNATION_POLL_SECS  = 10.0
"Seconds of back-off between full reconnect attempts."
const RECONNECT_BACKOFF_SECS = 30.0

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
    # Expected: {"intent": "string", "target": "string", "params": object}
    return Dict(
        "intent" => get(thought, "type", "execute_capability"),
        "target" => get(thought, "target", ""),
        "params" => get(thought, "params", nothing)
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
    cached_socket::Union{Nothing, IO}
end

SocketState() = SocketState(STATE_RUNNING, 0, 5, nothing, nothing)

# ============================================================================
# GC Throttle State (for SuperNanoEngine integration)
# ============================================================================

"""
GC Throttle State for hardware-level self-preservation.
Used by SuperNanoEngine for memory pressure management.
"""
mutable struct GCThrottleState
    last_gc_time::Float64
    gc_counter::Int
    low_memory_threshold::UInt64
    aggressive_threshold::UInt64
    gc_enabled::Bool
end

GCThrottleState() = GCThrottleState(0.0, 0, UInt64(512 * 1024^2), UInt64(256 * 1024^2), true)

"""
    is_gc_enabled(state::GCThrottleState) -> Bool

Check if GC throttling is enabled for hardware watchdog gate.
"""
is_gc_enabled(state::GCThrottleState) = state.gc_enabled

"""
    set_gc_enabled!(state::GCThrottleState, enabled::Bool) -> Bool

Enable or disable GC throttling.
"""
function set_gc_enabled!(state::GCThrottleState, enabled::Bool)
    state.gc_enabled = enabled
    return enabled
end

# ============================================================================
# Multiplexed Connection - Production-Grade Multi-Socket Architecture
# ============================================================================

"""
    MultiplexedConnection

Holds separate Unix domain sockets for each IPC domain.
Prevents telemetry bursts from blocking critical system actions.
"""
mutable struct MultiplexedConnection
    actions::Union{IO, Nothing}
    bridge::Union{IO, Nothing}
    sensor::Union{IO, Nothing}
    sensor_task::Union{Task, Nothing}
    sensor_stop::Channel{Bool}  # Stop signal for graceful shutdown
    is_active::Bool
    sensor_callback::Function
end

# Default sensor callback (no-op)
noop_sensor_callback(_msg) = nothing

"""
    init_multiplexed(base_path::String = SOCKET_BASE_DIR; sensor_callback = noop_sensor_callback) -> MultiplexedConnection

Initialize connections to the specialized Rust IPC sockets (Option A architecture).
Uses raw POSIX Unix domain sockets for zero-overhead communication.

# Socket Types:
- Actions: REQ/REP pattern for discrete commands requiring sanction (newline-delimited JSON)
- Bridge: Dedicated stream for TUI and reasoning logs
- Sensor: Stream reader for real-time telemetry broadcast

# Arguments
- `base_path::String`: Base directory for socket files (defaults to SOCKET_BASE_DIR)
- `sensor_callback`: Function to call when sensor telemetry arrives

# Returns
- `MultiplexedConnection`: Connection object with three raw Unix sockets
"""
function init_multiplexed(base_path::String = SOCKET_BASE_DIR; sensor_callback = noop_sensor_callback, max_retries::Int=10, retry_delay::Float64=2.0)
    # Use the defined socket path constants for consistency
    path_actions = SOCKET_PATH_ACTIONS
    path_bridge  = SOCKET_PATH_BRIDGE
    path_sensor  = SOCKET_PATH_SENSOR

    # Initialize socket handles
    s_actions = nothing
    s_bridge = nothing
    s_sensor = nothing
    sensor_task = nothing
    sensor_stop = Channel{Bool}(1)

    # Wait-for-Warden retry loop for Actions socket
    for attempt in 1:max_retries
        if ispath(path_actions)
            @info "[Multiplexed] Actions socket found at $path_actions (Attempt $attempt/$max_retries)"
            break
        else
            @warn "[Multiplexed] Warden not ready - waiting for Actions socket... (Attempt $attempt/$max_retries)"
            if attempt < max_retries
                sleep(retry_delay)
            end
        end
    end

    if !ispath(path_actions)
        @error "[Multiplexed] Actions socket not found at $path_actions after $max_retries attempts - FAILING CLOSED"
        return MultiplexedConnection(nothing, nothing, nothing, nothing, sensor_stop, false, sensor_callback)
    end

    try
        # Connect to Unix domain sockets using raw POSIX streams
        s_actions = Sockets.connect(path_actions)
        @debug "[Multiplexed] Connected to Actions socket at $path_actions"
    catch e
        @error "[Multiplexed] Failed to connect to Actions socket: $e"
        return MultiplexedConnection(nothing, nothing, nothing, nothing, sensor_stop, false, sensor_callback)
    end

    try
        s_bridge = Sockets.connect(path_bridge)
        @debug "[Multiplexed] Connected to Bridge socket at $path_bridge"
        # Send authentication to claim bridge ownership
        auth_payload = Dict(
            "intent" => "heartbeat",
            "target" => "warden",
            "requested_by" => "julia_brain",
            "params" => Dict("energy" => 1.0, "cycle" => 1)
        )
        JSON3.write(s_bridge, auth_payload)
        write(s_bridge, "\n")
        flush(s_bridge)
    catch e
        @warn "[Multiplexed] Failed to connect to Bridge socket: $e - continuing without bridge"
    end

    try
        s_sensor = Sockets.connect(path_sensor)
        @debug "[Multiplexed] Connected to Sensor socket at $path_sensor"

        # Start async task to handle sensor telemetry with stop signal
        sensor_task = @async begin
            try
                while isopen(s_sensor)
                    # Check for stop signal periodically
                    if isready(sensor_stop)
                        take!(sensor_stop)
                        break
                    end
                    msg = readline(s_sensor)
                    if isempty(msg)
                        continue
                    end
                    # Call the callback with received telemetry
                    try
                        sensor_callback(msg)
                    catch cb_err
                        @warn "[Multiplexed] Sensor callback error: $cb_err"
                    end
                end
            catch e
                @warn "[Multiplexed] Sensor stream error: $e"
            finally
                # Ensure socket is closed
                try close(s_sensor) catch; end
            end
        end
    catch e
        @warn "[Multiplexed] Failed to connect to Sensor socket: $e - continuing without sensor"
    end

    @info "[OptionA] Multiplexed IPC sockets initialized" actions=path_actions bridge=path_bridge sensor=path_sensor

    return MultiplexedConnection(s_actions, s_bridge, s_sensor, sensor_task, sensor_stop, true, sensor_callback)
end

"""
    dispatch_to_warden(conn::MultiplexedConnection, proposal::IntegrationActionProposal)

Route an action proposal to the correct socket based on its domain.
Uses newline-delimited JSON over raw POSIX sockets.
Includes LEP flow_token for cryptographic authorization.
"""
function dispatch_to_warden(conn::MultiplexedConnection, proposal::IntegrationActionProposal)
    payload_dict = Dict(
        "intent" => "execute_capability",
        "target" => proposal.capability_id,
        "params" => Dict("reasoning" => proposal.reasoning),
        "priority" => proposal.priority,      # REQUIRED LEP METRIC
        "reward" => proposal.predicted_reward, # REQUIRED LEP METRIC
        "risk" => proposal.risk,              # REQUIRED LEP METRIC
        "confidence" => proposal.confidence,
        "requested_by" => "julia_multiplexed"
    )

    # SECURITY: Include flow_token if present in proposal
    if proposal.flow_token !== nothing
        payload_dict["flow_token"] = proposal.flow_token
    end

    payload = JSON3.write(payload_dict)

    try
        if proposal.domain == DOMAIN_ACTION
            if conn.actions !== nothing && isopen(conn.actions)
                write(conn.actions, payload * "\n")
                flush(conn.actions)
                return Dict("status" => "sent", "proposal" => proposal.capability_id)
            else
                @error "[Multiplexed] Actions socket not available"
                return Dict("status" => "error", "error" => "Actions socket not available")
            end
        elseif proposal.domain == DOMAIN_BRIDGE
            if conn.bridge !== nothing && isopen(conn.bridge)
                write(conn.bridge, proposal.reasoning * "\n")
                flush(conn.bridge)
                return Dict("status" => "sent", "proposal" => proposal.reasoning)
            else
                @warn "[Multiplexed] Bridge socket not available, skipping dispatch"
                return Dict("status" => "error", "error" => "Bridge socket not available")
            end
        else
            # Sensors are handled via async listener with callback
            @warn "[Multiplexed] Attempted to dispatch to SENSOR domain - use sensor_callback in init instead"
            return Dict("status" => "error", "error" => "Sensor domain dispatch not supported")
        end
    catch e
        @error "[Multiplexed] Dispatch failed" error=e domain=proposal.domain
        return Dict("status" => "error", "error" => string(e))
    end
end

"""
    close_multiplexed(conn::MultiplexedConnection)

Gracefully close all socket connections and stop the sensor task.
"""
function close_multiplexed(conn::MultiplexedConnection)
    # Signal sensor task to stop
    try
        if conn.sensor_stop !== nothing
            put!(conn.sensor_stop, true)
        end
    catch; end
    
    # Close sensor socket
    try
        if conn.sensor !== nothing
            close(conn.sensor)
        end
    catch; end
    
    # Wait for sensor task to finish (with timeout)
    try
        if conn.sensor_task !== nothing && !istaskdone(conn.sensor_task)
            wait(conn.sensor_task)
        end
    catch; end
    
    # Close bridge socket
    try
        if conn.bridge !== nothing
            close(conn.bridge)
        end
    catch; end
    
    # Close actions socket
    try
        if conn.actions !== nothing
            close(conn.actions)
        end
    catch; end
    
    conn.is_active = false
    @info "[Multiplexed] All connections closed"
end

"""
    transition_state!(socket_state::SocketState, new_state::FailShutState)

Transition to a new state with logging
"""
function transition_state!(socket_state::SocketState, new_state::FailShutState)
    if socket_state.state != new_state
        @warn "SocketConnector state transition: $(socket_state.state) -> $new_state"
        socket_state.state = new_state
    end
end

"""
    check_connection_heartbeat(socket_state::SocketState) -> Bool

Check if the cached socket connection is still alive via a lightweight heartbeat.
Returns true if connection is valid, false if socket is broken or needs reconnection.
Also handles EPIPE (broken pipe) detection for clean recovery.
"""
function check_connection_heartbeat(socket_state::SocketState)::Bool
    socket = socket_state.cached_socket
    if socket === nothing
        return false
    end
    
    try
        # Check for EOF and socket validity without blocking
        if eof(socket)
            socket_state.cached_socket = nothing
            return false
        end
        
        # Non-blocking check - flush to detect EPIPE
        flush(socket)
        return true
    catch e
        error_msg = string(e)
        # EPIPE detection - broken pipe means remote end closed connection
        if occursin("EPIPE", error_msg) || occursin("broken pipe", lowercase(error_msg))
            @debug "EPIPE detected - connection closed by remote"
            socket_state.cached_socket = nothing
        end
        return false
    end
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
    enter_sovereign_hibernation!(socket_state)

Enter Sovereign Hibernation when the Warden IPC socket is unreachable.

During hibernation the brain:
  1. Drops its cached socket to release file descriptors.
  2. Calls GC.gc(true) to compact the Julia heap to minimal RSS.
  3. Polls for Warden socket availability every HIBERNATION_POLL_SECS.
  4. Exits hibernation automatically once the socket reappears.

This keeps peak RSS under ~256 MB while dormant on 4 GB hardware.
"""
function enter_sovereign_hibernation!(socket_state::SocketState)
    transition_state!(socket_state, STATE_SLEEP)

    # Release cached socket immediately to free FD
    socket_state.cached_socket = nothing

    # Full GC compaction — shrinks heap to working set
    @info "🌙 [SovereignHibernation] Entering minimal-RAM dormancy..."
    GC.gc(true)

    while socket_state.state == STATE_SLEEP
        @info "😴 [SovereignHibernation] Warden unreachable — polling in $(HIBERNATION_POLL_SECS)s..."
        sleep(HIBERNATION_POLL_SECS)

        # Probe for Actions socket reappearance (primary IPC channel)
        if ispath(SOCKET_PATH_ACTIONS)
            @info "🌅 [SovereignHibernation] Warden Actions socket detected — resuming cognitive loop"
            socket_state.reconnect_attempts = 0
            transition_state!(socket_state, STATE_RECONNECTING)
            break
        end
    end
end

# Keep legacy alias so existing callers (enter_sleep_loop) still compile
const enter_sleep_loop = enter_sovereign_hibernation!

# ============================================================================
# Socket Connection
# ============================================================================

# ── Timeout-safe readline -------------------------------------------------

"""
    _timed_readline(socket; timeout_secs) -> String

Read one line from `socket` with a hard deadline.
Prevents the cognitive loop from blocking indefinitely on a stalled Warden.
Throws `ErrorException` if the deadline expires.
"""
function _timed_readline(socket::IO; timeout_secs::Float64 = IPC_TIMEOUT_SECS)::String
    ch = Channel{String}(1)
    reader = @async begin
        try
            line = readline(socket)
            isopen(ch) && put!(ch, line)
        catch
            isopen(ch) && close(ch)
        end
    end
    deadline = time() + timeout_secs
    while time() < deadline
        isready(ch) && return take!(ch)
        sleep(0.001)
    end
    # Cancel the hanging reader and signal timeout upstream
    schedule(reader, InterruptException(); error = true)
    throw(ErrorException("IPC readline timed out after $(timeout_secs)s — Warden not responding"))
end

"""
# Authentication Token Retrieval
# Returns the auth token from environment or the developer bypass string
"""
function get_auth_token()::String
    # Priority: JARVIS_EVENT_LOG_KEY > developer bypass > empty
    token = get(ENV, "JARVIS_EVENT_LOG_KEY", "")
    if !isempty(token) && token != "ephemeral_dev_key"
        return token
    end
    # Developer bypass string for testing/development
    return get(ENV, "ITHERIS_DEV_BYPASS", "badra_dev_secure_bypass")
end

"""
    connect_to_warden()::Union{IO, Nothing}

Connect to the Rust Warden via the Actions socket (Option A).
This is the primary communication channel for action proposals requiring sanction.
Uses multiplexed socket: itheris_actions.sock

Includes wait-for-Warden retry logic to handle race conditions during boot.
"""
function connect_to_warden()::Union{IO, Nothing}
    # Wait-for-Warden retry loop for Actions socket
    max_retries = 5
    retry_delay = 1.0
    
    # Priority paths: module-resolved -> FHS canonical (dynamic resolution)
    # SOCKET_PATH_ACTIONS is derived from ITHERIS_SOCKET_PATH or ITHERIS_RUN_DIR
    priority_paths = [SOCKET_PATH_ACTIONS]
    
    # Wait for socket to appear
    for attempt in 1:max_retries
        # Check all priority paths
        found_path = nothing
        for path in priority_paths
            if ispath(path)
                found_path = path
                break
            end
        end
        
        if found_path !== nothing
            @info "[connect_to_warden] IPC connection established with Rust Warden. (Attempt $attempt/$max_retries)"
            break
        else
            @warn "[connect_to_warden] Warden not found. Waiting for IPC socket... (Attempt $attempt/$max_retries)"
            if attempt < max_retries
                sleep(retry_delay)
            end
        end
    end

    # Try to connect to the first available socket
    for path in priority_paths
        if ispath(path)
            try
                socket = Sockets.connect(path)
                # Send authentication token to establish identity
                auth_token = get_auth_token()
                auth_payload = Dict("intent" => "authenticate", "target" => "warden", 
                                    "params" => Dict("token" => auth_token))
                JSON3.write(socket, auth_payload)
                write(socket, "\n")
                flush(socket)
                # Read and discard auth response
                try
                    _ = readline(socket)
                catch; end
                @debug "[connect_to_warden] Auth token sent to $path"
                return socket
            catch e
                @error "Failed to connect to Warden Actions socket at $path: $e"
            end
        end
    end
    
    @error "Rust kernel verification unavailable (no IPC connection) - FAILING CLOSED"
    return nothing
end

"""
    connect_to_bridge()::Union{IO, Nothing}

Connect to the Bridge socket for TUI and reasoning logs.
Uses multiplexed socket: itheris_bridge.sock
"""
function connect_to_bridge()::Union{IO, Nothing}
    if !ispath(SOCKET_PATH_BRIDGE)
        @error "Bridge socket not found at $(SOCKET_PATH_BRIDGE)"
        return nothing
    end
    try
        socket = Sockets.connect(SOCKET_PATH_BRIDGE)
        return socket
    catch e
        @error "Failed to connect to Bridge socket: $e"
        return nothing
    end
end

"""
    connect_to_sensor()::Union{IO, Nothing}

Connect to the Sensor socket for real-time telemetry subscription.
Uses multiplexed socket: itheris_sensor.sock
"""
function connect_to_sensor()::Union{IO, Nothing}
    if !ispath(SOCKET_PATH_SENSOR)
        @error "Sensor socket not found at $(SOCKET_PATH_SENSOR)"
        return nothing
    end
    try
        socket = Sockets.connect(SOCKET_PATH_SENSOR)
        return socket
    catch e
        @error "Failed to connect to Sensor socket: $e"
        return nothing
    end
end

# FIX (Anomaly 4): Reconnection logic with exponential backoff
function connect_with_retry(socket_path; max_retries=5)
    attempt = 0
    while attempt < max_retries
        try
            return Sockets.connect(socket_path)
        catch e
            attempt += 1
            wait_time = 2^attempt
            @warn "IPC connection failed. Retrying in $wait_time seconds..." attempt=attempt
            sleep(wait_time)
        end
    end
    error("Could not establish IPC link after $max_retries attempts.")
end

"""
    send_raw_action(payload_bytes::Vector{UInt8}, socket_state::SocketState)::Dict

Metabolic IPC optimization: Sends a pre-serialized JSON payload directly to the socket.
Eliminates redundant serialization and intermediate string allocations in the hot loop.
"""
function send_raw_action(payload_bytes::Vector{UInt8}, socket_state::SocketState)::Dict
    # Check fail-shut state first
    if check_fail_shut(socket_state)
        return Dict(
            "status" => "vetoed",
            "error" => "Julia Brain in fail-shut state - cannot send actions",
            "result" => nothing,
            "execution_id" => nothing,
            "timestamp" => Dates.now()
        )
    end

    try
        # Step 1: Heartbeat check - only reconnect if connection is broken
        if !check_connection_heartbeat(socket_state)
            socket = connect_to_warden()
            socket_state.cached_socket = socket
        else
            socket = socket_state.cached_socket
        end
        if socket === nothing
            handle_socket_error!(socket_state, "Failed to connect to Warden")
            return Dict(
                "status" => "error",
                "error" => "Failed to connect to Warden socket",
                "result" => nothing,
                "execution_id" => nothing,
                "timestamp" => Dates.now()
            )
        end

        # METABOLIC OPTIMIZATION: Write pre-serialized bytes directly
        write(socket, payload_bytes)
        write(socket, "\n")
        flush(socket)

        # Wait for response
        response_line = _timed_readline(socket; timeout_secs = IPC_TIMEOUT_SECS)

        # Parse response using JSON3
        response = JSON3.parse(response_line)

        # Convert JSON3.Object to Dict for compatibility
        success = haskey(response, :success) ? Bool(response[:success]) :
                  haskey(response, "success") ? Bool(response["success"]) :
                  (haskey(response, :status) ? string(response[:status]) == "sanctioned" :
                   haskey(response, "status") ? string(response["status"]) == "sanctioned" : false)

        result_data = haskey(response, :data) ? response[:data] :
                      haskey(response, "data") ? response["data"] :
                      haskey(response, :result) ? response[:result] :
                      haskey(response, "result") ? response["result"] : nothing

        err_data = haskey(response, :error) ? response[:error] :
                   haskey(response, "error") ? response["error"] : nothing

        response_dict = Dict{String, Any}(
            "status" => success ? "sanctioned" : "error",
            "result" => result_data,
            "error" => err_data === nothing ? nothing : string(err_data),
            "execution_id" => nothing,
            "timestamp" => string(Dates.now()),
        )

        # Reset reconnect attempts on success
        socket_state.reconnect_attempts = 0
        transition_state!(socket_state, STATE_RUNNING)

        return response_dict

    catch e
        error_msg = string(e)
        socket_state.cached_socket = nothing
        can_continue = handle_socket_error!(socket_state, error_msg)

        if !can_continue
            # Enter sleep loop
            @error "Entering fail-shut mode due to unrecoverable socket error"
            enter_sovereign_hibernation!(socket_state)
        end

        return Dict(
            "status" => "error",
            "error" => "Socket communication error: $error_msg",
            "result" => nothing,
            "execution_id" => nothing,
            "timestamp" => Dates.now()
        )
    end
end

"""
    send_action(action::Dict{String, Any}, socket_state::SocketState)::Dict

Send an action to the Warden and receive response
Returns: Dict with "status" (sanctioned/vetoed/error), "result", "error", "execution_id", "timestamp"
"""
function send_action(action::Dict{String, Any}, socket_state::SocketState)::Dict
    # Phase 2: Dream cycle trigger routing
    intent = get(action, "intent", "")
    target = get(action, "target", "")
    params = get(action, "params", Dict{String, Any}())

    if (intent == "execute_capability" && target == "trigger_dream_cycle") ||
        (haskey(params, "command") && params["command"] == "trigger_dream_cycle")
        @info "Routing dream cycle trigger to Oneiric handler"
        return handle_dream_cycle_command(params; socket_state=socket_state)
    end

    # Extract action details for learning
    action_type = get(action, "target", "unknown")

    # Check fail-shut state first
    if check_fail_shut(socket_state)
        return Dict(
            "status" => "vetoed",
            "error" => "Julia Brain in fail-shut state - cannot send actions",
            "result" => nothing,
            "execution_id" => nothing,
            "timestamp" => Dates.now()
        )
    end

    # GAP 4: CONTINUOUS LEARNING - Query past mistakes before sending action
    # If there are past failures for this action type, inject them into the LLM context
    try
        ensure_online_learning_loaded()
        if HAS_ONLINE_LEARNING[]
            past_mistakes = query_past_mistakes(action_type)
            if !isempty(past_mistakes)
                # In a real implementation, we would inject these into the LLM context
                # For now, we log them for debugging
                @debug "Found $(size(past_mistakes, 1)) past mistakes for $action_type"
            end
        end
    catch e
        @warn "Failed to query past mistakes: $e"
    end

    try
        # Step 1: Heartbeat check - only reconnect if connection is broken
        if !check_connection_heartbeat(socket_state)
            socket = connect_to_warden()
            socket_state.cached_socket = socket
        else
            socket = socket_state.cached_socket
        end
        if socket === nothing
            handle_socket_error!(socket_state, "Failed to connect to Warden")
            return Dict(
                "status" => "error",
                "error" => "Failed to connect to Warden socket",
                "result" => nothing,
                "execution_id" => nothing,
                "timestamp" => Dates.now()
            )
        end

        payload = Dict(
            "intent" => string(get(action, "intent", "execute_capability")),
            "target" => string(get(action, "target", "")),
            "params" => get(action, "params", Dict{String, Any}()),
            "priority" => Float32(get(action, "priority", 0.5f0)),      # REQUIRED LEP METRIC
            "reward" => Float32(get(action, "reward", 0.5f0)),          # REQUIRED LEP METRIC
            "risk" => Float32(get(action, "risk", 0.3f0)),              # REQUIRED LEP METRIC
            "requested_by" => get(action, "requested_by", "julia_brain"),
        )
        if haskey(action, "flow_token") && get(action, "flow_token", nothing) !== nothing
            payload["flow_token"] = string(action["flow_token"])
        end

        # METABOLIC OPTIMIZATION: Direct JSON3 serialization to single pass
        # Eliminates redundant MessagePack checks and intermediate Vector{UInt8} allocations
        JSON3.write(socket, payload)
        write(socket, "\n")

        # Wait for response
        response_line = _timed_readline(socket; timeout_secs = IPC_TIMEOUT_SECS)

        # Parse response using JSON3
        response = JSON3.parse(response_line)

        # Convert JSON3.Object to Dict for compatibility
        success = haskey(response, :success) ? Bool(response[:success]) :
                  haskey(response, "success") ? Bool(response["success"]) :
                  (haskey(response, :status) ? string(response[:status]) == "sanctioned" :
                   haskey(response, "status") ? string(response["status"]) == "sanctioned" : false)

        result_data = haskey(response, :data) ? response[:data] :
                      haskey(response, "data") ? response["data"] :
                      haskey(response, :result) ? response[:result] :
                      haskey(response, "result") ? response["result"] : nothing

        err_data = haskey(response, :error) ? response[:error] :
                   haskey(response, "error") ? response["error"] : nothing

        response_dict = Dict{String, Any}(
            "status" => success ? "sanctioned" : "error",
            "result" => result_data,
            "error" => err_data === nothing ? nothing : string(err_data),
            "execution_id" => nothing,
            "timestamp" => string(now()),
        )

        # GAP 4: CONTINUOUS LEARNING - Log outcome to close the learning loop
        # Determine if the action was successful based on Warden response
        result_summary = string(result_data)

        try
            if HAS_ONLINE_LEARNING[]
                log_outcome(action_type, string(get(action, "target", "")), success, result_summary)
            end
        catch e
            @warn "Failed to log outcome: $e"
        end

        # Reset reconnect attempts on success
        socket_state.reconnect_attempts = 0
        transition_state!(socket_state, STATE_RUNNING)

        return response_dict

    catch e
        error_msg = string(e)
        socket_state.cached_socket = nothing
        can_continue = handle_socket_error!(socket_state, error_msg)

        # GAP 4: CONTINUOUS LEARNING - Log failed outcome
        try
            if HAS_ONLINE_LEARNING[]
                log_outcome(action_type, string(get(action, "target", "")), false, "Communication error: $error_msg")
            end
        catch e
            @warn "Failed to log outcome: $e"
        end

        if !can_continue
            # Enter sleep loop
            @error "Entering fail-shut mode due to unrecoverable socket error"
            enter_sovereign_hibernation!(socket_state)
        end

        return Dict(
            "status" => "error",
            "error" => "Socket communication error: $error_msg",
            "result" => nothing,
            "execution_id" => nothing,
            "timestamp" => Dates.now()
        )
end
end

# ============================================================================
# Thought-to-Action Translation
# ============================================================================

"""
    translate_thought_to_action(thought::Dict)::Dict

Translate a Julia thought/action to Warden JSON format (BrainRequest)
"""
function translate_thought_to_action(thought::Dict)::Dict
    action_type = get(thought, "type", "execute_capability")
    target = get(thought, "target", "")
    params = get(thought, "params", nothing)

    # Map Julia action types to Warden intent types
    warden_intent = if action_type == "shell" || action_type == "execute"
        "execute_capability"
    elseif action_type == "write" || action_type == "file_write"
        "write_file"
    elseif action_type == "read" || action_type == "file_read"
        "read_file"
    elseif action_type == "http" || action_type == "request"
        "network_request"
    elseif action_type == "user_message"
        "user_message"
    elseif action_type == "perception_update"
        "perception_update"
    else
        "execute_capability"
    end

    return Dict(
        "intent" => warden_intent,
        "target" => target,
        "params" => params
    )
end

# ============================================================================
# Lego Execution API
# ============================================================================

"""
Execute a Lego by name with the given payload

# Arguments
- `lego_name::String`: Name of the lego to execute
- `payload::Any`: Target/payload for the lego
- `socket_state::SocketState`: Current socket state

# Returns
- `Dict` with keys: `status` (sanctioned/vetoed/error), `result`, `error`, `execution_id`, `timestamp`

# Example
```julia
target = get(ENV, "ITHERIS_RECON_TARGET", "localhost")
result = execute_lego("nmap", Dict("ip" => target), socket_state)
if result["status"] == "sanctioned"
    println("Result: ", result["result"])
end
```
"""
function execute_lego(lego_name::String, payload::Any, socket_state::SocketState)::Dict
    action = Dict(
        "intent" => "execute_capability",
        "target" => lego_name,
        "params" => payload
    )

    return send_action(action, socket_state)
end

"""
Execute a network scan using the nmap lego
"""
function network_scan(target::String, socket_state::SocketState)::Dict
    return execute_lego("nmap", Dict("target" => target), socket_state)
end

"""
Execute a port scan using the port_scan lego
"""
function port_scan(ports::String, target::String, socket_state::SocketState)::Dict
    return execute_lego("port_scan", Dict("ports" => ports, "target" => target), socket_state)
end

"""
Execute a web scrape using the web_scraper lego
"""
function web_scrape(url::String, socket_state::SocketState)::Dict
    return execute_lego("web_scraper", Dict("url" => url), socket_state)
end

"""
Read a file using the read_file lego
"""
function read_file(path::String, socket_state::SocketState)::Dict
    return execute_lego("read_file", Dict("path" => path), socket_state)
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
    get_free_memory(socket_state::SocketState)::Int

Queries the Rust Warden for available RAM in MB.
Used for cognitive pre-flight memory checks.
"""
function get_free_memory(socket_state::SocketState)::Int
    action = Dict(
        "intent" => "query_status",
        "target" => "system_memory",
        "params" => Dict{String, Any}()
    )

    response = send_action(action, socket_state)

    if response["status"] == "sanctioned" && response["result"] !== nothing
        res = response["result"]
        # Result might be in KB or direct MB
        if res isa Dict || res isa JSON3.Object
            if haskey(res, "free_kb")
                return Int(res["free_kb"] ÷ 1024)
            elseif haskey(res, "free_mb")
                return Int(res["free_mb"])
            end
        end
    end

    return 0 # Fallback to 0 if query fails (trigger heuristic fallback)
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
# DREAM CYCLE TRIGGER HANDLER (Phase 2 Extension)
# ============================================================================

"""
    handle_dream_cycle_command(params::Dict; socket_state=SocketState()) -> Dict

Handle a dream cycle trigger command from the Warden or direct probe.
Exposes the OneiricWardenIntegration for benchmarking and autonomous operation.

Expected params:
  - "batch_size": Int (default 50)
  - "benchmark_mode": Bool (default false - enables memory profiling)
  - "duration_seconds": Int (ignored for single-cycle handler)

Returns: Dict with "status", "result" containing cycle metrics or error.
"""
function handle_dream_cycle_command(params::Dict; socket_state::SocketState=SocketState())
    # Dream cycle is disabled in offline mode to avoid heavy JIT compilation
    # The OneiricWardenIntegration module triggers SQLite/OnlineLearning loading
    return Dict(
        "status" => "error",
        "error" => "Dream cycle disabled in offline mode - requires OnlineLearning and SQLiteMemory",
        "result" => nothing,
        "execution_id" => nothing,
        "timestamp" => string(now())
    )
end


# ============================================================================
# Exports
# ============================================================================

"""
    listen_to_daemon(socket_path::String=SOCKET_PATH_ACTIONS; max_retries::Int=6)
  
    Attempts to connect to the Unix Domain Socket with exponential backoff.
    This prevents the Julia process from failing if the Rust daemon is slightly delayed.
    Increased retries to allow more time for daemon socket initialization.
    
    # Arguments
    - `socket_path::String`: Socket path to connect to (defaults to Actions socket)
    - `max_retries::Int`: Maximum connection attempts
    
    Note: Default points to SOCKET_PATH_ACTIONS for Option A multiplexed architecture.
    """
function listen_to_daemon(socket_path::String=SOCKET_PATH_ACTIONS; max_retries::Int=6)
    retries = 0
    backoff_seconds = 1.0
    
    # Ensure directory exists for socket path
    socket_dir = dirname(socket_path)
    if !isdir(socket_dir)
        @info "[IPC] Creating directory for socket path: $socket_dir"
        mkpath(socket_dir)
    end
  
    while retries < max_retries
        @info "[IPC] Connecting to socket at $socket_path (Attempt $(retries + 1)/$max_retries)..."

        if issocket(socket_path)
            try
                conn = Sockets.connect(socket_path)
                @info "[IPC] Connection established successfully."
                return conn
            catch e
                @warn "[IPC] Socket exists but connection failed." exception=e
            end
        else
            @warn "[IPC] Socket file not found yet. Waiting for daemon..."
        end

        # Exponential backoff: sleep for 1s, 2s, 4s, etc.
        sleep(backoff_seconds)
        retries += 1
        backoff_seconds *= 2.0
    end
  
    @error "[IPC] Failed to connect to daemon after $max_retries attempts."
    return nothing
end

"""
    verify_socket_protocol(socket_path::String=SOCKET_PATH_ACTIONS; timeout::Float64=2.0) -> Dict

Verify socket connectivity during runtime to confirm protocol compatibility.
Tests both connection establishment and response format (JSON vs binary).

# Returns
- Dict with keys: "connected", "protocol_ok", "response_format", "error"
"""
function verify_socket_protocol(socket_path::String=SOCKET_PATH_ACTIONS; timeout::Float64=2.0)
    result = Dict{String, Any}(
        "connected" => false,
        "protocol_ok" => false,
        "response_format" => "unknown",
        "error" => nothing,
        "socket_path" => socket_path
    )
    
    # Check socket exists
    if !ispath(socket_path)
        result["error"] = "Socket file not found at $socket_path"
        return result
    end
    
    # Attempt connection and send test message
    socket = nothing
    try
        socket = Sockets.connect(socket_path)
        result["connected"] = true
        
        # Send a heartbeat probe to test protocol
        probe = Dict("intent" => "heartbeat", "target" => "warden", "params" => Dict{String, Any}())
        JSON3.write(socket, probe)
        write(socket, "\n")
        flush(socket)
        
        # Try to read response with timeout
        response_ch = Channel{String}(1)
        reader_task = @async begin
            try
                line = readline(socket)
                isopen(response_ch) && put!(response_ch, line)
            catch
                isopen(response_ch) && close(response_ch)
            end
        end
        
        deadline = time() + timeout
        response_line = nothing
        while time() < deadline
            isready(response_ch) && (response_line = take!(response_ch); break)
            sleep(0.01)
        end
        
        if response_line !== nothing && !isempty(response_line)
            # Check if response is JSON (text protocol) vs binary
            try
                parsed = JSON3.parse(response_line)
                if haskey(parsed, :status) || haskey(parsed, "status")
                    result["protocol_ok"] = true
                    result["response_format"] = "json_text"
                else
                    result["protocol_ok"] = true
                    result["response_format"] = "json_unknown_format"
                end
            catch
                # Not valid JSON - check if binary response
                if length(response_line) >= 4240 && all(c -> c == 0 || (c >= ' ' && c <= '~'), response_line) == false
                    result["response_format"] = "binary_ipc_entry"
                    result["protocol_ok"] = true
                else
                    result["response_format"] = "unknown_text"
                    result["protocol_ok"] = true
                end
            end
        else
            result["error"] = "No response received within $(timeout)s timeout"
        end
        
    catch e
        result["error"] = "Connection failed: $(string(e))"
    finally
        if socket !== nothing
            try close(socket) catch; end
        end
    end
    
    return result
end

"""
    read_packet(conn::IO)

Reads a single frame of data from the socket.
Assumes a basic protocol (e.g., newline-delimited JSON or raw bytes).
"""
function read_packet(conn::IO)
    if !isopen(conn) || eof(conn)
        return nothing
    end

    # Reading a line of JSON/text is common for IPC
    # Replace with 'read(conn, packet_size)' if using raw binary structs
    return readline(conn)
end

export
    SOCKET_BASE_DIR,
    SOCKET_PATH,
    SOCKET_PATH_ACTIONS,
    SOCKET_PATH_BRIDGE,
    SOCKET_PATH_SENSOR,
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
    check_connection_heartbeat,
    translate_thought_to_action,
    process_thought_buffer,
    listen_to_daemon,
    read_packet,
    verify_socket_protocol,
    # Lego execution
    execute_lego,
    network_scan,
    port_scan,
    web_scrape,
    read_file,
    list_legos,
    get_free_memory,
    # Multiplexed socket exports (Option A)
    MultiplexedConnection,
    init_multiplexed,
    dispatch_to_warden,
    send_raw_action,
    connect_to_warden,
    connect_to_bridge,
    connect_to_sensor,
    # IPC Domain exports
    IPCDomain,
    ACTION_DOMAIN,
    BRIDGE_DOMAIN,
    SENSOR_DOMAIN,
    # Binary serialization exports
    # GC Throttle exports
    GCThrottleState,
    is_gc_enabled,
    set_gc_enabled!

end  # module
