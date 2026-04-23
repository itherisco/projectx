#!/usr/bin/env julia
"""
ZMQ Bridge with LocalLLMBridge - gets the GUI connected with LLM responses
"""

using Pkg
Pkg.activate(@__DIR__)

using Dates, ZMQ, JSON3, UUIDs

println("=" ^ 60)
println("🧠 ITHERIS ZMQ Bridge with LLM")
println("=" ^ 60)

# Load LocalLLMBridge for Groq integration
println("\n[LLM] Loading LocalLLMBridge...")
include(joinpath(@__DIR__, "ipc", "LocalLLMBridge.jl"))
using .LocalLLMBridge
println("[LLM] LocalLLMBridge loaded")
println("[LLM] Backend: $(LocalLLMBridge.BACKEND)")
println("[LLM] Available: $(LocalLLMBridge.is_available())")

const CHAT_PORT = 5555
const METRICS_PORT = 5556

# Simple context for metrics
mutable struct SimpleContext
    cycle_count::Int
    trust_level::Symbol
    energy::Float64
end

ctx = SimpleContext(0, :TRUST_STANDARD, 0.5)

# Create ZMQ context and sockets
println("\n[ZMQ] Creating context and sockets...")
ctx = ZMQ.context()
# Use PAIR socket for simple bidirectional communication (no identity frame handling)
router = ZMQ.Socket(ctx, ZMQ.PAIR)
publisher = ZMQ.Socket(ctx, ZMQ.PUB)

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
            message_id = get(data, :message_id, "")
            
            println("[Chat] Received: $content")
            
            # Try to get LLM response
            llm_response = ""
            kernel_decision = "APPROVED"
            risk_score = 0.2
            trust_level = "TRUST_STANDARD"
            
            if LocalLLMBridge.is_available()
                println("[LLM] Querying Groq...")
                try
                    llm_response = LocalLLMBridge.query(
                        content;
                        system="You are ITHERIS, a sovereign AI assistant. Provide helpful, accurate, and concise responses.",
                        max_tokens=256,
                        temperature=0.7
                    )
                    println("[LLM] Got response")
                catch e
                    println("[LLM] Error: $e")
                    llm_response = "I apologize, but I'm having trouble processing your request right now."
                    kernel_decision = "STOPPED"
                    risk_score = 0.8
                end
            else
                println("[LLM] Not available - using fallback response")
                llm_response = "Itheris is running but LLM backend is not available. Please configure GROQ_API_KEY."
                kernel_decision = "DENIED"
                risk_score = 0.5
            end
            
            # Build response
            response = JSON3.write(Dict(
                "type" => "response",
                "content" => llm_response,
                "session_id" => session_id,
                "message_id" => message_id,
                "timestamp" => string(now()),
                "kernel_decision" => kernel_decision,
                "trust_level" => trust_level,
                "risk_score" => risk_score
            ))
            
            return response
            
        elseif msg_type == "ping" || msg_type == "attention_ping"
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
            # PAIR socket: receive single frame directly (no identity/delimiter frames)
            raw = ZMQ.recv(router)
            
            # Debug: show raw message
            try
                raw_str = String(raw)
                println("[Chat] Raw message: '$raw_str' (length: $(length(raw_str)))")
            catch e
                println("[Chat] Cannot convert to string: $e")
                continue
            end
            
            # Verify raw_msg looks like JSON
            if length(raw_str) < 2 || raw_str[1] != '{'
                println("[Chat] Skipping - message doesn't start with {")
                continue
            end
            
            println("[Chat] Parsing message...")
            response = handle_message(raw)
            
            if response !== nothing
                println("[Chat] Sending response")
                # PAIR socket: send single message without identity frames
                ZMQ.send(router, ZMQ.Message(response))
                println("[Chat] Response sent")
            end
        catch e
            if running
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
println("Press Ctrl+C to stop")

# Main loop
try
    while true
        println("[Heartbeat] Cycle $(ctx.cycle_count)")
        ctx.energy = min(1.0, ctx.energy + 0.01)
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
ZMQ.close(ctx)
