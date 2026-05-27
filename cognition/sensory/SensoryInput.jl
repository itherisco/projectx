# cognition/sensory/SensoryInput.jl
# Wires real audio (Whisper API) and visual (CLIP-compatible) inputs
# into the 12-dimensional SensorySnapshot expected by the Itheris brain.
#
# Dimension map for SensorySnapshot (all values normalized to [0.0, 1.0]):
#   1:  speech_energy       - RMS amplitude of current audio frame
#   2:  speech_clarity      - ASR confidence score from Whisper
#   3:  novelty_audio       - cosine distance from previous audio embedding
#   4:  visual_activity     - mean absolute pixel delta between frames
#   5:  visual_salience     - fraction of frame flagged as salient by vision model
#   6:  novelty_visual      - cosine distance from previous visual embedding
#   7:  cpu_load            - normalized system CPU usage [0,1]
#   8:  memory_pressure     - normalized system RAM usage [0,1]
#   9:  io_wait             - normalized disk I/O wait fraction
#  10:  time_of_day         - hour/23 (0 = midnight, 1 = 23:00)
#  11:  interaction_recency - 1/(1 + seconds_since_last_user_input)
#  12:  emotional_valence   - carry-through from AffectiveState (read-only here)

module SensoryInput

using HTTP, JSON, Dates, Statistics, Base64

export SensorySnapshot, SensoryInputPipeline
export capture_snapshot!, transcribe_audio, encode_visual_frame

# ─── Constants ────────────────────────────────────────────────────────────────

const WHISPER_API_URL  = "https://api.openai.com/v1/audio/transcriptions"
const WHISPER_MODEL    = "whisper-1"
const SNAPSHOT_DIMS    = 12
const AUDIO_SAMPLE_RATE = 16_000   # Hz expected by Whisper
const MAX_AUDIO_SECONDS = 30

# ─── Data Structures ──────────────────────────────────────────────────────────

"""
12-dimensional bounded perception vector.
All values guaranteed in [0.0, 1.0].
"""
struct SensorySnapshot
    features::NTuple{SNAPSHOT_DIMS, Float32}
    transcript::String          # raw ASR text (empty if no speech detected)
    visual_description::String  # caption or object list from vision model
    timestamp::DateTime
    confidence::Float32         # overall snapshot confidence [0,1]
end

"""
Mutable pipeline state — holds previous embeddings for novelty computation.
"""
mutable struct SensoryInputPipeline
    api_key::String
    prev_audio_embedding::Vector{Float32}
    prev_visual_embedding::Vector{Float32}
    last_interaction::DateTime
    last_emotional_valence::Float32   # injected from AffectiveState
    enabled_modalities::Set{Symbol}   # :audio, :visual, :system
end

function SensoryInputPipeline(api_key::String;
        modalities::Set{Symbol} = Set([:audio, :visual, :system]))
    SensoryInputPipeline(
        api_key,
        zeros(Float32, 512),   # placeholder embedding size
        zeros(Float32, 512),
        now() - Second(9999),
        0.5f0,
        modalities
    )
end

# ─── Audio Processing ─────────────────────────────────────────────────────────

