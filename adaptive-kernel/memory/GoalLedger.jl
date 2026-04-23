# adaptive-kernel/memory/GoalLedger.jl - Goal Ledger for Episodic Memory-based RAG
# Implements goal tracking using the same infrastructure as semantic memory
# Part of HIGH-2 priority: Goal Coherence System

module GoalLedger

using Dates
using JSON3
using SHA
using LinearAlgebra
using Logging

# ============================================================================
# Goal Sources - Where goals can originate from
# ============================================================================

@enum GoalSource voiced typed_text calendar doctrine_file inferred

# ============================================================================
# GoalEntry - Core structure for storing goals
# ============================================================================

"""
    GoalEntry - Represents a single goal in the ledger

# Fields
- `id::String`: SHA256-based unique identifier
- `text::String`: Raw goal text
- `embedding::Vector{Float32}`: 1536-dim embedding (or fallback 8-dim)
- `weight::Float32`: Importance 0.0–1.0
- `source::GoalSource`: Origin of the goal
- `created_at::DateTime`: When the goal was first recorded
- `last_reinforced::DateTime`: Last time goal was re-stated
- `decay_rate::Float32`: How fast goal fades if not reinforced
"""
struct GoalEntry
    id::String
    text::String
    embedding::Vector{Float32}
    weight::Float32
    source::GoalSource
    created_at::DateTime
    last_reinforced::DateTime
    decay_rate::Float32
end

# ============================================================================
# ID Generation
# ============================================================================

"""
    make_id(text::String, ts::DateTime) -> String

Generate a deterministic 16-character hex ID from goal text and timestamp.
"""
function make_id(text::String, ts::DateTime)::String
    bytes2hex(sha256(text * string(ts)))[1:16]
end

# ============================================================================
# Embedding Pipeline (reuse from LanguageUnderstanding)
# ============================================================================

# Try to import existing embedding functions
const HAS_LANG_UNDERSTANDING = isdir(joinpath(@__DIR__, "..", "cognition", "language"))

if HAS_LANG_UNDERSTANDING
    try
        include(joinpath(@__DIR__, "..", "cognition", "language", "LanguageUnderstanding.jl"))
        using .LanguageUnderstanding: generate_simple_embedding
    catch e
        @warn "Could not load LanguageUnderstanding for embeddings: $e"
    end
end

# Fallback deterministic embedding if external not available
function _fallback_embed(text::String)::Vector{Float32}
    """
    Generate a deterministic embedding from text using SHA hash.
    Falls back to simple hashing if external embedding unavailable.
    Uses 1536 dimensions to match text-embedding-3-small, but with hash cycling.
    """
    # Create deterministic hash from text
    hash_bytes = sha256(text)
    
    # Generate 1536-dim embedding by cycling through hash bytes
    embedding = Vector{Float32}(undef, 1536)
    hash_len = length(hash_bytes)
    
    for i in 1:1536
        byte_idx = ((i - 1) % hash_len) + 1
        embedding[i] = Float32(hash_bytes[byte_idx]) / 255.0f0
    end
    
    # Normalize to unit vector
    embedding ./= norm(embedding) + 1f-8
    
    return embedding
end

"""
    embed(text::String) -> Vector{Float32}

Generate embeddings for text. Uses existing pipeline if available,
falls back to deterministic hashing.
"""
function embed(text::String)::Vector{Float32}
    try
        # Try using LanguageUnderstanding's embedding
        if HAS_LANG_UNDERSTANDING
            return generate_simple_embedding(text)
        end
    catch e
        @debug "Using fallback embedding: $e"
    end
    
    return _fallback_embed(text)
end

"""
    cosine_similarity(a::Vector{Float32}, b::Vector{Float32}) -> Float32

Compute cosine similarity between two vectors.
"""
function cosine_similarity(a::Vector{Float32}, b::Vector{Float32})::Float32
    dot(a, b) / (norm(a) * norm(b) + 1f-8)
end

# ============================================================================
# Goal Entry Creation
# ============================================================================

"""
    create_entry(text::String, source::GoalSource; weight::Float32, decay::Float32) -> GoalEntry

Create a new GoalEntry with embedding and timestamps.
"""
function create_entry(text::String, source::GoalSource;
                      weight::Float32=0.7f0,
                      decay::Float32=0.02f0)::GoalEntry
    ts = now()
    GoalEntry(
        id               = make_id(text, ts),
        text             = text,
        embedding        = embed(text),
        weight           = weight,
        source           = source,
        created_at       = ts,
        last_reinforced  = ts,
        decay_rate       = decay
    )
end

"""
    reinforce!(entry::GoalEntry) -> GoalEntry

Reinforce a goal by updating its last_reinforced time and slightly increasing weight.
"""
function reinforce!(entry::GoalEntry)::GoalEntry
    new_weight = min(entry.weight * 1.05f0, 1.0f0)  # Slight bump, cap at 1.0
    GoalEntry(
        entry.id,
        entry.text,
        entry.embedding,
        new_weight,
        entry.source,
        entry.created_at,
        now(),  # Update last_reinforced
        entry.decay_rate
    )
end

# ============================================================================
# Persistence Layer
# ============================================================================

const LEDGER_PATH = joinpath(
    get(ENV, "ITHERIS_DATA_DIR", expanduser("~/.itheris")),
    "memory", "goal_ledger"
)

"""
    persist!(entry::GoalEntry)

Persist a goal entry to disk as JSON.
"""
function persist!(entry::GoalEntry)
    mkpath(LEDGER_PATH)
    path = joinpath(LEDGER_PATH, entry.id * ".json")
    open(path, "w") do f
        JSON3.write(f, entry)
    end
    @debug "Persisted goal entry" id=entry.id path=path
end

