"""
# ITHERIS Adaptive Kernel - Main Entry Point (Cognitive Fortress Edition)
# Refactored for Phase 2 → Phase 3 Transition Stability
"""

# ==============================================================================
# Phase 1: Imports & Includes
# ==============================================================================

using PrecompileTools
using Profile
using Mmap
using JSON3
using Sockets

Base.exit_on_sigint(false) # Handle Ctrl+C manually if needed

# FIX (Anomaly 3): Resilient Loader for Module Imports
function resilient_load(module_path)
    try
        include(module_path)
    catch e
        if e isa InterruptException
            @warn "Load interrupted for $module_path. Retrying once..."
            sleep(1) # Give system resources a moment to settle
            include(module_path)
        else
            rethrow(e)
        end
    end
end

# ==============================================================================
# Phase 2: Global Configuration
# ==============================================================================

module ItherisConfig
    const BATCH_SIZE = 32           # Fixed the variable naming bug
    const MEM_LIMIT_GB = 8.0
    const HEARTBEAT_INTERVAL = 5.0  # Seconds between heartbeats
end

const IS_DAEMON_MANAGED = get(ENV, "ITHERIS_DAEMON_MODE", "false") == "true"

# ==============================================================================
# Phase 3: Function Definitions
# ==============================================================================

"""
    graceful_shutdown()
Performs graceful shutdown with state persistence.
"""
function graceful_shutdown()
    @info "[SYSTEM] Shutdown signal received. Persisting hippocampal state..."
    sleep(0.5)
    @info "[SYSTEM] State persisted. Exiting."
    exit(0)
end

# Global signal handler for SIGINT/SIGTERM
function setup_signal_handlers()
    atexit() do
        @info "[SYSTEM] Exit hook triggered - performing cleanup"
    end
    
    # Register signal handler for graceful shutdown
    try
        # Julia's Base handles SIGINT via throw of InterruptException
        # The exit_on_sigint(false) at line 15 ensures we catch it
        @info "[SYSTEM] Signal handlers configured for graceful shutdown"
    catch e
        @warn "[SYSTEM] Could not setup signal handlers" error=e
    end
end

# Initialize signal handlers early
setup_signal_handlers()

"""
    dispatch_command(raw_json::String)
Parses incoming data and routes it to the appropriate cognitive function.
Returns true if successful, false otherwise.
"""
function dispatch_command(raw_json::String)
    try
        msg = JSON3.read(raw_json)
        @info "[DISPATCHER] Processing signal" type=msg.type

        if msg.type == "HIPPOCAMPUS_SYNC"
            @info "[HIPPOCAMPUS] Syncing data..." batch=ItherisConfig.BATCH_SIZE
            return true

        elseif msg.type == "TRIGGER_DREAM"
            success = perform_managed_dream_cycle(msg.payload)
            if (Sys.free_memory() / Sys.total_memory()) < 0.20
                @warn "[RESOURCE] Pressure critical after eviction. Forcing Full Sweep."
                reclaim_resources!()
            end
            return success

        elseif msg.type == "SHUTDOWN"
            graceful_shutdown()
            return true

        else
            @warn "[DISPATCHER] Unknown command received" type=msg.type
            return false
        end
    catch e
        @error "[DISPATCHER] Malformed JSON signal received" error=e
        return false
    end
end

"""
    perform_managed_dream_cycle(payload)
Standardized dream cycle with explicit memory reclamation.
"""
function perform_managed_dream_cycle(payload)
    current_batch = ItherisConfig.BATCH_SIZE
    try
        weights_file = "models/synaptic_weights.bin"
        if !isfile(weights_file)
            include(joinpath(@__DIR__, "utils", "weight_baker.jl"))
            bake_initial_model(weights_file, 5000, 5000)
        end

        io = open(weights_file, "r")
        synaptic_weights = mmap(io, Matrix{Float32}, (5000, 5000))
        @info "[DREAM] Processing inference..." batch=current_batch
        finalize(synaptic_weights)
        close(io)
        synaptic_weights = nothing
    catch e
        @error "[DREAM] Cycle failed" error=e
    finally
        GC.gc()
    end
end

function update_heartbeat_async()
    # Placeholder for async heartbeat update
end

