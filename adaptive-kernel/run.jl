"""
# ITHERIS Adaptive Kernel - Main Entry Point (Cognitive Fortress Edition)
"""

# SOVEREIGN OFFLINE MODE: Prevent any external network calls
ENV["JULIA_OFFLINE"] = get(ENV, "JULIA_OFFLINE", "false")
ENV["JULIA_PKG_OFFLINE"] = get(ENV, "JULIA_PKG_OFFLINE", "true")
# ENV["JULIA_PRECOMPILATION"] = "false"

# Activate project environment FIRST before loading any packages
using Pkg
# NOTE: Using global v1.12 environment (dependency resolution issues with local project)
Pkg.activate(".")
@info "Activated local project environment"

# Skip Pkg.instantiate() in offline mode to prevent network calls
if get(ENV, "JULIA_OFFLINE", "false") != "true"
    Pkg.instantiate()
else
    @info "[Offline Mode] Skipping Pkg.instantiate() - network disabled"
end

using Dates
GC.gc()
using JSON
GC.gc()
using ZMQ
GC.gc()
using ZMQ
GC.gc()

# 1. CORE INFRASTRUCTURE (Shared/IPC)
include("../kernel/ipc/RustIPC.jl")
include("../kernel/ipc/SocketConnector.jl")
include("../ipc/LocalLLMBridge.jl")
include("../src/SharedTypes/types.jl")

# 2. COGNITIVE MODULES
include("../kernel/Kernel.jl")
# include("../cognition/consciousness/ConsciousnessMetrics.jl")
# include("../cognition/consciousness/ConsciousnessTelemetry.jl")
include("../kernel/ipc/SovereignReasoning.jl")
include("../kernel/ipc/ChatProtocol.jl")
# Sovereign Linguistic Interface
include("../autonomy/LinguisticInterface.jl")
include("../autonomy/MissionDecomposer.jl")

# 3. PERCEPTION & SENSORS (lazy loaded)
# include("../perception/PerceptionStream.jl")
# include("../perception/sensors/AudioSensor.jl")
# include("../perception/sensors/CalendarSensor.jl")
# include("../perception/VoiceBridge.jl")

# 4. MEMORY & BRAIN (Cognitive Fortress Core)
include("../ipc/VectorMemory.jl")
include("../src/CognitiveRuntime.jl")

# Proactive and user modeling systems (lazy loaded)
# include("../../cognition/goals/ProactiveGoalEngine.jl")
# using .ProactiveGoalEngine
# include("../proactive/ProactiveNotifier.jl")
# using .ProactiveNotifier
# include("../../cognition/user/UserModel.jl")
# using .UserModel
GC.gc()  # Final cleanup after all module loads

# Dream cycle support (Phase 2)
include("../../cognition/oneiric/OneiricWardenIntegration.jl")
using .OneiricWardenIntegration

