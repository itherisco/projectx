#!/usr/bin/env julia
# SqliteJournal.jl - SQLite-based persistence for Itheris Goal System
#
# Provides structured storage for goals, experiences, and memories with querying capabilities.
# Complements the existing JSONL GoalJournal with relational capabilities.

module SqliteJournal

using SQLite
import DBInterface: prepare, execute, finalize!
using Dates
using UUIDs
using JSON3

# ============================================================================
# CONSTANTS & CONFIGURATION
# ============================================================================

const DEFAULT_DB_PATH = joinpath(homedir(), ".itheris", "itheris_memory.db")
const DB_TIMEOUT_MS = 5000

# ============================================================================
# DATA TYPES
# ============================================================================

"""
    GoalState

Represents the current state of a goal in the journal.
"""
mutable struct GoalState
    id::String
    goal_name::String
    progress_percent::Float64
    timestamp::DateTime
    status::Symbol  # :active, :completed, :suspended, :failed
    metadata::Dict{String, Any}

    function GoalState(goal_name::String, progress_percent::Float64; 
                       status::Symbol=:active, metadata::Dict=Dict{String, Any}(),
                       timestamp::DateTime=now())
        id = string(uuid4())
        new(id, goal_name, progress_percent, timestamp, status, metadata)
    end
end

"""
    ExperienceEntry

Represents a learned experience or memory.
"""
mutable struct ExperienceEntry
    id::String
    experience_type::String  # e.g., "recon_finding", "action_result", "pattern"
    content::Dict{String, Any}
    timestamp::DateTime
    source::String  # "brain", "manual", "sensor"
    tags::Vector{String}
    confidence::Float64  # 0.0 to 1.0

    function ExperienceEntry(experience_type::String, content::Dict{String, Any};
                             source::String="brain", tags::Vector{String}=String[],
                             confidence::Float64=1.0, timestamp::DateTime=now())
        id = string(uuid4())
        new(id, experience_type, content, timestamp, source, tags, confidence)
    end
end

"""
    ActionRecord

Record of an action taken by the system.
"""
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
# DATABASE INITIALIZATION
# ============================================================================

"""
    init_database(db_path::String=DEFAULT_DB_PATH)

Initialize the SQLite database with required tables.
"""
function init_database(db_path::String=DEFAULT_DB_PATH)
    # Ensure directory exists
    dir = dirname(db_path)
    if !isdir(dir)
        mkpath(dir)
    end
    
    # Open connection
    db = SQLite.DB(db_path)
    
    # Enable foreign keys
    execute(db, "PRAGMA foreign_keys = ON;")
    
    # Create tables if they don't exist
    execute(db, """
        CREATE TABLE IF NOT EXISTS goals (
            id TEXT PRIMARY KEY,
            goal_name TEXT NOT NULL,
            progress_percent REAL NOT NULL,
            timestamp TEXT NOT NULL,
            status TEXT NOT NULL,
            metadata TEXT  -- JSON stored as TEXT
        )
    """)
    
    execute(db, """
        CREATE TABLE IF NOT EXISTS experiences (
            id TEXT PRIMARY KEY,
            experience_type TEXT NOT NULL,
            content TEXT NOT NULL,  -- JSON stored as TEXT
            timestamp TEXT NOT NULL,
            source TEXT NOT NULL,
            tags TEXT,  -- JSON array stored as TEXT
            confidence REAL NOT NULL
        )
    """)
    
    execute(db, """
        CREATE TABLE IF NOT EXISTS actions (
            id TEXT PRIMARY KEY,
            action_type TEXT NOT NULL,
            parameters TEXT NOT NULL,  -- JSON stored as TEXT
            result TEXT NOT NULL,  -- JSON stored as TEXT
            timestamp TEXT NOT NULL,
            approved INTEGER NOT NULL,  -- Boolean as INTEGER
            risk_level TEXT NOT NULL,
            reasoning TEXT NOT NULL
        )
    """)
    
    # Create indexes for performance
    execute(db, "CREATE INDEX IF NOT EXISTS idx_goals_status ON goals(status);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_goals_timestamp ON goals(timestamp);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_experiences_type ON experiences(experience_type);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_experiences_timestamp ON experiences(timestamp);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_actions_timestamp ON actions(timestamp);")
    execute(db, "CREATE INDEX IF NOT EXISTS idx_actions_approved ON actions(approved);")
    
    return db
end

# ============================================================================
# GOAL OPERATIONS
# ============================================================================

