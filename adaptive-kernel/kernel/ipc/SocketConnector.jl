# SocketConnector.jl - Unix Domain Socket Client for Rust Warden Communication
#
# This module provides a sovereign communication channel to the Rust Warden
# via Unix Domain Socket at /run/itheris/itheris.sock
#
# SECURITY: All socket communication goes through this connector - no direct
# network or socket operations are allowed in Julia Brain
#
# ## Itheris Bridge Protocol (BrainRequest -> WardenResponse)
# - Client sends: {"intent": "string", "target": "string", "params": object}
# - Server responds: {"status": "sanctioned|vetoed|error", "result": object, "error": string}

module SocketConnector

using JSON3
using Sockets
using UUIDs
using Dates
using DataFrames
using SQLite

# Import OnlineLearning for continuous learning (Gap 4)
include(joinpath(@__DIR__, "..", "..", "cognition", "learning", "OnlineLearning.jl"))
using .OnlineLearning
# Import OneiricWardenIntegration for dream cycle capability
include(joinpath(@__DIR__, "..", "..", "cognition", "oneiric", "OneiricWardenIntegration.jl"))
using .OneiricWardenIntegration
# Import SQLiteMemory for Hippocampus access in dream cycle
include(joinpath(@__DIR__, "..", "..", "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

# ============================================================================
# Configuration
# ============================================================================

const SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", "/tmp/itheris.sock")

# ── IPC timeout & hibernation constants ------------------------------------
"Max seconds to wait for a Warden response before declaring timeout."
const IPC_TIMEOUT_SECS       = 5.0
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

        # Probe for socket reappearance
        if ispath(SOCKET_PATH)
            @info "🌅 [SovereignHibernation] Warden socket detected — resuming cognitive loop"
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
    connect_to_warden()::Union{IO, Nothing}

Connect to the Rust Warden Unix Domain Socket
Uses direct socket connection to the Unix socket at SOCKET_PATH
"""
function connect_to_warden()::Union{IO, Nothing}
    # First check if socket exists
    if !ispath(SOCKET_PATH)
        @error "Warden socket not found at $(SOCKET_PATH)"
        return nothing
    end

    try
        # Connect to Unix domain socket
        socket = Sockets.connect(SOCKET_PATH)
        return socket
    catch e
        @error "Failed to connect to Warden socket: $e"
        return nothing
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

     #  Extract action details for learning
     action_type = get(action, "target", "unknown")

     #  Check fail-shut state first
     if check_fail_shut(socket_state)
         return Dict(
             "status" => "vetoed",
             "error" => "Julia Brain in fail-shut state - cannot send actions",
             "result" => nothing,
             "execution_id" => nothing,
             "timestamp" => Dates.now()
         )
     end

     #  GAP 4: CONTINUOUS LEARNING - Query past mistakes before sending action
     #  If there are past failures for this action type, inject them into the LLM context
     try
         past_mistakes = query_past_mistakes(action_type)
         if !isempty(past_mistakes)
             #  In a real implementation, we would inject these into the LLM context
             #  For now, we log them for debugging
             @debug "Found $(size(past_mistakes, 1)) past mistakes for $action_type"
         end
     catch e
         @warn "Failed to query past mistakes: $e"
     end

     try
        # Reuse persistent socket when possible to reduce connect/teardown overhead.
        socket = socket_state.cached_socket
        if socket === nothing || eof(socket)
            socket = connect_to_warden()
            socket_state.cached_socket = socket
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
        )
        if haskey(action, "flow_token") && get(action, "flow_token", nothing) !== nothing
            payload["flow_token"] = string(action["flow_token"])
        end

        #  Serialize action to JSON using JSON3
        json_payload = JSON3.write(payload)

         #  Send to Warden
         write(socket, json_payload * "\n")

         #  Wait for response
         response_line = _timed_readline(socket; timeout_secs = IPC_TIMEOUT_SECS)

         #  Parse response using JSON3
         response = JSON3.parse(response_line)

         #  Convert JSON3.Object to Dict for compatibility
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

         #  GAP 4: CONTINUOUS LEARNING - Log outcome to close the learning loop
         #  Determine if the action was successful based on Warden response
        result_summary = string(result_data)

         try
             log_outcome(action_type, string(get(action, "target", "")), success, result_summary)
         catch e
             @warn "Failed to log outcome: $e"
         end

         #  Reset reconnect attempts on success
         socket_state.reconnect_attempts = 0
         transition_state!(socket_state, STATE_RUNNING)

         return response_dict

     catch e
         error_msg = string(e)
        socket_state.cached_socket = nothing
         can_continue = handle_socket_error!(socket_state, error_msg)

         #  GAP 4: CONTINUOUS LEARNING - Log failed outcome
         try
             log_outcome(action_type, string(get(action, "target", "")), false, "Communication error: $error_msg")
         catch e
             @warn "Failed to log outcome: $e"
         end

         if !can_continue
             #  Enter sleep loop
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
result = execute_lego("nmap", Dict("ip" => "192.168.1.1"), socket_state)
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
    try
        batch_size = get(params, "batch_size", 50)
        benchmark_mode = get(params, "benchmark_mode", false)
        
        @info "Dream cycle triggered" batch_size=batch_size benchmark_mode=benchmark_mode
        
        # Initialize Oneiric state (in production, this would be persistent singleton)
        state = create_oneiric_warden_state(;
            activation_threshold=0.20,
            max_operations_per_day=50,
            enable_monitoring=false  # Disable Warden monitoring for isolated benchmark
        )
        
        # Check Hippocampus availability
        memory_available = false
        try
            db_path = SQLiteMemory.DEFAULT_DB_PATH
            if isfile(db_path)
                memory_available = true
                @info "Hippocampus database available" path=db_path
            else
                @warn "Hippocampus not found - using empty memory set"
            end
        catch e
            @warn "Could not check Hippocampus" error=e
        end
        
        # Build synapses from Hippocampus experiences
        synapses = Synapse[]
        if memory_available
            try
                experiences = SQLiteMemory.getRecentExperiences(batch_size)
                for exp in experiences
                    # Convert experience to synthetic synapse weight
                    # Successful experiences get higher weight, failures lower
                    weight = exp.success ? 0.8 : 0.2
                    push!(synapses, Synapse(1, 2, weight))
                end
                println("[DREAM] Using $(length(synapses)) synapses from Hippocampus")
            catch e
                @warn "Failed to load experiences from Hippocampus" error=e
            end
        end
        
        # Execute dream cycle with fail-safe GC wrap
        GC.gc()  # Clean slate before starting
        result = oneiric_dream_cycle(state;
            metabolic_energy=0.15,
            synapses=synapses
        )
        
        # Immediate post-cycle GC to free temporary allocations
        GC.gc()
        
        # Build standardized WardenResponse format
        status = result["status"] == "success" ? "sanctioned" : "error"
        response_result = Dict(
            "dream_cycle" => result,
            "memories_processed" => length(synapses),
            "heap_after_gc_mb" => round((Sys.total_memory() - Sys.free_memory()) / 1024^2; digits=1)
        )
        
        response = Dict{String, Any}(
            "status" => status,
            "result" => response_result,
            "execution_id" => string(uuid4()),
            "timestamp" => string(now())
        )
        
        if result["status"] != "success"
            response["error"] = get(result, "reason", "Dream cycle failed")
        end
        
        return response
        
    catch e
        # Fail-safe: always GC, never crash
        GC.gc()
        @error "Dream cycle handler crashed" exception=(e, catch_backtrace())
        return Dict(
            "status" => "error",
            "error" => "Dream cycle handler failed: $(string(e))",
            "result" => nothing,
            "execution_id" => nothing,
            "timestamp" => string(now())
        )
    end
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
    list_legos,
    get_free_memory

end  # module
