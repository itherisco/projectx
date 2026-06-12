module ZMQBridge

using ZMQ, JSON3, Dates, UUIDs

using Main.ChatProtocol
const _has_sovereign_reasoning = try
    using Main.SovereignReasoning
    true
catch
    false
end

# Include CognitiveRuntime for trade outcome processing
const _has_cognitive_runtime = try
    using Main.CognitiveRuntime
    true
catch
    false
end

const _has_consciousness_telemetry = try
    using Main.ConsciousnessTelemetry
    true
catch
    false
end

const SHUTDOWN_FLAG = getfield(Main, :SHUTDOWN_FLAG)

const _has_local_llm_bridge = try
    using Main.LocalLLMBridge
    true
catch
    false
end

const _has_supernano = try
    using Main.SuperNanoEngine
    true
catch
    false
end

using Main.Kernel

const CHAT_PORT    = parse(Int, get(ENV, "ITHERIS_ZMQ_CHAT_PORT", "5555"))
const METRICS_PORT = parse(Int, get(ENV, "ITHERIS_ZMQ_METRICS_PORT", "5556"))
const ZMQ_MAX_RETRIES = 5

const ZMQ_RETRY_BASE_DELAY = 0.1
const ZMQ_RETRY_MAX_DELAY = 5.0
const ZMQ_JITTER_FACTOR = 0.1
const MAX_MESSAGE_SIZE = 10 * 1024 * 1024

@enum CircuitState OPEN CLOSED HALF_OPEN

mutable struct CircuitBreaker
    state::CircuitState
    failure_count::Int
    failure_threshold::Int
    last_failure::DateTime
    timeout::Float64
    half_open_success::Int
    half_open_threshold::Int
end

CircuitBreaker(;failure_threshold=5, timeout=60.0, half_open_threshold=2) =
    CircuitBreaker(CLOSED, 0, failure_threshold, now(), timeout, 0, half_open_threshold)

function can_execute(cb::CircuitBreaker)
    if cb.state == CLOSED
        return true
    elseif cb.state == OPEN
        elapsed_ms = Dates.value(now() - cb.last_failure)
        if elapsed_ms >= cb.timeout * 1000
            cb.state = HALF_OPEN
            cb.half_open_success = 0
            @info "[ZMQ] Circuit breaker half-open"
            return true
        end
        return false
    else
        return true
    end
end

function record_success(cb::CircuitBreaker)
    if cb.state == HALF_OPEN
        cb.half_open_success += 1
        if cb.half_open_success >= cb.half_open_threshold
            cb.state = CLOSED
            cb.failure_count = 0
            @info "[ZMQ] Circuit breaker closed"
        end
    elseif cb.state == CLOSED
        cb.failure_count = max(0, cb.failure_count - 1)
    end
end

function record_failure(cb::CircuitBreaker)
    cb.failure_count += 1
    cb.last_failure = now()
    if cb.state == HALF_OPEN || cb.failure_count >= cb.failure_threshold
        cb.state = OPEN
        @warn "[ZMQ] Circuit breaker opened" failures=cb.failure_count
    end
end

struct ZMQMetrics
    messages_received::Ref{Int}
    messages_sent::Ref{Int}
    bytes_received::Ref{Int}
    bytes_sent::Ref{Int}
    errors::Ref{Int}
    reconnect_attempts::Ref{Int}
    last_message_time::Ref{DateTime}
end

ZMQMetrics() = ZMQMetrics(
    Ref(0), Ref(0), Ref(0), Ref(0), Ref(0), Ref(0), Ref(now())
)

function exponential_backoff(attempt::Int)
    base_delay = ZMQ_RETRY_BASE_DELAY * (2 ^ (attempt - 1))
    capped_delay = min(base_delay, ZMQ_RETRY_MAX_DELAY)
    jitter = capped_delay * ZMQ_JITTER_FACTOR * (rand() - 0.5)
    return max(ZMQ_RETRY_BASE_DELAY, capped_delay + jitter)
end

