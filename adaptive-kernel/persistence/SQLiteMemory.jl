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

module SQLiteMemory

using SQLite
using Dates
using JSON3
using Random
import DBInterface: prepare, execute, close!

# DBInterface is re-exported by SQLite.jl
const DBI = SQLite.DBInterface

# ============================================================================
# CONSTANTS & CONFIGURATION
# ============================================================================

const DEFAULT_DB_PATH = joinpath(homedir(), ".itheris", "data", "itheris_memory.db")
const MAX_EXPERIENCE_AGE_DAYS = 365  # Keep experiences for 1 year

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

# ============================================================================
# DATABASE INITIALIZATION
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

"""
    init_memory_db(db_path::String=DEFAULT_DB_PATH)

Initialize the SQLite database with required tables.
"""
function init_memory_db(db_path::String=DEFAULT_DB_PATH)
    ensure_data_directory()
    
    db = SQLite.DB(db_path)
    
    # Create experiences table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS experiences (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TEXT NOT NULL,
            prompt TEXT NOT NULL,
            action TEXT NOT NULL,
            result TEXT,
            success INTEGER DEFAULT 1,
            metadata TEXT,
            category TEXT DEFAULT 'general'
        )
    """)
    
    # Create learnings table for patterns
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS learnings (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TEXT NOT NULL,
            pattern TEXT NOT NULL,
            context TEXT,
            outcome TEXT,
            confidence REAL DEFAULT 0.5,
            usage_count INTEGER DEFAULT 1
        )
    """)
    
    # Create index for faster queries
    SQLite.execute(db, """
        CREATE INDEX IF NOT EXISTS idx_experiences_timestamp
        ON experiences(timestamp)
    """)

    SQLite.execute(db, """
        CREATE INDEX IF NOT EXISTS idx_experiences_category
        ON experiences(category)
    """)

    SQLite.execute(db, """
        CREATE INDEX IF NOT EXISTS idx_learnings_pattern
        ON learnings(pattern)
    """)

    # ============================================================================
    # NEW TABLES FOR KNOWLEDGEBASE MIGRATION
    # ============================================================================

    # Restricted zones table (replaces knowledge_base.jsonl restricted_zones)
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS restricted_zones (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            target TEXT NOT NULL,
            reason TEXT,
            timestamp TEXT NOT NULL,
            veto_count INTEGER DEFAULT 1
        )
    """)

    # Knowledge entries table (replaces knowledge_base.jsonl lessons learned)
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS knowledge_entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TEXT NOT NULL,
            event TEXT NOT NULL,
            data TEXT,
            category TEXT DEFAULT 'general'
        )
    """)

    # Known devices table (replaces knowledge_base.jsonl device entries)
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS known_devices (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ip TEXT NOT NULL,
            vendor TEXT,
            hostname TEXT,
            discovered_at TEXT NOT NULL
        )
    """)

    # Create indexes for new tables
    SQLite.execute(db, """
        CREATE INDEX IF NOT EXISTS idx_restricted_zones_target
        ON restricted_zones(target)
    """)

    SQLite.execute(db, """
        CREATE INDEX IF NOT EXISTS idx_knowledge_entries_timestamp
        ON knowledge_entries(timestamp)
    """)

    SQLite.execute(db, """
        CREATE INDEX IF NOT EXISTS idx_known_devices_ip
        ON known_devices(ip)
    """)

    return db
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
        INSERT INTO experiences (timestamp, prompt, action, result, success, metadata, category)
        VALUES (?, ?, ?, ?, ?, ?, ?)
    """, (timestamp, prompt, action, result, success ? 1 : 0, metadata_json, category))
    
    # Get the last inserted ID using SQLite's built-in function
    return SQLite.last_insert_rowid(db)
end

