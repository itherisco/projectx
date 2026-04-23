#!/usr/bin/env julia
# GoalJournal.jl - Persistence & Memory System for Itheris
#
# The "Dream System" - A Message-Pack (msgpack) or JSONL append-only log
# for persisting goals between restarts without bloating Warden's RAM.
#
# Key Features:
#   - Fast append-only JSONL log (crash-safe)
#   - Easy readability by both Rust and Julia
#   - State synchronization with Warden
#   - History tracking and goal resumption

module GoalJournal

using JSON3
using Dates
using Random

# ============================================================================
# CONSTANTS & CONFIGURATION
# ============================================================================

# Default journal file path
const DEFAULT_JOURNAL_PATH = joinpath(homedir(), ".itheris", "goal_journal.jsonl")
const MAX_JOURNAL_SIZE_MB = 10  # Maximum journal size before rotation

# ============================================================================
# DATA TYPES
# ============================================================================

"""
    GoalState
    
    Represents the current state of a goal in the journal.
    """
struct GoalState
    goal_name::String
    progress_percent::Float64
    timestamp::DateTime
    status::Symbol  # :active, :completed, :suspended, :failed
    metadata::Dict{String, Any}
end

function GoalState(
    goal_name::String,
    progress_percent::Float64;
    status::Symbol=:active,
    metadata::Dict=Dict{String, Any}(),
    timestamp::DateTime=now(),
)
    return GoalState(goal_name, progress_percent, timestamp, status, Dict{String, Any}(metadata))
end

"""
    JournalEntry
    
    Single entry in the goal journal (JSONL format).
    """
struct JournalEntry
    state::GoalState
    pulse_id::Int
    source::String  # "brain" or "manual"
end

# ============================================================================
# CORE FUNCTIONS
# ============================================================================

"""
    ensure_journal_directory()

Create the journal directory if it doesn't exist.
"""
function ensure_journal_directory()
    dir = dirname(DEFAULT_JOURNAL_PATH)
    if !isdir(dir)
        mkpath(dir)
    end
end

"""
    write_goal_state(goal_name::String, progress_percent::Float64; 
                    status::Symbol=:active, metadata::Dict=Dict{String, Any}())

Write a goal state to the journal file (append-only JSONL).
"""
function write_goal_state(goal_name::String, progress_percent::Float64;
                         status::Symbol=:active, metadata::Dict=Dict{String, Any}())
    ensure_journal_directory()
    
    # Create the goal state
    state = GoalState(goal_name, progress_percent; status=status, metadata=metadata)
    
    # Create the journal entry
    entry = JournalEntry(state, rand(1:100000), "brain")
    
    # Serialize to JSONL (one JSON object per line)
    json_line = JSON3.write(entry)
    
    # Append to the journal file
    open(DEFAULT_JOURNAL_PATH, "a") do io
        println(io, json_line)
    end
    
    # Check file size and rotate if necessary
    check_and_rotate()
    
    return entry
end

"""
    check_and_rotate()

Check journal size and rotate if it exceeds the maximum.
"""
function check_and_rotate()
    if isfile(DEFAULT_JOURNAL_PATH)
        size_bytes = filesize(DEFAULT_JOURNAL_PATH)
        size_mb = size_bytes / (1024 * 1024)
        
        if size_mb > MAX_JOURNAL_SIZE_MB
            # Rotate: rename old file with timestamp
            timestamp = Dates.format(now(), "yyyymmdd_HHMMSS")
            rotated_path = replace(DEFAULT_JOURNAL_PATH, ".jsonl" => "_$timestamp.jsonl")
            mv(DEFAULT_JOURNAL_PATH, rotated_path)
            println("Journal rotated to: $rotated_path")
        end
    end
end

"""
    read_last_goal_state()

Read the last goal state from the journal (for resumption on startup).
Returns nothing if the journal is empty.
"""
function read_last_goal_state()
    if !isfile(DEFAULT_JOURNAL_PATH)
        return nothing
    end
    
    last_entry = nothing

    # Stream and keep only the latest valid entry to avoid loading full history.
    open(DEFAULT_JOURNAL_PATH, "r") do io
        for line in eachline(io)
            if !isempty(strip(line))
                try
                    last_entry = JSON3.read(line, JournalEntry)
                catch e
                    # Skip malformed lines
                    @warn "Skipping malformed journal entry: $e"
                end
            end
        end
    end
    
    return last_entry
end

"""
    get_journal_history(count::Int=10)

Get the last N entries from the journal history.
"""
function get_journal_history(count::Int=10)
    if !isfile(DEFAULT_JOURNAL_PATH)
        return []
    end
    
    entries = Vector{JournalEntry}()
    
    open(DEFAULT_JOURNAL_PATH, "r") do io
        for line in eachline(io)
            if !isempty(strip(line))
                try
                    entry = JSON3.read(line, JournalEntry)
                    push!(entries, entry)
                catch e
                    # Skip malformed lines
                end
            end
        end
    end
    
    # Return last N entries (bounded slice)
    start_idx = max(1, length(entries) - count + 1)
    return entries[start_idx:end]
end

"""
    get_journal_size()

Get the current journal file size in bytes.
"""
function get_journal_size()
    if isfile(DEFAULT_JOURNAL_PATH)
        return filesize(DEFAULT_JOURNAL_PATH)
    end
    return 0
end

"""
    format_state_message(goal_name::String, progress_percent::Float64)

Format a state message for the Warden in the format:
"STATE:GOAL_NAME:PROGRESS_PERCENT"
"""
function format_state_message(goal_name::String, progress_percent::Float64)
    return "STATE:$(goal_name):$(round(Int, progress_percent))"
end

"""
    clear_journal()

Clear all entries from the journal (for testing/reset).
"""
function clear_journal()
    if isfile(DEFAULT_JOURNAL_PATH)
        rm(DEFAULT_JOURNAL_PATH)
    end
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export
    GoalState,
    JournalEntry,
    write_goal_state,
    read_last_goal_state,
    get_journal_history,
    get_journal_size,
    format_state_message,
    clear_journal,
    DEFAULT_JOURNAL_PATH

end # module