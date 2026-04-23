# GoalJournalExtended.jl - Extended functions for GoalJournal
# These functions are kept separate to avoid incremental compilation issues

const DEFAULT_JOURNAL_PATH = joinpath(homedir(), ".itheris", "goal_journal.jsonl")
const MAX_JOURNAL_SIZE_MB = 10  # Maximum journal size before rotation

using JSON3
using Dates

"""
    read_recent(n::Int=500)
    
    Read the last N entries from the GoalJournal (for Consolidator module).
    
    # Arguments
    - `n::Int`: Number of recent entries to read (default: 500)
    
    # Returns
    - `Vector{JournalEntry}`: Array of journal entries
    
    # Example
    ```julia
    memories = GoalJournal.read_recent(500)
    ```
"""
function read_recent(n::Int=500)::Vector{JournalEntry}
    entries = Vector{JournalEntry}()
    
    if !isfile(DEFAULT_JOURNAL_PATH)
        return entries
    end
    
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
    
    # Return only the last n entries
    if length(entries) > n
        entries = entries[end-n+1:end]
    end
    
    return entries
end

"""
    rotate_logs()
    
    Rotate the GoalJournal when it exceeds the maximum size.
    This is called by the Consolidator after sleep cycle to clear active memory.
"""
function rotate_logs()
    if isfile(DEFAULT_JOURNAL_PATH)
        size_bytes = filesize(DEFAULT_JOURNAL_PATH)
        size_mb = size_bytes / (1024 * 1024)
        
        if size_mb > MAX_JOURNAL_SIZE_MB
            timestamp = Dates.format(now(), "yyyymmdd_HHMMSS")
            rotated_path = replace(DEFAULT_JOURNAL_PATH, ".jsonl" => "_$timestamp.jsonl")
            mv(DEFAULT_JOURNAL_PATH, rotated_path)
            println("Journal rotated to: $rotated_path")
        end
    end
end

"""
    load_since(dt::DateTime)::Vector{JournalEntry}
    
    Load journal entries since a given datetime.
"""
function load_since(dt::DateTime)::Vector{JournalEntry}
    entries = Vector{JournalEntry}()
    
    if !isfile(DEFAULT_JOURNAL_PATH)
        return entries
    end
    
    open(DEFAULT_JOURNAL_PATH, "r") do io
        for line in eachline(io)
            if !isempty(strip(line))
                try
                    entry = JSON3.read(line, JournalEntry)
                    if entry.state.timestamp >= dt
                        push!(entries, entry)
                    end
                catch
                end
            end
        end
    end
    
    return entries
end