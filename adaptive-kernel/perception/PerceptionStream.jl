"""
PerceptionStream — Continuous perception pipeline for Itheris

This module implements the push-based perception architecture where sensors
run independently and push percepts into a shared ring buffer that the 
cognitive cycle samples from.
"""
module PerceptionStream

using Dates, Base.Threads

# ============================================================================
# Percept Types
# ============================================================================

@enum PerceptSource mqtt_sensor audio_mic system_metrics
                    calendar_event email_event camera_vlm
                    user_voice user_text

@enum PerceptPriority routine=1 notable=2 urgent=3 critical=4

"""
    Percept

A single unit of perceived information flowing through the sensory pipeline.
Each percept has:
- id: unique identifier
- source: origin of the percept
- priority: processing priority
- payload: raw sensor data
- salience: 0.0-1.0 score determining importance
- arrived_at: timestamp of arrival
- expires_at: TTL — stale percepts are evicted
"""
struct Percept
    id::String
    source::PerceptSource
    priority::PerceptPriority
    payload::Dict{String,Any}     # raw sensor data
    salience::Float32             # 0.0–1.0, scored on arrival
    arrived_at::DateTime
    expires_at::DateTime          # percepts have a TTL — stale data evicted
end

# ============================================================================
# Sensory Ring Buffer
# ============================================================================

"""
    SensoryRingBuffer

The shared buffer between all sensor tasks and the cognitive cycle.
A Julia Channel that sensors push into and the cognitive cycle drains from.
Neither side ever blocks the other.
"""
struct SensoryRingBuffer
    channel::Channel{Percept}     # Julia Channel is thread-safe by default
    capacity::Int
    dropped::Ref{Int}             # count of evicted percepts (monitoring)
end

function SensoryRingBuffer(capacity::Int=512)
    SensoryRingBuffer(Channel{Percept}(capacity), capacity, Ref(0))
end

"""
    push_percept!(buf::SensoryRingBuffer, p::Percept)

Non-blocking push — drops oldest percept if buffer is full.
"""
function push_percept!(buf::SensoryRingBuffer, p::Percept)
    if !isready(buf.channel) || length(buf.channel.data) < buf.capacity
        put!(buf.channel, p)
    else
        # Buffer full — evict and requeue
        take!(buf.channel)          # drop oldest
        buf.dropped[] += 1
        put!(buf.channel, p)
    end
end

"""
    drain!(buf::SensoryRingBuffer; k::Int=32, now_ts::DateTime=now())::Vector{Percept}

Drain up to k percepts, skipping expired ones.
"""
function drain!(buf::SensoryRingBuffer; k::Int=32,
                now_ts::DateTime=now())::Vector{Percept}
    percepts = Percept[]
    while isready(buf.channel) && length(percepts) < k
        p = take!(buf.channel)
        p.expires_at > now_ts && push!(percepts, p)  # skip stale
    end
    percepts
end

# ============================================================================
# Salience Scorer
# ============================================================================

"""
    score_salience(source::PerceptSource, payload::Dict{String,Any}, world_model_context::Dict{Symbol,Any})::Float32

Calculate the salience score (0.0-1.0) for a percept based on its source,
payload content, and relevance to current goals.
"""
function score_salience(source::PerceptSource,
                        payload::Dict{String,Any},
                        world_model_context::Dict{Symbol,Any})::Float32

    # Base scores by source type
    base = Dict(
        mqtt_sensor    => 0.15f0,
        audio_mic      => 0.25f0,
        system_metrics => 0.10f0,
        calendar_event => 0.50f0,
        email_event    => 0.40f0,
        camera_vlm     => 0.30f0,
        user_voice     => 0.90f0,
        user_text      => 0.90f0,
    )
    s = get(base, source, 0.2f0)

    # Novelty boost: is this value unusual compared to recent history?
    if haskey(payload, "value") && haskey(payload, "baseline")
        deviation = abs(payload["value"] - payload["baseline"]) /
                    (payload["baseline"] + 1e-6)
        s += Float32(min(0.4, deviation * 0.5))
    end

    # Urgency signals in payload
    get(payload, "alert", false)    && (s += 0.3f0)
    get(payload, "anomaly", false)  && (s += 0.25f0)
    get(payload, "overdue", false)  && (s += 0.20f0)

    # Relevance: does this match an active goal?
    active_goal_tags = get(world_model_context, :active_goal_tags, Symbol[])
    source_tags = source_to_tags(source)
    if !isempty(intersect(Set(active_goal_tags), Set(source_tags)))
        s += 0.15f0
    end

    clamp(s, 0.0f0, 1.0f0)
end

"""
    source_to_tags(source::PerceptSource)::Vector{Symbol}

Map sources to semantic tags for goal relevance.
"""
function source_to_tags(source::PerceptSource)::Vector{Symbol}
    Dict(
        mqtt_sensor    => [:iot, :environment, :home],
        audio_mic      => [:voice, :speech, :ambient],
        system_metrics => [:performance, :system, :security],
        calendar_event => [:schedule, :time, :planning],
        email_event    => [:communication, :work],
        camera_vlm     => [:visual, :presence],
        user_voice     => [:input, :command, :voice],
        user_text      => [:input, :command, :text],
    )[source]
end

# ============================================================================
# Attended Percept (for cognitive cycle)
# ============================================================================

"""
    AttendedPercept

Summarization of percepts that the cognitive cycle should act on.
"""
struct AttendedPercept
    percepts::Vector{Percept}
    sources::Vector{PerceptSource}
    max_salience::Float32
    cycle_ts::DateTime
end

# ============================================================================
# Utility Functions
# ============================================================================

"""
    priority_to_salience(p::PerceptPriority)::Float32

Convert priority enum to approximate salience value.
"""
function priority_to_salience(p::PerceptPriority)::Float32
    Float32(Int(p) * 0.25f0)
end

"""
    is_expired(p::Percept; now_ts::DateTime=now())::Bool

Check if a percept has expired.
"""
function is_expired(p::Percept; now_ts::DateTime=now())::Bool
    p.expires_at <= now_ts
end

"""
    percept_summary(p::Percept)::String

Get a one-line summary of a percept for logging.
"""
function percept_summary(p::Percept)::String
    "$(p.source) salience=$(round(p.salience, digits=2)) priority=$(p.priority)"
end

end # module PerceptionStream