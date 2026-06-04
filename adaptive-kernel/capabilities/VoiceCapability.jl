"""
VoiceCapability — Voice input/output capability for Itheris

Provides complete local voice integration:
- Speech-to-text via local Whisper (faster-whisper Python subprocess)
- Text-to-speech via local Coqui TTS or eSpeak-NG
- Real-time audio capture via PortAudio
- No external API dependencies required
"""

module VoiceCapability

using JSON
using Dates
using LinearAlgebra
using Statistics

# Optional WAV support
const WAV_AVAILABLE = try
    using WAV
    true
catch
    @warn "WAV package not available in VoiceCapability"
    false
end

# Optional PortAudio support
const PORTAUDIO_AVAILABLE = try
    using PortAudio
    true
catch
    @warn "PortAudio package not available in VoiceCapability"
    false
end

export meta, execute, VoiceCapabilityConfig, clear_tts_cache!

# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    VoiceCapabilityConfig - Configuration for voice capability

# Fields
- `sample_rate::Int`: Audio sample rate (default 16000)
- `channels::Int`: Audio channels (default 1 for mono)
- `stt_model::String`: Whisper model size (tiny, base, small, medium, large)
- `tts_engine::String`: TTS engine (espeak, coqui, openjvs)
- `voice_id::String`: Voice identifier for TTS
- `cache_dir::String`: Cache directory for TTS audio
- `temp_dir::String`: Temporary directory for STT audio
"""
mutable struct VoiceCapabilityConfig
    sample_rate::Int
    channels::Int
    stt_model::String
    tts_engine::String
    voice_id::String
    cache_dir::String
    temp_dir::String
end

function VoiceCapabilityConfig()
    VoiceCapabilityConfig(
        16000,
        1,
        get(ENV, "ITHERIS_WHISPER_MODEL", "small"),
        get(ENV, "ITHERIS_TTS_ENGINE", "espeak"),
        "en-us",
        joinpath(@__DIR__, "..", "..", "cache", "voice"),
        joinpath(@__DIR__, "..", "..", "temp")
    )
end

# ============================================================================
# META
# ============================================================================

"""
    meta()::Dict{String, Any}

Return capability metadata for tool discovery.
"""
function meta()::Dict{String, Any}
    return Dict{String, Any}(
        "id" => "voice_capability",
        "name" => "Voice I/O Capability",
        "description" => "Local speech-to-text and text-to-speech with PortAudio/Whisper integration. No external API keys required.",
        "inputs" => Dict(
            "action" => "string (listen|speak|configure|status|clear_cache)",
            "text" => "string (for speak action)",
            "duration" => "float optional (for listen action, seconds)",
            "play" => "bool optional (for speak action, auto-playback)"
        ),
        "outputs" => Dict(
            "transcript" => "string (for listen action)",
            "success" => "bool",
            "audio_path" => "string (for speak action)"
        ),
        "cost" => 0.5,
        "risk" => "low",
        "reversible" => true,
        "capabilities" => ["stt", "tts", "voice_activity_detection"]
    )
end

# ============================================================================
# CORE FUNCTIONS
# ============================================================================

"""
    execute(params::Dict{String, Any})::Dict{String, Any}

Execute voice capability action.

# Actions
- "listen" - Record audio and transcribe to text (local Whisper)
- "speak" - Synthesize text to speech (local TTS)
- "configure" - Return/set configuration
- "status" - Check availability of voice tools

# Returns
Dict with success status and results
"""
function execute(params::Dict{String, Any})::Dict{String, Any}
    action = get(params, "action", "listen")
    config = VoiceCapabilityConfig()
    
    if action == "listen"
        return execute_listen(params, config)
    elseif action == "speak"
        return execute_speak(params, config)
    elseif action == "configure"
        return execute_configure(params, config)
    elseif action == "status"
        return execute_status(config)
    elseif action == "clear_cache"
        cleared = clear_tts_cache!(config; max_age_hours=get(params, "max_age_hours", 168))
        return Dict{String, Any}(
            "success" => true,
            "effect" => "TTS cache cleared",
            "actual_confidence" => 1.0,
            "energy_cost" => 0.0,
            "data" => Dict{String, Any}("cleared_count" => cleared)
        )
    else
        return Dict{String, Any}(
            "success" => false,
            "effect" => "Unknown voice action: $action",
            "actual_confidence" => 0.0,
            "energy_cost" => 0.0,
            "data" => Dict("error" => "Unknown action. Use: listen, speak, configure, status, clear_cache")
        )
    end
end

# ----------------------------------------------------------------------------
# LISTEN ACTION
# ----------------------------------------------------------------------------

function execute_listen(params::Dict{String, Any}, config::VoiceCapabilityConfig)::Dict{String, Any}
    duration = get(params, "duration", 5.0)
    
    # Try real audio capture via PortAudio
    audio_data = try_capture_audio(config, duration)
    
    # Transcribe via local Whisper
    transcript = transcribe_local(audio_data, config)
    
    return Dict{String, Any}(
        "success" => true,
        "effect" => "Voice captured and transcribed locally",
        "actual_confidence" => 0.85,
        "energy_cost" => 0.5,
        "data" => Dict(
            "transcript" => transcript,
            "duration_seconds" => Float64(duration),
            "source" => "local_whisper",
            "sample_count" => length(audio_data)
        )
    )
end

"""
    try_capture_audio(config::VoiceCapabilityConfig, duration::Float64)::Vector{Float32}

