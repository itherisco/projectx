#!/usr/bin/env julia
# SQLiteMemory.jl - Persistent Memory System using SQLite
#
# Provides long-term storage for experiences, learnings, and outcomes
# for the Itheris autonomous system.
#
# Features:
#   - SQLite-based persistent storage
#   - Experience recording with success/failure tracking
#   - Query and recall functions for learning
#   - Integration with GoalJournal for comprehensive memory
#   - Zero-allocation BLOB storage for perception vectors (12D)

module SQLiteMemory

using SQLite
using Dates
using JSON3
using Random
using Base.Threads
using Statistics
import DBInterface: prepare, execute, close!

# DBInterface is re-exported by SQLite.jl
const DBI = SQLite.DBInterface

# ============================================================================
# CONSTANTS & CONFIGURATION
# ============================================================================

const DEFAULT_DB_PATH = joinpath(homedir(), ".itheris", "data", "itheris_memory.db")
const MAX_EXPERIENCE_AGE_DAYS = 365  # Keep experiences for 1 year
const PERCEPTION_VECTOR_DIMS = 12    # 12D sensory perception vector (matches SensoryInput)

# ============================================================================
# DATA TYPES
# ============================================================================

"""
    Experience

Represents a recorded experience with context, action, and outcome.
"""
struct Experience
    id::Int
    timestamp::DateTime
    prompt::String
    action::String
    result::String
    success::Bool
    metadata::Dict{String, Any}
    category::String  # :command, :goal, :learning, :error
end

"""
    Learning

Represents a learned pattern or strategy.
"""
struct Learning
    id::Int
    timestamp::DateTime
    pattern::String
    context::String
    outcome::String
    confidence::Float64
    usage_count::Int
end

"""
    RagSummary

Represents a compressed memory summary for RAG retrieval.
"""
struct RagSummary
    id::String
    timestamp::DateTime
    summary_text::String
    retention_score::Float64
    compressed_count::Int
    category::String
end

# ============================================================================
# DATABASE INITIALIZATION - WARDEN-FIRST UNIFIED SCHEMA
# ============================================================================

"""
    ensure_data_directory()

Create the data directory if it doesn't exist.
"""
function ensure_data_directory()
    dir = dirname(DEFAULT_DB_PATH)
    if !isdir(dir)
        mkpath(dir)
    end
end

# Cache for database connections to avoid lock issues
const _db_cache = Dict{String, SQLite.DB}()
const _db_lock = Base.Threads.ReentrantLock()

"""
    init_memory_db(db_path::String=DEFAULT_DB_PATH)

Initialize the SQLite database with the unified schema.
Uses WAL mode and BLOB storage for zero-allocation perception vectors.
This schema is enforced by the Rust Warden to guarantee consistency.
"""
function init_memory_db(db_path::String=DEFAULT_DB_PATH)
    ensure_data_directory()
    
    lock(_db_lock) do
        if haskey(_db_cache, db_path)
            db = _db_cache[db_path]
            # Verify connection is still valid
            try
                DBI.execute(db, "SELECT 1")
                return db
            catch
                delete!(_db_cache, db_path)
            end
        end
        
        db = SQLite.DB(db_path)
        
        # Enable WAL mode for better concurrency
        try
            SQLite.execute(db, "PRAGMA journal_mode=WAL")
            SQLite.execute(db, "PRAGMA synchronous=NORMAL")
            SQLite.execute(db, "PRAGMA foreign_keys=ON")
        catch
        end
        
        # ====================================================================
        # WARDEN-ENFORCED UNIFIED SCHEMA
        # ====================================================================
        
        # Experience table - unified schema for both Rust and Julia
        SQLite.execute(db, """
            CREATE TABLE IF NOT EXISTS experiences (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                timestamp INTEGER NOT NULL,
                intent TEXT NOT NULL,
                raw_context TEXT NOT NULL,
                perception_vector BLOB,
                compacted BOOLEAN DEFAULT 0
            )
        """)
        
        # Stratified memory table (long-term compressed summaries)
        SQLite.execute(db, """
            CREATE TABLE IF NOT EXISTS memory_stratified (
                id TEXT PRIMARY KEY,
                time_start INTEGER NOT NULL,
                time_end INTEGER NOT NULL,
                compressed_summary TEXT NOT NULL,
                semantic_embedding BLOB,
                aggregate_perception BLOB,
                retention_score REAL DEFAULT 1.0,
                compressed_count INTEGER DEFAULT 1,
                category TEXT DEFAULT 'memory',
                compression_level INTEGER DEFAULT 1
            )
        """)
        
        # Learnings table (unified with SqliteJournal)
        SQLite.execute(db, """
            CREATE TABLE IF NOT EXISTS learnings (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                timestamp TEXT NOT NULL,
                pattern TEXT NOT NULL UNIQUE,
                context TEXT,
                outcome TEXT,
                confidence REAL DEFAULT 0.5,
                usage_count INTEGER DEFAULT 1
            )
        """)
        
        # Create indexes for performance
        SQLite.execute(db, """
            CREATE INDEX IF NOT EXISTS idx_experiences_timestamp
            ON experiences(timestamp)
        """)
        
        SQLite.execute(db, """
            CREATE INDEX IF NOT EXISTS idx_experiences_compacted
            ON experiences(compacted, timestamp)
        """)
        
        SQLite.execute(db, """
            CREATE INDEX IF NOT EXISTS idx_learnings_pattern
            ON learnings(pattern)
        """)
        
        SQLite.execute(db, """
            CREATE INDEX IF NOT EXISTS idx_stratified_retention
            ON memory_stratified(retention_score DESC)
        """)
        
        SQLite.execute(db, """
            CREATE INDEX IF NOT EXISTS idx_stratified_timestamp
            ON memory_stratified(time_start)
        """)
        
        _db_cache[db_path] = db
        return db
    end
