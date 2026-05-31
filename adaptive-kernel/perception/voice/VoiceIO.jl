"""
VoiceIO — Speech-to-Text and Text-to-Speech for Itheris

Provides voice input/output capabilities using:
- STT: OpenAI Whisper API or local Whisper
- TTS: ElevenLabs API with voice cloning support, or local eSpeak-NG
- Audio capture via PortAudio
- Voice Activity Detection (VAD)
"""

module VoiceIO

using HTTP
using JSON
using Base64
using Logging
using Dates
using LinearAlgebra

# Optional WAV and PortAudio support
const WAV_AVAILABLE = try
    using WAV
    true
catch e
    @warn "WAV package not available, audio file operations will be limited" error=e
    false
end

const PORTAUDIO_AVAILABLE = try
    using PortAudio
    true
catch e
    @warn "PortAudio package not available, real-time audio capture will be disabled" error=e
    false
end

export
    # Types
    VoiceConfig, STTResult, TTSResult, AudioBuffer,
    # Configuration
    VoiceProvider, STTProvider, TTSProvider,
    # STT
    transcribe_audio!, transcribe_file, transcribe_microphone,
    # TTS
    synthesize_speech!, speak_text, stream_speech,
    # Audio I/O
    start_recording, stop_recording, play_audio,
    # VAD
    detect_voice_activity, is_speaking,
    # Voice management
    list_voices, clone_voice, delete_voice

# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    VoiceProvider — Supported voice service providers
"""
@enum VoiceProvider begin
    whisper_openai      # OpenAI Whisper API
    whisper_local       # Local Whisper (faster-whisper)
    elevenlabs          # ElevenLabs TTS
    coqui_tts           # Coqui TTS (local)
    openai_tts          # OpenAI TTS
end

@enum STTProvider openai_whisper local_whisper
@enum TTSProvider elevenlabs_tts coqui_local openai_tts_provider

"""
    VoiceConfig — Configuration for voice I/O
"""
mutable struct VoiceConfig
    # STT Settings
    stt_provider::STTProvider
    stt_api_key::String
    stt_model::String
    stt_language::String
    stt_timeout::Float64
    
    # TTS Settings
    tts_provider::TTSProvider
    tts_api_key::String
    tts_voice_id::String
    tts_model::String
    tts_speed::Float64
    tts_stability::Float64
    tts_clarity::Float64
    
    # Audio Settings
    sample_rate::Int
    channels::Int
    chunk_duration_ms::Int
    vad_threshold::Float64
    vad_silence_duration_ms::Int
    
    # Paths
    cache_dir::String
    temp_dir::String
end

to_stt_provider(s::String) = s == "openai" ? openai_whisper : local_whisper

to_tts_provider(s::String) = begin
    s == "elevenlabs" && return elevenlabs_tts
    s == "coqui" && return coqui_local
    return openai_tts_provider
end

"""
    default_voice_config() -> VoiceConfig

Create default voice configuration from environment variables.
"""
function default_voice_config()::VoiceConfig
    VoiceConfig(
        # STT
        get(ENV, "STT_PROVIDER", "openai") |> to_stt_provider,
        get(ENV, "OPENAI_API_KEY", ""),
        get(ENV, "WHISPER_MODEL", "whisper-1"),
        get(ENV, "WHISPER_LANG", "en"),
        30.0,
        
        # TTS
        get(ENV, "TTS_PROVIDER", "elevenlabs") |> to_tts_provider,
        get(ENV, "ELEVENLABS_API_KEY", ""),
        get(ENV, "ELEVENLABS_VOICE_ID", "XB0fDUnXU5powFXDhCwa"),  # Default voice
        get(ENV, "ELEVENLABS_MODEL", "eleven_multilingual_v2"),
        1.0,
        0.5,
        0.5,
        
        # Audio
        16000,
        1,
        100,
        0.5,
        1000,
        
        # Paths
        joinpath(@__DIR__, "..", "..", "cache", "voice"),
        joinpath(@__DIR__, "..", "..", "temp")
    )
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    STTResult — Speech-to-Text transcription result
"""
struct STTResult
    text::String
    confidence::Float64
    language::String
    duration_seconds::Float64
    words::Vector{Dict{String,Any}}
    segments::Vector{Dict{String,Any}}
