"""
# ITHERIS Adaptive Kernel - Main Entry Point

Runtime modes:
- `integrated` (default): Kernel + ZMQBridge full daemon path
- `cognitive`: Brain -> Kernel -> Execution cognitive runtime
- `heartbeat`: Minimal heartbeat runtime
"""

# Activate project environment FIRST before loading any packages
using Pkg
Pkg.activate(dirname(@__DIR__))
Pkg.instantiate()  # Ensure all dependencies are installed

# Now load packages from the activated project environment
using Dates
using JSON
using ZMQ

include("../kernel/ipc/SocketConnector.jl")
using .SocketConnector
include("startup_procedures.jl")
using .StartupProcedures
include("CognitiveRuntime.jl")
using .CognitiveRuntime
include("./SharedTypes/types.jl")
include("../kernel/ipc/ChatProtocol.jl")
include("../kernel/ipc/SovereignReasoning.jl")
include("../kernel/Kernel.jl")
using .Kernel
include("../cognition/consciousness/ConsciousnessMetrics.jl")
include("../cognition/consciousness/ConsciousnessTelemetry.jl")
include("../kernel/ipc/ZMQBridge.jl")

# Federated learning (for multi-instance knowledge sharing)
include("../federated/FederatedLearning.jl")

# Perception system
include("../perception/PerceptionStream.jl")
using ..PerceptionStream
include("../perception/sensors/AudioSensor.jl")
include("../perception/sensors/CalendarSensor.jl")
include("../perception/VoiceBridge.jl")

# Proactive and user modeling systems
include("../../cognition/goals/ProactiveGoalEngine.jl")
using .ProactiveGoalEngine
include("../proactive/ProactiveNotifier.jl")
using .ProactiveNotifier
include("../../cognition/user/UserModel.jl")
using .UserModel

mutable struct CognitiveContext
    cycle_count::Int
    trust_level::Symbol
    consciousness_metrics
    neural_firewall
    kernel_state::Union{KernelState, Nothing}
    sensory_buffer::Union{PerceptionStream.SensoryRingBuffer, Nothing}
    world_ctx::Dict{Symbol,Any}
    reflection_events::Vector{Dict}
    evolution_cycle_count::Int
    last_failed_module::Symbol
end

function resolve_initial_trust_level()::Symbol
    configured = uppercase(strip(get(ENV, "ITHERIS_INITIAL_TRUST_LEVEL", "TRUST_LIMITED")))
    valid = Set(["TRUST_NONE", "TRUST_RESTRICTED", "TRUST_LIMITED", "TRUST_STANDARD", "TRUST_FULL"])
    return configured in valid ? Symbol(configured) : :TRUST_LIMITED
end

function CognitiveContext(kernel_state=nothing)
    ctx = CognitiveContext(
        0, 
        resolve_initial_trust_level(), 
        nothing, 
        nothing, 
        kernel_state,
        nothing,  # sensory_buffer - initialized later
        Dict{Symbol,Any}(:active_goal_tags => Symbol[]),
        Dict[],
        0,
        :none
    )
    # Initialize consciousness history for telemetry
    ctx.world_ctx[:consciousness_history] = []
    return ctx
end

function heartbeat_main()
    println("============================================================")
    println("ITHERIS Adaptive Kernel - startup")
    println("Timestamp: $(now())")
    println("Mode: heartbeat runtime")
    println("============================================================")

    socket_state = SocketConnector.SocketState()
    cycle = 0
    energy = 1.0

    while true
        cycle += 1
        heartbeat_action = Dict{String, Any}(
            "intent" => "heartbeat",
            "target" => "warden",
            "params" => Dict("energy" => energy, "cycle" => cycle),
        )

        response = SocketConnector.send_action(heartbeat_action, socket_state)
        if get(response, "status", "error") != "sanctioned"
            @warn "Heartbeat not sanctioned" error = get(response, "error", "unknown")
        end

        sleep(10)
    end
end