end

# ============================================================================
# PERCEPTION VECTOR FUNCTIONS (12D BLOB Storage)
# ============================================================================

"""
    encode_perception_vector(features::NTuple{12, Float32}) -> Vector{UInt8}

Encode a 12D perception vector as a 48-byte BLOB (12 × 32-bit float).
Zero-allocation zero-copy encoding for direct storage.
"""
function encode_perception_vector(features::NTuple{12, Float32})::Vector{UInt8}
    return reinterpret(UInt8, features)
end

function encode_perception_vector(features::Vector{Float32})::Vector{UInt8}
    if length(features) != PERCEPTION_VECTOR_DIMS
        @warn "Perception vector dimension mismatch: expected $PERCEPTION_VECTOR_DIMS, got $(length(features))"
        return reinterpret(UInt8, zeros(Float32, PERCEPTION_VECTOR_DIMS))
    end
    return reinterpret(UInt8, NTuple{12, Float32}(features))
end

"""
    decode_perception_vector(blob::Vector{UInt8}) -> NTuple{12, Float32}

Decode a 48-byte BLOB back to a 12D perception vector.
Zero-allocation zero-copy decoding.
"""
function decode_perception_vector(blob::Vector{UInt8})::NTuple{12, Float32}
    if length(blob) >= 48
        return reinterpret(NTuple{12, Float32}, blob)
    else
        return ntuple(i -> 0.0f0, 12)
    end
end

"""
    save_perception_experience!(db::SQLite.DB, intent::String, context::String,
                              features::NTuple{12, Float32}, category::String="general")

Save an experience with its 12D perception vector to the unified schema.
"""
function save_perception_experience!(db::SQLite.DB, intent::String, context::String,
                                    features::NTuple{12, Float32}, 
                                    category::String="general")
    vec_blob = encode_perception_vector(features)
    timestamp_unix = Int(round(time()))
    
    DBI.execute(db, """
        INSERT INTO experiences (timestamp, intent, raw_context, perception_vector, compacted)
        VALUES (?, ?, ?, ?, 0)
    """, (timestamp_unix, intent, context, vec_blob))
    
    return SQLite.last_insert_rowid(db)
end

# ============================================================================
# EXPERIENCE FUNCTIONS
# ============================================================================