# Hippocampus persistence for dream cycle
include(joinpath(@__DIR__, "..", "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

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

# 5. INTEGRATION & SERVICES
include("../iot/IoTBridge.jl")
include("../kernel/ipc/ZMQBridge.jl")
include("../proactive/ProactiveNotifier.jl")
include("../federated/FederatedLearning.jl")
include("../src/startup_procedures.jl")

# Establish Main scope aliases
using .RustIPC
using .SocketConnector
using .LocalLLMBridge
using .Kernel
using .LinguisticInterface
using .MissionDecomposer
# using .ConsciousnessMetrics
# using .ConsciousnessTelemetry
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

    # Lazy load sensory buffer if perception is available
    try
        include("../perception/PerceptionStream.jl")
        ctx.sensory_buffer = PerceptionStream.SensoryRingBuffer(512)
        @info "Perception system loaded"
    catch e
        @warn "Perception system not available" error=e
        ctx.sensory_buffer = nothing
    end
    
    # Start ZMQ Bridge
    bridge = ZMQBridge.Bridge()
    @async ZMQBridge.start!(bridge, ctx)
    
    runtime_state = CognitiveRuntime.create_runtime_state()
    
    println("[Daemon] Entering Sovereign ReAct Loop...")
    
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
                                println("
[Cognitive] Received TUI message: $text")
                                # Process through Sovereign Linguistic Interface
                                try
                                    # Step 1: Security audit
                                    audit_result = PolicyChecker.semantic_audit(text)
                                    if audit_result.allowed
                                        println("  ✓ Security audit passed")
                                        
                                        # Step 2: Parse mission domain
                                        parse_result = LinguisticInterface.parse_mission(text)
                                        domain = parse_result["domain"]
                                        confidence = parse_result["confidence"]
                                        println("  ✓ Mission classified as: $domain (confidence: $(round(confidence * 100, digits=1))%)")
                                        
                                        # Step 3: Decompose into tasks
                                        decomp_result = MissionDecomposer.decompose_mission(text)
                                        task_chain = decomp_result["task_chain"]
                                        println("  ✓ Decomposed into $(length(task_chain)) tasks: $(join(task_chain, ", "))")
                                        
                                        # Step 4: Inject into cognitive loop (future integration)
                                        println("  📝 Mission ready for cognitive execution")
                                    else
                                        println("  ✗ Security violation: $(audit_result.reason)")
                                        # Could send alert to Warden here
                                    end
                                catch e
                                    println("  ✗ Linguistic processing failed: $e")
                                end
                            end
                        elseif get(msg, "intent", "") == "perception_update"
                            println("[Perception] Received context update from TUI")
                        elseif get(msg, "intent", "") == "maintenance"
                            payload = get(msg, "payload", Dict())
                            if get(payload, "operation", "") == "julia_gc_compact"
                                @info "🧹 [BRAIN] Maintenance request received: julia_gc_compact. Executing GC..."
                                GC.gc()
                            end
                        elseif get(msg, "intent", "") == "execute_capability" && get(msg, "target", "") == "trigger_dream_cycle"
                            @info "Dream cycle trigger received from Warden"
                            # Create Oneiric state
                            state = create_oneiric_warden_state(;
                                activation_threshold=0.20,
                                max_operations_per_day=50,
                                enable_monitoring=false
                            )
                            # Build synapses from Hippocampus experiences if available
                            synapses = Synapse[]
                            try
                                experiences = SQLiteMemory.getRecentExperiences(50)
                                for exp in experiences
                                    weight = exp.success ? 0.8 : 0.2
                                    push!(synapses, Synapse(1, 2, weight))
                                end
                                @info "Loaded $(length(synapses)) experiences from Hippocampus for dream cycle"
                            catch e
                                @warn "Could not load Hippocampus experiences" error=e
                            end
                            # Run dream cycle with fail-safe GC
                            GC.gc()
                            result = oneiric_dream_cycle(state; metabolic_energy=0.15, synapses=synapses)
                            GC.gc()
                            @info "Dream cycle completed (Warden-triggered)" result=result
                        elseif get(msg, "intent", "") == "offline_transition"
                            @warn "🔌 [BRAIN] Warden signaled air-gap transition. Entering Offline Local Mode."
                            # Simulation: disable external API routes
                            ENV["ITHERIS_OFFLINE_MODE"] = "true"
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
    # Check for --trigger-dream-cycle flag
    if "--trigger-dream-cycle" in ARGS
        println("[PHASE2] Dream cycle trigger flag detected")
        # Minimal initialization for standalone dream cycle
        using Pkg
        Pkg.activate(".")
        using JSON, Dates, Sys
        GC.gc()
        
        # Include required modules
        include(joinpath(@__DIR__, "..", "kernel", "ipc", "SocketConnector.jl"))
        using .SocketConnector
        include(joinpath(@__DIR__, "..", "cognition", "oneiric", "OneiricWardenIntegration.jl"))
        using .OneiricWardenIntegration
        include(joinpath(@__DIR__, "..", "persistence", "SQLiteMemory.jl"))
        using .SQLiteMemory
        
        # Parse optional args
        batch_size = 50
        for arg in ARGS
            if startswith(arg, "-batch=")
                batch_size = parse(Int, split(arg, "=")[2])
            end
        end
        
        println("[PHASE2] Initializing Hippocampus...")
        mkpath(dirname(SQLiteMemory.DEFAULT_DB_PATH))
        SQLiteMemory.init_memory_db()
        
        println("[PHASE2] Creating Oneiric state...")
        state = create_oneiric_warden_state(;
            activation_threshold=0.20,
            max_operations_per_day=50,
            enable_monitoring=false
        )
        
        # Load synapses from Hippocampus
        synapses = Synapse[]
        try
            experiences = SQLiteMemory.getRecentExperiences(batch_size)
            for exp in experiences
                weight = exp.success ? 0.8 : 0.2
                push!(synapses, Synapse(1, 2, weight))
            end
            println("[PHASE2] Loaded $(length(synapses)) experiences from Hippocampus")
        catch e
            @warn "Hippocampus query failed" error=e
        end
        
        # Memory check before cycle
        GC.gc()
        total_mem = Sys.total_memory()
        free_mem = Sys.free_memory()
        used_mb = (total_mem - free_mem) / 1024^2
        println("[PHASE2] Current memory: $(round(used_mb; digits=1))MB")
        
        if used_mb > 950
            @error "Memory threshold reached before cycle" used_mb=used_mb
            exit(1)
        end
        
        # Execute dream cycle
        println("[PHASE2] Starting dream cycle...")
        result = oneiric_dream_cycle(state; metabolic_energy=0.15, synapses=synapses)
        GC.gc()
        
        # Report
        println()
        println("="^60)
        println("DREAM CYCLE RESULTS")
        println("="^60)
        println("Status: $(get(result, "status", "unknown"))")
        if haskey(result, "synapse_count")
            println("Synapses processed: $(result["synapse_count"])")
            println("Gradient norm: $(round(get(result, "gradient_norm", 0.0); digits=4))")
            println("Warden approved: $(get(result, "warden_approved", false))")
        end
        println("Operations today: $(get(result, "operations_today", 0))")
        
        if haskey(result, "peak_memory_mb")
            println("Peak memory: $(result["peak_memory_mb"])MB")
        end
        
        # Exit with appropriate code
        if get(result, "status", "") == "success"
            println()
            println("✓ Dream cycle completed successfully")
            exit(0)
        elseif get(result, "status", "") == "aborted"
            println()
            println("✗ Dream cycle aborted: $(get(result, "reason", "unknown"))")
            if haskey(result, "memory_mb_at_abort")
                println("Memory at abort: $(result["memory_mb_at_abort"])MB")
            end
            exit(1)
        else
            println()
            println("✗ Dream cycle failed")
            exit(1)
        end
    else
        # Normal operation
        runtime_mode = lowercase(get(ENV, "ITHERIS_RUNTIME_MODE", "integrated"))
        if runtime_mode == "integrated"
            integrated_main()
        else
            CognitiveRuntime.run_cognitive_runtime()
        end
    end
end

end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