"""
Call Whisper API with raw PCM bytes (16kHz, mono, 16-bit).
Returns (transcript, confidence, energy, embedding_proxy).
SECURITY: Only uses external Whisper API if explicitly enabled via ITHERIS_ENABLE_WHISPER=1.
"""
function transcribe_audio(pipeline::SensoryInputPipeline,
                           pcm_bytes::Vector{UInt8})::NamedTuple
    isempty(pcm_bytes) && return (
        transcript="", confidence=0.0f0, energy=0.0f0,
        embedding=zeros(Float32, 512)
    )

    # Compute RMS energy (normalized)
    samples = reinterpret(Int16, pcm_bytes)
    rms = sqrt(mean(Float64.(samples) .^ 2)) / 32768.0
    energy = clamp(Float32(rms * 10.0), 0.0f0, 1.0f0)  # scale to [0,1]

    # Skip API call if nearly silent
    energy < 0.02f0 && return (
        transcript="", confidence=0.0f0, energy=energy,
        embedding=zeros(Float32, 512)
    )

    # SECURITY: Gate external API calls behind environment variable
    whisper_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_WHISPER", "0")) in ["1", "true", "yes"]
    if !whisper_enabled || isempty(pipeline.api_key)
        return (transcript="", confidence=0.0f0, energy=energy,
                embedding=zeros(Float32, 512))
    end

    # Encode as WAV for Whisper (minimal WAV header)
    wav_bytes = encode_wav(pcm_bytes, AUDIO_SAMPLE_RATE)
    b64 = base64encode(wav_bytes)

    try
        resp = HTTP.post(
            WHISPER_API_URL,
            ["Authorization" => "Bearer $(pipeline.api_key)",
             "Content-Type"  => "application/json"],
            JSON.json(Dict(
                "model"           => WHISPER_MODEL,
                "file"            => b64,
                "response_format" => "verbose_json",
                "language"        => "en"
            ));
            readtimeout=10
        )

        body = JSON.parse(String(resp.body))
        transcript = get(body, "text", "")

        # Whisper verbose_json includes per-segment confidence (avg_logprob)
        segs = get(body, "segments", [])
        confidence = if isempty(segs)
            0.5f0
        else
            avg_lp = mean([get(s, "avg_logprob", -1.0) for s in segs])
            Float32(clamp(exp(avg_lp), 0.0, 1.0))
        end

        # Proxy embedding: bag-of-words hash projected to 512D
        embedding = text_to_proxy_embedding(transcript)

        return (transcript=transcript, confidence=confidence,
                energy=energy, embedding=embedding)

    catch e
        @warn "Whisper API error: $e"
        return (transcript="", confidence=0.0f0, energy=energy,
                embedding=zeros(Float32, 512))
    end
end

# ─── Visual Processing ────────────────────────────────────────────────────────

"""
Process a raw JPEG/PNG frame (bytes).
Returns (description, activity_score, salience_score, embedding_proxy).
Uses OpenAI vision endpoint (gpt-4o) for captioning.
SECURITY: Only uses external vision API if explicitly enabled via ITHERIS_ENABLE_VISION=1.
"""
function encode_visual_frame(pipeline::SensoryInputPipeline,
                               frame_bytes::Vector{UInt8},
                               prev_frame_bytes::Vector{UInt8})::NamedTuple

    isempty(frame_bytes) && return (
        description="", activity=0.0f0, salience=0.0f0,
        embedding=zeros(Float32, 512)
    )

    # Pixel-level activity score (mean absolute difference, proxy without OpenCV)
    activity = if length(prev_frame_bytes) == length(frame_bytes)
        diff = abs.(Int32.(frame_bytes) .- Int32.(prev_frame_bytes))
        Float32(clamp(mean(diff) / 128.0, 0.0, 1.0))
    else
        0.5f0
    end

    # SECURITY: Gate external API calls behind environment variable
    vision_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_VISION", "0")) in ["1", "true", "yes"]
    if !vision_enabled || isempty(pipeline.api_key)
        return (description="", activity=activity, salience=0.0f0,
                embedding=zeros(Float32, 512))
    end

    # Vision model caption via GPT-4o
    b64_frame = base64encode(frame_bytes)

    description, salience = try
        resp = HTTP.post(
            "https://api.openai.com/v1/chat/completions",
            ["Authorization" => "Bearer $(pipeline.api_key)",
             "Content-Type"  => "application/json"],
            JSON.json(Dict(
                "model"      => "gpt-4o",
                "max_tokens" => 150,
                "messages"   => [Dict(
                    "role"    => "user",
                    "content" => [
                        Dict("type" => "text",
                             "text" => """Describe this image in one sentence.
                                         Then on a new line output a salience
                                         score 0.0-1.0 (how visually important
                                         or unusual it is). Format:
                                         DESCRIPTION: <text>
                                         SALIENCE: <float>"""),
                        Dict("type"      => "image_url",
                             "image_url" => Dict("url" =>
                                 "data:image/jpeg;base64,$b64_frame"))
                    ]
                )]
            ));
            readtimeout=15
        )
        body    = JSON.parse(String(resp.body))
        content = body["choices"][1]["message"]["content"]
        lines   = split(content, "\n")
        desc    = ""
        sal     = 0.5f0
        for line in lines
            if startswith(line, "DESCRIPTION:")
                desc = strip(replace(line, "DESCRIPTION:" => ""))
            elseif startswith(line, "SALIENCE:")
                sal = Float32(clamp(
                    parse(Float64, strip(replace(line, "SALIENCE:" => ""))),
                    0.0, 1.0))
            end
        end
        (desc, sal)
    catch e
        @warn "Vision API error: $e"
        ("", 0.0f0)
    end

    embedding = text_to_proxy_embedding(description)
    return (description=description, activity=activity,
            salience=salience, embedding=embedding)