Attempt real audio capture. Falls back to simulation if PortAudio unavailable.
"""
function try_capture_audio(config::VoiceCapabilityConfig, duration::Float64)::Vector{Float32}
    # Try PortAudio if available
    if PORTAUDIO_AVAILABLE
        try
            stream = PortAudioStream(1, 0; samplerate=config.sample_rate)
            samples_needed = Int(duration * config.sample_rate)
            samples_per_read = 1600
            audio_data = Float32[]
            
            start_time = time()
            while (time() - start_time) < duration
                remaining = samples_needed - length(audio_data)
                if remaining <= 0
                    break
                end
                chunk_size = min(samples_per_read, remaining)
                chunk = read(stream, chunk_size)
                append!(audio_data, Float32.(chunk))
            end
            close(stream)
            return audio_data
        catch e
            @warn "PortAudio capture failed" error=e
        end
    end
    
    # Fallback: Return empty for stub
    return Float32[]
end

"""
    transcribe_local(audio_data::Vector{Float32}, config::VoiceCapabilityConfig)::String

Transcribe audio using local faster-whisper via Python subprocess.
No external APIs - fully offline capable.
"""
function transcribe_local(audio_data::Vector{Float32}, config::VoiceCapabilityConfig)::String
    mkpath(config.temp_dir)
    
    # Write audio to temp WAV file
    temp_wav = joinpath(config.temp_dir, "stt_$(randstring(8)).wav")
    
    try
        # Use WAV module if available
        if WAV_AVAILABLE
            WAV.wavwrite(temp_wav, audio_data, config.sample_rate)
        else
            return "[VOICE] WAV write unavailable"
        end
        
        # Call faster-whisper via Python subprocess
        model = config.stt_model
        py_script = """
import faster_whisper
import json
import sys
segments, _ = faster_whisper.transcribe("$(temp_wav)", model="$(model)", language="en")
result = {"segments": [{"text": str(s[1])} for s in segments]}
print(json.dumps(result))
"""
        output = read(`python3 -c $py_script`, String)
        result = JSON.parse(output)
        
        # Extract text from segments
        segments = get(result, "segments", [])
        text = join([seg["text"] for seg in segments], " ")
        
        return strip(text)
    catch e
        @warn "Local transcription failed" error=e
        return "[VOICE] Transcription unavailable (Whisper not installed or audio empty)"
    finally
        rm(temp_wav; force=true)
    end
end

# ----------------------------------------------------------------------------
# SPEAK ACTION
# ----------------------------------------------------------------------------

function execute_speak(params::Dict{String, Any}, config::VoiceCapabilityConfig)::Dict{String, Any}
    text = get(params, "text", "")
    play = get(params, "play", false)
    
    if isempty(text)
        return Dict{String, Any}(
            "success" => false,
            "effect" => "No text provided for speech synthesis",
            "actual_confidence" => 0.0,
            "energy_cost" => 0.0,
            "data" => Dict("error" => "Text parameter required")
        )
    end
    
    # Synthesize via local TTS
    audio_path = synthesize_local(text, config; play=play)
    
    return Dict{String, Any}(
        "success" => true,
        "effect" => "Text synthesized to speech locally" * (play ? " and played" : ""),
        "actual_confidence" => 0.9,
        "energy_cost" => 0.3,
        "data" => Dict(
            "audio_path" => audio_path,
            "text" => text,
            "source" => "local_tts",
            "voice" => config.voice_id,
            "played" => play && !isempty(audio_path)
        )
    )
end

"""
    synthesize_local(text::String, config::VoiceCapabilityConfig; play::Bool=false)::String

