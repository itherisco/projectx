#!/usr/bin/env julia
"""
Minimal ZMQ Bridge - gets the GUI connected without cognitive modules
"""

using Pkg
Pkg.activate(@__DIR__)

using Dates, ZMQ, JSON3, UUIDs

println("=" ^ 60)
println("🧠 ITHERIS Minimal ZMQ Bridge")
println("=" ^ 60)

const CHAT_PORT = 5555
const METRICS_PORT = 5556

# Simple context for metrics
mutable struct SimpleContext
    cycle_count::Int
    trust_level::Symbol
    energy::Float64
end

ctx = SimpleContext(0, :TRUST_STANDARD, 0.5)

# Create ZMQ sockets
println("\n[ZMQ] Creating sockets...")
router = ZMQ.Socket(ZMQ.context(), ZMQ.PAIR)  # Use PAIR for simple framing
publisher = ZMQ.Socket(ZMQ.context(), ZMQ.PUB)

# Bind to ports
ZMQ.bind(router, "tcp://127.0.0.1:$CHAT_PORT")
ZMQ.bind(publisher, "tcp://127.0.0.1:$METRICS_PORT")

println("[ZMQ] Chat port: $CHAT_PORT")
println("[ZMQ] Metrics port: $METRICS_PORT")

# Handle incoming messages
function handle_message(raw_msg)
    try
        data = JSON3.read(raw_msg)
        msg_type = get(data, :type, "unknown")
        
        if msg_type == "chat_message"
            content = get(data, :content, "")
            session_id = get(data, :session_id, "")
            
            println("[Chat] Received: $content")
            
            # Simple response
            response = JSON3.write(Dict(
                "type" => "response",
                "content" => "Itheris received: $content",
                "session_id" => session_id,
                "timestamp" => string(now())
            ))
            
            # Send response (need identity from router)
            return response
        elseif msg_type == "attention_ping"
            return JSON3.write(Dict("type" => "pong", "timestamp" => string(now())))
        end
    catch e
        println("[Error] Failed to parse message: $e")
    end
    return nothing
end

# Thread for handling chat messages
running = true
chat_thread = Threads.@spawn begin
    while running
        try
            # PAIR socket: receive single frame directly (no identity/delimiter)
            raw = ZMQ.recv(router)
            
            println("[Chat] Received message")
            response = handle_message(Vector{UInt8}(raw))
            
            if response !== nothing
                println("[Chat] Sending response")
                # PAIR socket: send single message without identity frames
                ZMQ.send(router, ZMQ.Message(response))
                println("[Chat] Response sent")
            end
        catch e
            if running
                # Only print non-blocking errors
                if !isa(e, ZMQ.StateError) || e.code != ZMQ.EAGAIN
                    println("[Chat] Error: $e")
                end
            end
        end
        sleep(0.05)
    end
end

# Thread for publishing metrics
metrics_thread = Threads.@spawn begin
    while running
        try
            ctx.cycle_count += 1
            
            # Generate metrics
            metrics = Dict(
                "type" => "metrics",
                "phi" => rand(0.3:0.7),
                "mcai" => rand(0.2:0.8),
                "gws" => rand(0.4:0.9),
                "wmc" => rand(0.5:0.95),
                "bci" => rand(0.3:0.7),
                "tcs" => rand(0.4:0.8),
                "trust_level" => "TRUST_STANDARD",
                "cycle_count" => ctx.cycle_count,
                "alert_level" => "normal",
                "energy" => ctx.energy
            )
            
            ZMQ.send(publisher, ZMQ.Message(JSON3.write(metrics)))
        catch e
            println("[Metrics] Error: $e")
        end
        sleep(2.0)
    end
end

println("\n=== Bridge Started ===")
println("Connect GUI to tcp://localhost:5555")

# Main loop
try
    while true
        println("[Heartbeat] Cycle $(ctx.cycle_count)")
        ctx.energy = min(1.0, ctx.energy + 0.01)  # Recharge energy
        sleep(10)
    end
catch e
    if e isa InterruptException
        println("\nShutting down...")
    end
end

running = false
wait(chat_thread)
wait(metrics_thread)

ZMQ.close(router)
ZMQ.close(publisher)
ZMQ.close(ZMQ.context())