end

# ─── System Telemetry ─────────────────────────────────────────────────────────

function system_telemetry()::NamedTuple
    # Cross-platform: parse /proc/stat and /proc/meminfo on Linux
    cpu_load = try
        lines = readlines("/proc/stat")
        vals  = parse.(Int64, split(lines[1])[2:end])
        idle  = vals[4]
        total = sum(vals)
        Float32(clamp(1.0 - idle / total, 0.0, 1.0))
    catch
        0.5f0
    end

    mem_pressure = try
        lines  = readlines("/proc/meminfo")
        total  = parse(Int64, split(lines[1])[2])
        avail  = parse(Int64, split(lines[3])[2])
        Float32(clamp(1.0 - avail / total, 0.0, 1.0))
    catch
        0.5f0
    end

    io_wait = try
        lines = readlines("/proc/stat")
        vals  = parse.(Int64, split(lines[1])[2:end])
        length(vals) >= 5 ? Float32(clamp(vals[5] / sum(vals), 0.0, 1.0)) : 0.0f0
    catch
        0.0f0
    end

    (cpu=cpu_load, memory=mem_pressure, io=io_wait)
end

# ─── Snapshot Assembly ────────────────────────────────────────────────────────

"""
Main entry point. Call once per cognitive cycle.
Mutates pipeline state (prev embeddings, last_interaction).
"""
function capture_snapshot!(pipeline::SensoryInputPipeline;
        audio_pcm::Vector{UInt8}  = UInt8[],
        frame_jpeg::Vector{UInt8} = UInt8[],
        prev_frame::Vector{UInt8} = UInt8[],
        emotional_valence::Float32 = pipeline.last_emotional_valence,
        user_spoke::Bool = false)::SensorySnapshot

    pipeline.last_emotional_valence = emotional_valence

    # — Audio —
    audio = if :audio in pipeline.enabled_modalities
        transcribe_audio(pipeline, audio_pcm)
    else
        (transcript="", confidence=0.0f0, energy=0.0f0,
         embedding=zeros(Float32, 512))
    end

    novelty_audio = cosine_distance(audio.embedding, pipeline.prev_audio_embedding)
    pipeline.prev_audio_embedding = audio.embedding

    # — Visual —
    visual = if :visual in pipeline.enabled_modalities
        encode_visual_frame(pipeline, frame_jpeg, prev_frame)
    else
        (description="", activity=0.0f0, salience=0.0f0,
         embedding=zeros(Float32, 512))
    end

    novelty_visual = cosine_distance(visual.embedding, pipeline.prev_visual_embedding)
    pipeline.prev_visual_embedding = visual.embedding

    # — System —
    sys = :system in pipeline.enabled_modalities ?
          system_telemetry() : (cpu=0.5f0, memory=0.5f0, io=0.0f0)

    # — Temporal features —
    now_dt    = now()
    time_feat = Float32(Dates.hour(now_dt) / 23.0)

    if user_spoke
        pipeline.last_interaction = now_dt
    end
    recency = Float32(clamp(
        1.0 / (1.0 + Dates.value(now_dt - pipeline.last_interaction) / 1000.0),
        0.0, 1.0))

    # — Assemble 12D vector —
    features = (
        audio.energy,          # 1
        audio.confidence,      # 2
        novelty_audio,         # 3
        visual.activity,       # 4
        visual.salience,       # 5
        novelty_visual,        # 6
        sys.cpu,               # 7
        sys.memory,            # 8
        sys.io,                # 9
        time_feat,             # 10
        recency,               # 11
        (emotional_valence + 1.0f0) / 2.0f0,  # 12: shift [-1,1]→[0,1]
    )

    overall_confidence = mean([
        audio.confidence,
        audio.energy > 0.02f0 ? audio.confidence : 1.0f0,
        1.0f0 - novelty_visual * 0.5f0
    ])

    SensorySnapshot(
        NTuple{SNAPSHOT_DIMS, Float32}(features),
        audio.transcript,
        visual.description,
        now_dt,
        Float32(clamp(overall_confidence, 0.0, 1.0))
    )