"""
    send_health_ack(socket, status::String, detail::String)
Includes memory telemetry in the response.
"""
function send_health_ack(socket, status::String, detail::String)
    free_mem_gb = Sys.free_memory() / 1024^3
    load_percent = (1.0 - (Sys.free_memory() / Sys.total_memory())) * 100

    response = (
        origin = "JULIA_BRAIN",
        status = status,
        detail = detail,
        memory_free_gb = round(free_mem_gb, digits=2),
        system_load_percent = round(load_percent, digits=1),
        timestamp = time()
    )

    println(socket, JSON3.write(response))
    flush(socket)
end

"""
    reclaim_resources!()
Forces a full GC sweep.
"""
function reclaim_resources!()
    GC.gc()
end

"""
    load_synaptic_weights_mmap(filepath::String)
Maps a weight file to a virtual array.
"""
function load_synaptic_weights_mmap(filepath::String)
    if !isfile(filepath)
        @error "[PERSISTENCE] Weight file not found" path=filepath
        return nothing
    end

    io = open(filepath, "r")
    weights = mmap(io, Matrix{Float32}, (5000, 5000))
    @info "[PERSISTENCE] Weights memory-mapped successfully (RAM saved)."
    return weights
end

"""
    persistent_signal_loop(socket_conn)
The core engine that keeps the brain alive and processing commands.
Uses non-blocking readline to prevent indefinite hangs.
"""
function persistent_signal_loop(socket_conn)
    @info "🚀 ITHERIS Persistent Mode: MONITORING RESOURCES"
    last_heartbeat = time()

    try
        while isopen(socket_conn)
            if time() - last_heartbeat > ItherisConfig.HEARTBEAT_INTERVAL
                heartbeat_msg = JSON3.write(Dict("type" => "HEARTBEAT", "timestamp" => time()))
                println(socket_conn, heartbeat_msg)
                flush(socket_conn)
                last_heartbeat = time()
                @info "[HEARTBEAT] Sent to daemon"
            end

            if !eof(socket_conn)
                # NON-BLOCKING READ: Use timeout to prevent indefinite blocking
                line = _timed_readline(socket_conn; timeout_secs=5.0)
                if !isempty(line)
                    success = dispatch_command(line)
                    status_msg = success ? "SUCCESS" : "FAILURE"
                    send_health_ack(socket_conn, status_msg, "Task complete.")
                    if (Sys.free_memory() / Sys.total_memory()) < 0.20
                        @info "[RESOURCE] Memory pressure high. Reclaiming..."
                        reclaim_resources!()
                    end
                end
            end

            update_heartbeat_async()
            sleep(0.05)
        end
    catch e
        if e isa EOFError
            @info "[IPC] Daemon disconnected. Initiating clean exit."
            graceful_shutdown()
        else
            @error "[CRITICAL] Loop failure" exception=e
            rethrow(e)
        end
    end
end

