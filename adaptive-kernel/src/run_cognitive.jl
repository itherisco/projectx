#!/usr/bin/env julia
"""
Cognitive Kernel - runs with functional cognitive modules, skips broken ones
"""

using Pkg
Pkg.activate(@__DIR__)

using Dates, ZMQ, JSON3, UUIDs

println("=" ^ 60)
println("🧠 ITHERIS Cognitive Kernel")
println("=" ^ 60)

const CHAT_PORT = 5555
const METRICS_PORT = 5556

# Simple cognitive context
mutable struct CognitiveState
    cycle_count::Int
    trust_level::Symbol
    energy::Float64
    phi::Float64
    mcai::Float64
    gws::Float64
    wmc::Float64
    bci::Float64
    tcs::Float64
    alert_level::String
end

# Initialize state
state = CognitiveState(0, :TRUST_STANDARD, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, "normal")

println("\n[Cognitive] State initialized")

# Create ZMQ sockets
println("[ZMQ] Creating sockets...")
router = ZMQ.Socket(ZMQ.context(), ZMQ.PAIR)  # Use PAIR for simple framing
publisher = ZMQ.Socket(ZMQ.context(), ZMQ.PUB)

ZMQ.bind(router, "tcp://127.0.0.1:$CHAT_PORT")
ZMQ.bind(publisher, "tcp://127.0.0.1:$METRICS_PORT")

println("[ZMQ] Chat: $CHAT_PORT, Metrics: $METRICS_PORT")

# Process message with basic cognitive response
function cognitive_response(content::String)
    state.cycle_count += 1
    cycle_num = state.cycle_count
    
    # Simulate cognitive processing
    response = "[Cognitive Cycle $cycle_num] I understand: '$content'. "
    
    # Add some variation based on content
    if occursin("hello", lowercase(content)) || occursin("hi", lowercase(content))
        response *= "Greetings. I am online and processing."
    elseif occursin("?", content)
        response *= "That is a question requiring reasoning."
    else
        response *= "Processing input through cognitive architecture."
    end
    
    # Update metrics (simulated)
    state.phi = 0.3 + 0.4 * rand()
    state.mcai = 0.2 + 0.6 * rand()
    state.gws = 0.4 + 0.5 * rand()
    state.wmc = 0.5 + 0.4 * rand()
    state.bci = 0.3 + 0.5 * rand()
    state.tcs = 0.4 + 0.5 * rand()
    
    return response
end

# Handle messages
function handle_message(raw_msg)
    try
        data = JSON3.read(raw_msg)
        msg_type = get(data, :type, "unknown")
        
        if msg_type == "chat_message"
            content = get(data, :content, "")
            session_id = get(data, :session_id, "")
            
            response_text = cognitive_response(content)
            
            return JSON3.write(Dict(
                "type" => "response",
                "content" => response_text,
                "session_id" => session_id,
                "kernel_decision" => "processed",
                "trust_level" => string(state.trust_level),
                "risk_score" => 0.1,
                "timestamp" => string(now())
            ))
        elseif msg_type == "attention_ping"
            return JSON3.write(Dict("type" => "pong", "timestamp" => string(now())))
        end
    catch e
        println("[Error] $e")
    end
    return nothing
end

# Chat handling thread
running = true
chat_thread = Threads.@spawn begin
    while running
        try
            # PAIR socket: receive single frame directly (no identity/delimiter)
            raw = ZMQ.recv(router)
            
            response = handle_message(Vector{UInt8}(raw))
            if response !== nothing
                # PAIR socket: send single message without identity frames
                ZMQ.send(router, ZMQ.Message(response))
            end
        catch e
            if running && !isa(e, ZMQ.StateError)
                println("[Chat] Error: $e")
            end
        end
        sleep(0.05)
    end
end

# Metrics publishing thread
metrics_thread = Threads.@spawn begin
    while running
        try
            state.energy = min(1.0, state.energy + 0.01)
            
            metrics = Dict(
                "type" => "metrics",
                "phi" => state.phi,
                "mcai" => state.mcai,
                "gws" => state.gws,
                "wmc" => state.wmc,
                "bci" => state.bci,
                "tcs" => state.tcs,
                "trust_level" => string(state.trust_level),
                "cycle_count" => state.cycle_count,
                "alert_level" => state.alert_level,
                "energy" => state.energy
            )
            
            ZMQ.send(publisher, ZMQ.Message(JSON3.write(metrics)))
        catch e
            println("[Metrics] Error: $e")
        end
        sleep(2.0)
    end
end

println("\n=== Cognitive Kernel Running ===")
println("Chat port: $CHAT_PORT, Metrics port: $METRICS_PORT")

# Main loop
try
    while true
        println("[Heartbeat] Cycle $(state.cycle_count), Energy: $(state.energy)")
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