end

# ─── Utilities ────────────────────────────────────────────────────────────────

function cosine_distance(a::Vector{Float32}, b::Vector{Float32})::Float32
    (all(iszero, a) || all(iszero, b)) && return 0.5f0
    dot   = sum(a .* b)
    norms = sqrt(sum(a .^ 2)) * sqrt(sum(b .^ 2))
    norms ≈ 0.0 && return 0.5f0
    Float32(clamp(1.0 - dot / norms, 0.0, 1.0))
end

"""
Proxy embedding: deterministic hash of text → 512D float vector.
Not semantic quality — just for novelty detection without a second model call.
Replace with actual embedding API call if needed.
"""
function text_to_proxy_embedding(text::String)::Vector{Float32}
    v = zeros(Float32, 512)
    isempty(text) && return v
    for (i, c) in enumerate(text)
        idx = (Int(c) * i) % 512 + 1
        v[idx] += 1.0f0
    end
    nrm = sqrt(sum(v .^ 2))
    nrm > 0 ? v ./= nrm : v
end

"""
Minimal WAV header encoder for raw PCM bytes.
"""
function encode_wav(pcm::Vector{UInt8}, sample_rate::Int)::Vector{UInt8}
    n_channels  = 1
    bit_depth   = 16
    byte_rate   = sample_rate * n_channels * bit_depth ÷ 8
    block_align = n_channels * bit_depth ÷ 8
    data_size   = length(pcm)
    chunk_size  = 36 + data_size

    header = UInt8[]
    append!(header, b"RIFF")
    append!(header, reinterpret(UInt8, [UInt32(chunk_size)]))
    append!(header, b"WAVE")
    append!(header, b"fmt ")
    append!(header, reinterpret(UInt8, [UInt32(16)]))       # subchunk1 size
    append!(header, reinterpret(UInt8, [UInt16(1)]))        # PCM format
    append!(header, reinterpret(UInt8, [UInt16(n_channels)]))
    append!(header, reinterpret(UInt8, [UInt32(sample_rate)]))
    append!(header, reinterpret(UInt8, [UInt32(byte_rate)]))
    append!(header, reinterpret(UInt8, [UInt16(block_align)]))
    append!(header, reinterpret(UInt8, [UInt16(bit_depth)]))
    append!(header, b"data")
    append!(header, reinterpret(UInt8, [UInt32(data_size)]))
    [header; pcm]
end

end # module SensoryInput