end

"""
    TTSResult — Text-to-Speech synthesis result
"""
struct TTSResult
    audio_data::Vector{Float32}
    sample_rate::Int
    duration_seconds::Float64
    voice_id::String
    cached::Bool
end

"""
    AudioBuffer — Audio capture buffer
"""
mutable struct AudioBuffer
    samples::Vector{Float32}
    sample_rate::Int
    channels::Int
    is_recording::Bool
    start_time::Union{DateTime,Nothing}
end

"""
    VoiceProfile — Voice configuration for TTS
"""
struct VoiceProfile
    id::String
    name::String
    description::String
    labels::Dict{String,String}
    preview_url::Union{String,Nothing}
    category::String
end

# ============================================================================
# STT - SPEECH TO TEXT
# ============================================================================

"""
    transcribe_audio!(config::VoiceConfig, audio_data::Vector{Float32}) -> STTResult

Transcribe audio data using configured STT provider.
"""
function transcribe_audio!(config::VoiceConfig, audio_data::Vector{Float32})::STTResult
    # Convert to WAV bytes
    io = IOBuffer()
    WAV.wavwrite(io, audio_data, config.sample_rate, nbits=16)
    audio_bytes = take!(io)
    
    if config.stt_provider == openai_whisper
        return transcribe_openai(config, audio_bytes)
    else
        return transcribe_local_whisper(config, audio_bytes)
    end
end

"""
    transcribe_file(config::VoiceConfig, filepath::String) -> STTResult

Transcribe audio file.
"""
function transcribe_file(config::VoiceConfig, filepath::String)::STTResult
    audio_data, sr = WAV.wavread(filepath)
    # Convert to mono if stereo
    if ndims(audio_data) == 2
        audio_data = vec(mean(audio_data, dims=2))
    end
    # Resample if needed (simplified - real implementation would use proper resampling)
    if sr != config.sample_rate
        audio_data = resample_simple(audio_data, sr, config.sample_rate)
    end
    
    transcribe_audio!(config, Float32.(audio_data))
end

"""
    transcribe_openai(config::VoiceConfig, audio_bytes::Vector{UInt8}) -> STTResult
"""
function transcribe_openai(config::VoiceConfig, audio_bytes::Vector{UInt8})::STTResult
    # SECURITY: Gate external API calls behind environment variable
    whisper_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_WHISPER", "0")) in ["1", "true", "yes"]
    isempty(config.stt_api_key) && (whisper_enabled = false)
    
    if !whisper_enabled
        @info "Whisper disabled - returning empty result"
        return STTResult("", 0.0, config.stt_language, 0.0, Dict{String,Any}[], Dict{String,Any}[])
    end
    
    url = "https://api.openai.com/v1/audio/transcriptions"
    
    # Build multipart form
    boundary = "----WebKitFormBoundary" * randstring(16)
    
    body = IOBuffer()
    write(body, "--$boundary\r\n")
    write(body, "Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n")
    write(body, "Content-Type: audio/wav\r\n\r\n")
    write(body, audio_bytes)
    write(body, "\r\n--$boundary\r\n")
    write(body, "Content-Disposition: form-data; name=\"model\"\r\n\r\n")
    write(body, config.stt_model)
    write(body, "\r\n--$boundary\r\n")
    write(body, "Content-Disposition: form-data; name=\"language\"\r\n\r\n")
    write(body, config.stt_language)
    write(body, "\r\n--$boundary\r\n")
    write(body, "Content-Disposition: form-data; name=\"response_format\"\r\n\r\n")
    write(body, "verbose_json")
    write(body, "\r\n--$boundary--\r\n")
    
    headers = [
        "Authorization" => "Bearer $(config.stt_api_key)",
        "Content-Type" => "multipart/form-data; boundary=$boundary"
    ]
    
    try
        response = HTTP.post(url, headers, take!(body); timeout=config.stt_timeout)
        result = JSON.parse(String(response.body))
        
        return STTResult(
            get(result, "text", ""),
            get(result, "confidence", 0.0),
            get(result, "language", config.stt_language),
            get(result, "duration", 0.0),
            get(result, "words", Dict{String,Any}[]),
            get(result, "segments", Dict{String,Any}[])
        )
    catch e
        @error "OpenAI transcription failed" error=e
        rethrow(e)
    end