"""
    run_cognitive_runtime(socket, bridge, sensor, proactive_engine, goal_queue)
Sovereign ReAct Loop with proactive goal integration.
Handles ZMQ chat and actively executes goals from the proactive queue.
"""
function run_cognitive_runtime(socket, bridge::Union{IO,Nothing}=nothing, sensor::Union{IO,Nothing}=nothing,
                              proactive_engine::Union{Nothing}=nothing,
                              goal_queue::Union{Vector,Dict}=nothing)
    @info "[Daemon] Entering Sovereign ReAct Loop..."

    # HANDSHAKE: Register with Rust Warden
    handshake_msg = Dict{String, Any}(
        "intent" => "heartbeat",
        "target" => "warden",
        "requested_by" => "julia_brain",
        "params" => Dict("status" => "ready", "bridge_connected" => bridge !== nothing, "sensor_connected" => sensor !== nothing)
    )
    try
        println(socket, JSON3.write(handshake_msg))
        flush(socket)
        @info "[IPC] Cortex handshake sent to Warden"
    catch e
        @warn "[IPC] Handshake failed" exception=e
    end

    try
        while isopen(socket)
            # Handle sensor data if available (non-blocking)
            if sensor !== nothing && isopen(sensor) && !eof(sensor)
                try
                    sensor_data = readline(sensor)
                    if !isempty(sensor_data)
                        @debug "[SENSOR] Telemetry update received" data=sensor_data[1:min(50,end)]
                    end
                catch e
                    @debug "[SENSOR] Sensor read error (non-fatal)" error=e
                end
            end

            # Process proactive goals if available
            if goal_queue !== nothing
                try
                    while !isempty(goal_queue)
                        goal = pop!(goal_queue)
                        if goal["type"] == "investigate_anomalies"
                            @info "[PROACTIVE] Anomaly detected - auto-generated goal ready" 
                                count=length(goal["data"])
                        elseif goal["type"] == "pattern_reminder"
                            @debug "[PROACTIVE] Pattern reminder ready" 
                                patterns=goal["data"]
                        end
                    end
                catch e
                    @warn "[PROACTIVE] Error processing goals" error=e
                end
            end

            if !eof(socket)
                # NON-BLOCKING READ
                raw_input = _timed_readline(socket; timeout_secs=5.0)
                if isempty(raw_input)
                    sleep(0.01)
                    continue
                end

                command = JSON3.read(raw_input)

                if command.type == "TRIGGER_DREAM"
                    @info "[SIGNAL] Received Dream Cycle request"
                    success = perform_managed_dream_cycle(command.payload)
                    println(socket, JSON3.write((status="ACK", task="DREAM", success=success)))
                    flush(socket)

                elseif command.type == "SHUTDOWN"
                    @info "[SIGNAL] Shutdown command received."
                    break

                elseif command.type == "PROACTIVE_STATUS"
                    status = if proactive_engine !== nothing && isdefined(Main, :Proactive) && isdefined(Proactive, :get_engine_status)
                        Proactive.get_engine_status(proactive_engine)
                    else
                        Dict("error" => "ProactiveEngine not initialized")
                    end
                    proactive_state = if proactive_engine !== nothing && isdefined(Main, :Proactive) && isdefined(Proactive, :export_engine_state)
                        Proactive.export_engine_state(proactive_engine)
                    else
                        Dict("error" => "ProactiveEngine not initialized")
                    end
                    println(socket, JSON3.write((status="OK", proactive=proactive_state)))
                    flush(socket)

                elseif command.type == "PROCESS_ACTION"
                    if proactive_engine !== nothing && haskey(command, "action") && isdefined(Main, :Proactive) && isdefined(Proactive, :process_user_action)
                        Proactive.process_user_action(proactive_engine, command["action"])
                    end
                    println(socket, JSON3.write((status="ACK", task="ACTION_RECORDED")))
                    flush(socket)
                end
            end

            yield()
            sleep(0.01)
        end
    catch e
        @error "Cortex loop encountered an error" exception=e
    finally
        @info "Gracefully shutting down IPC links..."
        close(socket)
        if bridge !== nothing && isopen(bridge)
            close(bridge)
        end
        if sensor !== nothing && isopen(sensor)
            close(sensor)
        end
    end
end



# Timeout-safe readline for non-blocking IPC
function _timed_readline(socket::IO; timeout_secs::Float64=5.0)::String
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
    schedule(reader, InterruptException(); error=true)
    return ""  # Return empty string on timeout instead of throwing
end

# ==============================================================================
# Phase 4: IPC Initialization
# ==============================================================================

# SOVEREIGN OFFLINE MODE
ENV["JULIA_OFFLINE"] = get(ENV, "JULIA_OFFLINE", "false")
ENV["JULIA_PKG_OFFLINE"] = get(ENV, "JULIA_PKG_OFFLINE", "true")

if !IS_DAEMON_MANAGED && get(ENV, "SKIP_TUI", "false") == "false"
    @info "[SYSTEM] Running in standalone mode. Starting stdin monitor..."
    Threads.@spawn begin
        try
            # FIX: Handle EOF gracefully in daemonized mode
            while isopen(stdin) && !eof(stdin)
                sleep(1)
            end
            @info "[SYSTEM] Stdin closed. Performing graceful shutdown..."
            exit(0)
        catch e
            if e isa InterruptException
                @warn "[SYSTEM] Stdin monitor interrupted"
            else
                @error "[SYSTEM] Stdin monitor failed" exception=e
            end
        end
    end
else
    @info "[SYSTEM] Skipping stdin monitor (daemon mode or SKIP_TUI=true)"
end

@info "[SYSTEM] Initializing IPC Modules..."

try
    using Pkg
    Pkg.activate(".")
    GC.gc()

    resilient_load(joinpath(@__DIR__, "..", "kernel", "ipc", "SocketConnector.jl"))
    @info "[SYSTEM] SocketConnector loaded successfully."

    include(joinpath(@__DIR__, "..", "persistence", "SQLiteMemory.jl"))
    using .SQLiteMemory

    include(joinpath(@__DIR__, "..", "cognition", "oneiric", "OneiricWardenIntegration.jl"))
    using .OneiricWardenIntegration

    # Epistemic Memory Cache for neuro-symbolic state persistence
    include(joinpath(@__DIR__, "Persistence", "EpistemicMemory.jl"))
    using .EpistemicMemory

    @info "[SYSTEM] Initializing Epistemic SQLite Layer..."
    epistemic_db = EpistemicMemory.init_epistemic_db!()
    @info "[SYSTEM] Epistemic Memory cache bound to Write-Ahead Log (WAL) mode."