function integrated_main()
    println("=" ^ 60)
    println("ITHERIS Adaptive Kernel - Starting (Integrated Mode)")
    println("=" ^ 60)
    println("Timestamp: $(now())")
    println("Mode: INTEGRATED (Kernel + ZMQBridge)")
    println("=" ^ 60)

    kernel_config = Dict(
        "goals" => [
            Dict("id" => "respond_to_user", "description" => "Respond to user requests", "priority" => 0.9),
            Dict("id" => "maintain_safety", "description" => "Maintain system safety and sovereignty", "priority" => 1.0),
        ],
        "observations" => Dict(
            "cpu_load" => 0.5,
            "memory_usage" => 4096,
            "disk_io" => 100,
        ),
    )

    println("\n[Kernel] Initializing adaptive kernel...")
    kernel = init_kernel(kernel_config)
    println("[Kernel] Kernel initialized - cycle: $(kernel.cycle[])")

    ctx = CognitiveContext(kernel)
    
    # Initialize proactive systems
    println("\n[Proactive] Initializing proactive goal engine...")
    proactive_engine = ProactiveGoalEngine.ProactiveEngine(check_interval=5)
    proactive_notifier = ProactiveNotifier.create_notifier()
    ctx.world_ctx[:proactive_engine] = proactive_engine
    ctx.world_ctx[:proactive_notifier] = proactive_notifier
    println("[Proactive] Proactive engine ready (scan interval: 5 min)")
    
    # Initialize user profile for personalized suggestions
    println("[Proactive] Initializing user profile...")
    try
        UserModel.initialize_user_profile()
        ctx.world_ctx[:user_profile_initialized] = true
        println("[Proactive] User profile ready")
    catch e
        @warn "User profile initialization failed, running without personalization" error=e
        ctx.world_ctx[:user_profile_initialized] = false
    end
    
    # Initialize interaction log for proactive scanning
    ctx.world_ctx[:interaction_log] = Dict[]
    
    # Initialize sensory perception system
    println("\n[Perception] Initializing sensory ring buffer...")
    ctx.sensory_buffer = PerceptionStream.SensoryRingBuffer(512)
    ctx.world_ctx = merge(ctx.world_ctx, Dict{Symbol,Any}(
        :active_goal_tags => [:voice, :schedule, :system]
    ))
    
    # Launch sensors
    println("[Perception] Starting audio sensor...")
    try
        AudioSensor.start_audio_sensor!(ctx.sensory_buffer, "hey itheris", ctx.world_ctx)
        println("[Perception] Audio sensor started")
    catch e
        @warn "Audio sensor failed to start, running without audio" error=e
    end
    
    println("[Perception] Starting calendar sensor...")
    try
        # Use the Calendar capability as the calendar client
        calendar_client = Dict(
            "upcoming" => (hours=4) -> _get_mock_calendar_events(hours)
        )
        CalendarSensor.start_calendar_sensor!(ctx.sensory_buffer, calendar_client, ctx.world_ctx)
        println("[Perception] Calendar sensor started")
    catch e
        @warn "Calendar sensor failed to start, running without calendar" error=e
    end
    
    # Start VoiceBridge for wake word detection
    println("\n[Voice] Starting wake word bridge...")
    voice_bridge_proc = nothing
    voice_listener = nothing
    try
        # Start Python voice bridge subprocess
        voice_script = joinpath(@__DIR__, "..", "..", "gui", "voice_bridge.py")
        if isfile(voice_script)
            voice_bridge_proc = run(`python3 $(voice_script)`, detach=true)
            println("[Voice] Python voice bridge started (PID: $(voice_bridge_proc.pid))")
            
            # Wait a moment for Python to initialize
            sleep(2)
            
            # Connect Julia listener
            voice_listener = VoiceBridge.VoiceListener()
            VoiceBridge.start_listening!(voice_listener, ctx.sensory_buffer, ctx.world_ctx)
            println("[Voice] Voice listener connected")
        else
            @warn "Voice bridge script not found: $(voice_script)"
        end
    catch e
        @warn "Voice bridge failed to start, running without voice" error=e
    end
    
    runtime_state = CognitiveRuntime.create_runtime_state()
    
    # Initialize federated learning if enabled
    enable_federated = get(ENV, "ITHERIS_ENABLE_FEDERATED", "false") == "true"
    if enable_federated
        println("\n[Federated] Initializing federated learning...")
        try
            # Use appropriate config based on instance ID
            instance_id = get(ENV, "ITHERIS_INSTANCE_ID", "instance_a")
            config = if instance_id == "instance_a"
                FederatedLearning.create_2instance_config_a()
            else
                FederatedLearning.create_2instance_config_b()
            end
            
            # Start receiver
            FederatedLearning.start_receiving!(config, 9000, ctx.world_ctx)
            
            # Store config for broadcaster
            ctx.world_ctx[:federated_config] = config
            ctx.world_ctx[:federated_enabled] = true
            
            println("[Federated] Receiver started on port 9000")
            println("[Federated] Peers: $(config.peers)")
        catch e
            @warn "Federated learning failed to start" error=e
            ctx.world_ctx[:federated_enabled] = false
        end
    end

    println("\n[SocketRelay] Starting cognitive listener...")
    # Spawn background listener for Warden's relayed TUI messages
    Threads.@spawn begin
        try
            # Connect and identify as julia_brain to own the bridge
            socket_state = SocketConnector.SocketState()
            conn = SocketConnector.connect_to_warden()
            if conn !== nothing
                # Identify self to Warden
                id_msg = Dict(
                    "intent" => "heartbeat",
                    "target" => "warden",
                    "requested_by" => "julia_brain",
                    "params" => Dict("status" => "ready")
                )
                write(conn, JSON.json(id_msg) * "\n")

                # Main listener loop
                while isopen(conn) && !eof(conn)
                    line = readline(conn)
                    if isempty(line)
                        sleep(0.1)
                        continue
                    end

                    try
                        msg = JSON.parse(line)
                        if get(msg, "intent", "") == "user_message"
                            payload = get(msg, "payload", Dict())
                            text = get(payload, "text", "")
                            if !isempty(text)
                                println("\n[Cognitive] Received TUI message: $text")
                                # Process through semantic triage
                                # For this implementation, we log the triage result.
                                # In a full system, this would be injected into the CognitiveLoop.
                            end
                        elseif get(msg, "intent", "") == "perception_update"
                            println("[Perception] Received context update from TUI")
                        elseif get(msg, "intent", "") == "maintenance"
                            payload = get(msg, "payload", Dict())
                            if get(payload, "operation", "") == "julia_gc_compact"
                                @info "🧹 [BRAIN] Maintenance request received: julia_gc_compact. Executing GC..."
                                GC.gc()
                            end
                        elseif get(msg, "intent", "") == "offline_transition"
                            @warn "🔌 [BRAIN] Warden signaled air-gap transition. Entering Offline Local Mode."
                            # Simulation: disable external API routes
                            ENV["ITHERIS_OFFLINE_MODE"] = "true"
                            ENV["ITHERIS_OFFLINE_MODE"] = "true"
                        end
                        elseif get(msg, "intent", "") == "maintenance"
                            payload = get(msg, "payload", Dict())
                            if get(payload, "operation", "") == "julia_gc_compact"
                                @info "🧹 [BRAIN] Maintenance request received: julia_gc_compact. Executing GC..."
                                GC.gc()
                            end
                        elseif get(msg, "intent", "") == "offline_transition"
                            @warn "🔌 [BRAIN] Warden signaled air-gap transition. Entering Offline Local Mode."
                            # Simulation: disable external API routes
                            ENV["ITHERIS_OFFLINE_MODE"] = "true"
                        end
                            end
                        end
                    catch e
                        @warn "Failed to parse relayed message" error=e
                    end
                end
            end
        catch e
            @error "Cognitive listener failed" error=e
        end
    end

    println("\n[ZMQBridge] Starting chat interface...")
    bridge = ZMQBridge.Bridge()
    ZMQBridge.start!(bridge, ctx)

    println("\n[Daemon] Chat interface ready (chat_port=5555, metrics_port=5556)")
    println("[Daemon] Kernel integration: ACTIVE")
    println("[Daemon] Entering main loop...")
    println("[Daemon] Press Ctrl+C to stop\n")

    try
        julia_energy = 1.0
        while true
            println("[Daemon] Heartbeat - running (energy: $(julia_energy))")
            ctx.cycle_count += 1

            try
                heartbeat_action = Dict(
                    "intent" => "heartbeat",
                    "target" => "warden",
                    "params" => Dict(
                        "energy" => julia_energy,
                        "cycle" => ctx.cycle_count,
                    ),
                )
                socket_state = SocketConnector.SocketState()
                response = SocketConnector.send_action(heartbeat_action, socket_state)
                if get(response, "status", "error") != "sanctioned"
                    @warn "Failed to send heartbeat to Warden: $(get(response, "error", "Unknown error"))"
                end
            catch e
                @warn "Failed to send heartbeat to Warden: $e"
            end

            # Converged path: integrated mode also executes one cognitive cycle.
            try
                CognitiveRuntime.run_single_cycle!(runtime_state)
            catch e
                @warn "Integrated cognitive cycle failed" error=string(e)
            end

            julia_energy = min(1.0, julia_energy + 0.02)
            
            # Federated learning: broadcast knowledge every 50 cycles
            if enable_federated && ctx.cycle_count % 50 == 0
                try
                    config = ctx.world_ctx[:federated_config]
                    
                    # Get recent cognitive history and compress
                    recent_history = length(ctx.world_ctx[:consciousness_history]) >= 50 ? 
                        ctx.world_ctx[:consciousness_history][end-49:end] : 
                        ctx.world_ctx[:consciousness_history]
                    
                    emb = FederatedLearning.compress_experience(recent_history, latent_dim=128)
                    
                    latent = FederatedLearning.LatentEmbedding(
                        config.instance_id,
                        ctx.cycle_count,
                        emb,
                        now(),
                        config
                    )
                    
                    FederatedLearning.broadcast_embedding!(config, latent)
                    @debug "Federated: Broadcasted embedding to peers" cycle=ctx.cycle_count
                catch e
                    @debug "Federated: Failed to broadcast" error=e
                end
            end
            
            # Proactive goal scanning every 10 cycles (~5 minutes)
            if ctx.cycle_count % 10 == 0
                try
                    proactive_engine = ctx.world_ctx[:proactive_engine]
                    proactive_notifier = ctx.world_ctx[:proactive_notifier]
                    
                    # Get user profile for personalized suggestions
                    user_profile = ctx.world_ctx[:user_profile_initialized] ? 
                        UserModel.get_profile_summary() : Dict()
                    
                    # Get interaction log
                    interaction_log = get(ctx.world_ctx, :interaction_log, Dict[])
                    
                    # Get calendar events from sensory buffer
                    upcoming_events = get(ctx.world_ctx, :upcoming_calendar_events, [])
                    
                    # Scan for proactive goals
                    new_goals = ProactiveGoalEngine.scan_for_goals!(
                        proactive_engine,
                        user_profile,
                        interaction_log;
                        upcoming_events=upcoming_events,
                        unread_emails=0  # Would integrate with Email capability
                    )
                    
                    # Notify user of new goals
                    if !isempty(new_goals)
                        println("[Proactive] Found $(length(new_goals)) proactive suggestions")
                        for goal in new_goals
                            ProactiveNotifier.notify_user(proactive_notifier, goal, ctx.world_ctx)
                        end
                    end
                    
                    @debug "Proactive scan complete" goals_found=length(new_goals)
                catch e
                    @debug "Proactive scan failed" error=e
                end
            end
            
            sleep(30)
        end
    finally
        # Stop voice bridge
        if voice_listener !== nothing
            try
                VoiceBridge.stop_listening!(voice_listener)
                println("[Voice] Voice listener stopped")
            catch e
                @debug "Error stopping voice listener" error=e
            end
        end
        
        # Stop federated learning
        if enable_federated
            try
                FederatedLearning.stop_receiving!(ctx.world_ctx)
                println("[Federated] Receiver stopped")
            catch e
                @debug "Error stopping federated receiver" error=e
            end
        end
        
        ZMQBridge.stop!(bridge)
        println("[Daemon] Shutdown complete")
    end
