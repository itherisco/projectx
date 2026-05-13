# MemoryOptimizer.jl - Module 3: The Library (Massive Memory Stress)
# High-volume data ingestion, filtering, and memory optimization
# Operates under strict 1GB heap limit

module MemoryOptimizer

using Dates
using SQLite
using JSON3
using Logging

# Import types
include(joinpath(@__DIR__, "..", "cognition", "types.jl"))
using .CognitionTypes

export ImportanceScorer, optimize_memory!, get_memory_stats, ingest_experiences, filter_by_importance

# ============================================================================
# CONFIGURATION
# ============================================================================

const MAX_HEAP_MB = 950  # Stay under 1GB
const CRITICAL_HEAP_MB = 900  # Aggressive cleanup threshold
const TARGET_RETENTION = 100  # Keep at most 100 most important experiences
const BATCH_SIZE = 500  # Process in batches to control memory

# ============================================================================
# IMPORTANCE SCORER
# ============================================================================

"""
    ImportanceScorer

Scores experiences for retention based on priority, frequency,
recency, and success patterns.
"""
mutable struct ImportanceScorer
    priority_weights::Dict{String, Float64}
    recency_decay::Float64
    frequency_boost::Float64
    success_bonus::Float64
end

"""
    ImportanceScorer(;kwargs...)

Create an ImportanceScorer with configurable weights.

# Keyword Arguments
- `priority_weights::Dict`: Weight for each category (default: uniform)
- `recency_decay::Float64`: How fast old experiences lose value (0.0-1.0)
- `frequency_boost::Float64`: Bonus for frequently occurring patterns
- `success_bonus::Float64`: Bonus for successful experiences
"""
function ImportanceScorer(;
    priority_weights::Dict{String, Float64}=Dict{String, Float64}(),
    recency_decay::Float64=0.95,
    frequency_boost::Float64=1.2,
    success_bonus::Float64=1.5
)
    # Default weights if none provided
    if isempty(priority_weights)
        priority_weights = Dict(
            "command" => 1.0,
            "goal" => 1.5,
            "learning" => 2.0,
            "error" => 0.5,
            "recon" => 0.8,
            "system" => 1.2,
            "security" => 1.8,
            "network" => 0.9,
            "file_ops" => 0.7,
            "memory" => 1.3
        )
    end

    return ImportanceScorer(
        priority_weights,
        recency_decay,
        frequency_boost,
        success_bonus
    )
end

"""
    score_experience(scorer::ImportanceScorer, experience::Dict)::Float64

Calculate importance score for a single experience.

# Scoring Formula:
    score = category_weight × recency_factor × frequency_boost × success_bonus

Where:
- category_weight: Priority of the experience category
- recency_factor: Decays exponentially with age
- frequency_boost: Higher for patterns seen many times
- success_bonus: Higher for successful experiences
"""
function score_experience(scorer::ImportanceScorer, experience::Dict)::Float64
    # Get category
    category = get(experience, "category", "general")
    category_weight = get(scorer.priority_weights, category, 1.0)

    # Recency factor - decays with age
    timestamp_str = get(experience, "timestamp", "")
    recency_factor = 1.0
    if !isempty(timestamp_str)
        try
            ts = DateTime(timestamp_str, "yyyy-mm-ddTHH:MM:SS")
            age_hours = (now() - ts).value / 3600000  # Convert millis to hours
            recency_factor = scorer.recency_decay ^ age_hours
        catch
            recency_factor = 0.5  # Default for unparseable timestamps
        end
    end

    # Frequency boost - based on how many similar experiences exist
    # (Simplified: use metadata if available)
    metadata = get(experience, "metadata", Dict())
    usage_count = get(metadata, "usage_count", 1)
    frequency_boost = min(scorer.frequency_boost, 1.0 + 0.1 * log2(max(usage_count, 1)))

    # Success bonus
    success = get(experience, "success", 1) == 1
    success_bonus = scorer.success_bonus * success + 0.5 * !success

    # Final score
    score = category_weight * recency_factor * frequency_boost * success_bonus

    return score
end

