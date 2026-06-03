#!/usr/bin/env julia
# legos/Consolidator.jl - Memory Consolidation Module (The "Sleep" Cycle)
#
# This module runs at 4:00 AM (or on manual trigger) to perform Long-Term Reflection.
# It parses the last 24 hours of logs and identifies patterns in Warden Vetos
# to update the permanent knowledge base.
#
# Key Features:
#   - Scheduled sleep cycle (4:00 AM) or manual trigger
#   - Parse GoalJournal for veto patterns
#   - Extract "High Friction" targets (commonly vetoed)
#   - Create "Lessons Learned" summary
#   - Stratified RAG compaction for long-term retention
#

module Consolidator

using JSON3
using Dates
using Statistics
using SQLite
import DBInterface: execute as DBI

const SQLITE_MEMORY_PATH = joinpath(@__DIR__, "..", "adaptive-kernel", "persistence", "SQLiteMemory.jl")
include(SQLITE_MEMORY_PATH)
using .SQLiteMemory

const PERCEPTION_DIMS = 12

# ============================================================================
# Configuration
# ============================================================================

const DEFAULT_JOURNAL_PATH = joinpath(homedir(), ".itheris", "goal_journal.jsonl")
const KNOWLEDGE_BASE_PATH = SQLiteMemory.DEFAULT_DB_PATH
const DEFAULT_READ_COUNT = 500
const SCHEDULED_SLEEP_HOUR = 4

# Stratified compaction thresholds
const STRATIFIED_THRESHOLD_SEC = 7200
const STRATIFIED_BATCH_SIZE = 50

# ============================================================================
# Data Types
# ============================================================================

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
        
        if length(entries) > n
            entries = entries[end-n+1:end]
        end
    catch e
        @error "Failed to read GoalJournal: $e"
    end
    
    return entries
end

function extract_vetoed_targets(entries::Vector{Dict})::Vector{String}
    vetoed = Vector{String}()
    
    for entry in entries
        state = get(entry, "state", nothing)
        if state !== nothing
            status = get(state, "status", nothing)
            target = get(state, "goal_name", nothing)
            
            if status == :denied || status == "denied" || status == :vetoed || status == "vetoed"
                if target !== nothing
                    push!(vetoed, string(target))
                end
            end
            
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

function calculate_success_rate(entries::Vector{Dict})::Float64
    total = length(entries)
    total == 0 && return 0.0
    
    completed = count(e -> begin
        state = get(e, "state", nothing)
        state !== nothing && get(state, "status", nothing) in [:completed, "completed"]
    end for e in entries)
    
    return (completed / total) * 100.0
end

function create_lessons_learned(entries::Vector{Dict})::Dict
    vetoed_targets = extract_vetoed_targets(entries)
    unique_vetos = unique(vetoed_targets)
    success_rate = calculate_success_rate(entries)
    
    return Dict(
        "timestamp" => string(now()),
        "entries_processed" => length(entries),
        "restricted_zones" => unique_vetos,
        "unique_veto_count" => length(unique_vetos),
        "success_rate" => success_rate,
        "veto_patterns" => Dict(
            "total_vetos" => length(vetoed_targets),
            "most_common" => length(unique_vetos) > 0 ? unique_vetos[1:min(5, length(unique_vetos))] : String[]
        )
    )
end

function append_to_knowledge_base(lessons::Dict)::Bool
    try
        SQLiteMemory.addKnowledgeEntry(
            "consolidation",
            lessons,
            category="lessons_learned"
        )
        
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

function rotate_logs()
    try
        if isfile(DEFAULT_JOURNAL_PATH)
            size_bytes = filesize(DEFAULT_JOURNAL_PATH)
            size_mb = size_bytes / (1024 * 1024)
            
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

# ============================================================================
# STRATIFIED COMPILED MEMORY INTEGRATION
# ============================================================================

