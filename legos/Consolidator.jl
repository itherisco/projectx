#!/usr/bin/env julia
# legos/Consolidator.jl - Memory Consolidation Module (The "Sleep" Cycle)
#
# This module runs at 4:00 AM (or on manual trigger) to perform Long-Term Reflection.
# It parses the last 24 hours of logs and identifies patterns in Warden Vetos
# to update the permanent knowledge_base.json.
#
# Key Features:
#   - Scheduled sleep cycle (4:00 AM) or manual trigger
#   - Parse GoalJournal for veto patterns
#   - Extract "High Friction" targets (commonly vetoed)
#   - Create "Lessons Learned" summary
#   - Append to knowledge_base.jsonl
#   - Clear active journal to save RAM

module Consolidator

using JSON3
using Dates
using Statistics

# Include SQLiteMemory for knowledge base operations
const SQLITE_MEMORY_PATH = joinpath(@__DIR__, "..", "adaptive-kernel", "persistence", "SQLiteMemory.jl")
include(SQLITE_MEMORY_PATH)
using .SQLiteMemory

# ============================================================================
# Configuration
# ============================================================================

"""
Default path to the GoalJournal (remains JSONL for high-write efficiency)
"""
const DEFAULT_JOURNAL_PATH = joinpath(homedir(), ".itheris", "goal_journal.jsonl")

"""
Default path to the knowledge base (now SQLite database)
Note: This is kept for reference - actual storage uses SQLiteMemory.DEFAULT_DB_PATH
"""
const KNOWLEDGE_BASE_PATH = SQLiteMemory.DEFAULT_DB_PATH

"""
Default number of recent entries to read from journal
"""
const DEFAULT_READ_COUNT = 500

"""
Scheduled sleep hour (4:00 AM)
"""
const SCHEDULED_SLEEP_HOUR = 4

# ============================================================================
# Data Types
# ============================================================================

"""
    ConsolidationResult

Result of a sleep cycle consolidation operation.
"""
struct ConsolidationResult
    timestamp::DateTime
    entries_processed::Int
    vetoed_targets::Vector{String}
    unique_vetos::Int
    success_rate::Float64
    restricted_zones::Vector{String}
    journal_rotated::Bool
    success::Bool
    error_message::Union{Nothing, String}
end

# ============================================================================
# Core Functions
# ============================================================================

"""
    read_recent(n::Int=500)

Read the last N entries from the GoalJournal.

# Arguments
- `n::Int`: Number of recent entries to read (default: 500)

# Returns
- `Vector{Dict}`: Array of parsed journal entries

# Example
```julia
memories = Consolidator.read_recent(500)
```
"""
function read_recent(n::Int=DEFAULT_READ_COUNT)::Vector{Dict}
    entries = Vector{Dict}()
    
    if !isfile(DEFAULT_JOURNAL_PATH)
        @warn "GoalJournal not found at $DEFAULT_JOURNAL_PATH"
        return entries
    end
    
    try
        open(DEFAULT_JOURNAL_PATH, "r") do io
            for line in eachline(io)
                if !isempty(strip(line))
                    try
                        entry = JSON3.read(line, Dict)
                        push!(entries, entry)
                    catch e
                        @warn "Skipping malformed journal entry: $e"
                    end
                end
            end
        end
        
        # Return only the last n entries
        if length(entries) > n
            entries = entries[end-n+1:end]
        end
        
    catch e
        @error "Failed to read GoalJournal: $e"
    end
    
    return entries
end

"""
    extract_vetoed_targets(entries::Vector{Dict})

Extract targets that were denied/vetoed from journal entries.

# Arguments
- `entries::Vector{Dict}`: Array of journal entries

# Returns
- `Vector{String}`: Array of vetoed target identifiers
"""
function extract_vetoed_targets(entries::Vector{Dict})::Vector{String}
    vetoed = Vector{String}()
    
    for entry in entries
        # Check for denied status in various formats
        state = get(entry, "state", nothing)
        if state !== nothing
            status = get(state, "status", nothing)
            target = get(state, "goal_name", nothing)
            
            # Check for denied/vetoed status
            if status == :denied || status == "denied" || status == :vetoed || status == "vetoed"
                if target !== nothing
                    push!(vetoed, string(target))
                end
            end
            
            # Also check metadata for veto information
            metadata = get(state, "metadata", nothing)
            if metadata !== nothing
                if get(metadata, "vetoed", false) == true
                    target = get(state, "goal_name", "unknown")
                    push!(vetoed, string(target))
                end
            end
        end
    end
    
    return vetoed