"""
    score_experience_batch(scorer::ImportanceScorer, experiences::Vector{Dict})::Vector{Tuple{Dict, Float64}}

Score a batch of experiences, returning (experience, score) tuples.
"""
function score_experience_batch(scorer::ImportanceScorer, experiences::Vector{Dict})::Vector{Tuple{Dict, Float64}}
    scored = Vector{Tuple{Dict, Float64}}()
    sizehint!(scored, length(experiences))

    for exp in experiences
        push!(scored, (exp, score_experience(scorer, exp)))
    end

    # Sort by score descending
    sort!(scored, by=x -> x[2], rev=true)

    return scored
end

# ============================================================================
# MEMORY OPTIMIZATION
# ============================================================================

"""
    optimize_memory!(db_path::String=SQLiteMemory.DEFAULT_DB_PATH;
                     max_heap_mb::Float64=MAX_HEAP_MB,
                     target_retention::Int=TARGET_RETENTION)::Dict

Perform memory optimization:
1. Check current heap usage
2. If above threshold, fetch all experiences
3. Score them by importance
4. Delete all but the most important ones
5. Run GC

# Returns
- `Dict` with optimization results
"""
function optimize_memory!(;
    db_path::String=SQLiteMemory.DEFAULT_DB_PATH,
    max_heap_mb::Float64=MAX_HEAP_MB,
    target_retention::Int=TARGET_RETENTION
)::Dict

    GC.gc()  # Initial cleanup

    result = Dict(
        "optimized" => false,
        "deleted_count" => 0,
        "retained_count" => 0,
        "heap_before_mb" => 0.0,
        "heap_after_mb" => 0.0,
        "scores_computed" => 0,
        "threshold_mb" => max_heap_mb,
        "target_retention" => target_retention,
        "timestamp" => string(now())
    )

    # Check current heap usage
    current_heap_mb = (Sys.total_memory() - Sys.free_memory()) / 1024^2
    result["heap_before_mb"] = round(current_heap_mb; digits=2)

    if current_heap_mb < max_heap_mb * 0.8
        result["reason"] = "Heap usage ($current_heap_mb MB) below 80% of threshold ($max_heap_mb MB) - optimization not needed"
        @info "MemoryOptimizer: Optimization not needed" current_mb=current_heap_mb threshold=max_heap_mb
        result["heap_after_mb"] = result["heap_before_mb"]
        return result
    end

    @info "MemoryOptimizer: Optimization triggered" current_mb=current_heap_mb threshold=max_heap_mb

    # Create importance scorer
    scorer = ImportanceScorer()

    try
        # Fetch all experiences in batches
        all_experiences = Dict[]
        db = SQLite.DB(db_path)

        # Get total count
        count_result = DBInterface.execute(db, "SELECT COUNT(*) as count FROM experiences")
        total_rows = 0
        for row in count_result
            total_rows = row.count
        end

        result["total_in_db"] = total_rows
        @info "MemoryOptimizer: Processing $total_rows experiences"

        # Fetch in batches to control memory
        offset = 0
        while offset < total_rows
            batch = DBInterface.execute(db,
                "SELECT * FROM experiences ORDER BY timestamp ASC LIMIT ? OFFSET ?",
                (BATCH_SIZE, offset)
            )

            for row in batch
                metadata_str = ismissing(row.metadata) ? "{}" : row.metadata
                try
                    metadata = JSON3.read(metadata_str, Dict)
                catch
                    metadata = Dict()
                end

                push!(all_experiences, Dict(
                    "id" => row.id,
                    "timestamp" => row.timestamp,
                    "prompt" => row.prompt,
                    "action" => row.action,
                    "result" => ismissing(row.result) ? "" : row.result,
                    "success" => row.success == 1,
                    "metadata" => metadata,
                    "category" => row.category
                ))
            end

            offset += BATCH_SIZE

            # GC between batches
            GC.gc()
        end

        SQLite.close(db)

        @info "MemoryOptimizer: Scoring $(length(all_experiences)) experiences"

        # Score all experiences
        scored = score_experience_batch(scorer, all_experiences)
        result["scores_computed"] = length(scored)

        # Determine retention threshold
        retain_count = min(target_retention, length(scored))
        if retain_count < length(scored)
            # Find the cutoff score
            cutoff_score = scored[retain_count][2]
            result["cutoff_score"] = round(cutoff_score; digits=4)
        else
            result["cutoff_score"] = 0.0
        end

        # Separate retained and deleted
        retained_ids = Set{Int64}()
        for i in 1:retain_count
            push!(retained_ids, scored[i][1]["id"])
        end

        # Get IDs to delete
        all_ids = Set(exp["id"] for exp in all_experiences)
        delete_ids = setdiff(all_ids, retained_ids)

        @info "MemoryOptimizer: Retaining $retain_count, deleting $(length(delete_ids))"

        # Delete low-importance experiences
        if !isempty(delete_ids)
            db = SQLite.DB(db_path)

            # Delete in batches
            delete_batch = Int64[]
            deleted_total = 0

            for id in delete_ids
                push!(delete_batch, id)
                if length(delete_batch) >= BATCH_SIZE
                    placeholders = join(fill("?", length(delete_batch)), ",")
                    DBInterface.execute(db, "DELETE FROM experiences WHERE id IN ($placeholders)",
                        tuple(delete_batch...))
                    deleted_total += length(delete_batch)
                    result["deleted_count"] += length(delete_batch)
                    empty!(delete_batch)
                    GC.gc()  # GC after each batch delete
                end
            end

            # Delete remaining
            if !isempty(delete_batch)
                placeholders = join(fill("?", length(delete_batch)), ",")
                DBInterface.execute(db, "DELETE FROM experiences WHERE id IN ($placeholders)",
                    tuple(delete_batch...))
                result["deleted_count"] += length(delete_batch)
            end

            SQLite.close(db)
            @info "MemoryOptimizer: Deleted $(result["deleted_count"]) experiences"
        end

        result["retained_count"] = length(all_experiences) - result["deleted_count"]

        # Force garbage collection
        GC.gc(true)

        # Check post-optimization heap
        post_heap_mb = (Sys.total_memory() - Sys.free_memory()) / 1024^2
        result["heap_after_mb"] = round(post_heap_mb; digits=2)

        result["optimized"] = true
        result["reason"] = "Optimization complete: deleted $(result["deleted_count"]) of $(result["scores_computed"]) experiences"

        @info "MemoryOptimizer: Optimization complete" deleted=result["deleted_count"] retained=result["retained_count"] heap_before=result["heap_before_mb"] heap_after=result["heap_after_mb"]

    catch e
        @error "MemoryOptimizer: Optimization failed" error=e
        result["error"] = string(e)
        GC.gc(true)  # Emergency cleanup
    end

    return result