"""
    saveExperience(prompt::String, action::String, result::String; 
                   success::Bool=true, metadata::Dict=Dict{String,Any}(), 
                   category::String="general")

Save an experience to the memory database.
"""
function saveExperience(prompt::String, action::String, result::String;
                       success::Bool=true, 
                       metadata::Dict=Dict{String,Any}(),
                       category::String="general",
                       db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    metadata_json = JSON3.write(metadata)
    timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
    
    DBI.execute(db, """
        INSERT INTO experiences (timestamp, intent, raw_context, perception_vector, compacted)
        VALUES (?, ?, ?, ?, 0)
    """, (Int(round(time())), prompt, result, zeros(UInt8, 48)))
    
    return SQLite.last_insert_rowid(db)
end

# ============================================================================
# STRATIFIED COMPILED MEMORY FUNCTIONS
# ============================================================================

const COMPACTION_THRESHOLD_SEC = 7200  # 2 hours
const COMPACTION_BATCH_SIZE = 50

"""
    sweep_eligible_memories(db::SQLite.DB, threshold_sec::Int=COMPACTION_THRESHOLD_SEC)

Fetch uncompacted memories older than threshold for compression.
Returns a vector of NamedTuples with memory data.
"""
function sweep_eligible_memories(db::SQLite.DB, threshold_sec::Int=COMPACTION_THRESHOLD_SEC)
    current_time = Int(round(time()))
    cutoff = current_time - threshold_sec
    
    results = DBI.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector
        FROM experiences 
        WHERE compacted = 0 AND timestamp < ?
        ORDER BY timestamp ASC 
        LIMIT ?
    """, (cutoff, COMPACTION_BATCH_SIZE))
    
    eligible = []
    for row in results
        push!(eligible, (
            id = row.id,
            timestamp = row.timestamp,
            intent = row.intent,
            raw_context = row.raw_context,
            perception_vector = row.perception_vector
        ))
    end
    
    return eligible
end

"""
    compress_memories_to_stratified!(db::SQLite.DB, memories::Vector, 
                                    llm_infer::Function)

Compress memories into stratified long-term table.
Uses provided LLM inference function for summarization.
"""
function compress_memories_to_stratified!(db::SQLite.DB, memories::Vector,
                                          llm_infer::Function)
    isempty(memories) && return 0
    
    # Calculate time bounds
    time_start = minimum(m.timestamp for m in memories)
    time_end = maximum(m.timestamp for m in memories)
    
    # Concatenate context for summarization
    fused_context = join([m.raw_context for m in memories], "\n---\n")
    summary_prompt = "Condense the following system experiences into a dense, factual summary for long-term storage:\n\n" * fused_context
    
    # Generate summary via LLM
    compressed_summary = try
        llm_infer(summary_prompt)
    catch e
        @warn "LLM summarization failed, using raw concatenation" error=e
        fused_context[1:min(500, length(fused_context))]
    end
    
    # Calculate mean perception vector
    decoded_vecs = [decode_perception_vector(m.perception_vector) for m in memories 
                    if m.perception_vector !== missing && m.perception_vector !== nothing]
    
    if !isempty(decoded_vecs)
        # Stack and compute mean
        vec_matrix = reduce(hcat, [collect(v) for v in decoded_vecs])
        mean_vec = mean(vec_matrix, dims=2)
        aggregate_blob = reinterpret(UInt8, NTuple{12, Float32}(tuple(mean_vec...)))
    else
        aggregate_blob = zeros(UInt8, 48)
    end
    
    # Calculate retention score based on recency and count
    age_hours = (time_end - time_start) / 3600.0
    retention_score = min(1.0, 10.0 / max(1.0, age_hours))
    
    # Generate summary embedding (simple hash-based for now)
    embedding = text_to_proxy_embedding(compressed_summary)
    
    # Insert into stratified table
    summary_id = string(hash(fused_context), "_", time_start)
    
    DBI.execute(db, """
        INSERT INTO memory_stratified 
        (id, time_start, time_end, compressed_summary, semantic_embedding, 
         aggregate_perception, retention_score, compressed_count, category, compression_level)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (summary_id, time_start, time_end, compressed_summary, 
          reinterpret(UInt8, embedding), aggregate_blob, retention_score,
          length(memories), "memory", 1))
    
    # Mark originals as compacted and delete
    ids_to_delete = [m.id for m in memories]
    
    SQLite.transaction(db) do
        # Delete compacted experiences (permanent purge)
        for id in ids_to_delete
            DBI.execute(db, "DELETE FROM experiences WHERE id = ?", (id,))
        end
    end
    
    return length(memories)
