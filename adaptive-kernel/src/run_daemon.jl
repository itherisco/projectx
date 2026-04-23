#!/usr/bin/env julia
"""
ITHERIS ZMQ Bridge Service - Infinite loop version
This keeps the ZeroMQ bridge running for GUI connectivity.
"""

using Pkg
Pkg.activate(@__DIR__)

using Dates, ZMQ, JSON3

println("[Service] Loading modules...")

include("types.jl")
println("[Service] Types loaded")

include("kernel/ipc/ChatProtocol.jl")
println("[Service] ChatProtocol loaded")

include("kernel/ipc/SovereignReasoning.jl")
println("[Service] SovereignReasoning loaded")

include("kernel/Kernel.jl")
println("[Service] Kernel loaded")

# Load modules in dependency order for ConsciousnessTelemetry
include("cognition/Consciousness.jl")
println("[Service] Consciousness loaded")

include("cognition/consciousness/ConsciousnessMetrics.jl")
println("[Service] ConsciousnessMetrics loaded")

include("cognition/consciousness/ConsciousnessTelemetry.jl")
println("[Service] ConsciousnessTelemetry loaded")

include("iot/IoTBridge.jl")
println("[Service] IoTBridge loaded")

include("kernel/ipc/ZMQBridge.jl")
println("[Service] ZMQBridge loaded")

mutable struct DaemonContext
    cycle_count::Int
    trust_level::Symbol
end

ctx = DaemonContext(0, :TRUST_STANDARD)

println("[Service] Starting ZMQBridge...")
bridge = ZMQBridge.Bridge()
ZMQBridge.start!(bridge, ctx)

println("===========================================")
println("  ITHERIS ZMQ Bridge Service - RUNNING")
println("===========================================")
println("  Chat port: 5555, Metrics port: 5556")
println("===========================================")

# Main loop - infinite
try
    while true
        ctx.cycle_count += 1
        if mod(ctx.cycle_count, 10) == 0
            println("[Service] Heartbeat cycle $(ctx.cycle_count)")
        end
        sleep(5)
    end
catch e
    if e isa InterruptException
        println("\n[Service] Shutting down...")
    else
        println("[Service] Error: $e")
    end
end

ZMQBridge.stop!(bridge)
println("[Service] Stopped")