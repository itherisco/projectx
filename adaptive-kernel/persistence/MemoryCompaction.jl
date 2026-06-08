#!/usr/bin/env julia
# MemoryCompaction.jl - Stratified Compaction Pipeline for Long-Term Memory
#
# Integrates into Julia's memory management during GC cooldown windows (120s).
# Summarizes, compresses, and indexes old agent experiences into vector-based RAG.
#
# Architecture:
#   - Sweep: Fetch uncompacted memories older than threshold
#   - Compress: Generate summary via LLM, compute mean perception vector
#   - Commit & Purge: Write to memory_stratified, delete from experiences

module MemoryCompaction

using SQLite
using Dates
using JSON3
using Statistics
using Base: ReentrantLock, lock
import DBInterface: prepare, execute, close!

# DBInterface is re-exported by SQLite.jl
const DBI = SQLite.DBInterface

# ============================================================================
# CONFIGURATION
# ============================================================================

const DEFAULT_DB_PATH = joinpath(homedir(), ".itheris", "data", "itheris_memory.db")
const PERCEPTION_DIMS = 12

const MIN_RETENTION_SCORE = 0.1
const MAX_RETENTION_SCORE = 1.0

# Compaction timing
const COMPACTION_THRESHOLD_SEC = 14400    # 4 hours (conservative: was 2 hours)
const COMPACTION_BATCH_SIZE = 50
const GC_COOLDOWN_WINDOW_SEC = 120       # Integration with Julia GC

# Memory pressure thresholds
const MEMORY_PRESSURE_THRESHOLD = 0.85    # 85% - trigger compaction cooldown
const MEMORY_CRITICAL_THRESHOLD = 0.95    # 95% - skip compaction entirely

# ============================================================================
# DATA TYPES
# ============================================================================

"""
    CompactionStats

Statistics from a compaction run.
"""
struct CompactionStats
    timestamp::DateTime
    memories_swept::Int
    memories_compressed::Int
    summary_length::Int
    retention_score::Float64
    success::Bool
    error_message::Union{String, Nothing}
end

"""
    MemoryEpoch

Represents a compressed epoch of agent experiences.
"""
struct MemoryEpoch
    id::String
    time_start::DateTime
    time_end::DateTime
    summary::String
    mean_perception::Vector{Float32}
    retention_score::Float64
    category::String
end

# ============================================================================
# PERCEPTION VECTOR UTILITIES
# ============================================================================

function encode_perception(features::NTuple{12, Float32})::Vector{UInt8}
    return reinterpret(UInt8, features)
end

function decode_perception(blob::Vector{UInt8})::NTuple{12, Float32}
    if length(blob) >= 48
        return reinterpret(NTuple{12, Float32}, blob)
    end
    return ntuple(i -> 0.0f0, 12)
end

function cosine_distance(a::Vector{Float32}, b::Vector{Float32})::Float32
    (all(iszero, a) || all(iszero, b)) && return 0.5f0
    dot_val = sum(a .* b)
    norms = sqrt(sum(a .^ 2)) * sqrt(sum(b .^ 2))
    Float32(clamp(1.0 - dot_val / max(norms, eps()), 0.0, 1.0))
end

function text_to_embedding(text::String)::Vector{Float32}
    v = zeros(Float32, 384)
    isempty(text) && return v
    for (i, c) in enumerate(text)
        idx = (Int(c) * i) % 384 + 1
        v[idx] += 1.0f0
    end
    nrm = sqrt(sum(v .^ 2))
    nrm > 0 ? v ./= nrm : v
end

# ============================================================================
# MEMORY PRESSURE MONITORING
# ============================================================================

"""
    get_memory_pressure() -> Float64

Get current memory pressure as a fraction of total system memory.
Returns value in [0.0, 1.0] where 1.0 means fully saturated.
"""
function get_memory_pressure()::Float64
    try
        total = Sys.total_memory()
        used = total - Sys.free_memory()
        return Float64(used) / Float64(total)
    catch
        return 0.5  # Default conservative estimate if memory stats unavailable
    end