end

"""
    transcribe_local_whisper(config::VoiceConfig, audio_bytes::Vector{UInt8}) -> STTResult

Transcribe using local faster-whisper (requires Python subprocess).
"""
function transcribe_local_whisper(config::VoiceConfig, audio_bytes::Vector{UInt8})::STTResult
    # Write to temp file
    temp_path = joinpath(config.temp_dir, "stt_$(randstring(8)).wav")
    mkpath(dirname(temp_path))
    write(temp_path, audio_bytes)
    
    try
        # Call faster-whisper via Python subprocess
        cmd = `python3 -m faster_whisper $(temp_path) --model small --language $(config.stt_language) --output_json`
        output = read(cmd, String)
        result = JSON.parse(output)
        
        text = join([seg["text"] for seg in get(result, "segments", [])], " ")
        
        return STTResult(
            text,
            mean([seg["avg_logprob"] for seg in get(result, "segments", [])], init=0.0),
            get(result, "language", config.stt_language),
            get(result, "duration", 0.0),
            Dict{String,Any}[],
            get(result, "segments", Dict{String,Any}[])
        )
    catch e
        @error "Local whisper transcription failed" error=e
        # Return empty result instead of falling back to OpenAI (security policy)
        @warn "STT failed - returning empty result per security policy"
        return STTResult("", 0.0, config.stt_language, 0.0, Dict{String,Any}[], Dict{String,Any}[])
    finally
        rm(temp_path; force=true)
    end
end

# ============================================================================
# TTS - TEXT TO SPEECH
# ============================================================================

"""
    synthesize_speech!(config::VoiceConfig, text::String; 
                       voice_id::Union{String,Nothing}=nothing) -> TTSResult

Synthesize speech from text.
"""
function synthesize_speech!(config::VoiceConfig, text::String;
                            voice_id::Union{String,Nothing}=nothing)::TTSResult
    actual_voice_id = something(voice_id, config.tts_voice_id)
    
    # Check cache
    cache_key = hash(text * actual_voice_id)
    cached_path = joinpath(config.cache_dir, "tts_$(cache_key).wav")
    
    if isfile(cached_path)
        audio_data, sr = WAV.wavread(cached_path)
        return TTSResult(
            Float32.(vec(audio_data)),
            Int(sr),
            length(audio_data) / sr,
            actual_voice_id,
            true
        )
    end
    
    result = if config.tts_provider == elevenlabs_tts
        synthesize_elevenlabs(config, text, actual_voice_id)
    elseif config.tts_provider == coqui_local
        synthesize_coqui(config, text)
    else
        synthesize_openai(config, text)
    end
    
    # Cache result
    mkpath(dirname(cached_path))
    WAV.wavwrite(cached_path, result.audio_data, result.sample_rate)
    
    return result
end

"""
    speak_text(config::VoiceConfig, text::String; play::Bool=true) -> TTSResult

Synthesize and optionally play text immediately.
"""
function speak_text(config::VoiceConfig, text::String; play::Bool=true)::TTSResult
    result = synthesize_speech!(config, text)
    
    if play
        play_audio(result.audio_data, result.sample_rate)
    end
    
    result