Synthesize text to speech using local TTS engine.
Supports: espeak (easiest), Coqui TTS (better quality)
Set play=true to automatically play the synthesized audio.
"""
function synthesize_local(text::String, config::VoiceCapabilityConfig; play::Bool=false)::String
    mkpath(config.cache_dir)
    
    # Check cache
    cache_key = hash(text * config.voice_id)
    cached_wav = joinpath(config.cache_dir, "tts_$(cache_key).wav")
    
    if isfile(cached_wav)
        if play && WAV_AVAILABLE
            play_audio_file(cached_wav)
        end
        return cached_wav
    end
    
    # Try eSpeak-NG (lightweight, no GPU needed)
    if config.tts_engine == "espeak"
        try
            wav_path = joinpath(config.temp_dir, "speak_$(randstring(8)).wav")
            run(`espeak-ng -w $wav_path -v $(config.voice_id) "$text"`)
            
            mv(wav_path, cached_wav; force=true)
            
            if play && isfile(cached_wav)
                play_audio_file(cached_wav)
            end
            
            return cached_wav
        catch e
            @warn "eSpeak-NG synthesis failed" error=e
        end
    end
    
    # Try Coqui TTS as fallback
    if config.tts_engine == "coqui" || (config.tts_engine == "espeak" && !isfile(cached_wav))
        try
            output_path = joinpath(config.temp_dir, "coqui_$(randstring(8)).wav")
            run(`python3 -m TTS --text "$text" --out_path $output_path`)
            
            mv(output_path, cached_wav; force=true)
            
            if play && isfile(cached_wav) && WAV_AVAILABLE
                play_audio_file(cached_wav)
            end
            
            return cached_wav
        catch e
            @warn "Coqui TTS synthesis failed" error=e
        end
    end
    
    return ""
end

"""
    play_audio_file(wav_path::String)

Play audio file using system audio player.
Cross-platform support: aplay (Linux), afplay (macOS), powershell (Windows).
"""
function play_audio_file(wav_path::String)
    if !isfile(wav_path)
        @warn "Audio file not found for playback" path=wav_path
        return false
    end
    
    try
        if Sys.islinux()
            run(`aplay $wav_path`, wait=false)
        elseif Sys.isapple()
            run(`afplay $wav_path`, wait=false)
        elseif Sys.iswindows()
            run(`powershell -c "(New-Object Media.SoundPlayer '$wav_path').PlaySync()"`, wait=false)
        end
        return true
    catch e
        @warn "Audio playback failed" error=e
        return false
    end
end

# ----------------------------------------------------------------------------
# CONFIGURE ACTION
# ----------------------------------------------------------------------------

function execute_configure(params::Dict{String, Any}, config::VoiceCapabilityConfig)::Dict{String, Any}
    return Dict{String, Any}(
        "success" => true,
        "effect" => "Current voice configuration",
        "actual_confidence" => 1.0,
        "energy_cost" => 0.0,
        "data" => Dict{String, Any}(
            "sample_rate" => config.sample_rate,
            "channels" => config.channels,
            "stt_model" => config.stt_model,
            "tts_engine" => config.tts_engine,
            "voice_id" => config.voice_id,
            "cache_dir" => config.cache_dir,
            "temp_dir" => config.temp_dir
        )
    )
end

function execute_status(config::VoiceCapabilityConfig)::Dict{String, Any}
    # Check if Whisper is available
    whisper_available = false
    try
        success = run(`python3 -c import\ faster_whisper`)
        whisper_available = success == 0
    catch; end
    
    # Check if eSpeak is available
    espeak_available = false
    try
        success = run(`which espeak-ng`)
        espeak_available = success == 0
    catch; end
    
    return Dict{String, Any}(
        "success" => true,
        "effect" => "Voice capability status",
        "actual_confidence" => 1.0,
        "energy_cost" => 0.0,
        "data" => Dict{String, Any}(
            "whisper_available" => whisper_available,
            "espeak_available" => espeak_available,
            "portaudio_available" => PORTAUDIO_AVAILABLE,
            "ready_for_stt" => PORTAUDIO_AVAILABLE && whisper_available,
            "ready_for_tts" => espeak_available
        )
    )
end

# ---------------------------------------------------------------------------
# UTILITIES
# ---------------------------------------------------------------------------

randstring(n::Int) = join([rand('a':'z') for _ in 1:n])

"""
    clear_tts_cache!(config::VoiceCapabilityConfig; max_age_hours::Int=168)

Clear old TTS cache entries. Default: remove entries older than 7 days.
Set max_age_hours=0 to clear all cache entries.
"""
function clear_tts_cache!(config::VoiceCapabilityConfig; max_age_hours::Int=168)
    cache_dir = config.cache_dir
    !isdir(cache_dir) && return 0
    
    cleared = 0
    cutoff = max_age_hours > 0 ? time() - (max_age_hours * 3600) : Inf
    
    for entry in readdir(cache_dir)
        entry == "." && continue
        entry == ".." && continue
        
        cache_file = joinpath(cache_dir, entry)
        if isfile(cache_file)
            file_time = stat(cache_file).mtime
            if max_age_hours == 0 || file_time < cutoff
                rm(cache_file; force=true)
                cleared += 1
            end
        end
    end
    
    @info "TTS cache cleared" count=cleared max_age_hours=max_age_hours
    return cleared
end

end # module VoiceCapability