"""
    write_goal_state(db::SQLite.DB, goal_name::String, progress_percent::Float64;
                     status::Symbol=:active, metadata::Dict=Dict{String, Any}())

Write or update a goal state in the database.
"""
function write_goal_state(db::SQLite.DB, goal_name::String, progress_percent::Float64;
                         status::Symbol=:active, metadata::Dict=Dict{String, Any}())
    # Check if goal already exists (by name)
    stmt = prepare(db, "SELECT id FROM goals WHERE goal_name = ? ORDER BY timestamp DESC LIMIT 1")
    result = execute(stmt, (goal_name,))
    existing_id = nothing
    
    for row in result
        existing_id = row[1]
        break
    end
    finalize!(stmt)
    
    if existing_id !== nothing
        # Update existing goal
        execute(db, """
            UPDATE goals 
            SET progress_percent = ?, timestamp = ?, status = ?, metadata = ?
            WHERE id = ?
        """, (progress_percent, string(now()), string(status), JSON3.write(metadata), existing_id))
        
        return GoalState(goal_name, progress_percent; status=status, metadata=metadata, 
                         timestamp=now())  # Return with existing ID would require fetch
    else
        # Insert new goal
        goal = GoalState(goal_name, progress_percent; status=status, metadata=metadata)
        execute(db, """
            INSERT INTO goals (id, goal_name, progress_percent, timestamp, status, metadata)
            VALUES (?, ?, ?, ?, ?, ?)
        """, (goal.id, goal.goal_name, goal.progress_percent, string(goal.timestamp), 
             string(goal.status), JSON3.write(goal.metadata)))
        
        return goal
    end
end

"""
    read_last_goal_state(db::SQLite.DB)

Read the most recent goal state from the database.
"""
function read_last_goal_state(db::SQLite.DB)
    stmt = prepare(db, """
        SELECT id, goal_name, progress_percent, timestamp, status, metadata 
        FROM goals 
        ORDER BY timestamp DESC 
        LIMIT 1
    """)
    result = execute(stmt, ())
    
    for row in result
        goal = GoalState(
            String(row[2]),  # goal_name
            Float64(row[3]), # progress_percent
            DateTime(row[4]), # timestamp
            Symbol(row[5]),  # status
            Dict{String, Any}(String(k) => v for (k, v) in pairs(JSON3.read(String(row[6]))))  # metadata
        )
        goal.id = String(row[1])  # Set the ID
        finalize!(stmt)
        return goal
    end
    
    finalize!(stmt)
    return nothing
end

"""
    get_goal_history(db::SQLite.DB, count::Int=10)

Get the last N goal states from the database.
"""
function get_goal_history(db::SQLite.DB, count::Int=10)
    stmt = prepare(db, """
        SELECT id, goal_name, progress_percent, timestamp, status, metadata 
        FROM goals 
        ORDER BY timestamp DESC 
        LIMIT ?
    """)
    result = execute(stmt, (count,))
    
    goals = Vector{GoalState}()
    for row in result
        goal = GoalState(
            String(row[2]),  # goal_name
            Float64(row[3]), # progress_percent
            DateTime(row[4]), # timestamp
            Symbol(row[5]),  # status
            JSON3.read(String(row[6]))  # metadata
        )
        goal.id = String(row[1])  # Set the ID
        push!(goals, goal)
    end
    
    finalize!(stmt)
    return goals
end

# ============================================================================
# EXPERIENCE OPERATIONS
# ============================================================================

"""
    write_experience(db::SQLite.DB, experience_type::String, content::Dict{String, Any};
                     source::String="brain", tags::Vector{String}=String[],
                     confidence::Float64=1.0, timestamp::DateTime=now())

Write an experience to the database.
"""
function write_experience(db::SQLite.DB, experience_type::String, content::Dict{String, Any};
                         source::String="brain", tags::Vector{String}=String[],
                         confidence::Float64=1.0, timestamp::DateTime=now())
    exp = ExperienceEntry(experience_type, content; 
                         source=source, tags=tags, confidence=confidence, timestamp=timestamp)
    
    execute(db, """
        INSERT INTO experiences (id, experience_type, content, timestamp, source, tags, confidence)
        VALUES (?, ?, ?, ?, ?, ?, ?)
    """, (exp.id, exp.experience_type, JSON3.write(exp.content), string(exp.timestamp),
         exp.source, JSON3.write(exp.tags), exp.confidence))
    
    return exp
end