end

"""
    synthesize_elevenlabs(config::VoiceConfig, text::String, voice_id::String) -> TTSResult
"""
function synthesize_elevenlabs(config::VoiceConfig, text::String, voice_id::String)::TTSResult
    # SECURITY: Gate external API calls behind environment variable
    tts_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_TTS", "0")) in ["1", "true", "yes"]
    isempty(config.tts_api_key) && (tts_enabled = false)

    if !tts_enabled
        @info "ElevenLabs TTS disabled - returning empty result"
        return TTSResult(Float32[], 24000, 0.0, "elevenlabs_disabled", true)
    end

    url = "https://api.elevenlabs.io/v1/text-to-speech/$(voice_id)/stream"
    
    headers = [
        "xi-api-key" => config.tts_api_key,
        "Content-Type" => "application/json"
    ]
    
    body = JSON.json(Dict(
        "text" => text,
        "model_id" => config.tts_model,
        "voice_settings" => Dict(
            "stability" => config.tts_stability,
            "similarity_boost" => config.tts_clarity,
            "speed" => config.tts_speed
        )
    ))
    
    try
        response = HTTP.post(url, headers, body; timeout=30.0)
        audio_bytes = response.body
        
        # Decode MP3 to WAV (simplified - real implementation would use proper MP3 decoder)
        # For now, return as-is and assume downstream handles it
        audio_data = decode_mp3_simple(audio_bytes)
        
        return TTSResult(
            audio_data,
            24000,  # ElevenLabs default
            length(audio_data) / 24000,
            voice_id,
            false
        )
    catch e
        @error "ElevenLabs synthesis failed" error=e
        rethrow(e)
    end
end

"""
    synthesize_openai(config::VoiceConfig, text::String) -> TTSResult
"""
function synthesize_openai(config::VoiceConfig, text::String)::TTSResult
    # SECURITY: Gate external API calls behind environment variable
    openai_tts_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_TTS", "0")) in ["1", "true", "yes"]
    isempty(config.stt_api_key) && (openai_tts_enabled = false)

    if !openai_tts_enabled
        @info "OpenAI TTS disabled - returning empty result"
        return TTSResult(Float32[], 24000, 0.0, "openai_tts_disabled", true)
    end

    url = "https://api.openai.com/v1/audio/speech"
    
    headers = [
        "Authorization" => "Bearer $(config.stt_api_key)",
        "Content-Type" => "application/json"
    ]
    
    body = JSON.json(Dict(
        "model" => "tts-1",
        "input" => text,
        "voice" => "alloy",
        "speed" => config.tts_speed
    ))
    
    try
        response = HTTP.post(url, headers, body; timeout=30.0)
        audio_data = decode_mp3_simple(response.body)
        
        return TTSResult(
            audio_data,
            24000,
            length(audio_data) / 24000,
            "openai_alloy",
            false
        )
    catch e
        @error "OpenAI TTS failed" error=e
        rethrow(e)
    end
end

"""
    synthesize_coqui(config::VoiceConfig, text::String) -> TTSResult

Synthesize using local Coqui TTS.
"""
function synthesize_coqui(config::VoiceConfig, text::String)::TTSResult
    # SECURITY: Skip in offline mode - no fallback to external APIs
    tts_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_TTS", "0")) in ["1", "true", "yes"]
    
    if !tts_enabled
        @info "TTS disabled - returning empty result"
        return TTSResult(Float32[], 24000, 0.0, "coqui_disabled", true)
    end

    output_path = joinpath(config.temp_dir, "coqui_$(randstring(8)).wav")
    
    try
        cmd = `python3 -m TTS --text $(text) --out_path $(output_path)`
        run(cmd)
        
        audio_data, sr = WAV.wavread(output_path)
        
        return TTSResult(
            Float32.(vec(audio_data)),
            Int(sr),
            length(audio_data) / sr,
            "coqui_default",
            false
        )
    catch e
        @error "Coqui TTS failed" error=e
        # SECURITY: Return empty result instead of falling back to ElevenLabs
        @warn "TTS failed - returning empty result per local-only policy"
        return TTSResult(Float32[], 24000, 0.0, "coqui_failed", false)
    finally
        rm(output_path; force=true)
    end