end

"""
    calculate_success_rate(entries::Vector{Dict})

Calculate the success rate from journal entries.

# Arguments
- `entries::Vector{Dict}`: Array of journal entries

# Returns
- `Float64`: Success rate as percentage (0-100)
"""
function calculate_success_rate(entries::Vector{Dict})::Float64
    total = length(entries)
    if total == 0
        return 0.0
    end
    
    completed = 0
    for entry in entries
        state = get(entry, "state", nothing)
        if state !== nothing
            status = get(state, "status", nothing)
            if status == :completed || status == "completed"
                completed += 1
            end
        end
    end
    
    return (completed / total) * 100.0
end

"""
    create_lessons_learned(entries::Vector{Dict})

Create a "Lessons Learned" summary from journal entries.

# Arguments
- `entries::Vector{Dict}`: Array of journal entries

# Returns
- `Dict`: Lessons learned summary
"""
function create_lessons_learned(entries::Vector{Dict})::Dict
    # Extract vetoed targets
    vetoed_targets = extract_vetoed_targets(entries)
    unique_vetos = unique(vetoed_targets)
    
    # Calculate success rate
    success_rate = calculate_success_rate(entries)
    
    # Create summary
    lessons = Dict(
        "timestamp" => string(now()),
        "entries_processed" => length(entries),
        "restricted_zones" => unique_vetos,
        "unique_veto_count" => length(unique_vetos),
        "success_rate" => success_rate,
        "veto_patterns" => Dict(
            "total_vetos" => length(vetoed_targets),
            "most_common" => length(unique_vetos) > 0 ? unique_vetos[1:min(5, length(unique_vetos))] : []
        )
    )
    
    return lessons
end

"""
    append_to_knowledge_base(lessons::Dict)

Append lessons learned to the permanent knowledge base (SQLite).
Also adds any restricted zones to the restricted_zones table.

# Arguments
- `lessons::Dict`: Lessons learned summary to append

# Returns
- `Bool`: true if successful
"""
function append_to_knowledge_base(lessons::Dict)::Bool
    try
        # Add the lessons as a knowledge entry
        SQLiteMemory.addKnowledgeEntry(
            "consolidation",
            lessons,
            category="lessons_learned"
        )

        # Also add each restricted zone individually for efficient lookup
        if haskey(lessons, "restricted_zones")
            zones = lessons["restricted_zones"]
            for target in zones
                SQLiteMemory.addRestrictedZone(
                    target,
                    "Auto-added from consolidation (success_rate: $(get(lessons, "success_rate", "unknown"))%)"
                )
            end
        end

        @info "Knowledge base updated" path=KNOWLEDGE_BASE_PATH
        return true

    catch e
        @error "Failed to update knowledge base: $e"
        return false
    end
end

"""
    rotate_logs()

Rotate the GoalJournal to save disk/RAM.
This is called after consolidation to clear active memory.
"""
function rotate_logs()
    try
        if isfile(DEFAULT_JOURNAL_PATH)
            # Get file size
            size_bytes = filesize(DEFAULT_JOURNAL_PATH)
            size_mb = size_bytes / (1024 * 1024)
            
            # Rotate if file is larger than 5MB
            if size_mb > 5.0
                timestamp = Dates.format(now(), "yyyymmdd_HHMMSS")
                rotated_path = replace(DEFAULT_JOURNAL_PATH, ".jsonl" => "_$timestamp.jsonl")
                mv(DEFAULT_JOURNAL_PATH, rotated_path)
                @info "Journal rotated to: $rotated_path"
            end
        end
    catch e
        @warn "Failed to rotate logs: $e"
    end
end

