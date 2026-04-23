#!/usr/bin/env julia
"""
Simplified run.jl - bypasses RustIPC issues to get ZMQBridge running
"""

using Pkg
Pkg.activate(@__DIR__)

using Dates, ZMQ, JSON3

println("Loading modules...")

# Load types
include("types.jl")
println("Types loaded")

# Load ChatProtocol  
include("kernel/ipc/ChatProtocol.jl")
println("ChatProtocol loaded")

# Load SovereignReasoning
include("kernel/ipc/SovereignReasoning.jl")
println("SovereignReasoning loaded")

# Create a minimal Kernel-like structure without RustIPC
println("\nCreating simplified kernel...")

# Simple context
mutable struct SimpleContext
    cycle_count::Int
    trust_level::Symbol
end

ctx = SimpleContext(0, :TRUST_STANDARD)

# Load ZMQBridge
println("\nLoading ZMQBridge...")
include("kernel/ipc/ZMQBridge.jl")
println("ZMQBridge loaded")

# Start the bridge
println("\nStarting ZMQBridge...")
bridge = ZMQBridge.Bridge()
ZMQBridge.start!(bridge, ctx)

println("\n=== ZMQBridge Started Successfully ===")
println("Chat port: 5555, Metrics port: 5556")

# Main loop
try
    for i in 1:10
        println("Heartbeat $i")
        ctx.cycle_count += 1
        sleep(5)
    end
catch e
    if e isa InterruptException
        println("\nShutting down...")
    else
        println("Error: $e")
    end
end

ZMQBridge.stop!(bridge)
println("Done")
