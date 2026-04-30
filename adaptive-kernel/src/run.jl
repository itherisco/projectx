"""
# ITHERIS Adaptive Kernel - Main Entry Point (Cognitive Fortress Edition)
"""

using Pkg
Pkg.activate(dirname(@__DIR__))

using Dates
using JSON
using ZMQ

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

# 4. MEMORY & BRAIN (Cognitive Fortress Core)
include("../ipc/VectorMemory.jl")
include("CognitiveRuntime.jl")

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
    
    println("[Daemon] Entering Sovereign ReAct Loop...")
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
