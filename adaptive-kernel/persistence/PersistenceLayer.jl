#!/usr/bin/env julia
# PersistenceLayer.jl - SQLite-based Persistent Storage for ITHERIS Sovereign Cortex
#
# Zero-overhead database layer for persistent state storage using SQLite.
# Handles serialization of Float32 tensor weights via BLOB storage and
# maps dynamic string-to-float state dictionaries to relational schema.
#
# Features:
#   - Binary BLOB storage for zero-copy Float32 tensor serialization
#   - Three-table schema: cortex_metrics, dream_tensors, constitutional_goals
#   - Warm boot restoration of full cognitive state

module PersistenceLayer

using SQLite
using DataFrames
using Dates
using Logging
using SHA
import DBInterface: prepare, execute, close!

export init_database!, init_database, save_cortex_state!, load_latest_cortex_state!,
       save_constitutional_goals!, load_constitutional_goals!,
       check_constitution_drift, resolve_constitution_drift!,
       CortexDB, close_database!, serialize_tensor, deserialize_tensor

# ============================================================================
# DATABASE CONNECTION MANAGEMENT
# ============================================================================

const DEFAULT_DB_PATH = joinpath(homedir(), ".itheris", "cortex_history.db")
const DB_CACHE = Dict{String, SQLite.DB}()
const DB_LOCK = Base.Threads.ReentrantLock()

"""
    CortexDB

Manages SQLite connection for cortex state persistence with WAL mode and thread safety.
"""
struct CortexDB
    db::SQLite.DB
    path::String
    initialized::Bool
end

"""
    _get_or_create_db(db_path::String) -> SQLite.DB

Thread-safe database connection cache with reconnection verification.
"""
function _get_or_create_db(db_path::String)::SQLite.DB
    lock(DB_LOCK) do
        if haskey(DB_CACHE, db_path)
            db = DB_CACHE[db_path]
            try
                # Verify connection is still valid
                SQLite.execute(db, "SELECT 1")
                return db
            catch
                delete!(DB_CACHE, db_path)
            end
        end
        
        # Create directory if needed
        db_dir = dirname(db_path)
        !isdir(db_dir) && mkpath(db_dir)
        
        db = SQLite.DB(db_path)
        
        # Enable WAL mode for better concurrency
        try
            SQLite.execute(db, "PRAGMA journal_mode=WAL")
            SQLite.execute(db, "PRAGMA synchronous=NORMAL")
            SQLite.execute(db, "PRAGMA foreign_keys=ON")
        catch
        end
        
        DB_CACHE[db_path] = db
        return db
    end
end

# ============================================================================
# SCHEMA INITIALIZATION
# ============================================================================

"""
    init_database!(db_path::String=DEFAULT_DB_PATH)::CortexDB

Initializes the SQLite database and establishes the relational schema for
cortex state persistence. Creates three tables:
- cortex_metrics: Historical affective and cognitive metrics
- dream_tensors: Raw binary tensor blobs
- constitutional_goals: Structural priorities for re-seeding
"""
function init_database!(db_path::String=DEFAULT_DB_PATH)::CortexDB
    db = _get_or_create_db(db_path)
    
    # 1. Metrics and Affective States Table
    SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS cortex_metrics (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
        stability REAL, curiosity REAL, boredom REAL, creativity REAL, control REAL,
        arousal REAL, valence REAL, confidence REAL,
        reconstruction_loss REAL
    );
    """)
    
    # 2. Dream Buffer Tensor Storage (Stored as raw binary BLOBs)
    SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS dream_tensors (
        metrics_id INTEGER,
        tensor_blob BLOB,
        FOREIGN KEY(metrics_id) REFERENCES cortex_metrics(id)
    );
    """)
    
    # 3. Constitutional Goals Table
    SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS constitutional_goals (
        metrics_id INTEGER,
        goal_text TEXT,
        priority REAL,
        FOREIGN KEY(metrics_id) REFERENCES cortex_metrics(id)
    );
    """)
    
    # Create indexes for performance
    SQLite.execute(db, """
    CREATE INDEX IF NOT EXISTS idx_metrics_timestamp 
    ON cortex_metrics(timestamp DESC)
    """)
    
    # Constitution manifest table for hash tracking
    SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS constitution_manifest (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
        sha256_hash TEXT NOT NULL,
        resolution_action TEXT NOT NULL
    );
    """)
    
    return CortexDB(db, db_path, true)