end

"""
    check_memory_safety() -> Tuple{Bool, String}

Check if memory pressure is safe for compaction.
Returns (is_safe, reason) tuple.
"""
function check_memory_safety()::Tuple{Bool, String}
    pressure = get_memory_pressure()
    if pressure >= MEMORY_CRITICAL_THRESHOLD
        return (false, "Critical memory pressure: $(round(pressure * 100, 1))%")
    elseif pressure >= MEMORY_PRESSURE_THRESHOLD
        return (false, "High memory pressure: $(round(pressure * 100, 1))%")
    end
    return (true, "Memory pressure at $(round(pressure * 100, 1))%")
end

# ============================================================================
# PHASE 1: SWEEP
# ============================================================================

"""
    sweep_ephemeral_memories(db::SQLite.DB; 
                              threshold_sec::Int=COMPACTION_THRESHOLD_SEC,
                              batch_size::Int=COMPACTION_BATCH_SIZE)

Fetch uncompacted memories older than threshold for compression.
Returns vector of Dict with memory data (BLOB perception preserved).
"""
function sweep_ephemeral_memories(db::SQLite.DB;
                                  threshold_sec::Int=COMPACTION_THRESHOLD_SEC,
                                  batch_size::Int=COMPACTION_BATCH_SIZE)
    current_time = Int(round(time()))
    cutoff = current_time - threshold_sec
    
    results = DBI.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector
        FROM experiences 
        WHERE compacted = 0 AND timestamp < ?
        ORDER BY timestamp ASC 
        LIMIT ?
    """, (cutoff, batch_size))
    
    memories = Dict{String, Any}[]
    for row in results
        vec_blob = row.perception_vector === missing ? zeros(UInt8, 48) : row.perception_vector
        push!(memories, Dict{String, Any}(
            "id" => row.id,
            "timestamp" => row.timestamp,
            "intent" => row.intent,
            "raw_context" => row.raw_context,
            "perception_vector" => vec_blob
        ))
    end
    
    return memories
end

# ============================================================================
# PHASE 2: COMPRESS
# ============================================================================

"""
    compute_epoch_summary(memories::Vector{Dict}) -> String

Concatenate and summarize raw context for LLM compression.
"""
function compute_epoch_summary(memories::Vector{Dict{String, Any}})::String
    fused_context = join((m["raw_context"] for m in memories), "\n---\n")
    
    # Truncate to reasonable size for LLM
    max_context = 2000
    if length(fused_context) > max_context
        fused_context = fused_context[1:max_context] * "\n...[truncated]"
    end
    
    return fused_context
end

"""
     compute_aggregate_perception(memories::Vector{Dict{String, Any}}) -> NTuple{12, Float32}

Compute mean perception vector for the epoch.
"""
function compute_aggregate_perception(memories::Vector{Dict{String, Any}})::NTuple{12, Float32}
    vecs = Vector{Float32}[]
    
    for m in memories
        vec_blob = get(m, "perception_vector", nothing)
        if vec_blob !== nothing && vec_blob !== missing && length(vec_blob) >= 48
            vecs_perception = decode_perception(vec_blob)
            push!(vecs, collect(vecs_perception))
        end
    end
    
    if isempty(vecs)
        return ntuple(i -> 0.0f0, 12)
    end
    
    matrix = reduce(hcat, vecs)
    mean_vec = mean(matrix, dims=2)
    return NTuple{12, Float32}(tuple(mean_vec...))
end

"""
     calculate_retention_score(memories::Vector{Dict{String, Any}}, time_start::Int, time_end::Int) -> Float64