mutable struct Bridge
    ctx::ZMQ.Context
    router::ZMQ.Socket
    publisher::ZMQ.Socket
    running::Bool
    approval_channel::Channel{Tuple{String,Bool}}
    circuit_breaker::CircuitBreaker
    metrics::ZMQMetrics
    health_check_channel::Channel{Bool}
    shutdown_requested::Ref{Bool}
    chat_socket_opts::Dict{Symbol,Any}
    metrics_socket_opts::Dict{Symbol,Any}
end

function Bridge(;socket_opts::Dict{Symbol,Any}=Dict{Symbol,Any}())
    ctx = ZMQ.Context()
    router    = ZMQ.Socket(ctx, ZMQ.DEALER)  # DEALER for async bidirectional communication
    publisher = ZMQ.Socket(ctx, ZMQ.PUB)
    
    chat_socket_opts = Dict{Symbol,Any}(get(socket_opts, :chat, Dict{Symbol,Any}()))
    metrics_socket_opts = Dict{Symbol,Any}(get(socket_opts, :metrics, Dict{Symbol,Any}()))
    
    Bridge(ctx, router, publisher, false,
           Channel{Tuple{String,Bool}}(32),
           CircuitBreaker(),
           ZMQMetrics(),
           Channel{Bool}(1),
           Ref(false),
           chat_socket_opts,
           metrics_socket_opts)
end

function apply_socket_options(socket::ZMQ.Socket, opts::Dict{Symbol,Any})
    for (key, value) in opts
        try
            if key == :hwm && hasmethod(ZMQ.setsockopt, Tuple{ZMQ.Socket, Int})
                ZMQ.setsockopt(socket, value)
            elseif key == :rcvbuf && hasmethod(ZMQ.setsockopt, Tuple{ZMQ.Socket, Int})
                ZMQ.setsockopt(socket, value)
            elseif key == :sndbuf && hasmethod(ZMQ.setsockopt, Tuple{ZMQ.Socket, Int})
                ZMQ.setsockopt(socket, value)
            elseif key == :timeout && hasmethod(ZMQ.setsockopt, Tuple{ZMQ.Socket, Int})
                ZMQ.setsockopt(socket, value)
            elseif key == :reconnect_ivl
                ZMQ.setsockopt(socket, value)
            end
        catch e
            @warn "[ZMQ] Failed to set socket option $key" error=e
        end
    end
end

function find_available_port(start_port::Int, max_attempts::Int=10)::Int
    for offset in 0:(max_attempts-1)
        test_port = start_port + offset
        test_socket = ZMQ.Socket(ZMQ.Context(), ZMQ.DEALER)
        try
            ZMQ.bind(test_socket, "tcp://127.0.0.1:$test_port")
            ZMQ.close(test_socket)
            return test_port
        catch
            ZMQ.close(test_socket)
        end
    end
    return start_port
end

function validate_message_size(data::Vector{UInt8})
    if length(data) > MAX_MESSAGE_SIZE
        throw(ArgumentError("Message size $(length(data)) exceeds maximum allowed $MAX_MESSAGE_SIZE"))
    end
    return true
end