end

"""
    filter_by_importance(experiences::Vector{Dict}, threshold::Float64)::Vector{Dict}

Filter experiences, keeping only those above the importance threshold.
"""
function filter_by_importance(experiences::Vector{Dict}, threshold::Float64)::Vector{Dict}
    scorer = ImportanceScorer()
    scored = score_experience_batch(scorer, experiences)
    return [exp for (exp, score) in scored if score >= threshold]
end

"""
    ingest_experiences(db_path::String, count::Int)::Dict

Generate and ingest synthetic experiences for testing.
(Wrapper around the Python seed_hippocampus.py for use from Julia)
"""
function ingest_experiences(;count::Int=5000, db_path::String=SQLiteMemory.DEFAULT_DB_PATH)::Dict
    try
        # Check if Python script exists
        script_path = joinpath(dirname(dirname(@__DIR__)), "seed_hippocampus.py")

        if isfile(script_path)
            # Run Python seed script
            cmd = `python3 $script_path --count $count --db-path $db_path`
            output = read(cmd, String)
            println(output)
            return Dict("success" => true, "method" => "python_script", "output" => output)
        else
            # Fallback: Generate directly in Julia
            return _generate_julia_experiences(count, db_path)
        end
    catch e
        @warn "ingest_experiences: Python script failed, falling back to Julia generation" error=e
        return _generate_julia_experiences(count, db_path)
    end
end