"""
    run_sleep_cycle(manual::Bool=false)

Execute the complete sleep cycle (memory consolidation).

# Arguments
- `manual::Bool`: If true, run regardless of scheduled time (default: false)

# Returns
- `ConsolidationResult`: Result of the consolidation operation

# Example
```julia
result = Consolidator.run_sleep_cycle()
```
"""
function run_sleep_cycle(manual::Bool=false)::ConsolidationResult
    println("🌙 SYSTEM: Entering Sleep Cycle (Memory Consolidation)...")
    
    current_hour = Dates.hour(now())
    
    # Check if we should run (4:00 AM or manual trigger)
    if !manual && current_hour != SCHEDULED_SLEEP_HOUR
        println("⏭ SKIP: Not scheduled time (current hour: $current_hour, scheduled: $SCHEDULED_SLEEP_HOUR)")
        return ConsolidationResult(
            now(), 0, [], 0, 0.0, [], false, true, nothing
        )
    end
    
    try
        # 1. Read the last 500 lines of the GoalJournal
        println("📖 Reading recent journal entries...")
        memories = read_recent(DEFAULT_READ_COUNT)
        println("   → Read $(length(memories)) entries")
        
        # 2. Extract "High Friction" targets (Commonly Vetoed)
        println("🔍 Analyzing veto patterns...")
        vetoed_targets = extract_vetoed_targets(memories)
        unique_vetos = unique(vetoed_targets)
        println("   → Found $(length(unique_vetos)) unique vetoed targets")
        
        # 3. Create a "Lessons Learned" summary
        println("📝 Creating lessons learned...")
        lessons = create_lessons_learned(memories)
        
        # 4. Append to permanent knowledge base
        println("💾 Updating knowledge base...")
        kb_success = append_to_knowledge_base(lessons)
        
        # 5. Clear the active journal to save disk/RAM
        println("🧹 Rotating logs...")
        rotate_logs()
        
        success_rate = calculate_success_rate(memories)
        
        println("✅ SLEEP COMPLETE: Active memory cleared. Knowledge base updated.")
        
        return ConsolidationResult(
            now(),
            length(memories),
            vetoed_targets,
            length(unique_vetos),
            success_rate,
            unique_vetos,
            true,
            true,
            nothing
        )
        
    catch e
        error_msg = string(e)
        @error "Sleep cycle failed: $e"
        println("❌ SLEEP FAILED: $error_msg")
        
        return ConsolidationResult(
            now(),
            0,
            [],
            0,
            0.0,
            [],
            false,
            false,
            error_msg
        )
    end
end

"""
    should_run_scheduled()

Check if the scheduled sleep time has arrived.

# Returns
- `Bool`: true if it's time to run the scheduled sleep cycle
"""
function should_run_scheduled()::Bool
    current_hour = Dates.hour(now())
    return current_hour == SCHEDULED_SLEEP_HOUR
end

"""
    get_knowledge_base_summary()

Get a summary of the knowledge base for display.

# Returns
- `Dict`: Summary of stored knowledge
"""
function get_knowledge_base_summary()::Dict
    summary = Dict(
        "total_entries" => 0,
        "restricted_zones" => [],
        "last_update" => nothing
    )
    
    if !isfile(KNOWLEDGE_BASE_PATH)
        return summary
    end
    
    try
        entries = Vector{Dict}()
        open(KNOWLEDGE_BASE_PATH, "r") do io
            for line in eachline(io)
                if !isempty(strip(line))
                    try
                        entry = JSON3.read(line, Dict)
                        push!(entries, entry)
                    catch e
                        # Skip malformed
                    end
                end
            end
        end
        
        summary["total_entries"] = length(entries)
        
        # Collect all restricted zones
        all_zones = Set{String}()
        for entry in entries
            zones = get(entry, "restricted_zones", [])
            for zone in zones
                push!(all_zones, string(zone))
            end
        end
        summary["restricted_zones"] = collect(all_zones)
        
        # Get last update timestamp
        if length(entries) > 0
            summary["last_update"] = get(entries[end], "timestamp", nothing)
        end
        
    catch e
        @warn "Failed to read knowledge base summary: $e"
    end
    
    return summary
end

# ============================================================================
# Export Functions
# ============================================================================

export
    ConsolidationResult,
    read_recent,
    extract_vetoed_targets,
    calculate_success_rate,
    create_lessons_learned,
    append_to_knowledge_base,
    rotate_logs,
    run_sleep_cycle,
    should_run_scheduled,
    get_knowledge_base_summary,
    DEFAULT_JOURNAL_PATH,
    KNOWLEDGE_BASE_PATH,
    SCHEDULED_SLEEP_HOUR

end # module