"""
    recallExperiences(prompt_query::String; limit::Int=10, db_path::String=DEFAULT_DB_PATH)

Recall experiences similar to a given prompt query.
Uses simple substring matching - more sophisticated methods can be added.
"""
function recallExperiences(prompt_query::String; limit::Int=10, db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    # Use LIKE for simple pattern matching
    pattern = "%" * prompt_query * "%"
    
    # Execute query with prepared statement for proper parameter binding
    stmt = prepare(db, """
        SELECT * FROM experiences 
        WHERE prompt LIKE ? OR action LIKE ? OR result LIKE ?
        ORDER BY timestamp DESC
        LIMIT ?
    """)
    result = execute(stmt, (pattern, pattern, pattern, limit))
    
    # Collect all rows into an array first (avoids forward-only iterator issues)
    row_data = collect(result)
    
    experiences = Experience[]
    for row in row_data
        metadata_str = ismissing(row.metadata) ? "{}" : row.metadata
        metadata = JSON3.read(metadata_str, Dict{String, Any})
        exp = Experience(
            row.id,
            DateTime(row.timestamp),
            row.prompt,
            row.action,
            row.result,
            row.success == 1,
            metadata,
            row.category
        )
        push!(experiences, exp)
    end
    
    return experiences
end

"""
    getRecentExperiences(limit::Int=50; category::Union{String,Nothing}=nothing)

Get recent experiences, optionally filtered by category.
"""
function getRecentExperiences(limit::Int=50; 
                               category::Union{String,Nothing}=nothing,
                               db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    if category === nothing
        stmt = prepare(db, """
            SELECT * FROM experiences 
            ORDER BY timestamp DESC
            LIMIT ?
        """)
        result = execute(stmt, (limit,))
    else
        stmt = prepare(db, """
            SELECT * FROM experiences 
            WHERE category = ?
            ORDER BY timestamp DESC
            LIMIT ?
        """)
        result = execute(stmt, (category, limit))
    end
    
    # Collect rows immediately to avoid forward-only iterator issues
    row_data = collect(result)
    
    experiences = Experience[]
    for row in row_data
        metadata_str = ismissing(row.metadata) ? "{}" : row.metadata
        metadata = JSON3.read(metadata_str, Dict{String, Any})
        exp = Experience(
            row.id,
            DateTime(row.timestamp),
            row.prompt,
            row.action,
            row.result,
            row.success == 1,
            metadata,
            row.category
        )
        push!(experiences, exp)
    end
    
    return experiences
end

"""
    getAllExperiences(; db_path::String=DEFAULT_DB_PATH)::Vector{Experience}

Get all experiences from the database (use with caution for memory reasons).
"""
function getAllExperiences(; db_path::String=DEFAULT_DB_PATH)::Vector{Experience}
    db = init_memory_db(db_path)
    
    stmt = prepare(db, "SELECT * FROM experiences ORDER BY timestamp DESC")
    result = execute(stmt)
    
    # Collect rows immediately to avoid forward-only iterator issues
    row_data = collect(result)
    
    experiences = Experience[]
    for row in row_data
        metadata_str = ismissing(row.metadata) ? "{}" : row.metadata
        metadata = JSON3.read(metadata_str, Dict{String, Any})
        exp = Experience(
            row.id,
            DateTime(row.timestamp),
            row.prompt,
            row.action,
            row.result,
            row.success == 1,
            metadata,
            row.category
        )
        push!(experiences, exp)
    end
    
    return experiences
end

"""
    getExperienceStats(; db_path::String=DEFAULT_DB_PATH)

Get statistics about stored experiences.
"""
function getExperienceStats(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    # Total count
    result = DBI.execute(db, "SELECT COUNT(*) as count FROM experiences")
    total_count = 0
    rows = collect(result)
    if !isempty(rows)
        total_count = rows[1].count
    end
    
    # Success rate
    result = DBI.execute(db, """
        SELECT 
            SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) as successes,
            COUNT(*) as total
        FROM experiences
    """)
    success_rate = 0.0
    rows = collect(result)
    if !isempty(rows)
        successes = ismissing(rows[1].successes) ? 0 : rows[1].successes
        total = ismissing(rows[1].total) ? 0 : rows[1].total
        success_rate = total > 0 ? successes / total : 0.0
    end
    
    # Category breakdown
    result = DBI.execute(db, """
        SELECT category, COUNT(*) as count 
        FROM experiences 
        GROUP BY category
    """)
    categories = Dict{String, Int}()
    rows = collect(result)
    for row in rows
        if !ismissing(row.category)
            categories[row.category] = row.count
        end
    end
    
    return Dict(
        "total_count" => total_count,
        "success_rate" => success_rate,
        "categories" => categories
    )
end

# ============================================================================
# LEARNING FUNCTIONS
# ============================================================================

"""
    saveLearning(pattern::String, context::String, outcome::String; 
                   confidence::Float64=0.5)

Save a learned pattern or strategy.
"""
function saveLearning(pattern::String, context::String, outcome::String;
                     confidence::Float64=0.5,
                     db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
    
    # Check if pattern already exists
    result = DBI.execute(db, """
        SELECT id, usage_count FROM learnings 
        WHERE pattern = ? AND context = ?
    """, (pattern, context))
    
    existing = nothing
    rows = collect(result)
    if !isempty(rows)
        existing = rows[1]
    end
    
    if existing !== nothing
        # Update existing learning
        new_count = existing.usage_count + 1
        new_confidence = min(1.0, confidence + (0.05 * new_count))  # Boost confidence with usage
        
        DBI.execute(db, """
            UPDATE learnings 
            SET outcome = ?, confidence = ?, usage_count = ?, timestamp = ?
            WHERE id = ?
        """, (outcome, new_confidence, new_count, timestamp, existing.id))
        
        return existing.id
    else
        # Insert new learning
        DBI.execute(db, """
            INSERT INTO learnings (timestamp, pattern, context, outcome, confidence, usage_count)
            VALUES (?, ?, ?, ?, ?, ?)
        """, (timestamp, pattern, context, outcome, confidence, 1))
        
        # Get the last inserted ID using SQLite's built-in function
        return SQLite.last_insert_rowid(db)
    end
end

"""
    findLearnings(pattern_query::String; min_confidence::Float64=0.3, limit::Int=5)

Find learned patterns matching a query.
"""
function findLearnings(pattern_query::String; 
                        min_confidence::Float64=0.3, 
                        limit::Int=5,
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
    rows = collect(result)
    for row in rows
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

# ============================================================================
# MAINTENANCE FUNCTIONS
# ============================================================================

"""
    cleanupOldExperiences(max_age_days::Int=MAX_EXPERIENCE_AGE_DAYS)

Remove experiences older than the specified age.
"""
function cleanupOldExperiences(max_age_days::Int=MAX_EXPERIENCE_AGE_DAYS;
                               db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    cutoff_date = Dates.format(now() - Day(max_age_days), "yyyy-mm-dd")
    
    SQLite.execute(db, """
        DELETE FROM experiences 
        WHERE timestamp < ?
    """, (cutoff_date,))
    
    rows_affected = SQLite.changes(db)
    return rows_affected
end

"""
    getMemorySize(; db_path::String=DEFAULT_DB_PATH)

Get the size of the memory database in bytes.
"""
function getMemorySize(; db_path::String=DEFAULT_DB_PATH)
    if isfile(db_path)
        return filesize(db_path)
    end
    return 0
end

"""
    clearAllMemory(; db_path::String=DEFAULT_DB_PATH)

Clear all memory (use with caution - for testing/reset).
"""
function clearAllMemory(; db_path::String=DEFAULT_DB_PATH)
    if isfile(db_path)
        rm(db_path)
    end
    return true
end

# ============================================================================
# RESTRICTED ZONES FUNCTIONS (for KnowledgeBase migration)
# ============================================================================

"""
    addRestrictedZone(target::String, reason::String; db_path::String=DEFAULT_DB_PATH)

Add a target to the restricted zones. If target exists, increment veto_count.
"""
function addRestrictedZone(target::String, reason::String; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")

    # Check if target already exists
    result = DBI.execute(db, """
        SELECT id, veto_count FROM restricted_zones WHERE target = ?
    """, (target,))

    rows = collect(result)
    if !isempty(rows)
        # Update existing entry
        new_count = rows[1].veto_count + 1
        DBI.execute(db, """
            UPDATE restricted_zones
            SET veto_count = ?, timestamp = ?, reason = ?
            WHERE id = ?
        """, (new_count, timestamp, reason, rows[1].id))
        return rows[1].id
    else
        # Insert new entry
        DBI.execute(db, """
            INSERT INTO restricted_zones (target, reason, timestamp, veto_count)
            VALUES (?, ?, ?, ?)
        """, (target, reason, timestamp, 1))
        return SQLite.last_insert_rowid(db)
    end
end

"""
    isTargetRestricted(target::String; db_path::String=DEFAULT_DB_PATH) -> Tuple{Bool, String}

Check if a target is restricted. Returns (is_restricted, reason).
"""
function isTargetRestricted(target::String; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)

    result = DBI.execute(db, """
        SELECT reason, timestamp, veto_count FROM restricted_zones WHERE target = ?
    """, (target,))

    rows = collect(result)
    if !isempty(rows)
        reason = "Learned Avoidance: Target was repeatedly vetoed on $(rows[1].timestamp) (count: $(rows[1].veto_count))"
        return (true, reason)
    end

    return (false, "")
end

"""
    getRestrictedZones(; db_path::String=DEFAULT_DB_PATH) -> Vector{String}

Get all restricted zone targets.
"""
function getRestrictedZones(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    stmt = prepare(db, """
        SELECT target FROM restricted_zones ORDER BY veto_count DESC, timestamp DESC
    """)
    result = execute(stmt)
    
    zones = String[]
    rows = collect(result)
    for row in rows
        push!(zones, row.target)
    end
    
    return zones
end

"""
    getRestrictedZoneStats(; db_path::String=DEFAULT_DB_PATH) -> Dict

Get statistics about restricted zones.
"""
function getRestrictedZoneStats(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)

    result = DBI.execute(db, """
        SELECT COUNT(*) as count, SUM(veto_count) as total_vetos,
               MAX(veto_count) as max_vetos
        FROM restricted_zones
    """)

    rows = collect(result)
    if !isempty(rows)
        return Dict(
            "count" => rows[1].count,
            "total_vetos" => rows[1].total_vetos,
            "max_vetos" => rows[1].max_vetos
        )
    end

    return Dict("count" => 0, "total_vetos" => 0, "max_vetos" => 0)
end

# ============================================================================
# KNOWN DEVICES FUNCTIONS (for KnowledgeBase migration)
# ============================================================================

"""
    addKnownDevice(ip::String, vendor::String; hostname::String="", db_path::String=DEFAULT_DB_PATH)

Add a discovered device to the known devices table.
"""
function addKnownDevice(ip::String, vendor::String; hostname::String="", db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    discovered_at = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")

    # Check if device already exists
    result = DBI.execute(db, """
        SELECT id FROM known_devices WHERE ip = ?
    """, (ip,))

    rows = collect(result)
    if !isempty(rows)
        # Update existing entry
        DBI.execute(db, """
            UPDATE known_devices
            SET vendor = ?, hostname = ?, discovered_at = ?
            WHERE id = ?
        """, (vendor, hostname, discovered_at, rows[1].id))
        return rows[1].id
    else
        # Insert new entry
        DBI.execute(db, """
            INSERT INTO known_devices (ip, vendor, hostname, discovered_at)
            VALUES (?, ?, ?, ?)
        """, (ip, vendor, hostname, discovered_at))
        return SQLite.last_insert_rowid(db)
    end
end

"""
    getKnownDevices(; db_path::String=DEFAULT_DB_PATH) -> Vector{Dict}

Get all known devices.
"""
function getKnownDevices(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    
    stmt = prepare(db, """
        SELECT ip, vendor, hostname, discovered_at FROM known_devices
        ORDER BY discovered_at DESC
    """)
    result = execute(stmt)
    
    devices = Dict[]
    rows = collect(result)
    for row in rows
        push!(devices, Dict(
            "ip" => row.ip,
            "vendor" => row.vendor,
            "hostname" => row.hostname,
            "discovered_at" => row.discovered_at
        ))
    end
    
    return devices
end

# ============================================================================
# KNOWLEDGE ENTRIES FUNCTIONS (for Consolidator migration)
# ============================================================================

"""
    addKnowledgeEntry(event::String, data::Dict; category::String="general", db_path::String=DEFAULT_DB_PATH)

Add a knowledge entry (lessons learned from sleep cycle).
"""
function addKnowledgeEntry(event::String, data::Dict; category::String="general", db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)
    timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
    data_json = JSON3.write(data)

    DBI.execute(db, """
        INSERT INTO knowledge_entries (timestamp, event, data, category)
        VALUES (?, ?, ?, ?)
    """, (timestamp, event, data_json, category))

    return SQLite.last_insert_rowid(db)
end

"""
    getKnowledgeEntries(; category::Union{String,Nothing}=nothing, limit::Int=100, db_path::String=DEFAULT_DB_PATH)

Get knowledge entries, optionally filtered by category.
"""
function getKnowledgeEntries(; category::Union{String,Nothing}=nothing, limit::Int=100, db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)

    if category === nothing
        result = DBI.execute(db, """
            SELECT timestamp, event, data, category FROM knowledge_entries
            ORDER BY timestamp DESC
            LIMIT ?
        """, (limit,))
    else
        result = DBI.execute(db, """
            SELECT timestamp, event, data, category FROM knowledge_entries
            WHERE category = ?
            ORDER BY timestamp DESC
            LIMIT ?
        """, (category, limit))
    end

    entries = Dict[]
    rows = collect(result)
    for row in rows
        data = JSON3.read(row.data, Dict)
        push!(entries, Dict(
            "timestamp" => row.timestamp,
            "event" => row.event,
            "data" => data,
            "category" => row.category
        ))
    end

    return entries
end

"""
    getKnowledgeBaseStats(; db_path::String=DEFAULT_DB_PATH) -> Dict

Get overall knowledge base statistics for performance trend analysis.
"""
function getKnowledgeBaseStats(; db_path::String=DEFAULT_DB_PATH)
    db = init_memory_db(db_path)

    # Count restricted zones
    rz_stats = getRestrictedZoneStats(db_path=db_path)

    # Count knowledge entries by category
    result = DBI.execute(db, """
        SELECT category, COUNT(*) as count FROM knowledge_entries
        GROUP BY category
    """)

    categories = Dict{String, Int}()
    rows = collect(result)
    for row in rows
        categories[row.category] = row.count
    end

    # Get recent entries (last 24 hours)
    yesterday = Dates.format(now() - Day(1), "yyyy-mm-ddTHH:MM:SS")
    result = DBI.execute(db, """
        SELECT COUNT(*) as recent_count FROM knowledge_entries
        WHERE timestamp > ?
    """, (yesterday,))

    recent_count = 0
    rows = collect(result)
    if !isempty(rows)
        recent_count = rows[1].recent_count
    end

    return Dict(
        "restricted_zone_count" => rz_stats["count"],
        "total_vetos" => rz_stats["total_vetos"],
        "knowledge_entries" => categories,
        "recent_entries_24h" => recent_count,
        "trend" => recent_count > 0 ? "active" : "stable"
    )
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export
    Experience,
    Learning,
    init_memory_db,
    saveExperience,
    recallExperiences,
    getRecentExperiences,
    getAllExperiences,
    getExperienceStats,
    saveLearning,
    findLearnings,
    cleanupOldExperiences,
    getMemorySize,
    clearAllMemory,
    DEFAULT_DB_PATH,
    # KnowledgeBase migration functions
    addRestrictedZone,
    isTargetRestricted,
    getRestrictedZones,
    getRestrictedZoneStats,
    addKnownDevice,
    getKnownDevices,
    addKnowledgeEntry,
    getKnowledgeEntries,
    getKnowledgeBaseStats

end # module