function trigger_stratified_compaction!(db_path::String=KNOWLEDGE_BASE_PATH;
                                        llm_infer::Function=summarize_with_heuristics)
    db = SQLiteMemory.init_memory_db(db_path)
    
    current_time = time()
    cutoff = current_time - STRATIFIED_THRESHOLD_SEC
    
    memories = DBI.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector 
        FROM experiences 
        WHERE compacted = 0 AND timestamp < ? 
        ORDER BY timestamp ASC 
        LIMIT ?
    """, (Int(cutoff), STRATIFIED_BATCH_SIZE))
    
    eligible = Vector{Dict{String, Any}}()
    for row in memories
        vec_blob = row.perception_vector === missing ? zeros(UInt8, 48) : row.perception_vector
        push!(eligible, Dict(
            "id" => row.id,
            "timestamp" => row.timestamp,
            "intent" => row.intent,
            "raw_context" => row.raw_context,
            "perception_vector" => vec_blob
        ))
    end
    
    isempty(eligible) && return 0
    
    fused_context = join((m["raw_context"] for m in eligible), "\n---\n")
    summary = llm_infer(fused_context)
    
    decoded_vecs = [SQLiteMemory.decode_perception_vector(m["perception_vector"]) 
                    for m in eligible if length(m["perception_vector"]) >= 48]
    
    aggregate_vec = if !isempty(decoded_vecs)
        vec_matrix = reduce(hcat, [collect(v) for v in decoded_vecs])
        mean_vec = mean(vec_matrix, dims=2)
        Float32.(mean_vec)
    else
        zeros(Float32, 12)
    end
    
    time_start = minimum(m["timestamp"] for m in eligible)
    time_end = maximum(m["timestamp"] for m in eligible)
    age_hours = (time_end - time_start) / 3600.0
    retention = clamp(10.0 / max(1.0, age_hours), 0.1, 1.0)
    
    epoch_id = "epoch_$(time_start)_$(length(eligible))_$(randstring(4))"
    agg_blob = SQLiteMemory.encode_perception_vector(NTuple{12, Float32}(Tuple(aggregate_vec)))
    
    DBI.execute(db, """
        INSERT INTO memory_stratified 
        (id, time_start, time_end, compressed_summary, aggregate_perception, 
         retention_score, compressed_count, category, compression_level)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (epoch_id, time_start, time_end, summary, agg_blob, retention,
          length(eligible), "memory", 1))
    
    SQLite.transaction(db) do
        for m in eligible
            DBI.execute(db, "DELETE FROM experiences WHERE id = ?", (m["id"],))
        end
    end
    
    @info "[STRATIFIED] Compressed $(length(eligible)) memories to epoch $epoch_id"
    return length(eligible)
end

function integrate_with_stratified_memory!(rt_state; time_since_gc::Float64=0.0)
    time_since_gc < 120.0 && return nothing
    
    @async begin
        try
            compressed = trigger_stratified_compaction!()
            @info "[STRATIFIED] Async compaction complete: $compressed memories"
        catch e
            @error "[STRATIFIED] Compaction failed" error=e
        end
    end
    
    return nothing
end

function summarize_with_heuristics(text::String)::String
    sentences = split(text, r"[.!?]+")
    keywords = filter(w -> length(w) > 4, split(lowercase(text), r"\W+"))
    
    summary = "Epoch summary: "
    if !isempty(sentences)
        summary *= strip(sentences[1]) * ". "
    end
    
    unique_kw = unique(keywords)
    if !isempty(unique_kw)
        summary *= "Key concepts: " * join(unique_kw[1:min(10, length(unique_kw))], ", ") * "."
    end
    
    return summary
end

# ============================================================================
# Main Sleep Cycle
# ============================================================================

function run_sleep_cycle(manual::Bool=false)::ConsolidationResult
    println("🌙 SYSTEM: Entering Sleep Cycle (Memory Consolidation)...")
    
    current_hour = Dates.hour(now())
    
    if !manual && current_hour != SCHEDULED_SLEEP_HOUR
        println("⏭ SKIP: Not scheduled time (current hour: $current_hour, scheduled: $SCHEDULED_SLEEP_HOUR)")
        return ConsolidationResult(
            now(), 0, String[], 0, 0.0, String[], false, true, nothing
        )
    end
    
    try
        println("📖 Reading recent journal entries...")
        memories = read_recent(DEFAULT_READ_COUNT)
        println("   → Read $(length(memories)) entries")
        
        println("🔍 Analyzing veto patterns...")
        vetoed_targets = extract_vetoed_targets(memories)
        unique_vetos = unique(vetoed_targets)
        println("   → Found $(length(unique_vetos)) unique vetoed targets")
        
        println("📝 Creating lessons learned...")
        lessons = create_lessons_learned(memories)
        
        println("💾 Updating knowledge base...")
        kb_success = append_to_knowledge_base(lessons)
        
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
            String[],
            0,
            0.0,
            String[],
            false,
            false,
            error_msg
        )
    end
end

function should_run_scheduled()::Bool
    current_hour = Dates.hour(now())
    return current_hour == SCHEDULED_SLEEP_HOUR
end

function get_knowledge_base_summary()::Dict
    summary = Dict(
        "total_entries" => 0,
        "restricted_zones" => String[],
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
                    catch
                    end
                end
            end
        end
        
        summary["total_entries"] = length(entries)
        
        all_zones = Set{String}()
        for entry in entries
            zones = get(entry, "restricted_zones", String[])
            for zone in zones
                push!(all_zones, string(zone))
            end
        end
        summary["restricted_zones"] = collect(all_zones)
        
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
    SCHEDULED_SLEEP_HOUR,
    trigger_stratified_compaction!,
    integrate_with_stratified_memory!,
    summarize_with_heuristics,
    STRATIFIED_THRESHOLD_SEC,
    STRATIFIED_BATCH_SIZE,
    PERCEPTION_DIMS

end # module