end

"""
    close_database!(cortex_db::CortexDB)

Close the database connection and remove from cache.
"""
function close_database!(cortex_db::CortexDB)
    lock(DB_LOCK) do
        if haskey(DB_CACHE, cortex_db.path)
            try
                SQLite.close(DB_CACHE[cortex_db.path])
            catch
            end
            delete!(DB_CACHE, cortex_db.path)
        end
    end
    return nothing
end

# ============================================================================
# TENSOR SERIALIZATION (Zero-Copy BLOB Storage)
# ============================================================================

"""
    serialize_tensor(buffer::Vector{Float32})::Vector{UInt8}

Serialize Float32 vector to raw bytes for BLOB storage.
Uses reinterpret for zero-copy performance - no string parsing overhead.
"""
function serialize_tensor(buffer::Vector{Float32})::Vector{UInt8}
    return reinterpret(UInt8, buffer)
end

"""
    deserialize_tensor(raw_blob::Vector{UInt8})::Vector{Float32}

Reconstruct Float32 array from binary blob without string parsing.
"""
function deserialize_tensor(raw_blob::Vector{UInt8})::Vector{Float32}
    return reinterpret(Float32, raw_blob) |> collect
end

# ============================================================================
# STATE PERSISTENCE
# ============================================================================

"""
    save_cortex_state!(cortex_db::CortexDB, drives::Dict{String, Float32}, 
                       affective_state::Dict{String, Float32},
                       dream_buffer::Vector{Float32}, dream_loss::Float32)

Serializes and saves the active ITHERIS state into the SQLite layer.
Uses zero-copy BLOB serialization for tensor weights.
"""
function save_cortex_state!(cortex_db::CortexDB, drives::Dict{String, Float32},
                           affective_state::Dict{String, Float32},
                           dream_buffer::Vector{Float32}, dream_loss::Float32)
    db = cortex_db.db
    
    # Step 1: Insert core metrics
    insert_metrics_stmt = SQLite.Stmt(db, """
    INSERT INTO cortex_metrics (stability, curiosity, boredom, creativity, control, 
                                arousal, valence, confidence, reconstruction_loss)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
    """)
    
    SQLite.execute(insert_metrics_stmt, [
        get(drives, "stability", 0.0f0),
        get(drives, "curiosity", 0.0f0),
        get(drives, "boredom", 0.0f0),
        get(drives, "creativity", 0.0f0),
        get(drives, "control", 0.0f0),
        get(affective_state, "arousal", 0.0f0),
        get(affective_state, "valence", 0.0f0),
        get(affective_state, "confidence", 0.0f0),
        dream_loss
    ])
    
    # Fetch the ID of the row we just inserted
    metrics_id = SQLite.last_insert_rowid(db)
    
    # Step 2: Serialize Float32 Vector to raw byte array (BLOB) for zero-copy performance
    raw_bytes = serialize_tensor(dream_buffer)
    
    insert_tensor_stmt = SQLite.Stmt(db, """
    INSERT INTO dream_tensors (metrics_id, tensor_blob) VALUES (?, ?);
    """)
    
    SQLite.execute(insert_tensor_stmt, [metrics_id, raw_bytes])
    
    @info "[PERSISTENCE] Core state successfully committed to storage segment." metrics_id dream_loss
    
    return metrics_id
end

# Legacy interface for BrainCore type
"""
    save_cortex_state!(cortex_db::CortexDB, brain_core, dream_loss::Float32)

Legacy interface: Saves BrainCore state using its internal structures.
"""
function save_cortex_state!(cortex_db::CortexDB, brain_core, dream_loss::Float32)
    return save_cortex_state!(cortex_db,
        brain_core.memory.drives,
        brain_core.memory.emotional_state,
        brain_core.dream_buffer.input_buffer,
        dream_loss)
end