end

# ============================================================================
# AUDIO I/O
# ============================================================================

"""
    start_recording(;sample_rate::Int=16000, channels::Int=1) -> AudioBuffer

Start recording from microphone using PortAudio.
Falls back to simulation mode if PortAudio unavailable.
"""
function start_recording(;sample_rate::Int=16000, channels::Int=1)::AudioBuffer
    # Try PortAudio for real audio capture
    if WAV_AVAILABLE
        try
            using PortAudio
            pa_stream = nothing
            try
                pa_stream = PortAudio.PortAudioStream(channels, 0; samplerate=sample_rate)
                @info "Recording started via PortAudio" sample_rate=sample_rate channels=channels
                
                # Spawn background task to continuously read audio
                buffer = AudioBuffer(
                    Float32[],
                    sample_rate,
                    channels,
                    true,
                    now()
                )
                
                task = Threads.@spawn begin
                    while buffer.is_recording
                        try
                            chunk = read(pa_stream, 1600)  # 100ms chunks
                            append!(buffer.samples, Float32.(chunk))
                            sleep(0.1)
                        catch e
                            @warn "Audio capture error" error=e
                            break
                        end
                    end
                    close(pa_stream)
                end
                buffer
            catch e
                @warn "PortAudio not available, using simulation mode" error=e
            end
        catch
            # PortAudio not available, use stub
        end
    end
    
    # Stub fallback
    buffer = AudioBuffer(
        Float32[],
        sample_rate,
        channels,
        true,
        now()
    )
    
    @info "Recording started (stub - PortAudio integration recommended)"
    buffer
end

"""
    stop_recording(buffer::AudioBuffer) -> Vector{Float32}

Stop recording and return captured audio.
"""
function stop_recording(buffer::AudioBuffer)::Vector{Float32}
    buffer.is_recording = false
    @info "Recording stopped" samples=length(buffer.samples) duration=length(buffer.samples)/buffer.sample_rate
    return buffer.samples
end

"""
    play_audio(audio_data::Vector{Float32}, sample_rate::Int=16000)

Play audio through speakers.
"""
function play_audio(audio_data::Vector{Float32}, sample_rate::Int=16000)
    # Stub - real implementation would use PortAudio.jl
    # Write to temp file and use system player as fallback
    
    temp_path = tempname() * ".wav"
    WAV.wavwrite(temp_path, audio_data, sample_rate)
    
    try
        if Sys.islinux()
            run(`aplay $temp_path`, wait=false)
        elseif Sys.isapple()
            run(`afplay $temp_path`, wait=false)
        elseif Sys.iswindows()
            # Use PowerShell to play audio on Windows
            run(`powershell -c "(New-Object Media.SoundPlayer '$temp_path').PlaySync()"`, wait=false)
        end
    catch e
        @warn "Audio playback failed" error=e
    finally
        # Clean up after reasonable delay
        @async begin
            sleep(length(audio_data) / sample_rate + 1)
            rm(temp_path; force=true)
        end
    end
end

"""
    stream_speech(config::VoiceConfig, text_iterator)

Stream TTS from an iterator of text chunks.
"""
function stream_speech(config::VoiceConfig, text_iterator)
    # Accumulate text until sentence boundary, then synthesize
    buffer = ""
    
    for chunk in text_iterator
        buffer *= chunk
        
        # Check for sentence boundaries
        if occursin(r"[.!?]\s*$", buffer) || length(buffer) > 100
            if !isempty(strip(buffer))
                result = synthesize_speech!(config, buffer)
                play_audio(result.audio_data, result.sample_rate)
            end
            buffer = ""
        end
    end
    
    # Play any remaining text
    if !isempty(strip(buffer))
        result = synthesize_speech!(config, buffer)
        play_audio(result.audio_data, result.sample_rate)
    end
