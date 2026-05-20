# ===========================================================================
# memory/MemoryGuardrails.jl - Bounded History Buffers for Sovereign Autonomy
#
# Prevents unbounded heap growth in CognitiveState history vectors.
# At 136.1 Hz the unguarded consciousness_history fills at ~490 000
# entries/hour.  These guardrails keep peak RSS well under the 2.5 GB
# heap budget on 4 GB / i3 hardware.
#
# Designed to be maximally non-invasive: call compact_history!(state)
# once every N cycles from cognition_cycle(); no struct changes required.
# ===========================================================================

module MemoryGuardrails

export SlidingWindow, push_window!, to_vec, window_length
export trim_to_window!, compact_history!
export estimate_history_bytes, log_memory_footprint

# ── Window-size constants (tuned for 4 GB / 2.5 GB heap) -----------------

"Max consciousness snapshots kept in RAM (500 ≈ 3.7 s at 136.1 Hz)"
const MAX_CONSCIOUSNESS_HISTORY = 500

"Max MCAI decision-history entries (MCAI sliding window needs ~50)"
const MAX_DECISION_HISTORY      = 1_000

"Max evolution-agent event records"
const MAX_EVOLUTION_HISTORY     = 200

"Max reflection / failure-analysis events"
const MAX_REFLECTION_EVENTS     = 100

"Max DQN experience-replay entries in NeuralBrainCore"
const MAX_EXPERIENCE_BUFFER     = 10_000

"Max conversation-context turns for multi-turn context window"
const MAX_CONVERSATION_TURNS    = 128

# ── Circular Buffer --------------------------------------------------------

"""
    SlidingWindow{T}

Memory-safe circular buffer with O(1) push and O(n) `to_vec`.
Drop-in replacement for unbounded `Vector{T}` history buffers.
"""
mutable struct SlidingWindow{T}
    _data::Vector{T}
    _capacity::Int
    _head::Int    # next write index (1-based)
    _count::Int   # current number of entries

    function SlidingWindow{T}(capacity::Int) where T
        @assert capacity > 0 "SlidingWindow capacity must be > 0"
        new{T}(Vector{T}(undef, capacity), capacity, 1, 0)
    end
end

"Maximum entries this window can hold."
Base.length(w::SlidingWindow)   = w._count
window_length(w::SlidingWindow) = w._count
Base.isempty(w::SlidingWindow)  = w._count == 0

"Push an item; silently evicts the oldest entry when full."
function push_window!(w::SlidingWindow{T}, item::T) where T
    w._data[w._head] = item
    w._head  = (w._head % w._capacity) + 1
    w._count = min(w._count + 1, w._capacity)
    nothing
end

"""
    to_vec(w) -> Vector{T}

Return a copy of all entries in chronological order (oldest → newest).
"""
function to_vec(w::SlidingWindow{T})::Vector{T} where T
    w._count == 0 && return T[]
    if w._count < w._capacity
        return copy(w._data[1:w._count])
    end
    # Full buffer: _head points at the slot that will be overwritten next,
    # which is currently the *oldest* entry.
    if w._head == 1
        return copy(w._data)
    end
    return vcat(w._data[w._head:end], w._data[1:w._head - 1])
end

# ── In-place trim for plain Vector{T} (no struct change needed) -----------

"""
    trim_to_window!(vec, max_size)

Trim a `Vector` in-place to at most `max_size` entries, keeping the
**most recent** (highest-index) elements.  No-op when already within bounds.
"""
function trim_to_window!(vec::Vector{T}, max_size::Int) where T
     excess = length(vec) - max_size
     excess > 0 && (vec .= vec[(end-max_size+1):end])
     nothing
 end

# ── Batch compaction for CognitiveState -----------------------------------

"""
    compact_history!(state)

Trim all unbounded history vectors in a `CognitiveState`-like object.
Works via duck-typing: any object with the expected fields is supported.
Call this once every 10 cognitive cycles for near-zero overhead.
"""
function compact_history!(state)::Nothing
    if isdefined(state, :consciousness_history) &&
            state.consciousness_history isa Vector
        trim_to_window!(state.consciousness_history, MAX_CONSCIOUSNESS_HISTORY)
    end
    if isdefined(state, :decision_history) &&
            state.decision_history isa Vector
        trim_to_window!(state.decision_history, MAX_DECISION_HISTORY)
    end
    if isdefined(state, :evolution_history) &&
            state.evolution_history isa Vector
        trim_to_window!(state.evolution_history, MAX_EVOLUTION_HISTORY)
    end
    if isdefined(state, :reflection_events) &&
            state.reflection_events isa Vector
        trim_to_window!(state.reflection_events, MAX_REFLECTION_EVENTS)
    end
    nothing
end

# ── Memory estimator -------------------------------------------------------

"""
    estimate_history_bytes(state) -> Int

Rough byte estimate for all guarded history buffers (256 B/entry heuristic).
"""
function estimate_history_bytes(state)::Int
    total = 0
    for field in (:consciousness_history, :decision_history,
                  :evolution_history, :reflection_events)
        if isdefined(state, field)
            v = getfield(state, field)
            v isa Vector && (total += length(v) * 256)
        end
    end
    return total
end

"""
    log_memory_footprint(; label="")

Print current process RSS (from `/proc/self/status`) and GC live bytes.
"""
function log_memory_footprint(; label::String = "")
    rss_kb = try
        m = match(r"VmRSS:\s+(\d+)\s+kB", read("/proc/self/status", String))
        m !== nothing ? parse(Int, m[1]) : 0
    catch
        0
    end
    gc_live = Base.gc_live_bytes() ÷ (1024 * 1024)
    tag = isempty(label) ? "" : ":$(label)"
    @info "📊 [MemoryGuardrail$(tag)] RSS=$(rss_kb ÷ 1024)MB  GC-live=$(gc_live)MB"
end

end # module MemoryGuardrails
