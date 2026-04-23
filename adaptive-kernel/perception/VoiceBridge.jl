"""
VoiceBridge.jl - Julia interface to Python wake word bridge

Receives wake word detection events from Python voice_bridge.py via ZMQ
and converts them to Percepts for the perception stream.

Usage:
    1. Start Python voice_bridge: python3 gui/voice_bridge.py
    2. Initialize in run.jl:
       vl = VoiceBridge.VoiceListener()
       VoiceBridge.start_listening!(vl, ctx.sensory_buffer, ctx.world_ctx)
"""

module VoiceBridge

using ZMQ, JSON, UUIDs, Dates
using ..PerceptionStream

export VoiceListener, start_listening!, stop_listening!

const ZMQ_SUB_ADDRESS = "tcp://127.0.0.1:5557"

"""
    VoiceListener

ZMQ subscriber that listens for wake word events from the Python voice bridge.
"""
struct VoiceListener
    context::Union{Context, Nothing}
    socket::Union{Socket, Nothing}
    task::Ref{Union{Task, Nothing}}
    running::Ref{Bool}
end

"""
    VoiceListener()

Create a new VoiceListener. Connects to the Python voice bridge ZMQ socket.
"""
function VoiceListener()
    try
        ctx = Context()
        sock = Socket(ctx, SUB)
        set(sock, SUBSCRIBE, "")  # Subscribe to all messages
        connect(sock, ZMQ_SUB_ADDRESS)
        
        @info "VoiceListener connected to Python bridge at $(ZMQ_SUB_ADDRESS)"
        
        return VoiceListener(ctx, sock, Ref{Task}(nothing), Ref(false))
    catch e
        @warn "VoiceListener failed to connect, voice bridge may not be running" error=e
        return VoiceListener(nothing, nothing, Ref{Task}(nothing), Ref(false))
    end
end

"""
    start_listening!(vl::VoiceListener, buf::PerceptionStream.SensoryRingBuffer, world_ctx::Dict)

Start listening for wake word events in a background task. 
Converts detected wake words to high-priority Percepts.
"""
function start_listening!(vl::VoiceListener, buf::PerceptionStream.SensoryRingBuffer, world_ctx::Dict)
    if vl.socket === nothing
        @warn "VoiceListener: No socket available, cannot start listening"
        return nothing
    end
    
    vl.running[] = true
    
    vl.task[] = Threads.@spawn begin
        @info "VoiceListener: Background listener started"
        
        while vl.running[]
            try
                # Poll with timeout to allow checking running flag
                if isready(vl.socket)
                    msg = recv(vl.socket)
                    data = JSON.parse(String(msg))
                    
                    handle_voice_event(data, buf, world_ctx)
                else
                    sleep(0.05)  # 50ms polling interval
                end
                
            catch e
                if e isa InterruptException
                    @info "VoiceListener: Interrupted"
                    break
                end
                @debug "VoiceListener: Error processing message" error=e
                sleep(1)
            end
        end
        
        @info "VoiceListener: Background listener stopped"
    end
    
    @info "VoiceListener: Started listening for wake words"
    return vl.task[]
end

"""
    stop_listening!(vl::VoiceListener)

Stop the background listener and cleanup resources.
"""
function stop_listening!(vl::VoiceListener)
    vl.running[] = false
    
    if vl.task[] !== nothing
        try
            wait(vl.task[])
        catch
            # Task may already be done
        end
    end
    
    if vl.socket !== nothing
        try
            close(vl.socket)
        catch
        end
    end
    
    if vl.context !== nothing
        try
            close(vl.context)
        catch
        end
    end
    
    @info "VoiceListener: Stopped and cleaned up"
end

"""
    handle_voice_event(data, buf, world_ctx)

Process a voice event from the Python bridge and create a Percept.
"""
function handle_voice_event(data, buf::PerceptionStream.SensoryRingBuffer, world_ctx::Dict)
    event_type = get(data, :type, "unknown")
    
    if event_type == "wake_word"
        confidence = Float32(get(data, :confidence, 0.5))
        is_fallback = get(data, :fallback, false)
        
        # Create high-priority percept for wake word
        payload = Dict{String,Any}(
            "confidence" => Float64(confidence),
            "triggered_at" => get(data, :timestamp, time()),
            "value" => 1.0,  # Max value for wake word
            "baseline" => 0.0,
            "alert" => true,
            "wake_word" => get(data, :wake_word, "unknown"),
            "source" => is_fallback ? "audio_fallback" : "openwakeword"
        )
        
        # Calculate salience - wake words are very high priority
        salience = min(0.95f0, 0.8f0 + confidence * 0.15f0)
        
        p = PerceptionStream.Percept(
            id = string(uuid4()),
            source = PerceptionStream.audio_mic,
            priority = PerceptionStream.urgent,
            payload = payload,
            salience = salience,
            arrived_at = now(),
            expires_at = now() + Second(10)  # Wake word percepts last 10 seconds
        )
        
        PerceptionStream.push_percept!(buf, p)
        
        @info "VoiceBridge: Wake word percept created" 
            confidence=round(confidence, digits=2)
            salience=round(salience, digits=2)
            is_fallback=is_fallback
        
    else
        @debug "VoiceBridge: Unknown event type" type=event_type
    end
end

end # module VoiceBridge
