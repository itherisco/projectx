# ui/VoiceLoop.jl
# Main voice-in / voice-out interaction loop.
# Handles:
#   - Microphone capture → Whisper transcription
#   - Brain response → TTS playback
#   - Conversational repair ("no", "stop", "that's wrong")
#   - Surfacing BrainOutput.reasoning to the user
#   - Graceful interrupt / correction handling
#
# SECURITY NOTE: Process termination uses Julia's kill() function. The 'kill' syscall
# must be allowed in the seccomp profile (see IsolationLayer.jl) to prevent SIGKILL
# from seccomp violations. Local-only policy is enforced via external host blocking.

module VoiceLoop

using HTTP, JSON, Dates, Base64

export VoiceSession, run_voice_loop!, speak, listen

# ─── Configuration ────────────────────────────────────────────────────────────

const TTS_URL            = "https://api.openai.com/v1/audio/speech"
const TTS_MODEL          = "tts-1"
const TTS_VOICE          = "nova"        # alloy|echo|fable|onyx|nova|shimmer
const SAMPLE_RATE        = 16_000
const FRAME_DURATION_MS  = 100
const SILENCE_THRESHOLD  = 0.01          # RMS below this = silence
const SILENCE_TIMEOUT_S  = 1.5          # seconds of silence to end utterance
const MAX_RECORD_S       = 30

# Repair triggers — user phrases that signal the last action/response was wrong
const REPAIR_TRIGGERS = [
    r"no[,.]?\s*(that'?s?\s*)?(not|wrong|incorrect)"i,
    r"stop[,.]?\s*(that|it|now)"i,
    r"cancel\s+(that|it|the\s+last)"i,
    r"that'?s?\s*(not\s+)?(right|correct|what\s+i\s+wanted)"i,
    r"undo\s+(that|it|the\s+last)"i,
    r"go\s+back"i,
    r"forget\s+(that|it)"i,
]

# Explain triggers — user wants to know why the system did something
const EXPLAIN_TRIGGERS = [
    r"why\s+did\s+you"i,
    r"what\s+made\s+you"i,
    r"explain\s+(that|your|what)"i,
    r"how\s+did\s+you\s+(decide|know|figure)"i,
    r"what('?s|\s+is)\s+your\s+reason"i,
]

# ─── Data Structures ──────────────────────────────────────────────────────────

mutable struct ConversationTurn
    speaker::Symbol          # :user or :assistant
    text::String
    reasoning::String        # populated for :assistant turns
    action_taken::String     # capability executed, if any
    timestamp::DateTime
end

mutable struct VoiceSession
    api_key::String
    turns::Vector{ConversationTurn}
    last_reasoning::String
    last_action::String
    is_speaking::Bool
    should_stop::Bool        # interrupt flag
    audio_device::String     # platform-specific device path
end

function VoiceSession(api_key::String; device::String = "default")
    VoiceSession(api_key, ConversationTurn[], "", "", false, false, device)
end

# ─── Audio I/O ────────────────────────────────────────────────────────────────

"""
Capture audio from microphone until SILENCE_TIMEOUT_S of silence.
Returns raw PCM bytes (16kHz, mono, 16-bit signed).
Uses `sox` (SoX) which is available on most Linux/macOS systems.
"""
function listen(session::VoiceSession)::Vector{UInt8}
    tmp_wav = tempname() * ".wav"
    try
        # SoX: record until 1.5s silence, max 30s, 16kHz mono 16-bit
        cmd = `sox -d -r $SAMPLE_RATE -c 1 -b 16 -e signed-integer $tmp_wav
               silence 1 0.1 $(SILENCE_THRESHOLD*100)%
                       1 $(SILENCE_TIMEOUT_S) $(SILENCE_THRESHOLD*100)%
               trim 0 $MAX_RECORD_S`

        proc = run(cmd; wait=false)
        # Listen for interrupt from UI thread
        for _ in 1:300  # max 30s
            process_running(proc) || break
            session.should_stop && (kill(proc); break)
            sleep(0.1)
        end
        process_running(proc) && kill(proc)

        isfile(tmp_wav) || return UInt8[]
        raw = read(tmp_wav)
        # Strip 44-byte WAV header to get raw PCM
        length(raw) > 44 ? raw[45:end] : UInt8[]
    catch e
        @warn "listen() failed: $e"
        UInt8[]
    finally
        isfile(tmp_wav) && rm(tmp_wav; force=true)
    end
end