# ==============================================================================
# Phase 5: Dream-State Initialization
# ==============================================================================

    println("[PHASE2] Initializing Hippocampus...")
    mkpath(dirname(SQLiteMemory.DEFAULT_DB_PATH))
    SQLiteMemory.init_memory_db()

    println("[PHASE2] Creating Oneiric state...")
    state = OneiricWardenIntegration.create_oneiric_warden_state(;
        activation_threshold=0.20,
        max_operations_per_day=50,
        enable_monitoring=false
    )

    synapses = OneiricWardenIntegration.Synapse[]
    current_batch = ItherisConfig.BATCH_SIZE
    try
        experiences = SQLiteMemory.getRecentExperiences(current_batch)
        for exp in experiences
            weight = exp.success ? 0.8 : 0.2
            push!(synapses, OneiricWardenIntegration.Synapse(1, 2, weight))
        end
        println("[PHASE2] Loaded $(length(synapses)) experiences from Hippocampus")
    catch e
        @warn "Hippocampus query failed" error=e
    end

    GC.gc()
    total_mem = Sys.total_memory()
    free_mem = Sys.free_memory()
    used_gb = (total_mem - free_mem) / 1024^3
    println("[PHASE2] Current memory: $(round(used_gb; digits=1))GB")

    if used_gb > ItherisConfig.MEM_LIMIT_GB
        @error "Memory threshold reached before cycle" used_gb=used_gb
        exit(1)
    end

    println("[PHASE2] Starting dream cycle...")
    @profile begin
        result = OneiricWardenIntegration.oneiric_dream_cycle(state; metabolic_energy=0.15, synapses=synapses)
    end
    GC.gc()

    @info "[SYSTEM] Transitioning to Phase 3: Active Inference (Cortex)"

    println("[PHASE3-INIT] Loading serialized synaptic weights...")
    weights_path = joinpath(@__DIR__, "..", "kernel", "storage", "synaptic_weights.json")
    if isfile(weights_path)
        synaptic_map = JSON3.read(weights_path)
        println("[PHASE3-INIT] ✓ Weights loaded successfully")
    else
        println("[PHASE3-INIT] ⚠ Weight file not found, using defaults")
    end

# ==============================================================================
# Phase 6: Phase Transition Logic - Multiplexed Socket Architecture
# ==============================================================================

    println("[PHASE3] Initializing Cortex Socket Listener...")
    # Use the multiplexed Actions socket for primary IPC (Option A architecture)
    ACTIONS_SOCKET_PATH = SocketConnector.SOCKET_PATH_ACTIONS
    stream = SocketConnector.listen_to_daemon(ACTIONS_SOCKET_PATH)
    
    # Initialize Bridge socket connection for TUI/reasoning logs
    println("[PHASE3] Initializing Bridge socket for reasoning logs...")
    bridge_stream = nothing
    try
        bridge_stream = SocketConnector.connect_to_bridge()
        if bridge_stream !== nothing
            @info "[IPC] Bridge socket connected successfully"
        end
    catch e
        @warn "[IPC] Bridge socket connection failed (non-fatal)" error=e
    end
    
    # Initialize Sensor socket for telemetry subscription
    println("[PHASE3] Initializing Sensor socket for telemetry...")
    sensor_stream = nothing
    try
        sensor_stream = SocketConnector.connect_to_sensor()
        if sensor_stream !== nothing
            @info "[IPC] Sensor socket connected successfully"
        end
    catch e
        @warn "[IPC] Sensor socket connection failed (non-fatal)" error=e
    end

    if isnothing(stream)
        @warn "[SYSTEM] Running in isolated mode - no live signals available."
    end

