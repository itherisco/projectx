#!/usr/bin/env julia
# legos/KnowledgeBase.jl - Long-Term Semantic Memory Module
#
# This module acts as Itheris's "Knowledge Base" - a persistent memory system
# that learns from past experiences to avoid repeating mistakes.
#
# Key Features:
#   - Parses knowledge_base.jsonl file (JSON Lines format for memory entries)
#   - Buffered reading to keep RAM usage low (for i3 with 4GB RAM)
#   - check_target_history: Pre-Reflex check if a target was previously restricted
#   - get_performance_trend: Track learning curve over time
#
# The Knowledge Base implements the "Read" path of Level V Intelligence:
#   Reflex (KnowledgeBase): "I know from experience this is bad. Stop now." (~0.1ms)
#   Emotion (SelfCorrection): "I'm feeling frustrated/restricted. Slow down." (~0.05ms)
#   Logic (LLM Reasoning): "This is new. Let me analyze." (~2000ms)

module KnowledgeBase

using Dates

# Include SQLiteMemory module for persistent storage
const SQLITE_MEMORY_PATH = joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "persistence", "SQLiteMemory.jl")
include(SQLITE_MEMORY_PATH)
using .SQLiteMemory

# ============================================================================
# Configuration
# ============================================================================

"""
Path to the SQLite database (replaces JSONL knowledge_base.jsonl)
"""
const DB_PATH = SQLiteMemory.DEFAULT_DB_PATH

"""
Maximum number of lines to read in a single query (buffer limit for RAM efficiency)
Kept for backward compatibility - not used with SQLite
"""
const MAX_LINES_TO_SCAN = 1000

# ============================================================================
# Core Functions
# ============================================================================

"""
    check_target_history(target::String) -> (is_restricted::Bool, reason::String)

Check if a target has a history of being Vetoed or Restricted.
This is the "Pre-Reflex" check - if the target exists in restricted_zones,
Itheris will skip the task immediately without spending CPU cycles on LLM inference.

Uses SQLite for fast lookups (~0.1ms query time).

# Arguments
- `target::String`: The target IP/hostname to check

# Returns
- `is_restricted::Bool`: true if the target was previously restricted/vetoed
- `reason::String`: Explanation of why the target is restricted

# Example
```julia
is_restricted, reason = KnowledgeBase.check_target_history("192.168.1.100")
if is_restricted
    println("Skipping: $reason")
end
```
"""
function check_target_history(target::String)
    return SQLiteMemory.isTargetRestricted(target)
end

"""
    add_restricted_zone(target::String; reason::String="Vetoed by Warden")

Add a target to the restricted zones in the knowledge base.
This is called when the Warden vetoes a target multiple times.

Uses SQLite for persistent storage with veto counting.

# Arguments
- `target::String`: The target IP/hostname to restrict
- `reason::String`: Optional reason for the restriction
"""
function add_restricted_zone(target::String; reason::String="Vetoed by Warden")
    try
        SQLiteMemory.addRestrictedZone(target, reason)
        println("📚 KNOWLEDGE BASE: Added $target to restricted zones")
    catch e
        @warn "Failed to add restricted zone: $e"
    end
end

"""
    add_known_device(ip::String, vendor::String; hostname::String="")

Add a discovered device to the known devices list in the knowledge base.
This is called by PassiveObserver when a new device is detected on the network.

Uses SQLite for persistent storage.

# Arguments
- `ip::String`: The IP address of the discovered device
- `vendor::String`: MAC vendor/manufacturer string
- `hostname::String`: Optional hostname if discovered
"""
function add_known_device(ip::String, vendor::String; hostname::String="")
    try
        SQLiteMemory.addKnownDevice(ip, vendor; hostname=hostname)
        println("📚 KNOWLEDGE BASE: Added known device: $ip ($vendor)")
    catch e
        @warn "Failed to add known device: $e"
    end
end

"""
    get_performance_trend() -> Dict{String, Any}

Get the overall success trend from past 'Sleep' cycles.
Useful for the TUI to show a 'Learning Curve' graph.

Uses SQLite for efficient aggregation queries.

# Returns
- `Dict`: Performance metrics including veto_count, success_count, trend direction
"""
function get_performance_trend()
    try
        stats = SQLiteMemory.getKnowledgeBaseStats()

        # Calculate derived metrics
        total_vetos = stats["total_vetos"]
        restricted_count = stats["restricted_zone_count"]
        recent_entries = stats["recent_entries_24h"]

        # Determine trend based on recent activity
        trend = stats["trend"]

        # Estimate success count from knowledge entries (non-veto events)
        knowledge_entries = stats["knowledge_entries"]
        success_count = sum(values(knowledge_entries)) - restricted_count

        return Dict(
            "status" => "ok",
            "total_entries" => restricted_count + success_count,
            "veto_count" => total_vetos,
            "success_count" => max(0, success_count),
            "recent_entries_24h" => recent_entries,
            "trend" => trend,
            "learning_efficiency" => success_count > 0 ? success_count / max(total_vetos, 1) : 0.0,
            "storage" => "sqlite",
            "database_path" => DB_PATH
        )
    catch e
        return Dict(
            "status" => "error",
            "message" => "Failed to analyze performance trend: $e"
        )
    end
end

"""
    is_knowledge_base_available() -> Bool

Check if the SQLite knowledge base is available and accessible.
"""
function is_knowledge_base_available()
    try
        # Try to initialize the database (creates if doesn't exist)
        SQLiteMemory.init_memory_db()
        return true
    catch
        return false
    end
end

"""
    get_restricted_zones() -> Vector{String}

Get all currently restricted zones from the knowledge base.

Uses SQLite for efficient querying.
"""
function get_restricted_zones()
    try
        return SQLiteMemory.getRestrictedZones()
    catch e
        @warn "Failed to get restricted zones: $e"
        return String[]
    end
end

# ============================================================================
# Exports
# ============================================================================

export
    check_target_history,
    add_restricted_zone,
    add_known_device,
    get_performance_trend,
    is_knowledge_base_available,
    get_restricted_zones,
    DB_PATH,  # Renamed from KB_PATH - now points to SQLite database
    KB_PATH   # Deprecated alias for backward compatibility

# Backward compatibility alias
const KB_PATH = DB_PATH

end # module KnowledgeBase