"""
    load_latest_cortex_state!(cortex_db::CortexDB)

Loads the absolute latest saved state from the database back into runtime structures.
Returns nothing if no historical states exist.
"""
function load_latest_cortex_state!(cortex_db::CortexDB)
    db = cortex_db.db
    
    # Check if data exists
    try
        result = SQLite.execute(db, "SELECT max(id) as max_id FROM cortex_metrics")
        max_id = nothing
        for row in result
            max_id = row.max_id
        end
        
        max_id === nothing && (max_id = missing)
    catch
        @warn "[PERSISTENCE] No recorded historical states found. Bootstrapping raw slate."
        return nothing
    end
    
    if ismissing(max_id)
        @warn "[PERSISTENCE] No recorded historical states found. Bootstrapping raw slate."
        return nothing
    end
    
    latest_id = max_id

    # Load metrics using DBInterface with parameterized query
    stmt_metrics = prepare(db, "SELECT * FROM cortex_metrics WHERE id = ?")
    df_metrics = execute(stmt_metrics, (latest_id,)) |> DataFrame

    # Load tensor blob with parameterized query
    stmt_tensor = prepare(db, "SELECT tensor_blob FROM dream_tensors WHERE metrics_id = ?")
    df_tensor = execute(stmt_tensor, (latest_id,)) |> DataFrame
    
    # Reconstruct the Float32 array instantly from binary block
    tensor_blob = if nrow(df_tensor) > 0
        df_tensor.tensor_blob[1]
    else
        @warn "[PERSISTENCE] No tensor blob found for latest state"
        UInt8[]
    end
    
    reconstructed_dream = deserialize_tensor(tensor_blob)
    
    # Build result dictionaries from DataFrame
    metrics = Dict{String, Float32}()
    affect = Dict{String, Float32}()
    
    if nrow(df_metrics) > 0
        row = df_metrics
        metrics["stability"] = Float32(row.stability[1])
        metrics["curiosity"] = Float32(row.curiosity[1])
        metrics["boredom"] = Float32(row.boredom[1])
        metrics["creativity"] = Float32(row.creativity[1])
        metrics["control"] = Float32(row.control[1])
        
        affect["arousal"] = Float32(row.arousal[1])
        affect["valence"] = Float32(row.valence[1])
        affect["confidence"] = Float32(row.confidence[1])
    end
    
    return (
        metrics = metrics,
        affect = affect,
        dream_buffer = reconstructed_dream
    )
end

# ============================================================================
# CONSTITUTIONAL GOALS
# ============================================================================

"""
    save_constitutional_goals!(cortex_db::CortexDB, goals::Vector{Dict{String, Any}}, 
                                dream_loss::Float32=0.0f0)::Int

Persists constitutional goals alongside metrics for re-seeding across restarts.
"""
function save_constitutional_goals!(cortex_db::CortexDB, goals::Vector{Dict{String, Any}},
                                    dream_loss::Float32=0.0f0)::Int
    db = cortex_db.db
    
    # First save metrics to get a metrics_id
    metrics_id = save_cortex_state!(cortex_db, Dict{String, Float32}(), Dict{String, Float32}(),
                                     zeros(Float32, 0), dream_loss)
    
    # Insert goals
    insert_goals_stmt = SQLite.Stmt(db, """
    INSERT INTO constitutional_goals (metrics_id, goal_text, priority) VALUES (?, ?, ?);
    """)
    
    for goal in goals
        goal_text = get(goal, "goal", get(goal, "description", ""))
        priority = get(goal, "priority", 0.5f0)
        
        SQLite.execute(insert_goals_stmt, [metrics_id, goal_text, priority])
    end
    
    @info "[PERSISTENCE] Saved $(length(goals)) constitutional goals with metrics_id=$metrics_id"
    return metrics_id
end

"""
    load_constitutional_goals!(cortex_db::CortexDB)::Vector{Dict{String, Any}}

Loads constitutional goals from the most recent state.
"""
function load_constitutional_goals!(cortex_db::CortexDB)::Vector{Dict{String, Any}}
    db = cortex_db.db
    
    # Get latest metrics_id
    try
        result = execute(db, "SELECT max(id) as max_id FROM cortex_metrics")
        max_id = missing
        for row in result
            max_id = row.max_id
        end
        
        (max_id === missing || max_id === nothing) && return Dict{String, Any}[]
    catch
        return Dict{String, Any}[]
    end
    
    # Load goals for latest metrics_id using parameterized query
    goals = Dict{String, Any}[]
    stmt_goals = prepare(db, "SELECT goal_text, priority FROM constitutional_goals WHERE metrics_id = ?")
    goal_result = execute(stmt_goals, (max_id,))
    
    for row in goal_result
        push!(goals, Dict{String, Any}(
            "goal" => row.goal_text,
            "priority" => Float32(row.priority)
        ))
    end
    
    return goals