function start!(bridge::Bridge, cognitive_ctx)
    chat_port = CHAT_PORT
    metrics_port = METRICS_PORT
    
    apply_socket_options(bridge.router, bridge.chat_socket_opts)
    apply_socket_options(bridge.publisher, bridge.metrics_socket_opts)
    
    chat_bound = false
    metrics_bound = false
    
    for attempt in 1:ZMQ_MAX_RETRIES
        try
            if !chat_bound
                ZMQ.bind(bridge.router, "tcp://127.0.0.1:$chat_port")
                chat_bound = true
                @info "[ZMQ] Chat socket bound to port $chat_port" attempt=attempt
            end
        catch e
            if attempt < ZMQ_MAX_RETRIES
                delay = exponential_backoff(attempt)
                bridge.metrics.reconnect_attempts[] += 1
                @warn "[ZMQ] Chat port $chat_port in use, trying fallback..." error=e attempt=attempt delay=delay
                chat_port = find_available_port(chat_port + 1)
                sleep(delay)
            else
                @warn "[ZMQ] Failed to bind chat socket after $ZMQ_MAX_RETRIES attempts" error=e
                rethrow(e)
            end
        end
    end
    
    for attempt in 1:ZMQ_MAX_RETRIES
        try
            if !metrics_bound
                ZMQ.bind(bridge.publisher, "tcp://127.0.0.1:$metrics_port")
                metrics_bound = true
                @info "[ZMQ] Metrics socket bound to port $metrics_port" attempt=attempt
            end
        catch e
            if attempt < ZMQ_MAX_RETRIES
                delay = exponential_backoff(attempt)
                bridge.metrics.reconnect_attempts[] += 1
                @warn "[ZMQ] Metrics port $metrics_port in use, trying fallback..." error=e attempt=attempt delay=delay
                metrics_port = find_available_port(metrics_port + 1)
                sleep(delay)
            else
                @warn "[ZMQ] Failed to bind metrics socket after $ZMQ_MAX_RETRIES attempts" error=e
                rethrow(e)
            end
        end
    end
    
    bridge.running = true
    @info "ZMQ bridge online" chat=chat_port metrics=metrics_port
    
    # Set recv timeout to allow regular loop checks
    try
        ZMQ.setsockopt(bridge.router, Int, 18)  # ZMQ_RCVTIMEO = 18
    catch e
        @debug "Could not set socket timeout" error=e
    end
    
    Threads.@spawn begin
        while bridge.running && !bridge.shutdown_requested[]
            try
                if !can_execute(bridge.circuit_breaker)
                    sleep(0.5)
                    continue
                end
                
                if SHUTDOWN_FLAG[]
                    @info "[ZMQ] Shutdown flag received"
                    bridge.shutdown_requested[] = true
                    bridge.running = false
                    break
                end
                
                # Try non-blocking receive
                raw = try
                    ZMQ.recv(bridge.router)
                catch
                    # Timeout or no data - loop continues
                    continue
                end
                validate_message_size(Vector{UInt8}(raw))
                
                bridge.metrics.messages_received[] += 1
                bridge.metrics.bytes_received[] += length(raw)
                bridge.metrics.last_message_time[] = now()
                
                println("[ZMQ] raw_len=$(length(raw))")
                msg = ChatProtocol.parse_inbound(Vector{UInt8}(raw))
                msg === nothing && (println("[ZMQ] Failed to parse message"); continue)
                
                println("[HANDLE] Calling handle_message for $(msg.type)")
                handle_message!(bridge, msg, cognitive_ctx)
                println("[HANDLE] handle_message returned")
                flush(stdout)
                
                record_success(bridge.circuit_breaker)
            catch e
                bridge.metrics.errors[] += 1
                if e isa ArgumentError
                    @warn "[ZMQ] Message validation error" error=e
                else
                    bridge.running || break
                    println("[ZMQ] Error: $e")
                    @warn "ZMQ receive error" error=e
                end
                record_failure(bridge.circuit_breaker)
                sleep(0.1)
            end
        end
    end
    
    Threads.@spawn begin
        while bridge.running && !bridge.shutdown_requested[]
            try
                if SHUTDOWN_FLAG[] || bridge.shutdown_requested[]
                    @info "[ZMQ] Metrics loop shutdown"
                    bridge.shutdown_requested[] = true
                    bridge.running = false
                    break
                end
                
                publish_metrics!(bridge, cognitive_ctx)
            catch e
                @warn "Metrics publish error" error=e
                bridge.metrics.errors[] += 1
            end
            sleep(2.0)
        end
    end
    
    Threads.@spawn begin
        while bridge.running
            try
                put!(bridge.health_check_channel, true)
            catch
            end
            sleep(30.0)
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

    if msg.type == ChatProtocol.trade_message
        if cognitive_ctx !== nothing && hasproperty(cognitive_ctx, :perception)
            trade_data = JSON3.read(msg.content)
            success = get(trade_data, :success, false)
            predicted_conf = Float32(get(trade_data, :predicted_confidence, 0.5))
            actual_reward = Float32(get(trade_data, :actual_reward, 0.0))
            
            CognitiveRuntime._update_evolution_metrics!(
                cognitive_ctx.perception, 
                success, 
                predicted_conf, 
                actual_reward
            )
            
            @info "[ZMQ] Trade outcome processed" 
                success=success 
                predicted_conf=predicted_conf 
                actual_reward=actual_reward
                cascade_ema=cognitive_ctx.perception.cascade_ema
                cumulative_surprise=cognitive_ctx.perception.cumulative_surprise
            
            # Check if evolution should trigger
            if CognitiveRuntime.should_trigger_evolution(cognitive_ctx.perception)
                @warn "[ZMQ] Evolution trigger fired from trade outcome"
            end
        end
        return
    end

    content = "Processing your request through the cognitive cycle..."
    kernel_decision = "STOPPED"
    trust_level = cognitive_ctx !== nothing && hasproperty(cognitive_ctx, :trust_level) ?
                  string(cognitive_ctx.trust_level) : "TRUST_LIMITED"
    risk_score = Float32(0.0)
    proposal_id = ""
    
    kernel = cognitive_ctx !== nothing && hasproperty(cognitive_ctx, :kernel_state) ? 
             cognitive_ctx.kernel_state : nothing
    
    try
        if _has_supernano && SuperNanoEngine.GLOBAL_ENGINE.initialized
            content = SuperNanoEngine.execute_inference(
                SuperNanoEngine.GLOBAL_ENGINE,
                msg.content,
                Dict{Symbol,Any}()
            )
        elseif _has_local_llm_bridge && LocalLLMBridge.is_available()
            warden_reply = _has_sovereign_reasoning ? SovereignReasoning.ask_warden_blocking(msg.content) : nothing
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
    
    if cognitive_ctx !== nothing
        cognitive_ctx.cycle_count += 1
        cognitive_ctx.trust_level = kernel_decision == "APPROVED" ? :TRUST_HIGH : 
                                    kernel_decision == "DENIED" ? :TRUST_LOW : :TRUST_STANDARD
        
        if kernel !== nothing && hasproperty(kernel, :self_metrics)
            cognitive_ctx.consciousness_metrics = kernel.self_metrics
        end
        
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
    
    validate_message_size(Vector{UInt8}(payload))
    
    # ROUTER socket sends multipart: [routing_id][empty_delim][payload]
    # We send just the payload since we're using DEALER pattern (no explicit routing)
    ZMQ.send(bridge.router, payload)
    bridge.metrics.messages_sent[] += 1
    bridge.metrics.bytes_sent[] += sizeof(payload)
    println("[SEND] Done")
    flush(stdout)