end

# ============================================================================
# RAG RETRIEVAL FUNCTIONS
# ============================================================================

"""
    retrieve_stratified_memories(db::SQLite.DB, query::String; 
                                  top_k::Int=5, min_score::Float64=0.3)

Retrieve compressed memories via semantic similarity search.
"""
function retrieve_stratified_memories(db::SQLite.DB, query::String; 
                                       top_k::Int=5, min_score::Float64=0.3)
    # Get all stratified summaries
    results = DBI.execute(db, """
        SELECT id, timestamp, compressed_summary, retention_score, aggregate_perception
        FROM memory_stratified 
        ORDER BY retention_score DESC 
        LIMIT 100
    """)
    
    candidates = []
    query_emb = text_to_proxy_embedding(query)
    
    for row in results
        summary = row.compressed_summary
        score = cosine_similarity(query_emb, text_to_proxy_embedding(summary))
        
        if score >= min_score
            agg_perception = row.aggregate_perception === missing ? nothing : row.aggregate_perception
            push!(candidates, (
                id = row.id,
                timestamp = row.timestamp,
                summary = summary,
                score = score,
                retention = row.retention_score,
                aggregate_perception = agg_perception
            ))
        end
    end
    
    # Sort by score descending
    sort!(candidates, by=c -> c.score, rev=true)
    
    return candidates[1:min(top_k, length(candidates))]
end

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

function cosine_similarity(a::Vector{Float32}, b::Vector{Float32})
    dot(a, b) / (norm(a) * norm(b) + eps())
end

function text_to_proxy_embedding(text::String)::Vector{Float32}
    v = zeros(Float32, 384)
    isempty(text) && return v
    for (i, c) in enumerate(text)
        idx = (Int(c) * i) % 384 + 1
        v[idx] += 1.0f0
    end
    nrm = sqrt(sum(v .^ 2))
    nrm > 0 ? v ./= nrm : v
end

"""
    trigger_stratified_compaction!(db::SQLite.DB, llm_infer::Function)

Main entry point for the stratified compaction pipeline.
Called during GC cooldown windows.
"""
function trigger_stratified_compaction!(db::SQLite.DB, llm_infer::Function)
    @info "[COMPACTION] Commencing Stratified Memory Compression..."
    
    # Phase 1: Sweep
    memories = sweep_eligible_memories(db)
    if isempty(memories)
        @info "[COMPACTION] No eligible memories for compression."
        return 0
    end
    
    # Phase 2 & 3: Compress and commit
    compressed_count = compress_memories_to_stratified!(db, memories, llm_infer)
    
    @info "[COMPACTION] Pipeline complete. $compressed_count memories compressed."
    return compressed_count
end

# ============================================================================
# MAINTENANCE FUNCTIONS
# ============================================================================