end

# ============================================================================
# VAD - VOICE ACTIVITY DETECTION
# ============================================================================

"""
    detect_voice_activity(audio_chunk::Vector{Float32}, threshold::Float64=0.5) -> Bool

Simple energy-based VAD.
"""
function detect_voice_activity(audio_chunk::Vector{Float32}, threshold::Float64=0.5)::Bool
    # Calculate RMS energy
    rms = sqrt(mean(audio_chunk.^2))
    
    # Normalize to 0-1 range (assuming 16-bit audio equivalent)
    normalized_energy = min(rms / 0.3, 1.0)
    
    return normalized_energy > threshold
end

"""
    is_speaking(buffer::AudioBuffer; lookback_seconds::Float64=0.5) -> Bool

Check if user is currently speaking based on recent audio.
"""
function is_speaking(buffer::AudioBuffer; lookback_seconds::Float64=0.5)::Bool
    !buffer.is_recording && return false
    
    lookback_samples = Int(lookback_seconds * buffer.sample_rate)
    start_idx = max(1, length(buffer.samples) - lookback_samples)
    
    recent_audio = buffer.samples[start_idx:end]
    
    detect_voice_activity(recent_audio, 0.3)  # Lower threshold for continuous detection
end

"""
    transcribe_microphone(config::VoiceConfig; max_duration_seconds::Float64=30.0,
                         silence_timeout_seconds::Float64=2.0) -> STTResult

Record from microphone and transcribe when user stops speaking.
"""
function transcribe_microphone(config::VoiceConfig; max_duration_seconds::Float64=30.0,
                               silence_timeout_seconds::Float64=2.0)::STTResult
    buffer = start_recording(sample_rate=config.sample_rate)
    
    silence_start = nothing
    start_time = now()
    
    try
        while true
            elapsed = (now() - start_time).value / 1000  # milliseconds to seconds
            elapsed > max_duration_seconds && break
            
            # Check for speech
            if is_speaking(buffer, lookback_seconds=0.5)
                silence_start = nothing
            else
                if silence_start === nothing
                    silence_start = now()
                else
                    silence_duration = (now() - silence_start).value / 1000
                    if silence_duration > silence_timeout_seconds * 1000
                        break  # User stopped speaking
                    end
                end
            end
            
            sleep(0.1)
        end
        
        audio_data = stop_recording(buffer)
        transcribe_audio!(config, audio_data)
        
    catch e
        buffer.is_recording = false
        rethrow(e)
    end
end

# ============================================================================
# VOICE MANAGEMENT (ElevenLabs)
# ============================================================================

"""
    list_voices(config::VoiceConfig) -> Vector{VoiceProfile}

List available voices from ElevenLabs.
"""
function list_voices(config::VoiceConfig)::Vector{VoiceProfile}
    isempty(config.tts_api_key) && error("ElevenLabs API key not configured")
    
    url = "https://api.elevenlabs.io/v1/voices"
    headers = ["xi-api-key" => config.tts_api_key]
    
    try
        response = HTTP.get(url, headers; timeout=10.0)
        result = JSON.parse(String(response.body))
        
        voices = VoiceProfile[]
        for v in get(result, "voices", [])
            push!(voices, VoiceProfile(
                get(v, "voice_id", ""),
                get(v, "name", ""),
                get(v, "description", ""),
                get(v, "labels", Dict{String,String}()),
                get(v, "preview_url", nothing),
                get(v, "category", "premade")
            ))
        end
        
        return voices
    catch e
        @error "Failed to list voices" error=e
        return VoiceProfile[]
    end
end

