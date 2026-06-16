module EpistemicMemory

using SQLite
using DBInterface
using JSON3
using Dates

export init_epistemic_db!, cache_memory_fragment!, retrieve_active_context
export journal_goal_state!, fetch_unresolved_goals
export MemoryFragment, GoalJournalEntry

Base.@kwdef struct MemoryFragment
    role::String
    content::String
    timestamp::Float64
end

Base.@kwdef struct GoalJournalEntry
    goal_id::String
    description::String
    status::String
    created_at::Float64
end

const DB_PATH = joinpath(homedir(), ".itheris", "epistemic_cache.db")

function init_epistemic_db!()
    mkpath(dirname(DB_PATH))
    
    db = SQLite.DB(DB_PATH)
    
    DBInterface.execute(db, """
        CREATE TABLE IF NOT EXISTS epistemic_fragments (
            fragment_id TEXT PRIMARY KEY,
            role TEXT NOT NULL,
            content TEXT NOT NULL,
            certainty_score REAL DEFAULT 1.0,
            timestamp REAL NOT NULL
        );
    """)
    
    DBInterface.execute(db, """
        CREATE TABLE IF NOT EXISTS goal_journal (
            goal_id TEXT PRIMARY KEY,
            description TEXT NOT NULL,
            status TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
    """)
    
    DBInterface.execute(db, "PRAGMA journal_mode = WAL;")
    DBInterface.execute(db, "PRAGMA synchronous = NORMAL;")
    
    return db
end

function cache_memory_fragment!(db::SQLite.DB, fragment::MemoryFragment, certainty::Float64=1.0)
    fragment_id = string(hash(fragment.content * string(fragment.timestamp)))
    
    stmt = DBInterface.prepare(db, """
        INSERT OR REPLACE INTO epistemic_fragments (fragment_id, role, content, certainty_score, timestamp)
        VALUES (?, ?, ?, ?, ?);
    """)
    
    DBInterface.execute(stmt, (fragment_id, fragment.role, fragment.content, certainty, fragment.timestamp))
    return fragment_id
end

function retrieve_active_context(db::SQLite.DB, limit::Int=10)
    cursor = DBInterface.execute(db, """
        SELECT role, content, timestamp FROM epistemic_fragments 
        ORDER BY timestamp DESC LIMIT ?;
    """, (limit,))
    
    fragments = MemoryFragment[]
    for row in cursor
        push!(fragments, MemoryFragment(
            role = row.role,
            content = row.content,
            timestamp = row.timestamp
        ))
    end
    return reverse(fragments)
end

function journal_goal_state!(db::SQLite.DB, entry::GoalJournalEntry)
    now_ts = datetime2unix(now())
    stmt = DBInterface.prepare(db, """
        INSERT INTO goal_journal (goal_id, description, status, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(goal_id) DO UPDATE SET
            status = excluded.status,
            updated_at = excluded.updated_at;
    """)
    
    DBInterface.execute(stmt, (entry.goal_id, entry.description, entry.status, entry.created_at, now_ts))
end

function fetch_unresolved_goals(db::SQLite.DB)
    cursor = DBInterface.execute(db, """
        SELECT goal_id, description, status, created_at FROM goal_journal 
        WHERE status != 'COMPLETED' AND status != 'VETOED';
    """)
    
    entries = GoalJournalEntry[]
    for row in cursor
        push!(entries, GoalJournalEntry(
            goal_id = row.goal_id,
            description = row.description,
            status = row.status,
            created_at = row.created_at
        ))
    end
    return entries
end

end # module EpistemicMemory