"""
    load_all() -> Vector{GoalEntry}

Load all goal entries from disk.
"""
function load_all()::Vector{GoalEntry}
    isdir(LEDGER_PATH) || return GoalEntry[]
    
    files = filter(f -> endswith(f, ".json"), readdir(LEDGER_PATH, join=true))
    entries = GoalEntry[]
    
    for f in files
        try
            entry = JSON3.read(read(f, String), GoalEntry)
            push!(entries, entry)
        catch e
            @warn "Failed to load goal entry from $f: $e"
        end
    end
    
    @debug "Loaded goal entries" count=length(entries)
    return entries
end

"""
    load_last_goal() -> Union{GoalEntry, Nothing}

Load the most recently reinforced goal entry from disk.
Used for startup resumption to restore the last active goal.
"""
function load_last_goal()::Union{GoalEntry, Nothing}
    entries = load_all()
    isempty(entries) && return nothing
    
    # Sort by last_reinforced (most recent first)
    sorted_entries = sort(entries, by=e -> e.last_reinforced, rev=true)
    return sorted_entries[1]
end

"""
    delete!(entry::GoalEntry)

Delete a goal entry from disk.
"""
function delete!(entry::GoalEntry)
    path = joinpath(LEDGER_PATH, entry.id * ".json")
    if isfile(path)
        rm(path)
        @debug "Deleted goal entry" id=entry.id
    end
end

# ============================================================================
# Top-K Retrieval (RAG Core)
# ============================================================================

"""
    top_goals(query_text::String; k::Int=5) -> Vector{GoalEntry}

Retrieve the top-k most relevant goals for a given query.
Uses cosine similarity weighted by decayed importance.
"""
function top_goals(query_text::String; k::Int=5)::Vector{GoalEntry}
    entries = load_all()
    isempty(entries) && return GoalEntry[]
    
    query_emb = embed(query_text)
    
    # Score each goal: cosine similarity × current weight (decayed)
    scored = map(entries) do e
        age_days = (now() - e.last_reinforced).value / 86_400_000.0
        decayed_weight = e.weight * exp(-e.decay_rate * age_days)
        sim = cosine_similarity(query_emb, e.embedding)
        (entry=e, score=sim * decayed_weight)
    end
    
    sort!(scored, by=x -> x.score, rev=true)
    [s.entry for s in scored[1:min(k, end)]]
end

"""
    get_decay_weight(entry::GoalEntry) -> Float32

Calculate the current decayed weight of a goal.
"""
function get_decay_weight(entry::GoalEntry)::Float32
    age_days = (now() - entry.last_reinforced).value / 86_400_000.0
    entry.weight * exp(-entry.decay_rate * age_days)
end

# ============================================================================
# Coherence Checking
# ============================================================================

"""
    compute_coherence(query_emb::Vector{Float32}, goal::GoalEntry) -> Float32

Compute coherence between an action embedding and a goal.
Returns similarity score (1.0 = perfectly aligned, 0.0 = no alignment).
"""
function compute_coherence(action_emb::Vector{Float32}, goal::GoalEntry)::Float32
    cosine_similarity(action_emb, goal.embedding)
end

"""
    check_coherence_gap(action_summary::String; threshold::Float32=0.45f0) -> Vector{Dict}

Check for coherence gaps between recent actions and top goals.
Returns list of contradictions detected.
"""
function check_coherence_gap(action_summary::String; threshold::Float32=0.45f0)::Vector{Dict}
    isempty(action_summary) && return Dict[]
    
    entries = load_all()
    isempty(entries) && return Dict[]
    
    action_emb = embed(action_summary)
    contradictions = Dict[]
    
    for entry in entries
        coherence = compute_coherence(action_emb, entry)
        gap = 1f0 - coherence
        
        if gap > threshold
            push!(contradictions, Dict(
                "goal_text" => entry.text,
                "coherence" => coherence,
                "gap" => gap,
                "source" => string(entry.source),
                "detected_at" => string(now())
            ))
        end
    end
    
    return contradictions
end

# ============================================================================
# Doctrine Loading
# ============================================================================

"""
    load_doctrine_goals!(doctrine_path::String) -> Vector{GoalEntry}

Load goals from a doctrine YAML file.
Doctrinal goals get weight 1.0 and very slow decay.
"""
function load_doctrine_goals!(doctrine_path::String)::Vector{GoalEntry}
    if !isfile(doctrine_path)
        @warn "Doctrine file not found" path=doctrine_path
        return GoalEntry[]
    end
    # Skip YAML loading - doctrine is optional feature
    @warn "Doctrine loading disabled - YAML package not available"
    return GoalEntry[]
end

# ============================================================================
# Statistics
# ============================================================================

"""
    get_ledger_stats() -> Dict

Get statistics about the goal ledger.
"""
function get_ledger_stats()::Dict
    entries = load_all()
    
    source_counts = Dict{String, Int}()
    for entry in entries
        key = string(entry.source)
        source_counts[key] = get(source_counts, key, 0) + 1
    end
    
    total_weight = sum(e.weight for e in entries)
    avg_weight = isempty(entries) ? 0f0 : total_weight / length(entries)
    
    return Dict(
        "total_goals" => length(entries),
        "source_distribution" => source_counts,
        "average_weight" => avg_weight,
        "ledger_path" => LEDGER_PATH
    )
end

# ============================================================================
# Export
# ============================================================================

export
    GoalEntry,
    GoalSource,
    embed,
    create_entry,
    persist!,
    load_all,
    load_last_goal,
    delete!,
    top_goals,
    reinforce!,
    get_decay_weight,
    compute_coherence,
    check_coherence_gap,
    load_doctrine_goals!,
    get_ledger_stats,
    cosine_similarity

end # module GoalLedger
