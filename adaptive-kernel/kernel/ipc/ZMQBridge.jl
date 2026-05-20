module ZMQBridge

using ZMQ, JSON3, Dates, UUIDs

# Use absolute imports from Main module scope (fixes relative import failure)
# These modules are loaded via safe_include() into Main, not as submodules
using Main.ChatProtocol
using Main.SovereignReasoning

# ConsciousnessTelemetry is included at top level in run.jl
# Try to import it, but make it optional to prevent crashes
const _has_consciousness_telemetry = try
    using Main.ConsciousnessTelemetry
    true
catch
    false
end

# Access SHUTDOWN_FLAG from parent Main module
const SHUTDOWN_FLAG = getfield(Main, :SHUTDOWN_FLAG)

# Include required modules before using them
# using Main.IoTBridge  # Temporarily disabled for testing


using Main.LocalLLMBridge

# Try to import SuperNanoEngine, make it optional
const _has_supernano = try
    using Main.SuperNanoEngine
    true
catch
    false
end

# Import Kernel for sovereignty decisions

using Main.Kernel

# Configurable ZMQ ports via environment variables (defaults: 5555, 5556)
const CHAT_PORT    = parse(Int, get(ENV, "ITHERIS_ZMQ_CHAT_PORT", "5555"))
const METRICS_PORT = parse(Int, get(ENV, "ITHERIS_ZMQ_METRICS_PORT", "5556"))
const ZMQ_MAX_RETRIES = 5

mutable struct Bridge
    ctx::ZMQ.Context
    router::ZMQ.Socket
    publisher::ZMQ.Socket
    running::Bool
    approval_channel::Channel{Tuple{String,Bool}}
end

function Bridge()
    ctx = ZMQ.Context()
    # Use DEALER socket for better multi-client support (replaces PAIR)
    # Note: setcurve_server! not available in all ZMQ.jl versions
    router    = ZMQ.Socket(ctx, ZMQ.DEALER)
    publisher = ZMQ.Socket(ctx, ZMQ.PUB)
    Bridge(ctx, router, publisher, false,
           Channel{Tuple{String,Bool}}(32))
end

function start!(bridge::Bridge, cognitive_ctx)
    # Try to bind with retry on port conflicts
    chat_bound = false
    metrics_bound = false
    
    for attempt in 1:ZMQ_MAX_RETRIES
        try
            if !chat_bound
                ZMQ.bind(bridge.router, "tcp://127.0.0.1:$CHAT_PORT")
                chat_bound = true
            end
        catch e
            if attempt < ZMQ_MAX_RETRIES
                @warn "[ZMQ] Chat port $CHAT_PORT in use, retrying..." error=e
                sleep(0.5)
            else
                rethrow(e)
            end
        end
    end
    
    for attempt in 1:ZMQ_MAX_RETRIES
        try
            if !metrics_bound
                ZMQ.bind(bridge.publisher, "tcp://127.0.0.1:$METRICS_PORT")
                metrics_bound = true
            end
        catch e
            if attempt < ZMQ_MAX_RETRIES
                @warn "[ZMQ] Metrics port $METRICS_PORT in use, retrying..." error=e
                sleep(0.5)
            else
                rethrow(e)
            end
        end
    end
    
    bridge.running = true
    @info "ZMQ bridge online" chat=CHAT_PORT metrics=METRICS_PORT

    Threads.@spawn begin
        while bridge.running
            try
                if SHUTDOWN_FLAG[]
                    @info "[ZMQ] Shutdown flag received"
                    bridge.running = false
                    break
                end
                raw      = ZMQ.recv(bridge.router)
                
                println("[ZMQ] raw_len=$(length(raw))")
                raw_bytes = Vector{UInt8}(raw)
                msg = ChatProtocol.parse_inbound(raw_bytes)
                msg === nothing && (println("[ZMQ] Failed to parse message"); continue)
                
                println("[HANDLE] Calling handle_message for $(msg.type)")
                handle_message!(bridge, msg, cognitive_ctx)
                println("[HANDLE] handle_message returned")
                flush(stdout)
            catch e
                bridge.running || break
                println("[ZMQ] Error: $e")
                @warn "ZMQ receive error" error=e
                sleep(0.1)
            end
        end
    end

    Threads.@spawn begin
        while bridge.running
            try
                if SHUTDOWN_FLAG[]
                    @info "[ZMQ] Metrics loop shutdown"
                    bridge.running = false
                    break
                end
                # IoTBridge.check_attention_and_speak!()  # Temporarily disabled
                
                publish_metrics!(bridge, cognitive_ctx)
            catch e
                @warn "Metrics publish error" error=e
            end
            sleep(2.0)
        end
    end

    bridge
end

