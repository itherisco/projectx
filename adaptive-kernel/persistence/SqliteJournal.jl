#!/usr/bin/env julia
# SqliteJournal.jl - SQLite-based persistence for Itheris Goal System (Unified Schema)
#
# Provides structured storage for goals, experiences, and memories with querying capabilities.
# Uses the unified Warden-enforced schema with BLOB perception vectors.

module SqliteJournal

using SQLite
# DBInterface functions available via SQLite.DBInterface
using Dates
using UUIDs
using JSON3
using Statistics
const DBI = SQLite.DBInterface

# ============================================================================
# CONSTANTS & CONFIGURATION
# ============================================================================

const DEFAULT_DB_PATH = joinpath(homedir(), ".itheris", "itheris_memory.db")
const PERCEPTION_DIMS = 12

# ============================================================================
# DATA TYPES
# ============================================================================

mutable struct GoalState
    id::String
    goal_name::String
    progress_percent::Float64
    timestamp::DateTime
    status::Symbol
    metadata::Dict{String, Any}

    function GoalState(goal_name::String, progress_percent::Float64; 
                       status::Symbol=:active, metadata::Dict=Dict{String, Any}(),
                       timestamp::DateTime=now())
        id = string(uuid4())
        new(id, goal_name, progress_percent, timestamp, Dict{String, Any}(metadata))
    end
end

mutable struct ExperienceEntry
    id::String
    experience_type::String
    content::Dict{String, Any}
    timestamp::DateTime
    source::String
    tags::Vector{String}
    confidence::Float64

    function ExperienceEntry(experience_type::String, content::Dict{String, Any};
                           source::String="brain", tags::Vector{String}=String[],
                           confidence::Float64=1.0, timestamp::DateTime=now())
        id = string(uuid4())
        new(id, experience_type, content, timestamp, source, tags, confidence)
    end
end

mutable struct ActionRecord
    id::String
    action_type::String
    parameters::Dict{String, Any}
    result::Dict{String, Any}
    timestamp::DateTime
    approved::Bool
    risk_level::String
    reasoning::String

    function ActionRecord(action_type::String, parameters::Dict{String, Any};
                        result::Dict{String, Any}=Dict{String, Any}(),
                        approved::Bool=false, risk_level::String="unknown",
                        reasoning::String="", timestamp::DateTime=now())
        id = string(uuid4())
        new(id, action_type, parameters, result, timestamp, approved, risk_level, reasoning)
    end
end

# ============================================================================
# DATABASE INITIALIZATION & SINGLETON - WARDEN-ENFORCED UNIFIED SCHEMA
# ============================================================================

const _DB_SINGLETON = Ref{Union{SQLite.DB, Nothing}}(nothing)
const _DB_SINGLETON_LOCK = Base.Threads.ReentrantLock()

"""
    get_database(db_path::String=DEFAULT_DB_PATH) -> SQLite.DB

Retrieve or lazily initialize the singleton SQLite database instance.
Reuses open file handle and avoids re-executing PRAGMAs and DDL schema/index statements
on every database write in hot cognitive loops.
"""
function get_database(db_path::String=DEFAULT_DB_PATH)::SQLite.DB
    lock(_DB_SINGLETON_LOCK) do
        if _DB_SINGLETON[] === nothing
            _DB_SINGLETON[] = init_database(db_path)
        end
        return _DB_SINGLETON[]
    end
end