end

# ============================================================================
# CONSTITUTION DRIFT DETECTION & RESOLUTION
# ============================================================================

"""
    check_constitution_drift(cortex_db::CortexDB, file_hash::String)::Symbol

Check if constitution.json has drifted from the last recorded hash.
Returns :SYNCED, :DRIFTED, or :INITIAL (no records yet).
"""
function check_constitution_drift(cortex_db::CortexDB, file_hash::String)::Symbol
    db = cortex_db.db
    
    result = execute(db, "SELECT sha256_hash FROM constitution_manifest ORDER BY id DESC LIMIT 1")
    last_hash = nothing
    for row in result
        last_hash = row.sha256_hash
    end
    
    if last_hash === nothing
        return :INITIAL
    elseif last_hash != file_hash
        return :DRIFTED
    else
        return :SYNCED
    end
end

"""
    record_constitution_hash!(cortex_db::CortexDB, file_hash::String, action::String)

Record a new constitution hash after resolution.
"""
function record_constitution_hash!(cortex_db::CortexDB, file_hash::String, action::String)
    db = cortex_db.db
    execute(db, "INSERT INTO constitution_manifest (sha256_hash, resolution_action) VALUES (?, ?)", 
            (file_hash, action))
    return SQLite.last_insert_rowid(db)
end

"""
    resolve_constitution_drift!(cortex_db::CortexDB, new_goals::Vector{Dict{String, Any}}, 
                                file_hash::String, strategy::Symbol=:DEFER)::Bool

Resolve constitutional drift with specified strategy.
:DEFER - Keep database as truth, log warning
:FILE_RESET - Overwrite database with fresh file
:MERGE - Smart merge of goals
Returns true if resolution succeeded.
"""
function resolve_constitution_drift!(cortex_db::CortexDB, new_goals::Vector{Dict{String, Any}},
                                    file_hash::String, strategy::Symbol=:DEFER)::Bool
    db = cortex_db.db
    
    if strategy == :DEFER
        @warn "[CONSTITUTION] Drift detected - deferring to database truth. Manual review recommended."
        record_constitution_hash!(cortex_db, file_hash, "DEFER")
        return true
        
    elseif strategy == :FILE_RESET
        @info "[CONSTITUTION] FILE_RESET - overwriting database with fresh constitution"
        execute(db, "DELETE FROM constitutional_goals")
        execute(db, "DELETE FROM cortex_metrics WHERE id NOT IN (SELECT metrics_id FROM dream_tensors)")
        save_constitutional_goals!(cortex_db, new_goals, 0.0f0)
        record_constitution_hash!(cortex_db, file_hash, "FILE_RESET")
        return true
        
    elseif strategy == :MERGE
        @info "[CONSTITUTION] MERGE - integrating goal changes"
        
        # Get existing goals
        existing = execute(db, "SELECT metrics_id, goal_text, priority FROM constitutional_goals ORDER BY metrics_id DESC LIMIT 100")
        goal_map = Dict{String, Float32}()
        for row in existing
            goal_map[row.goal_text] = Float32(row.priority)
        end
        
        # Track changes
        updated = 0
        inserted = 0
        for goal in new_goals
            goal_text = get(goal, "goal", get(goal, "description", ""))
            priority = Float32(get(goal, "priority", 0.5f0))
            
            if haskey(goal_map, goal_text)
                # Update existing
                execute(db, "UPDATE constitutional_goals SET priority = ? WHERE goal_text = ? AND metrics_id = (SELECT MAX(metrics_id) FROM cortex_metrics)", 
                        (priority, goal_text))
                updated += 1
            else
                # Insert new
                save_constitutional_goals!(cortex_db, [goal], 0.0f0)
                inserted += 1
            end
        end
        
        @info "[CONSTITUTION] Merge complete: $updated updated, $inserted inserted"
        record_constitution_hash!(cortex_db, file_hash, "MERGE")
        return true
    else
        @error "[CONSTITUTION] Unknown strategy: $strategy"
        return false
    end
end

# ============================================================================
# STANDALONE FUNCTIONS (for convenience)
# ============================================================================

"""
    init_database(db_path::String=DEFAULT_DB_PATH)

Standalone function to initialize database (returns CortexDB struct).
"""
function init_database(db_path::String=DEFAULT_DB_PATH)
    return init_database!(db_path)
end

end # module PersistenceLayer