"""
Convert text to speech via OpenAI TTS and play immediately.
Non-blocking: spawns aplay/afplay in background so UI stays responsive.
SECURITY: Only uses external TTS if explicitly enabled via ITHERIS_ENABLE_TTS=1.
"""
function speak(session::VoiceSession, text::String; block::Bool = false)
    isempty(text) && return
    session.is_speaking = true
    @async begin
        tmp_mp3 = tempname() * ".mp3"
        # SECURITY: Gate external API calls behind environment variable
        tts_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_TTS", "0")) in ["1", "true", "yes"]

        try
            if tts_enabled && !isempty(session.api_key)
                r = HTTP.post(
                    TTS_URL,
                    ["Authorization" => "Bearer $(session.api_key)",
                     "Content-Type"  => "application/json"],
                    JSON.json(Dict(
                        "model" => TTS_MODEL,
                        "voice" => TTS_VOICE,
                        "input" => text
                    ));
                    readtimeout=20
                )
                write(tmp_mp3, r.body)

                player = Sys.isapple() ? `afplay $tmp_mp3` :
                         Sys.iswindows() ? `powershell -c (New-Object Media.SoundPlayer "$tmp_mp3").PlaySync()` :
                         `mpg123 -q $tmp_mp3`

                proc = run(player; wait=false)
                while process_running(proc)
                    session.should_stop && (kill(proc); break)
                    sleep(0.05)
                end
            else
                # Fallback: print to terminal (local-only mode)
                @info "TTS disabled - printing to terminal"
                println("\n[Assistant]: $text\n")
            end
        catch e
            @warn "TTS failed: $e"
            # Fallback: print to terminal
            println("\n[Assistant]: $text\n")
        finally
            isfile(tmp_mp3) && rm(tmp_mp3; force=true)
            session.is_speaking = false
        end
    end
    block && while session.is_speaking; sleep(0.05); end
end

# ─── Repair Detection ─────────────────────────────────────────────────────────

function is_repair(text::String)::Bool
    any(r -> occursin(r, text), REPAIR_TRIGGERS)
end

function is_explain_request(text::String)::Bool
    any(r -> occursin(r, text), EXPLAIN_TRIGGERS)
end

"""
Handle conversational repair — undo last action if possible and apologize.
"""
function handle_repair!(session::VoiceSession, process_fn::Function)::String
    if !isempty(session.last_action)
        # Ask the kernel to reverse the last action
        undo_result = process_fn(Dict(
            "type"    => "undo",
            "action"  => session.last_action,
            "context" => "user indicated last action was incorrect"
        ))
        push!(session.turns, ConversationTurn(
            :assistant,
            "I've undone that. $undo_result",
            "User signaled repair; reversing last action.",
            "UNDO:$(session.last_action)",
            now()
        ))
        session.last_action = ""
        return "I've undone that. What would you like instead?"
    else
        return "Got it, I'll disregard that. What would you like to do?"
    end
end

"""
Surface the reasoning from the last assistant turn.
"""
function handle_explain(session::VoiceSession)::String
    if !isempty(session.last_reasoning)
        return "Here's my thinking: $(session.last_reasoning)"
    else
        return "I don't have a specific explanation for that — it was based on your request and the current context."
    end
end

# ─── Main Loop ────────────────────────────────────────────────────────────────

"""
Main voice interaction loop.

Arguments:
  session      - VoiceSession instance
  process_fn   - function(input::Dict) → (response::String, reasoning::String, action::String)
                 This is the bridge to the Itheris cognitive cycle.
  on_transcript - optional callback(text::String) for UI display

The loop runs until session.should_stop is set to true.
"""
function run_voice_loop!(
        session::VoiceSession,
        process_fn::Function;
        on_transcript = nothing,
        transcribe_fn = nothing)

    println("[VoiceLoop] Starting. Say something to begin. (Ctrl+C or set session.should_stop=true to exit)")
    speak(session, "Hello! I'm ready. How can I help you?"; block=true)

    while !session.should_stop
        # 1. Capture audio
        print("\r[Listening...]   ")
        pcm = listen(session)
        session.should_stop && break

        isempty(pcm) && continue

        # 2. Transcribe
        print("\r[Transcribing...] ")
        transcript = if transcribe_fn !== nothing
            transcribe_fn(pcm)
        else
            whisper_transcribe(session.api_key, pcm)
        end

        isempty(strip(transcript)) && continue

        println("\r[You]: $transcript                    ")
        on_transcript !== nothing && on_transcript(transcript)

        # Record user turn
        push!(session.turns, ConversationTurn(
            :user, transcript, "", "", now()
        ))

        # 3. Detect repair or explain intent before full processing
        response, reasoning, action = if is_repair(transcript)
            r = handle_repair!(session, process_fn)
            (r, "Conversational repair triggered by user.", "")
        elseif is_explain_request(transcript)
            r = handle_explain(session)
            (r, "User requested explanation of prior action.", "")
        else
            # 4. Full cognitive processing
            print("\r[Thinking...]     ")
            try
                result = process_fn(Dict(
                    "type"       => "utterance",
                    "text"       => transcript,
                    "history"    => last_n_turns(session, 6),
                    "timestamp"  => string(now())
                ))
                (get(result, "response", "I'm not sure how to respond."),
                 get(result, "reasoning", ""),
                 get(result, "action", ""))
            catch e
                @warn "Processing error: $e"
                ("I encountered an error processing that. Could you rephrase?",
                 "Error: $e", "")
            end
        end

        # 5. Update session state
        session.last_reasoning = reasoning
        session.last_action    = action

        push!(session.turns, ConversationTurn(
            :assistant, response, reasoning, action, now()
        ))

        # 6. Speak response
        println("\r[Assistant]: $response")
        !isempty(action) &&
            println("  [Action taken: $action]")
        speak(session, response)

        # Small pause between turns
        sleep(0.2)
    end

    speak(session, "Goodbye!"; block=true)
    println("\n[VoiceLoop] Session ended.")