function handle_message!(bridge::Bridge, msg::ChatProtocol.ChatMessage,
                          cognitive_ctx)

    if msg.type == ChatProtocol.ping
        reply = JSON3.write(Dict(:type => "pong", :timestamp => string(now())))
        send_reply!(bridge, msg.message_id, reply)
        return
    end

    if msg.type == ChatProtocol.attention_ping
        if _has_consciousness_telemetry && ConsciousnessTelemetry.GLOBAL_ATTENTION[] !== nothing
            ConsciousnessTelemetry.ping!(ConsciousnessTelemetry.GLOBAL_ATTENTION[])
        end
        return
    end

    if msg.type == ChatProtocol.chat_message
        if _has_consciousness_telemetry && ConsciousnessTelemetry.GLOBAL_ATTENTION[] !== nothing
            ConsciousnessTelemetry.ping!(ConsciousnessTelemetry.GLOBAL_ATTENTION[])
        end
    end

    if msg.type == ChatProtocol.approval_response
        d = JSON3.read(msg.content)
        put!(bridge.approval_channel,
             (get(d, :proposal_id, ""), get(d, :approved, false)))
        return
    end
    
    content = "Processing your request through the cognitive cycle..."
    kernel_decision = "STOPPED"
    trust_level = cognitive_ctx !== nothing && hasproperty(cognitive_ctx, :trust_level) ?
                  string(cognitive_ctx.trust_level) : "TRUST_LIMITED"
    risk_score = Float32(0.0)
    proposal_id = ""
    
    # Check if kernel is available in cognitive context
    kernel = cognitive_ctx !== nothing && hasproperty(cognitive_ctx, :kernel_state) ? 
             cognitive_ctx.kernel_state : nothing
    
    try
        # Check if SuperNanoEngine is available and initialized
        if _has_supernano && SuperNanoEngine.GLOBAL_ENGINE.initialized
            content = SuperNanoEngine.execute_inference(
                SuperNanoEngine.GLOBAL_ENGINE,
                msg.content,
                Dict{Symbol,Any}()
            )
        elseif LocalLLMBridge.is_available()
            # Prefer sovereign routed reasoning path; only allow local fallback when explicitly enabled.
            warden_reply = SovereignReasoning.ask_warden_blocking(msg.content)
            if warden_reply !== nothing
                content = string(warden_reply)
            elseif get(ENV, "ITHERIS_ALLOW_LOCAL_LLM_FALLBACK", "false") == "true"
                content = LocalLLMBridge.query(
                    msg.content;
                    system="You are ITHERIS, a sovereign AI assistant. Provide helpful, accurate responses.",
                    max_tokens=256,
                    temperature=0.7
                )
            else
                content = "[ITHERIS] Sovereign reasoning path unavailable and local fallback disabled."
                kernel_decision = "DENIED"
                risk_score = 0.7f0
            end
        else
            content = "[ITHERIS] SuperNano not initialized and Ollama not available. Please start SuperNano or Ollama to enable LLM responses."
            kernel_decision = "DENIED"
            risk_score = 0.5f0
        end
    catch e
        @warn "LLM/Kernel processing error" error=e
        content = "I apologize, but I'm having difficulty processing your request right now."
        kernel_decision = "STOPPED"
        risk_score = 1.0f0
    end
    
    # Update cognitive context metrics if available
    if cognitive_ctx !== nothing
        cognitive_ctx.cycle_count += 1
        cognitive_ctx.trust_level = kernel_decision == "APPROVED" ? :TRUST_HIGH : 
                                    kernel_decision == "DENIED" ? :TRUST_LOW : :TRUST_STANDARD
        
        # Update consciousness metrics from kernel if available
        if kernel !== nothing && hasproperty(kernel, :self_metrics)
            cognitive_ctx.consciousness_metrics = kernel.self_metrics
        end
        
        # Update neural firewall status from kernel if available
        if kernel !== nothing && kernel.neural_firewall !== nothing
            cognitive_ctx.neural_firewall = kernel.neural_firewall
        end

        trust_level = string(cognitive_ctx.trust_level)
    end
    
    reply = ChatProtocol.response_frame(
        content,
        msg.message_id;
        proposal_id     = proposal_id,
        kernel_decision = kernel_decision,
        trust_level     = trust_level,
        risk_score      = risk_score,
    )
    send_reply!(bridge, msg.message_id, reply)
end

function send_reply!(bridge::Bridge, message_id::String, payload::String)
    println("[SEND] Starting to send reply")
    println("[SEND] payload: $(payload[1:min(100,end)])")
    
    # PAIR socket: send single message without identity/delimiter frames
    ZMQ.send(bridge.router, payload)
    println("[SEND] Done")
    flush(stdout)
end

function publish_metrics!(bridge::Bridge, ctx)
    # Extract metrics from cognitive context if available
    phi = 0.5
    mcai = 0.5
    gws = 0.5
    wmc = 0.5
    bci = 0.5
    tcs = 0.5
    trust_level_str = "TRUST_STANDARD"
    cycle_count_val = 0
    alert_level_str = "normal"
    
    if ctx !== nothing
        try
            cycle_count_val = ctx.cycle_count
            trust_level_str = string(ctx.trust_level)
            
            # Try to extract consciousness metrics if available
            if hasproperty(ctx, :consciousness_metrics) && ctx.consciousness_metrics !== nothing
                cm = ctx.consciousness_metrics
                phi = getproperty(cm, :phi, 0.5)
                mcai = getproperty(cm, :mcai, 0.5)
                gws = getproperty(cm, :gws, 0.5)
                wmc = getproperty(cm, :wmc, 0.5)
                bci = getproperty(cm, :bci, 0.5)
                tcs = getproperty(cm, :tcs, 0.5)
            end
            
            # Try to extract neural firewall alert level
            if hasproperty(ctx, :neural_firewall) && ctx.neural_firewall !== nothing
                nf = ctx.neural_firewall
                alert_level_str = getproperty(nf, :alert_level, "normal")
            end
        catch e
            @warn "Error extracting metrics from context" error=e
        end
    end
    
    m = (
        phi         = phi,
        mcai        = mcai,
        gws         = gws,
        wmc         = wmc,
        bci         = bci,
        tcs         = tcs,
        trust_level = trust_level_str,
        cycle_count = cycle_count_val,
        alert_level = alert_level_str,
    )
    ZMQ.send(bridge.publisher, ChatProtocol.metrics_frame(m))
end

function stop!(bridge::Bridge)
    bridge.running = false
    ZMQ.close(bridge.router)
    ZMQ.close(bridge.publisher)
    ZMQ.close(bridge.ctx)
end

end