Compute retention score based on recency, count, and importance.
"""
function calculate_retention_score(memories::Vector{Dict{String, Any}}, time_start::Int, time_end::Int)::Float64
    # Age factor: newer = higher retention
    age_hours = (time_end - time_start) / 3600.0
    age_factor = clamp(1.0 - age_hours / 48.0, 0.0, 1.0)  # 48h window
    
    # Count factor: more memories = higher importance
    count_factor = clamp(log10(max(1, length(memories))) / 2.0, 0.0, 1.0)
    
    # Combined score
    retention = (age_factor * 0.7 + count_factor * 0.3)
    return clamp(retention, MIN_RETENTION_SCORE, MAX_RETENTION_SCORE)
end

# ============================================================================
# PHASE 3: COMMIT & PURGE
# ============================================================================

"""
     commit_stratified_epoch!(db::SQLite.DB, memories::Vector{Dict{String, Any}}, 
                             summary::String, aggregate_perception::NTuple{12, Float32},
                             llm_abstract_summary::Function)

Write compressed epoch to stratified table and purge originals.
"""
function commit_stratified_epoch!(db::SQLite.DB, memories::Vector{Dict{String, Any}},
                                 summary::String,
                                 aggregate_perception::NTuple{12, Float32},
                                 llm_abstract_summary::Function)
    if isempty(memories)
        return 0
    end
    
    time_start = minimum(m["timestamp"] for m in memories)
    time_end = maximum(m["timestamp"] for m in memories)
    
    retention = calculate_retention_score(memories, time_start, time_end)
    
    # Generate abstract summary via LLM if available
    abstract_summary = try
        llm_abstract_summary(summary)
    catch
        summary[1:min(500, length(summary))]
    end
    
    # Create embedding for RAG
    embedding = text_to_embedding(abstract_summary)
    agg_blob = encode_perception(aggregate_perception)
    emb_blob = reinterpret(UInt8, embedding)
    
    # Generate unique ID
    summary_id = "epoch_$(time_start)_$(length(memories))_$(randstring(4))"
    
    DBI.execute(db, """
        INSERT INTO memory_stratified 
        (id, time_start, time_end, compressed_summary, semantic_embedding, 
         aggregate_perception, retention_score, compressed_count, category, compression_level)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (summary_id, time_start, time_end, abstract_summary, emb_blob,
          agg_blob, retention, length(memories), "memory", 1))
    
    # Purge originals (atomic transaction)
    SQLite.transaction(db) do
        for m in memories
            DBI.execute(db, "DELETE FROM experiences WHERE id = ?", (m["id"],))
        end
    end
    
    return length(memories)
end

# ============================================================================
# MAIN PIPELINE ENTRY POINT
# ============================================================================

"""
     maybe_trigger_compaction(db::SQLite.DB; 
                                time_since_gc::Float64=0.0,
                                llm_infer::Function=summarize_with_heuristics)

Check if inside GC cooldown window and trigger compaction if appropriate.
Non-blocking: returns immediately if conditions not met.
"""
function maybe_trigger_compaction(db::SQLite.DB;
                                   time_since_gc::Float64=0.0,
                                   llm_infer::Function=summarize_with_heuristics)
    # Only run during GC cooldown window (120s after major GC)
    if time_since_gc < GC_COOLDOWN_WINDOW_SEC
        return nothing
    end
    
    memories = sweep_ephemeral_memories(db)
    if isempty(memories)
        return CompactionStats(now(), 0, 0, 0, 0.0, true, nothing)
    end
    
    summary = compute_epoch_summary(memories)
    aggregate = compute_aggregate_perception(memories)
    
    compressed = commit_stratified_epoch!(db, memories, summary, aggregate, llm_infer)
    
    return CompactionStats(
        now(),
        length(memories),
        compressed,
        length(summary),
        calculate_retention_score(memories, 
            minimum(m["timestamp"] for m in memories),
            maximum(m["timestamp"] for m in memories)),
        true,
        nothing
    )
end