"""
    clone_voice(config::VoiceConfig, name::String, audio_files::Vector{String};
                description::String="") -> String

Clone a voice from audio samples (ElevenLabs).
"""
function clone_voice(config::VoiceConfig, name::String, audio_files::Vector{String};
                     description::String="")::String
    isempty(config.tts_api_key) && error("ElevenLabs API key not configured")
    
    url = "https://api.elevenlabs.io/v1/voices/add"
    headers = ["xi-api-key" => config.tts_api_key]
    
    # Build multipart form with audio files
    boundary = "----WebKitFormBoundary" * randstring(16)
    
    body = IOBuffer()
    
    # Name
    write(body, "--$boundary\r\n")
    write(body, "Content-Disposition: form-data; name=\"name\"\r\n\r\n")
    write(body, name)
    write(body, "\r\n--$boundary\r\n")
    
    # Description
    if !isempty(description)
        write(body, "Content-Disposition: form-data; name=\"description\"\r\n\r\n")
        write(body, description)
        write(body, "\r\n--$boundary\r\n")
    end
    
    # Audio files
    for filepath in audio_files
        filename = basename(filepath)
        audio_bytes = read(filepath)
        
        write(body, "Content-Disposition: form-data; name=\"files\"; filename=\"$filename\"\r\n")
        write(body, "Content-Type: audio/wav\r\n\r\n")
        write(body, audio_bytes)
        write(body, "\r\n--$boundary\r\n")
    end
    
    write(body, "--")
    
    full_headers = [
        "xi-api-key" => config.tts_api_key,
        "Content-Type" => "multipart/form-data; boundary=$boundary"
    ]
    
    try
        response = HTTP.post(url, full_headers, take!(body); timeout=60.0)
        result = JSON.parse(String(response.body))
        
        voice_id = get(result, "voice_id", "")
        @info "Voice cloned successfully" name=name voice_id=voice_id
        
        return voice_id
    catch e
        @error "Voice cloning failed" error=e
        rethrow(e)
    end
end

"""
    delete_voice(config::VoiceConfig, voice_id::String) -> Bool

Delete a cloned voice.
"""
function delete_voice(config::VoiceConfig, voice_id::String)::Bool
    isempty(config.tts_api_key) && error("ElevenLabs API key not configured")
    
    url = "https://api.elevenlabs.io/v1/voices/$(voice_id)"
    headers = ["xi-api-key" => config.tts_api_key]
    
    try
        HTTP.delete(url, headers; timeout=10.0)
        @info "Voice deleted" voice_id=voice_id
        return true
    catch e
        @error "Failed to delete voice" error=e
        return false
    end
end

# ============================================================================
# UTILITIES
# ============================================================================

function resample_simple(audio::Vector{Float32}, from_sr::Int, to_sr::Int)::Vector{Float32}
    ratio = to_sr / from_sr
    new_length = Int(ceil(length(audio) * ratio))
    result = Vector{Float32}(undef, new_length)
    
    for i in 1:new_length
        src_idx = (i - 1) / ratio + 1
        idx_floor = floor(Int, src_idx)
        idx_ceil = min(idx_floor + 1, length(audio))
        frac = src_idx - idx_floor
        
        result[i] = audio[idx_floor] * (1 - frac) + audio[idx_ceil] * frac
    end
    
    result
end

function decode_mp3_simple(mp3_bytes::Vector{UInt8})::Vector{Float32}
    # Simplified MP3 decoder - real implementation would use MP3.jl or similar
    # For now, return zeros as placeholder
    @warn "MP3 decoding not fully implemented - using placeholder"
    
    # Estimate duration (rough heuristic)
    estimated_samples = Int(length(mp3_bytes) * 8)  # Very rough estimate
    return zeros(Float32, min(estimated_samples, 48000))  # Cap at 1 second @ 48kHz
end

randstring(n::Int) = join([rand('a':'z') for _ in 1:n])

end # module VoiceIO