"""
    _generate_julia_experiences(count::Int, db_path::String)::Dict

Generate synthetic experiences directly in Julia.
"""
function _generate_julia_experiences(count::Int, db_path::String)::Dict
    categories = ["command", "goal", "learning", "error", "recon", "system", "security", "network"]
    actions = ["check_memory", "compact_gc", "clear_logs", "verify_processes",
               "scan_network", "index_docs", "backup_state", "optimize_runtime"]

    db = SQLite.DB(db_path)

    for i in 1:count
        category = categories[rand(1:length(categories))]
        action = actions[rand(1:length(actions))]
        success = rand() > 0.15
        timestamp = Dates.format(now() - Day(rand(0:30)), "yyyy-mm-ddTHH:MM:SS")

        metadata = Dict(
            "source" => "julia_generator",
            "confidence" => rand(0.1:0.01:0.99),
            "energy_cost" => rand(0.01:0.01:0.5),
            "batch_id" => string(i ÷ 100)
        )

        DBInterface.execute(db,
            "INSERT INTO experiences (timestamp, prompt, action, result, success, metadata, category) VALUES (?, ?, ?, ?, ?, ?, ?)",
            (timestamp,
             "System task $i: $action for $category",
             action,
             success ? "Completed successfully" : "Failed with error",
             success ? 1 : 0,
             JSON3.write(metadata),
             category)
        )

        if i % 1000 == 0
            @info "Generated $i/$count experiences"
            GC.gc()
        end
    end

    SQLite.close(db)
    @info "Julia generation complete: $count experiences"

    return Dict("success" => true, "method" => "julia_generation", "count" => count)
end

# ============================================================================
# DREAM CYCLE INTEGRATION
# ============================================================================

"""
    DreamCycleMemoryOptimizer

Integration with the Oneiric dream cycle for memory optimization
during low metabolic energy states.
"""
mutable struct DreamCycleMemoryOptimizer
    scorer::ImportanceScorer
    last_optimization::Union{DateTime, Nothing}
    min_interval_seconds::Float64
    enabled::Bool
end

"""
    DreamCycleMemoryOptimizer(;kwargs...)

Create a DreamCycleMemoryOptimizer instance.
"""
function DreamCycleMemoryOptimizer(;
    min_interval_seconds::Float64=3600.0,
    enabled::Bool=true
)
    return DreamCycleMemoryOptimizer(
        ImportanceScorer(),
        nothing,
        min_interval_seconds,
        enabled
    )
end

"""
    should_optimize(opt::DreamCycleMemoryOptimizer, current_heap_mb::Float64)::Bool

Check if memory optimization should run based on heap usage and interval.
"""
function should_optimize(opt::DreamCycleMemoryOptimizer, current_heap_mb::Float64)::Bool
    if !opt.enabled
        return false
    end

    # Always optimize if critically high memory
    if current_heap_mb > CRITICAL_HEAP_MB
        return true
    end

    # Check interval
    if opt.last_optimization !== nothing
        elapsed = (now() - opt.last_optimization).value / 1000.0
        return elapsed >= opt.min_interval_seconds && current_heap_mb > MAX_HEAP_MB * 0.7
    end

    return current_heap_mb > MAX_HEAP_MB * 0.7
end

"""
    run_dream_cycle_optimization(opt::DreamCycleMemoryOptimizer, db_path::String)::Dict

Run memory optimization as part of the dream cycle.
"""
function run_dream_cycle_optimization(opt::DreamCycleMemoryOptimizer, db_path::String=SQLiteMemory.DEFAULT_DB_PATH)::Dict
    GC.gc()

    current_heap_mb = (Sys.total_memory() - Sys.free_memory()) / 1024^2

    if !should_optimize(opt, current_heap_mb)
        return Dict(
            "status" => "skipped",
            "current_heap_mb" => round(current_heap_mb; digits=2),
            "reason" => "Memory within acceptable bounds or too recently optimized"
        )
    end

    @info "DreamCycleMemoryOptimizer: Running memory optimization" current_mb=current_heap_mb

    result = optimize_memory!(db_path=db_path)

    opt.last_optimization = now()

    return Dict(
        "status" => "completed",
        "optimization" => result,
        "heap_before_mb" => result["heap_before_mb"],
        "heap_after_mb" => result["heap_after_mb"],
        "deleted" => result["deleted_count"],
        "retained" => result["retained_count"]
    )
end

end  # module MemoryOptimizer