end

# ─── Utilities ────────────────────────────────────────────────────────────────

function whisper_transcribe(api_key::String, pcm::Vector{UInt8})::String
    isempty(pcm) && return ""

    # SECURITY: Gate external API calls behind environment variable
    whisper_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_WHISPER", "0")) in ["1", "true", "yes"]
    isempty(api_key) && (whisper_enabled = false)

    if !whisper_enabled
        @info "Whisper disabled - returning empty string"
        return ""
    end

    tmp = tempname() * ".wav"
    try
        # Write minimal WAV
        open(tmp, "w") do f
            write(f, encode_wav(pcm))
        end
        form = HTTP.Form(Dict(
            "model" => "whisper-1",
            "file"  => open(tmp)
        ))
        r = HTTP.post(
            "https://api.openai.com/v1/audio/transcriptions",
            ["Authorization" => "Bearer $api_key"],
            form; readtimeout=15
        )
        get(JSON.parse(String(r.body)), "text", "")
    catch e
        @warn "Whisper error: $e"
        ""
    finally
        isfile(tmp) && rm(tmp; force=true)
    end
end

function last_n_turns(session::VoiceSession, n::Int)::Vector{Dict{String,String}}
    turns = session.turns[max(1, end-n+1):end]
    [Dict("speaker" => string(t.speaker), "text" => t.text) for t in turns]
end

function encode_wav(pcm::Vector{UInt8})::Vector{UInt8}
    sr   = SAMPLE_RATE
    nc   = 1
    bd   = 16
    br   = sr * nc * bd ÷ 8
    ba   = nc * bd ÷ 8
    ds   = length(pcm)
    cs   = 36 + ds
    buf  = UInt8[]
    append!(buf, b"RIFF"); append!(buf, reinterpret(UInt8, [UInt32(cs)]))
    append!(buf, b"WAVE"); append!(buf, b"fmt ")
    append!(buf, reinterpret(UInt8, [UInt32(16)]))
    append!(buf, reinterpret(UInt8, [UInt16(1), UInt16(nc)]))
    append!(buf, reinterpret(UInt8, [UInt32(sr), UInt32(br)]))
    append!(buf, reinterpret(UInt8, [UInt16(ba), UInt16(bd)]))
    append!(buf, b"data"); append!(buf, reinterpret(UInt8, [UInt32(ds)]))
    [buf; pcm]
end

# ─── Text-only fallback (no microphone) ──────────────────────────────────────

"""
Text-mode loop for development/testing without audio hardware.
"""
function run_text_loop!(session::VoiceSession, process_fn::Function)
    println("[TextLoop] Type messages. 'quit' to exit.\n")
    while !session.should_stop
        print("You: ")
        line = readline()
        (line == "quit" || session.should_stop) && break

        push!(session.turns, ConversationTurn(:user, line, "", "", now()))

        response, reasoning, action = if is_repair(line)
            r = handle_repair!(session, process_fn)
            (r, "Repair triggered.", "")
        elseif is_explain_request(line)
            r = handle_explain(session)
            (r, "Explain triggered.", "")
        else
            try
                result = process_fn(Dict(
                    "type"      => "utterance",
                    "text"      => line,
                    "history"   => last_n_turns(session, 6),
                    "timestamp" => string(now())
                ))
                (get(result, "response", ""),
                 get(result, "reasoning", ""),
                 get(result, "action", ""))
            catch e
                ("Error: $e", "", "")
            end
        end

        session.last_reasoning = reasoning
        session.last_action    = action
        push!(session.turns, ConversationTurn(
            :assistant, response, reasoning, action, now()))

        println("Assistant: $response")
        !isempty(reasoning) && println("  [Reasoning: $reasoning]")
        !isempty(action)    && println("  [Action: $action]")
        println()
    end
end

end # module VoiceLoop
