"""
AudioSensor — Audio input sensor for Itheris perception pipeline

Continuously monitors audio input using PortAudio and pushes Percepts into the shared
SensoryRingBuffer when significant sounds are detected (wake words,
sudden loud noises, etc.).
"""
module AudioSensor

using ..PerceptionStream
using PortAudio
using Statistics
using UUIDs, Dates

export start_audio_sensor!

const ENABLE_REAL_AUDIO = Ref{Bool}(true)  # Set to false for simulation mode

"""
    start_audio_sensor!(buf::SensoryRingBuffer,
                        wake_word::String,
                        world_ctx::Dict;
                        sample_rate::Int=16000,
                        chunk_size::Int=1600)

Start the audio sensor task. Runs indefinitely, pushing percepts into the buffer
when significant audio events are detected.

# Arguments
- `buf`: The shared sensory ring buffer
- `wake_word`: The wake word to detect (currently not used in simulation)
- `world_ctx`: World model context for salience scoring
- `sample_rate`: Audio sample rate (default 16000 Hz)
- `chunk_size`: Number of samples per chunk (default 1600 = 100ms)
"""
function start_audio_sensor!(buf::SensoryRingBuffer,
                             wake_word::String,
                             world_ctx::Dict;
                             sample_rate::Int=16000,
                             chunk_size::Int=1600)   # 100ms chunks

    Threads.@spawn begin
        @info "Audio sensor online" wake_word=wake_word sample_rate=sample_rate
        
        _audio_sensor_loop(buf, wake_word, world_ctx, sample_rate, chunk_size)
    end
end

function _audio_sensor_loop(buf::SensoryRingBuffer,
                            wake_word::String,
                            world_ctx::Dict,
                            sample_rate::Int,
                            chunk_size::Int)
    
    # RMS history for baseline calculation
    rms_history = Float32[]
    
    if ENABLE_REAL_AUDIO[]
        try
            @info "Audio sensor initializing PortAudio" sample_rate=sample_rate
            stream = PortAudioStream(1, 0; samplerate=sample_rate)
            @info "Audio sensor using real microphone" device=stream.source
            
            while true
                try
                    # Read audio chunk from microphone
                    chunk = read(stream, chunk_size)
                    rms = Float32(sqrt(mean(chunk .^ 2)))
                    
                    push!(rms_history, rms)
                    length(rms_history) > 100 && popfirst!(rms_history)

                    baseline = isempty(rms_history) ? rms : mean(rms_history)
                    deviation = rms / (baseline + 1e-6f0)

                    # Only push if above ambient noise floor
                    deviation < 1.5f0 && continue

                    payload = Dict{String,Any}(
                        "rms"       => Float64(rms),
                        "baseline"  => Float64(baseline),
                        "deviation" => Float64(deviation),
                        "value"     => Float64(rms),
                        "alert"     => deviation > 3.5f0,   # sudden loud sound
                    )

                    salience = score_salience(audio_mic, payload, world_ctx)
                    p = Percept(
                        id         = string(uuid4()),
                        source     = audio_mic,
                        priority   = deviation > 3.5f0 ? urgent : notable,
                        payload    = payload,
                        salience   = salience,
                        arrived_at = now(),
                        expires_at = now() + Second(5),
                    )
                    push_percept!(buf, p)
                    
                    deviation > 3.5f0 && @info "Audio alert detected" rms=rms deviation=deviation

                catch e
                    @warn "Audio sensor error in PortAudio loop" error=e
                    sleep(1)
                end
            end
        catch e
            @warn "PortAudio initialization failed, falling back to simulation" error=e
            ENABLE_REAL_AUDIO[] = false
            _simulated_audio_loop(buf, world_ctx, rms_history)
        end
    else
        _simulated_audio_loop(buf, world_ctx, rms_history)
    end
end

function _simulated_audio_loop(buf::SensoryRingBuffer, world_ctx::Dict, rms_history::Vector{Float32})
    @info "Audio sensor running in simulation mode"
    
    while true
        try
            sleep(0.1)  # 100ms interval
            
            # Simulate RMS with some variation
            base_rms = 0.05f0
            variation = rand(Float32) * 0.1f0
            rms = base_rms + variation
            
            push!(rms_history, rms)
            length(rms_history) > 100 && popfirst!(rms_history)

            baseline = isempty(rms_history) ? rms : mean(rms_history)
            deviation = rms / (baseline + 1e-6f0)

            deviation < 1.5f0 && continue

            payload = Dict{String,Any}(
                "rms"       => Float64(rms),
                "baseline"  => Float64(baseline),
                "deviation" => Float64(deviation),
                "value"     => Float64(rms),
                "alert"     => deviation > 3.5f0,
                "simulated" => true,
            )

            salience = score_salience(audio_mic, payload, world_ctx)
            p = Percept(
                id         = string(uuid4()),
                source     = audio_mic,
                priority   = deviation > 3.5f0 ? urgent : notable,
                payload    = payload,
                salience   = salience,
                arrived_at = now(),
                expires_at = now() + Second(5),
            )
            push_percept!(buf, p)

        catch e
            @warn "Audio sensor error (simulation)" error=e
            sleep(1)
        end
    end
end

end # module AudioSensor