"""
    trigger_stratified_compaction!(db::SQLite.DB, llm_infer::Function)

Main entry point for stratified compaction pipeline.
Can be called asynchronously after major GC.
"""
function trigger_stratified_compaction!(db::SQLite.DB, llm_infer::Function=summarize_with_heuristics)
    # Check memory pressure before sweeping to avoid COMPACTION_COOLDOWN triggers
    is_safe, reason = check_memory_safety()
    if !is_safe
        @info "[COMPACTION] Skipping - $reason"
        return 0
    end
    
    @info "[COMPACTION] Commencing Stratified Memory Compression..."
    
    memories = sweep_ephemeral_memories(db)
    if isempty(memories)
        @info "[COMPACTION] No eligible memories for compression."
        return 0
    end
    
    summary = compute_epoch_summary(memories)
    aggregate = compute_aggregate_perception(memories)
    
    compressed = commit_stratified_epoch!(db, memories, summary, aggregate, llm_infer)
    
    @info "[COMPACTION] Pipeline complete. $compressed memories compressed."
    return compressed
end

# ============================================================================
# HEURISTIC SUMMARIZATION (Fallback)
# ============================================================================

function summarize_with_heuristics(text::String)::String
    # Simple heuristic: extract first sentence and keywords
    sentences = split(text, r"[.!?]+")
    keywords = filter(w -> length(w) > 4, split(lowercase(text), r"\W+"))
    
    summary = "Epoch summary: "
    if !isempty(sentences)
        summary *= strip(sentences[1]) * ". "
    end
    
    unique_keywords = unique(keywords)[1:min(10, length(unique(keywords)))]
    if !isempty(unique_keywords)
        summary *= "Key concepts: " * join(unique_keywords, ", ") * "."
    end
    
    return summary
end

# ============================================================================
# RAG RETRIEVAL
# ============================================================================

"""
    search_stratified_memory(db::SQLite.DB, query::String; 
                               top_k::Int=5, min_score::Float64=0.3)

Search compressed stratified memories via semantic similarity.
"""
function search_stratified_memory(db::SQLite.DB, query::String;
                                  top_k::Int=5, min_score::Float64=0.3)
    results = DBI.execute(db, """
        SELECT id, timestamp, compressed_summary, retention_score, aggregate_perception
        FROM memory_stratified 
        ORDER BY retention_score DESC 
        LIMIT 100
    """)
    
    candidates = []
    query_emb = text_to_embedding(query)
    
    for row in results
        summary = row.compressed_summary
        score = cosine_distance(query_emb, text_to_embedding(summary))
        
        if score <= 1.0 - min_score  # Convert distance to similarity
            agg_perception = row.aggregate_perception === missing ? nothing : row.aggregate_perception
            push!(candidates, MemoryEpoch(
                row.id,
                DateTime(row.timestamp),
                DateTime(row.timestamp),
                summary,
                agg_perception !== nothing ? collect(decode_perception(agg_perception)) : zeros(Float32, 12),
                Float64(row.retention_score),
                "memory"
            ))
        end
    end
    
    sort!(candidates, by=e -> cosine_distance(query_emb, text_to_embedding(e.summary)), rev=true)
    
    return candidates[1:min(top_k, length(candidates))]
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export
    CompactionStats,
    MemoryEpoch,
    maybe_trigger_compaction,
    trigger_stratified_compaction!,
    sweep_ephemeral_memories,
    commit_stratified_epoch!,
    search_stratified_memory,
    compute_epoch_summary,
    compute_aggregate_perception,
    encode_perception,
    decode_perception,
    COMPACTION_THRESHOLD_SEC,
    COMPACTION_BATCH_SIZE,
    GC_COOLDOWN_WINDOW_SEC,
    MEMORY_PRESSURE_THRESHOLD,
    MEMORY_CRITICAL_THRESHOLD,
    get_memory_pressure,
    check_memory_safety

end # module