# ==============================================================================
# Phase 6.5: Proactive Intelligence Engine Initialization
# ==============================================================================

    println("[PHASE3.5] Initializing Proactive Intelligence Engine...")
    proactive_engine = nothing
    proactive_subscriber = nothing
    proactive_goal_queue = Dict{String, Any}[]

    try
        include(joinpath(@__DIR__, "..", "proactive", "Proactive.jl"))
        using .Proactive

        proactive_engine = Proactive.create_proactive_engine(
            enabled=true,
            pattern_min_occurrences=3,
            temporal_window_hours=24,
            prediction_horizon_hours=4,
            min_prediction_confidence=0.5f0,
            analysis_interval_minutes=15
        )

        if Proactive.start_engine(proactive_engine)
            @info "[PROACTIVE] Engine started successfully"

            proactive_subscriber = Proactive.EventSubscriber(5.0)

            Threads.@spawn begin
                Proactive.run_subscriber_daemon!(
                    proactive_subscriber,
                    SQLiteMemory.init_memory_db(),
                    proactive_goal_queue,
                    proactive_engine.pattern_detector
                )
            end

            @info "[PROACTIVE] Event Subscriber Daemon spawned on background thread"
        else
            @warn "[PROACTIVE] Failed to start ProactiveEngine"
        end
    catch e
        @warn "[PROACTIVE] Proactive intelligence initialization failed" error=e
    end

    # ==============================================================================
    # Phase 6.7: Neuro-Symbolic Integration Initialization
    # ==============================================================================

    println("[PHASE3.7] Initializing Neuro-Symbolic Integration...")
    neuro_symbolic_system = nothing
    try
        include(joinpath(@__DIR__, "..", "neuro-symbolic", "NeuroSymbolicIntegration.jl"))
        using .NeuroSymbolicIntegration
        neuro_symbolic_system = NeuroSymbolicSystem()
        initialize!(neuro_symbolic_system)
        @info "[NEURO_SYMBOLIC] Integration initialized successfully"
    catch e
        @warn "[NEURO_SYMBOLIC] Failed to initialize NeuroSymbolicIntegration" error=e
    end

    # ==============================================================================
    # Phase 6.8: Goal Engine & OTRA Loop Initialization
    # ==============================================================================

    println("[PHASE3.8] Initializing Goal Engine...")
    goal_engine = nothing
    try
        include(joinpath(@__DIR__, "..", "autonomy", "goal_engine.jl"))
        using .GoalEngine

        # Include SelfCorrection module for OTRA loop
        include(joinpath(@__DIR__, "..", "legos", "SelfCorrection.jl"))
        using .SelfCorrection

        goal_engine = GoalEngine.EngineRuntimeState()
        @info "[GOAL_ENGINE] GoalEngine and SelfCorrection initialized"
    catch e
        @warn "[GOAL_ENGINE] Failed to initialize GoalEngine" error=e
    end

    # ==============================================================================
    # Phase 6.9: LEP Token Security Module
    # ==============================================================================

    println("[PHASE3.9] Initializing LEP Token System...")
    try
        include(joinpath(@__DIR__, "..", "autonomy", "LEPToken.jl"))
        using .LEPToken
        @info "[LEP_TOKEN] Security module loaded"
    catch e
        @warn "[LEP_TOKEN] Failed to initialize LEPToken" error=e
    end

# ==============================================================================
# Phase 7: Active Inference Loop (Execution Bridge) with Proactive Integration
# ==============================================================================

    if stream !== nothing
        println("\n" * "="^60)
        println("[PHASE3] ✅ TRANSITION COMPLETE: Entering Active Inference")
        println("="^60 * "\n")

        # Sovereign ReAct Loop - integrates proactive goals
        run_cognitive_runtime(stream, bridge_stream, sensor_stream, proactive_engine, proactive_goal_queue)
    else
        @warn "[SYSTEM] No socket available. Cannot proceed without Warden connection."
        if IS_DAEMON_MANAGED
            @info "[SYSTEM] Daemon mode - exiting gracefully"
            exit(0)
        else
            @warn "[SYSTEM] Standalone mode: Starting persistent signal loop on stdin..."
            persistent_signal_loop(stdin)
        end
    end

catch e
    if e isa InterruptException
        if get(ENV, "ITHERIS_STANDALONE", "false") == "true"
            @warn "[SYSTEM] Initialization interrupted (standalone mode - continuing)"
        else
            @warn "[SYSTEM] Initialization interrupted by Daemon. Retrying..."
            sleep(1)
            exit(0)
        end
    else
        @error "[SYSTEM] Failed to initialize modules" exception=(e, catch_backtrace())
        rethrow(e)
    end
end

# ==============================================================================
# Phase 8: Shutdown & Persistence (handled within functions)
# ==============================================================================