"""
    read_experiences(db::SQLite.DB, experience_type::Union{String,Nothing}=nothing;
                     count::Int=100, since::Union{DateTime,Nothing}=nothing,
                     tags::Union{Vector{String},Nothing}=nothing)

Read experiences from the database with optional filtering.
"""
function read_experiences(db::SQLite.DB, experience_type::Union{String,Nothing}=nothing;
                         count::Int=100, since::Union{DateTime,Nothing}=nothing,
                         tags::Union{Vector{String},Nothing}=nothing)
    # Build query dynamically
    query = "SELECT id, experience_type, content, timestamp, source, tags, confidence FROM experiences WHERE 1=1"
    params = Any[]
    
    if experience_type !== nothing
        query *= " AND experience_type = ?"
        push!(params, experience_type)
    end
    
    if since !== nothing
        query *= " AND timestamp >= ?"
        push!(params, string(since))
    end
    
    if tags !== nothing && !isempty(tags)
        # Simple tag matching - checks if any tag exists in the JSON array
        # This is a simplified approach; for production, consider proper JSON querying
        query *= " AND (" 
        for (i, tag) in enumerate(tags)
            if i > 1
                query *= " OR "
            end
            query *= "tags LIKE ?"
            push!(params, "%\"$tag\"%")  # Simple substring match for demonstration
        end
        query *= ")"
    end
    
    query *= " ORDER BY timestamp DESC LIMIT ?"
    push!(params, count)
    
    stmt = prepare(db, query)
    result = execute(stmt, Tuple(params))
    
     experiences = Vector{ExperienceEntry}()
     for row in result
         exp = ExperienceEntry(
             String(row[2]),  # experience_type
             Dict{String, Any}(String(k) => v for (k, v) in pairs(JSON3.read(String(row[3])))),  # content
             source=String(row[5]),
             tags=[String(k) for k in JSON3.read(String(row[6]))],
             confidence=Float64(row[7])
             ; timestamp=DateTime(row[4]))
         exp.id = String(row[1])  # Set the ID
         push!(experiences, exp)
     end
    
    finalize!(stmt)
    return experiences
end

# ============================================================================
# ACTION OPERATIONS
# ============================================================================

"""
    write_action(db::SQLite.DB, action_type::String, parameters::Dict{String, Any};
                 result::Dict{String, Any}=Dict{String, Any}(),
                 approved::Bool=false, risk_level::String="unknown",
                 reasoning::String="", timestamp::DateTime=now())

Write an action record to the database.
"""
function write_action(db::SQLite.DB, action_type::String, parameters::Dict{String, Any};
                     result::Dict{String, Any}=Dict{String, Any}(),
                     approved::Bool=false, risk_level::String="unknown",
                     reasoning::String="", timestamp::DateTime=now())
    action = ActionRecord(action_type, parameters; 
                         result=result, approved=approved, risk_level=risk_level,
                         reasoning=reasoning, timestamp=timestamp)
    
    execute(db, """
        INSERT INTO actions (id, action_type, parameters, result, timestamp, approved, risk_level, reasoning)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    """, (action.id, action.action_type, JSON3.write(action.parameters), 
         JSON3.write(action.result), string(action.timestamp), 
         Int(action.approved), action.risk_level, action.reasoning))
    
    return action
end

"""
    read_actions(db::SQLite.DB, action_type::Union{String,Nothing}=nothing;
                 approved::Union{Bool,Nothing}=nothing, count::Int=100,
                 since::Union{DateTime,Nothing}=nothing)

Read action records from the database with optional filtering.
"""
function read_actions(db::SQLite.DB, action_type::Union{String,Nothing}=nothing;
                     approved::Union{Bool,Nothing}=nothing, count::Int=100,
                     since::Union{DateTime,Nothing}=nothing)
    # Build query dynamically
    query = "SELECT id, action_type, parameters, result, timestamp, approved, risk_level, reasoning FROM actions WHERE 1=1"
    params = Any[]
    
    if action_type !== nothing
        query *= " AND action_type = ?"
        push!(params, action_type)
    end
    
    if approved !== nothing
        query *= " AND approved = ?"
        push!(params, Int(approved))
    end
    
    if since !== nothing
        query *= " AND timestamp >= ?"
        push!(params, string(since))
    end
    
    query *= " ORDER BY timestamp DESC LIMIT ?"
    push!(params, count)
    
    stmt = prepare(db, query)
    result = execute(stmt, Tuple(params))
    
    actions = Vector{ActionRecord}()
    for row in result
        action = ActionRecord(
            String(row[2]),  # action_type
            Dict{String, Any}(String(k) => v for (k, v) in pairs(JSON3.read(String(row[3])))),  # parameters
            Dict{String, Any}(String(k) => v for (k, v) in pairs(JSON3.read(String(row[4])))),  # result
            DateTime(row[5]),  # timestamp
            Bool(row[6]),      # approved
            String(row[7]),    # risk_level
            String(row[8])     # reasoning
        )
        action.id = String(row[1])  # Set the ID
        push!(actions, action)
    end
    
    finalize!(stmt)
    return actions
end

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

"""
    get_database_size(db::SQLite.DB)

Get the size of the database file in bytes.
"""
function get_database_size(db::SQLite.DB)
    # This requires querying the sqlite_master table or using file size
    # For simplicity, we'll use file size approach outside this function
    return 0  # Placeholder
end

"""
    vacuum_database(db::SQLite.DB)

Run VACUUM to defragment the database file.
"""
function vacuum_database(db::SQLite.DB)
    execute(db, "VACUUM;")
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export 
    init_database,
    GoalState,
    ExperienceEntry,
    ActionRecord,
    write_goal_state,
    read_last_goal_state,
    get_goal_history,
    write_experience,
    read_experiences,
    write_action,
    read_actions,
    vacuum_database

end # module