function init_database(db_path::String=DEFAULT_DB_PATH)
    dir = dirname(db_path)
    if !isdir(dir)
        mkpath(dir)
    end
    
    db = SQLite.DB(db_path)
    
    # Enable WAL mode and foreign keys
    execute(db, "PRAGMA journal_mode=WAL;")
    execute(db, "PRAGMA synchronous=NORMAL;")
    execute(db, "PRAGMA foreign_keys=ON;")
    
    # Goals table - UUID primary key
    execute(db, """
        CREATE TABLE IF NOT EXISTS goals (
            id TEXT PRIMARY KEY,
            goal_name TEXT NOT NULL,
            progress_percent REAL NOT NULL,
            timestamp INTEGER NOT NULL,
            status TEXT NOT NULL,
            metadata TEXT
        )
    """)
    
    # Experience table - UNIFIED SCHEMA WITH BLOB PERCEPTION
    execute(db, """
        CREATE TABLE IF NOT EXISTS experiences (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp INTEGER NOT NULL,
            intent TEXT NOT NULL,
            raw_context TEXT NOT NULL,
            perception_vector BLOB,
            compacted BOOLEAN DEFAULT 0
        )
    """)
    
    # Stratified memory table (RAG target)
    execute(db, """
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
    
    # Actions table
    execute(db, """
        CREATE TABLE IF NOT EXISTS actions (
            id TEXT PRIMARY KEY,
            action_type TEXT NOT NULL,
            parameters TEXT NOT NULL,
            result TEXT NOT NULL,
            timestamp INTEGER NOT NULL,
            approved INTEGER NOT NULL,
            risk_level TEXT NOT NULL,
            reasoning TEXT NOT NULL
        )
    """)
    
    # Create indexes
    execute(db, "CREATE INDEX IF NOT EXISTS idx_goals_status ON goals(status);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_experiences_timestamp ON experiences(timestamp);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_experiences_compacted ON experiences(compacted, timestamp);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_stratified_retention ON memory_stratified(retention_score DESC);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_actions_timestamp ON actions(timestamp);")
    
    return db
end

# ============================================================================
# PERCEPTION VECTOR FUNCTIONS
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

# ============================================================================
# GOAL OPERATIONS
# ============================================================================

function write_goal_state(db::SQLite.DB, goal_name::String, progress_percent::Float64;
                         status::Symbol=:active, metadata::Dict=Dict{String, Any}())
    goal = GoalState(goal_name, progress_percent; status=status, metadata=metadata)
    execute(db, """
        INSERT INTO goals (id, goal_name, progress_percent, timestamp, status, metadata)
        VALUES (?, ?, ?, ?, ?, ?)
    """, (goal.id, goal.goal_name, goal.progress_percent, Int(round(Dates.value(now()))),
         string(status), JSON3.write(goal.metadata)))
    return goal
end

function read_last_goal_state(db::SQLite.DB)
    stmt = prepare(db, "SELECT id, goal_name, progress_percent, timestamp, status, metadata FROM goals ORDER BY timestamp DESC LIMIT 1")
    result = execute(stmt, ())
    
    for row in result
        goal = GoalState(
            String(row[2]),
            Float64(row[3]),
            timestamp=DateTime(row[4]),
            status=Symbol(row[5]),
            metadata=JSON3.read(String(row[6]))
        )
        goal.id = String(row[1])
        finalize!(stmt)
        return goal
    end
    finalize!(stmt)
    return nothing
end

# ============================================================================
# EXPERIENCE OPERATIONS
# ============================================================================

function write_experience(db::SQLite.DB, experience_type::String, content::Dict{String, Any};
                         source::String="brain", tags::Vector{String}=String[],
                         confidence::Float64=1.0, timestamp::DateTime=now(),
                         perception::NTuple{12, Float32}=ntuple(i -> 0.0f0, 12))
    vec_blob = encode_perception(perception)
    exp = ExperienceEntry(experience_type, content; source=source, tags=tags, 
                          confidence=confidence, timestamp=timestamp)
    execute(db, """
        INSERT INTO experiences (timestamp, intent, raw_context, perception_vector, compacted)
        VALUES (?, ?, ?, ?, 0)
    """, (Int(round(Dates.value(now()))), experience_type, JSON3.write(content), vec_blob))
    return exp
end

function read_experiences(db::SQLite.DB, experience_type::Union{String,Nothing}=nothing;
                         count::Int=100, since::Union{DateTime,Nothing}=nothing)
    query = "SELECT id, timestamp, intent, raw_context, perception_vector FROM experiences 
             WHERE experience_type IS NOT NULL"
    params = Any[]
    
    if experience_type !== nothing
        query *= " AND intent = ?"
        push!(params, experience_type)
    end
    
    if since !== nothing
        query *= " AND timestamp >= ?"
        push!(params, Int(round(Dates.value(since))))
    end
    
    query *= " ORDER BY timestamp DESC LIMIT ?"
    push!(params, count)
    
    stmt = prepare(db, query)
    result = execute(stmt, Tuple(params))
    
    experiences = Vector{ExperienceEntry}()
    for row in result
        vec = decode_perception(get(row, 5, zeros(UInt8, 48)))
        exp = ExperienceEntry(
            get(row, 3, ""),
            JSON3.read(get(row, 4, "{}")),
            source="stratified",
            timestamp=DateTime(get(row, 2, 0)),
        )
        push!(experiences, exp)
    end
    
    finalize!(stmt)
    return experiences
end

# ============================================================================
# ACTION OPERATIONS
# ============================================================================

function write_action(db::SQLite.DB, action_type::String, parameters::Dict{String, Any};
                    result::Dict{String, Any}=Dict{String, Any}(),
                    approved::Bool=false, risk_level::String="unknown",
                    reasoning::String="", timestamp::DateTime=now())
    action = ActionRecord(action_type, parameters; result=result, approved=approved, 
                        risk_level=risk_level, reasoning=reasoning, timestamp=timestamp)
    execute(db, """
        INSERT INTO actions (id, action_type, parameters, result, timestamp, approved, risk_level, reasoning)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    """, (action.id, action.action_type, JSON3.write(action.parameters), 
         JSON3.write(action.result), Int(round(Dates.value(action.timestamp))),
         Int(action.approved), action.risk_level, action.reasoning))
    return action
end

function read_actions(db::SQLite.DB, action_type::Union{String,Nothing}=nothing;
                    approved::Union{Bool,Nothing}=nothing, count::Int=100)
    query = "SELECT id, action_type, parameters, result, timestamp, approved, risk_level, reasoning 
             FROM actions WHERE 1=1"
    params = Any[]
    
    if action_type !== nothing
        query *= " AND action_type = ?"
        push!(params, action_type)
    end
    
    if approved !== nothing
        query *= " AND approved = ?"
        push!(params, Int(approved))
    end
    
    query *= " ORDER BY timestamp DESC LIMIT ?"
    push!(params, count)
    
    stmt = prepare(db, query)
    result = execute(stmt, Tuple(params))
    
    actions = Vector{ActionRecord}()
    for row in result
        action = ActionRecord(
            String(row[2]),
            JSON3.read(String(row[3])),
            JSON3.read(String(row[4])),
            DateTime(row[5]),
            Bool(row[6]),
            String(row[7]),
            String(row[8])
        )
        action.id = String(row[1])
        push!(actions, action)
    end
    
    finalize!(stmt)
    return actions
end

# ============================================================================
# STRATIFIED COMPILED MEMORY FUNCTIONS
# ============================================================================

const COMPACTION_THRESHOLD_SEC = 7200
const COMPACTION_BATCH_SIZE = 50

function sweep_for_stratified(db::SQLite.DB; threshold_sec::Int=COMPACTION_THRESHOLD_SEC)
    current_time = Int(round(time()))
    cutoff = current_time - threshold_sec
    
    DBI.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector 
        FROM experiences 
        WHERE compacted = 0 AND timestamp < ? 
        ORDER BY timestamp ASC 
        LIMIT ?
    """, (cutoff, COMPACTION_BATCH_SIZE))
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export 
    init_database,
    get_database,
    GoalState,
    ExperienceEntry,
    ActionRecord,
    write_goal_state,
    read_last_goal_state,
    write_experience,
    read_experiences,
    write_action,
    read_actions,
    encode_perception,
    decode_perception,
    PERCEPTION_DIMS,
    sweep_for_stratified,
    COMPACTION_THRESHOLD_SEC,
    COMPACTION_BATCH_SIZE

end # module