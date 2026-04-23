using ZMQ, JSON3, UUIDs, Dates

println("[ITHERIS] Starting ZMQ bridge (REP mode)...")

ctx = ZMQ.Context()
rep = ZMQ.Socket(ctx, ZMQ.REP)
publisher = ZMQ.Socket(ctx, ZMQ.PUB)

ZMQ.bind(rep, "tcp://127.0.0.1:5555")
ZMQ.bind(publisher, "tcp://127.0.0.1:5556")

println("[ITHERIS] Bridge online - chat=5555 metrics=5556")

running = true
counter = 0

while running
    try
        # REP waits for REQ, then sends reply
        raw = ZMQ.recv(rep)
        
        msg = JSON3.read(String(raw))
        msg_type = get(msg, :type, "chat_message")
        msg_id = get(msg, :message_id, string(uuid4()))
        content = get(msg, :content, "")
        
        if msg_type == "ping"
            reply = JSON3.write(Dict(:type => "pong", :message_id => msg_id, :timestamp => string(now())))
        else
            reply = JSON3.write(Dict(
                :type => "response",
                :message_id => msg_id,
                :content => "ITHERIS running. Sovereign, local, zero API dependencies.",
                :kernel_decision => "APPROVED",
                :trust_level => "TRUST_STANDARD",
                :risk_score => 0.001,
                :timestamp => string(now())
            ))
        end
        
        ZMQ.send(rep, reply)
        
    catch e
        if occursin("EAGAIN", string(e)) || occursin("Resource", string(e))
            # No message, continue
        else
            println("[ERROR] $e")
        end
    end
    
    counter += 1
    if counter % 4 == 0
        metrics = JSON3.write(Dict(
            :type => "metrics",
            :cycle_count => counter ÷ 4,
            :phi => 0.5, :mcai => 0.5, :gws => 0.5,
            :wmc => 0.5, :bci => 0.5, :tcs => 0.5,
            :trust_level => "TRUST_STANDARD",
            :alert_level => "normal",
            :timestamp => string(now())
        ))
        try ZMQ.send(publisher, metrics) catch end
    end
    
    sleep(0.5)
end

ZMQ.close(rep)
ZMQ.close(publisher)
ZMQ.close(ctx)
println("[ITHERIS] Bridge stopped")