end

function cognitive_main()
    sleep_seconds = try
        parse(Float64, get(ENV, "ITHERIS_CYCLE_SLEEP_SECONDS", "2.0"))
    catch
        2.0
    end
    CognitiveRuntime.run_cognitive_runtime(; sleep_seconds=sleep_seconds)
end

function main()
    runtime_mode = lowercase(get(ENV, "ITHERIS_RUNTIME_MODE", "integrated"))
    deployment_profile = get(ENV, "ITHERIS_DEPLOYMENT_PROFILE", "dev")
    if !StartupProcedures.validate_provider_configuration(; profile=deployment_profile)
        error("Provider configuration validation failed for profile=$(deployment_profile)")
    end
    if runtime_mode == "heartbeat"
        heartbeat_main()
    elseif runtime_mode == "cognitive"
        cognitive_main()
    else
        integrated_main()
    end
end

# Mock calendar events for CalendarSensor integration
struct MockCalendarEvent
    id::String
    title::String
    start_time::DateTime
    attendees::Vector{String}
    minutes_until::Int
end

function _get_mock_calendar_events(hours::Int)
    now_time = now()
    [
        MockCalendarEvent(
            "evt-$(rand(1000:9999))",
            "Team Standup",
            now_time + Minute(30),
            ["team@company.com"],
            30
        ),
        MockCalendarEvent(
            "evt-$(rand(1000:9999))",
            "Code Review",
            now_time + Hour(2),
            ["dev@company.com"],
            120
        ),
        MockCalendarEvent(
            "evt-$(rand(1000:9999))",
            "Architecture Discussion",
            now_time + Minute(10),
            ["architect@company.com", "lead@company.com"],
            10
        ),
    ]
end

if abspath(PROGRAM_FILE) == @__FILE__
    try
        main()
    catch e
        if e isa InterruptException
            println("Adaptive Kernel interrupted; exiting cleanly")
        else
            rethrow(e)
        end
    end
end
