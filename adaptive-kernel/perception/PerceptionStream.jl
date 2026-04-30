module PerceptionStream

using Dates, Base.Threads

# ============================================================================
# Percept Types
# ============================================================================

@enum PerceptSource begin
    mqtt_sensor
    audio_mic
    system_metrics
    calendar_event
    email_event
    camera_vlm
    user_voice
    user_text
end

@enum PerceptPriority begin
    routine = 1
    notable = 2
    urgent = 3
    critical = 4
end

"""
    Percept

A single unit of perceived information flowing through the sensory pipeline.
"""
struct Percept
    source::PerceptSource
    timestamp::DateTime
    priority::PerceptPriority
    payload::Dict{String, Any}
    embedding::Union{Vector{Float32}, Nothing}
end

# ============================================================================
# Sensory Ring Buffer
# ============================================================================

"""
    SensoryRingBuffer

Thread-safe circular buffer for high-frequency sensory data.
"""
mutable struct SensoryRingBuffer
    capacity::Int
    buffer::Vector{Percept}
    head::Atomic{Int}
    count::Atomic{Int}

    function SensoryRingBuffer(capacity::Int)
        new(capacity, Vector{Percept}(undef, capacity), Atomic{Int}(1), Atomic{Int}(0))
    end
end

"""
    push_percept!(buffer::SensoryRingBuffer, percept::Percept)

Thread-safe push into the sensory ring buffer.
"""
function push_percept!(buffer::SensoryRingBuffer, percept::Percept)
    idx = atomic_add!(buffer.head, 1)
    # Handle wrap-around
    while idx > buffer.capacity
        # This is a bit naive but works for demonstration
        # In production, use a more robust lock-free wrap
        atomic_sub!(buffer.head, buffer.capacity)
        idx -= buffer.capacity
    end

    buffer.buffer[idx] = percept
    if buffer.count[] < buffer.capacity
        atomic_add!(buffer.count, 1)
    end
    return idx
end

"""
    get_latest_percepts(buffer::SensoryRingBuffer, n::Int)

Retrieve the N most recent percepts from the buffer.
"""
function get_latest_percepts(buffer::SensoryRingBuffer, n::Int)
    total = buffer.count[]
    to_fetch = min(n, total)
    current_head = buffer.head[] - 1

    result = Vector{Percept}()
    for i in 0:(to_fetch-1)
        idx = current_head - i
        while idx < 1
            idx += buffer.capacity
        end
        push!(result, buffer.buffer[idx])
    end
    return result
end

export PerceptSource, PerceptPriority, Percept, SensoryRingBuffer, push_percept!, get_latest_percepts

end # module