end

function publish_metrics!(bridge::Bridge, ctx)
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
            
            if hasproperty(ctx, :consciousness_metrics) && ctx.consciousness_metrics !== nothing
                cm = ctx.consciousness_metrics
                phi = getproperty(cm, :phi, 0.5)
                mcai = getproperty(cm, :mcai, 0.5)
                gws = getproperty(cm, :gws, 0.5)
                wmc = getproperty(cm, :wmc, 0.5)
                bci = getproperty(cm, :bci, 0.5)
                tcs = getproperty(cm, :tcs, 0.5)
            end
            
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
    bridge.metrics.messages_sent[] += 1
end

function stop!(bridge::Bridge)
    @info "[ZMQ] Initiating graceful shutdown"
    bridge.shutdown_requested[] = true
    bridge.running = false
    
    for i in 1:10
        if !isopen(bridge.router) || !isopen(bridge.publisher)
            break
        end
        sleep(0.1)
    end
    
    try
        ZMQ.close(bridge.router)
    catch e
        @warn "[ZMQ] Error closing router socket" error=e
    end
    
    try
        ZMQ.close(bridge.publisher)
    catch e
        @warn "[ZMQ] Error closing publisher socket" error=e
    end
    
    try
        ZMQ.close(bridge.ctx)
    catch e
        @warn "[ZMQ] Error closing context" error=e
    end
    
    @info "[ZMQ] Bridge shutdown complete"
end

end