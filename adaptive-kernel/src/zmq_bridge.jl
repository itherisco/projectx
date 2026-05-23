#!/usr/bin/env julia
"""
ITHERIS ZMQ Bridge - Minimal version
Only loads essential modules for basic chat/metrics functionality.
"""

using Pkg
Pkg.activate(@__DIR__)

using Dates, ZMQ, JSON3, UUIDs

println("[ZMQ] Loading core modules...")

include("types.jl")
println("[ZMQ] Types loaded")

include("kernel/ipc/ChatProtocol.jl")
println("[ZMQ] ChatProtocol loaded")

println("[ZMQ] Starting bridge...")

# Read ports from environment variables with defaults
const CHAT_PORT = get(ENV, "ITHERIS_ZMQ_CHAT_PORT", "5555")
const METRICS_PORT = get(ENV, "ITHERIS_ZMQ_METRICS_PORT", "5556")

# Simple bridge struct
mutable struct Bridge
    ctx::ZMQ.Context
    router::ZMQ.Socket
    publisher::ZMQ.Socket
    running::Bool
end

function Bridge()
    ctx = ZMQ.Context()
    router = ZMQ.Socket(ctx, ZMQ.PAIR)  # Use PAIR for simple framing
    publisher = ZMQ.Socket(ctx, ZMQ.PUB)
    Bridge(ctx, router, publisher, false)
end

function start!(bridge::Bridge)
    ZMQ.bind(bridge.router, "tcp://127.0.0.1:$(CHAT_PORT)")
    ZMQ.bind(bridge.publisher, "tcp://127.0.0.1:$(METRICS_PORT)")
    bridge.running = true
    println("[ZMQ] Bridge online - chat=$(CHAT_PORT) metrics=$(METRICS_PORT)")
end

function stop!(bridge::Bridge)
    bridge.running = false
    ZMQ.close(bridge.router)
    ZMQ.close(bridge.publisher)
    ZMQ.close(bridge.ctx)
end

function handle_message(bridge::Bridge, raw)
    try
        msg = JSON3.read(String(raw))
        msg_type = get(msg, :type, "chat_message")
        content = get(msg, :content, "")
        message_id = get(msg, :message_id, string(uuid4()))
        
        if msg_type == "ping"
            reply = JSON3.write(Dict(
                :type => "pong",
                :message_id => message_id,
                :content => "pong",
                :timestamp => string(now())
            ))
            # PAIR socket: send single message
            ZMQ.send(bridge.router, reply)
        else
            reply = JSON3.write(Dict(
                :type => "response",
                :message_id => message_id,
                :content => "ITHERIS is running. Sovereign, local, zero API dependencies.",
                :kernel_decision => "APPROVED",
                :trust_level => "TRUST_STANDARD",
                :risk_score => 0.001,
                :timestamp => string(now())
            ))
            # PAIR socket: send single message
            ZMQ.send(bridge.router, reply)
        end
    catch e
        println("[ZMQ] Error handling message: $e")
    end
end

# Start bridge
bridge = Bridge()
start!(bridge)

println("============================================")
println("  ITHERIS ZMQ Bridge - ONLINE")
println("============================================")
println("  Chat port: $(CHAT_PORT)")
println("  Metrics port: $(METRICS_PORT)")
println("============================================")

# Message loop
metrics_count = 0
try
    while bridge.running
        try
            # PAIR socket: receive single frame directly
            raw = ZMQ.recv(bridge.router)
            handle_message(bridge, raw)
        catch e
            # Timeout is expected when no messages
            if !occursin("EAGAIN", string(e))
                println("[ZMQ] Receive error: $e")
            end
        end
        
        # Publish metrics every 2 seconds
        metrics_count += 1
        if metrics_count % 4 == 0
            metrics = JSON3.write(Dict(
                :type => "metrics",
                :cycle_count => metrics_count ÷ 4,
                :phi => 0.5,
                :mcai => 0.5,
                :gws => 0.5,
                :wmc => 0.5,
                :bci => 0.5,
                :tcs => 0.5,
                :trust_level => "TRUST_STANDARD",
                :alert_level => "normal",
                :timestamp => string(now())
            ))
            try
                ZMQ.send(bridge.publisher, metrics)
            catch
            end
        end
        
        sleep(0.5)
    end
catch e
    if e isa InterruptException
        println("\n[ZMQ] Shutting down...")
    else
        println("[ZMQ] Error: $e")
    end
end

stop!(bridge)
println("[ZMQ] Bridge stopped")