"""
# ITHERIS Adaptive Kernel - Main Entry Point (Cognitive Fortress Edition)
"""

<<<<<<< HEAD
using Pkg
Pkg.activate(dirname(@__DIR__))
=======
# SOVEREIGN OFFLINE MODE: Prevent any external network calls
ENV["JULIA_OFFLINE"] = get(ENV, "JULIA_OFFLINE", "true")
ENV["JULIA_PKG_OFFLINE"] = get(ENV, "JULIA_PKG_OFFLINE", "true")

# Activate project environment FIRST before loading any packages
using Pkg
Pkg.activate(dirname(@__DIR__))

# Skip Pkg.instantiate() in offline mode to prevent network calls
if get(ENV, "JULIA_OFFLINE", "false") != "true"
    Pkg.instantiate()
else
    @info "[Offline Mode] Skipping Pkg.instantiate() - network disabled"
end
>>>>>>> b986162 (fix(brain): enforce offline mode to prevent Warden SIGKILL on startup)

using Dates
GC.gc()  # Free memory after module load
using JSON
GC.gc()
using ZMQ
GC.gc()

# 1. CORE INFRASTRUCTURE (Shared/IPC)
include("../kernel/ipc/RustIPC.jl")
include("../kernel/ipc/SocketConnector.jl")
include("../ipc/LocalLLMBridge.jl")
include("./SharedTypes/types.jl")

# 2. COGNITIVE MODULES
include("../kernel/Kernel.jl")
include("../cognition/consciousness/ConsciousnessMetrics.jl")
include("../cognition/consciousness/ConsciousnessTelemetry.jl")
include("../kernel/ipc/SovereignReasoning.jl")
include("../kernel/ipc/ChatProtocol.jl")

# 3. PERCEPTION & SENSORS
include("../perception/PerceptionStream.jl")
include("../perception/sensors/AudioSensor.jl")
include("../perception/sensors/CalendarSensor.jl")
include("../perception/VoiceBridge.jl")

<<<<<<< HEAD
# 4. MEMORY & BRAIN (Cognitive Fortress Core)
include("../ipc/VectorMemory.jl")
include("CognitiveRuntime.jl")
=======
# Proactive and user modeling systems
include("../../cognition/goals/ProactiveGoalEngine.jl")
using .ProactiveGoalEngine
include("../proactive/ProactiveNotifier.jl")
using .ProactiveNotifier
include("../../cognition/user/UserModel.jl")
using .UserModel
GC.gc()  # Final cleanup after all module loads

# WARDEN KICK: Signal successful initialization to prevent watchdog timeout
println("[Init] Sending Warden kick signal...")
try
    socket_state = SocketConnector.SocketState()
    kick_action = Dict{String, Any}(
        "intent" => "kick",
        "target" => "warden",
        "params" => Dict(
            "status" => "initialized",
            "memory_mb" => round(Int, Sys.total_memory() / 1024^2),
            "free_memory_mb" => round(Int, Sys.free_memory() / 1024^2)
        ),
    )
    response = SocketConnector.send_action(kick_action, socket_state)
    if get(response, "status", "error") == "sanctioned"
        println("[Init] ✅ Warden kick successful - watchdog satisfied")
    else
        @warn "[Init] Warden kick failed" error=get(response, "error", "unknown")
    end
    GC.gc()
catch e
    @warn "[Init] Failed to send Warden kick" error=e
end
>>>>>>> b986162 (fix(brain): enforce offline mode to prevent Warden SIGKILL on startup)

# 5. INTEGRATION & SERVICES
include("../iot/IoTBridge.jl")
include("../kernel/ipc/ZMQBridge.jl")
include("../proactive/ProactiveNotifier.jl")
include("../federated/FederatedLearning.jl")
include("startup_procedures.jl")

# Establish Main scope aliases
using .RustIPC
using .SocketConnector
using .LocalLLMBridge
using .Kernel
using .ConsciousnessMetrics
using .ConsciousnessTelemetry
using .IoTBridge
using .ZMQBridge
using .PerceptionStream
using .CognitiveRuntime

# Cognitive Context
mutable struct CognitiveContext
    cycle_count::Int
    trust_level::Symbol
    consciousness_metrics
    kernel_state::Union{Kernel.KernelState, Nothing}
    sensory_buffer::Union{PerceptionStream.SensoryRingBuffer, Nothing}
    world_ctx::Dict{Symbol,Any}
end

function CognitiveContext(kernel_state=nothing)
    return CognitiveContext(
        0, 
        :TRUST_LIMITED,
        nothing, 
        kernel_state,
        nothing,
        Dict{Symbol,Any}(:consciousness_history => [])
    )
end

function integrated_main()
    println("🚀 ITHERIS Sovereign Cortex v2.0 - COGNITIVE FORTRESS ACTIVE")
    println("Timestamp: $(now()) | Mode: INTEGRATED")
    
    # Initialize Kernel
    kernel = Kernel.init_kernel(Dict("goals" => []))
    ctx = CognitiveContext(kernel)
    
    # Initialize Sensory Buffer
    ctx.sensory_buffer = PerceptionStream.SensoryRingBuffer(512)
    
    # Start ZMQ Bridge
    bridge = ZMQBridge.Bridge()
    @async ZMQBridge.start!(bridge, ctx)
    
    runtime_state = CognitiveRuntime.create_runtime_state()
    
<<<<<<< HEAD
    println("[Daemon] Entering Sovereign ReAct Loop...")
=======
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

>>>>>>> c854373 (good)
    try
        while true
            ctx.cycle_count += 1

            # 1. REASONING / ACTING / OBSERVING (ReAct)
            try
                CognitiveRuntime.run_single_cycle!(runtime_state)
            catch e
                @warn "Cognitive cycle failure" error=string(e)
            end
            
            # 2. TELEMETRY / HEARTBEAT
            try
                heartbeat = Dict(
                    "intent" => "heartbeat",
                    "target" => "warden",
                    "params" => Dict("cycle" => ctx.cycle_count, "status" => "nominal")
                )
                SocketConnector.send_action(heartbeat, SocketConnector.SocketState())
            catch e
                # Warden might be busy
            end

            sleep(5) # Throttled for dual-core simulation stability
        end
    finally
        ZMQBridge.stop!(bridge)
        println("Sovereign Shutdown Complete.")
    end
end

function main()
    runtime_mode = lowercase(get(ENV, "ITHERIS_RUNTIME_MODE", "integrated"))
    if runtime_mode == "integrated"
        integrated_main()
    else
        CognitiveRuntime.run_cognitive_runtime()
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