function cleanupOldExperiences(max_age_days::Int=MAX_EXPERIENCE_AGE_DAYS;
                               db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    cutoff_time = Int(round(time())) - Int(max_age_days * 24 * 3600)
    
    SQLite.execute(db, """
        DELETE FROM experiences 
        WHERE timestamp < ? AND compacted = 1
    """, (cutoff_time,))
    
    return SQLite.changes(db)
end

function getMemorySize(; db_path::String=DEFAULT_DB_PATH)
    if isfile(db_path)
        return filesize(db_path)
    end
    return 0
end

function clearAllMemory(; db_path::String=DEFAULT_DB_PATH)
    if isfile(db_path)
        rm(db_path)
    end
    # Also clear the cached connection
    lock(_db_lock) do
        if haskey(_db_cache, db_path)
            delete!(_db_cache, db_path)
        end
    end
    return true
end

# ============================================================================
# LEARNING FUNCTIONS
# ============================================================================

function saveLearning(pattern::String, context::String, outcome::String;
                       confidence::Float64=0.5,
                       db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
    
    DBI.execute(db, """
        INSERT INTO learnings (timestamp, pattern, context, outcome, confidence, usage_count)
        VALUES (?, ?, ?, ?, ?, 1)
        ON CONFLICT(pattern) 
        DO UPDATE SET 
            confidence = MAX(learnings.confidence, excluded.confidence),
            outcome = excluded.outcome,
            timestamp = excluded.timestamp,
            usage_count = usage_count + 1
    """, (timestamp, pattern, context, outcome, confidence))
    
    for row in DBI.execute(db, "SELECT id, confidence FROM learnings WHERE pattern = ?", (pattern,))
        return row.id, row.confidence
    end
    
    return SQLite.last_insert_rowid(db), confidence
end

function ingest_threat_pattern!(db::SQLite.DB, pattern::String, weight::Float32)
    timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
    
    sql = """
        INSERT INTO learnings (timestamp, pattern, context, outcome, confidence, usage_count)
        VALUES (?, ?, ?, ?, ?, 1)
        ON CONFLICT(pattern) 
        DO UPDATE SET 
            confidence = MAX(learnings.confidence, excluded.confidence),
            timestamp = excluded.timestamp,
            usage_count = usage_count + 1
    """
    
    stmt = DBI.prepare(db, sql)
    DBI.execute(stmt, (timestamp, pattern, "threat", "known_threat", weight))
end

function findLearnings(pattern_query::String; min_confidence::Float64=0.3, limit::Int=5,
                       db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    pattern = "%" * pattern_query * "%"
    
    result = DBI.execute(db, """
        SELECT * FROM learnings 
        WHERE (pattern LIKE ? OR context LIKE ?) AND confidence >= ?
        ORDER BY confidence DESC, usage_count DESC
        LIMIT ?
    """, (pattern, pattern, min_confidence, limit))
    
    learnings = Learning[]
    for row in result
        learning = Learning(
            row.id,
            DateTime(row.timestamp),
            row.pattern,
            row.context,
            row.outcome,
            row.confidence,
            row.usage_count
        )
        push!(learnings, learning)
    end
    
    return learnings
end

function deleteExperience(id::Int; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    DBI.execute(db, "DELETE FROM experiences WHERE id = ?", (id,))
    
    return SQLite.changes(db)
end

# ============================================================================
# EXPERIENCE RETRIEVAL FUNCTIONS
# ============================================================================

"""
    getRecentExperiences(limit::Int=50; db_path::String=DEFAULT_DB_PATH)

Get recent experiences from the database, ordered by timestamp descending.
Maps database columns to Experience struct fields.
"""
function getRecentExperiences(limit::Int=50; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    results = DBI.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector, compacted
        FROM experiences 
        ORDER BY timestamp DESC 
        LIMIT ?
    """, (limit,))
    
    experiences = Experience[]
    for row in results
        # Map DB schema to Experience struct:
        # - intent -> prompt (the user's intent/prompt)
        # - raw_context -> action (the executed command/action)
        # - raw_context -> result (for backward compatibility, using same as action)
        # Note: timestamp in DB is INTEGER (Unix epoch), convert to DateTime
        exp_timestamp = DateTime(1970) + Dates.Millisecond(Int(row.timestamp) * 1000)
        push!(experiences, Experience(
            row.id,
            exp_timestamp,
            row.intent,
            row.raw_context,
            row.raw_context,  # Using raw_context as result for backward compatibility
            true,  # Default success (compacted experiences are considered processed)
            Dict{String, Any}("compacted" => row.compacted),  # Empty metadata with compacted flag
            "general"  # Default category
        ))
    end
    return experiences
end

"""
    recallExperiences(pattern::String; limit::Int=50, db_path::String=DEFAULT_DB_PATH)

Recall experiences matching a pattern in the intent or raw_context fields.
"""
function recallExperiences(pattern::String; limit::Int=50, db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    search_pattern = "%" * pattern * "%"
    
    results = DBI.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector, compacted
        FROM experiences 
        WHERE intent LIKE ? OR raw_context LIKE ?
        ORDER BY timestamp DESC 
        LIMIT ?
    """, (search_pattern, search_pattern, limit))
    
    experiences = Experience[]
    for row in results
        exp_timestamp = DateTime(1970) + Dates.Millisecond(Int(row.timestamp) * 1000)
        push!(experiences, Experience(
            row.id,
            exp_timestamp,
            row.intent,
            row.raw_context,
            row.raw_context,
            true,
            Dict{String, Any}("compacted" => row.compacted),
            "general"
        ))
    end
    return experiences
end

# ============================================================================
# KNOWLEDGE BASE FUNCTIONS (aliases for backward compatibility)
# ============================================================================

"""
    getAllExperiences(; db_path::String=DEFAULT_DB_PATH)

Get all experiences from the database.
"""
function getAllExperiences(; db_path::String=DEFAULT_DB_PATH)
    return getRecentExperiences(10000; db_path=db_path)
end

"""
    addRestrictedZone(target::String, reason::String; db_path::String=DEFAULT_DB_PATH)

Add a target to restricted zones via the learnings table.
"""
function addRestrictedZone(target::String, reason::String; db_path::String=DEFAULT_DB_PATH)
    saveLearning(target, "restricted", reason; confidence=0.9, db_path=db_path)
end

"""
    isTargetRestricted(target::String; db_path::String=DEFAULT_DB_PATH) -> (Bool, String)

Check if a target is in the restricted zones.
Returns (is_restricted, reason).
"""
function isTargetRestricted(target::String; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    results = DBI.execute(db, """
        SELECT pattern, outcome FROM learnings 
        WHERE context = 'restricted' AND pattern = ?
    """, (target,))
    
    for row in results
        return true, row.outcome
    end
    return false, ""
end

"""
    addKnownDevice(ip::String, vendor::String; hostname::String="", db_path::String=DEFAULT_DB_PATH)

Add a known device to the knowledge base.
"""
function addKnownDevice(ip::String, vendor::String; hostname::String="", db_path::String=DEFAULT_DB_PATH)
    # Store device info in learnings table
    saveLearning(ip, "device", "$(vendor) $(hostname)"; db_path=db_path)
end

"""
    getKnowledgeBaseStats(; db_path::String=DEFAULT_DB_PATH) -> Dict

Get comprehensive knowledge base statistics.
"""
function getKnowledgeBaseStats(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    # Total vetos (restricted entries)
    vetos_row = first(DBI.execute(db, "SELECT COUNT(*) as cnt FROM learnings WHERE context = 'restricted'"))
    total_vetos = vetos_row.cnt
    
    # Restricted zone count
    zones = getRestrictedZones(; db_path=db_path)
    restricted_zone_count = length(zones)
    
    # Recent entries (24h) - experiences table uses INTEGER timestamps
    cutoff = Int(round(time())) - 24 * 3600
    recent_row = first(DBI.execute(db, "SELECT COUNT(*) as cnt FROM experiences WHERE timestamp > ?", (cutoff,)))
    recent_entries_24h = recent_row.cnt
    
    # Knowledge entries by context
    entries_result = DBI.execute(db, "SELECT context, COUNT(*) as cnt FROM learnings GROUP BY context")
    knowledge_entries = Dict{String, Int}()
    for row in entries_result
        knowledge_entries[row.context] = row.cnt
    end
    
    # Note: learnings timestamp is TEXT format, so we can't easily compare for trend
    # Return stable trend by default
    trend = "stable"
    
    return Dict{String, Any}(
        "total_vetos" => total_vetos,
        "restricted_zone_count" => restricted_zone_count,
        "recent_entries_24h" => recent_entries_24h,
        "knowledge_entries" => knowledge_entries,
        "trend" => trend
    )
end

"""
    getExperienceStats(; db_path::String=DEFAULT_DB_PATH)

Get statistics about experiences in the database.
"""
function getExperienceStats(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    # Get total count
    total_row = first(DBI.execute(db, "SELECT COUNT(*) as cnt FROM experiences"))
    total_count = total_row.cnt
    
    # Get success rate (experiences that are not compacted = assumed successful)
    success_row = first(DBI.execute(db, "SELECT COUNT(*) as cnt FROM experiences WHERE compacted = 0"))
    successful_count = success_row.cnt
    success_rate = total_count > 0 ? successful_count / total_count : 0.0
    
    return Dict{String, Any}(
        "total_count" => total_count,
        "total_experiences" => total_count,
        "success_rate" => success_rate,
        "successful_count" => successful_count
    )
end

"""
    getRestrictedZones(; db_path::String=DEFAULT_DB_PATH)

Get restricted zones/patterns from learnings table where context indicates restriction.
"""
function getRestrictedZones(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    results = DBI.execute(db, "SELECT pattern FROM learnings WHERE context = 'restricted'")
    
    return [row.pattern for row in results]
end

"""
    getRestrictedZoneStats(; db_path::String=DEFAULT_DB_PATH) -> Dict

Get statistics about restricted zones.
"""
function getRestrictedZoneStats(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    # Get total vetos (usage_count for restricted entries)
    vetos_result = DBI.execute(db, """
        SELECT SUM(usage_count) as total_vetos 
        FROM learnings 
        WHERE context = 'restricted'
    """)
    total_vetos = first(vetos_result).total_vetos
    total_vetos = total_vetos === missing ? 0 : total_vetos
    
    # Get unique restricted patterns
    results = DBI.execute(db, """
        SELECT pattern FROM learnings 
        WHERE context = 'restricted' 
        GROUP BY pattern
    """)
    
    zones = [row.pattern for row in results]
    
    return Dict{String, Any}(
        "count" => length(zones),
        "total_vetos" => total_vetos,
        "zones" => zones
    )
end

"""
    getKnownDevices(; db_path::String=DEFAULT_DB_PATH) -> Vector{Dict}

Get all known devices from the knowledge base.
"""
function getKnownDevices(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    results = DBI.execute(db, """
        SELECT pattern, outcome FROM learnings 
        WHERE context = 'device'
    """)
    
    devices = Dict[]
    for row in results
        push!(devices, Dict("ip" => row.pattern, "vendor" => row.outcome))
    end
    
    return devices
end

"""
    addKnowledgeEntry(phase::String, data::Dict; category::String="general", db_path::String=DEFAULT_DB_PATH)

Add a knowledge entry to the learnings table.
"""
function addKnowledgeEntry(phase::String, data::Dict; category::String="general", db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
    data_json = JSON3.write(data)
    
    DBI.execute(db, """
        INSERT INTO learnings (timestamp, pattern, context, outcome, confidence, usage_count)
        VALUES (?, ?, ?, ?, ?, 1)
        ON CONFLICT(pattern) 
        DO UPDATE SET 
            outcome = excluded.outcome,
            timestamp = excluded.timestamp,
            usage_count = usage_count + 1
    """, (timestamp, phase, category, data_json, 0.5))
end

"""
    getKnowledgeEntries(; category::String="", db_path::String=DEFAULT_DB_PATH) -> Vector{Dict}

Get knowledge entries, optionally filtered by category.
"""
function getKnowledgeEntries(; category::String="", db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    if isempty(category)
        results = DBI.execute(db, "SELECT pattern, context, outcome FROM learnings WHERE context != 'restricted' AND context != 'device'")
    else
        results = DBI.execute(db, "SELECT pattern, context, outcome FROM learnings WHERE context = ?", (category,))
    end
    
    entries = Dict[]
    for row in results
        push!(entries, Dict(
            "phase" => row.pattern,
            "category" => row.context,
            "data" => row.outcome
        ))
    end
    
    return entries
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export
    Experience,
    Learning,
    RagSummary,
    init_memory_db,
    saveExperience,
    deleteExperience,
    findLearnings,
    cleanupOldExperiences,
    getMemorySize,
    clearAllMemory,
    DEFAULT_DB_PATH,
    DBI,
    PERCEPTION_VECTOR_DIMS,
    # Perception vector functions
    encode_perception_vector,
    decode_perception_vector,
    save_perception_experience!,
    # Stratified compaction
    trigger_stratified_compaction!,
    sweep_eligible_memories,
    compress_memories_to_stratified!,
    retrieve_stratified_memories,
    COMPACTION_THRESHOLD_SEC,
    COMPACTION_BATCH_SIZE,
    # Experience retrieval
    getRecentExperiences,
    recallExperiences,
    getAllExperiences,
    getExperienceStats,
    # Knowledge base functions
    getRestrictedZones,
    getRestrictedZoneStats,
    addRestrictedZone,
    isTargetRestricted,
    addKnownDevice,
    getKnownDevices,
    addKnowledgeEntry,
    getKnowledgeEntries,
    getKnowledgeBaseStats

end # module