# autonomy/OnlineLearning.jl - Compliance Learning Protocol
# Converts denied Warden actions into hard constraints for future planning
# Part of the Goal-State Logic system

module OnlineLearning

using SQLite
using Dates
using JSON3
using Logging

export ingest_denial_into_memory, load_compliance_constraints, get_high_confidence_restrictions
export is_action_restricted, filter_plan_by_constraints

const DEFAULT_DB_PATH = joinpath(homedir(), ".itheris", "data", "itheris_memory.db")

"""
    ingest_denial_into_memory(failed_action::Dict, reason::String; db_path::String=DEFAULT_DB_PATH)

Ingests a denied action as a hard constraint. Uses MAX() logic to ensure
the system prioritizes avoiding this error by always remembering the highest
threat severity encountered.

# Arguments
- `failed_action`: Dict containing the denied action with at least a 'pattern' key
- `reason`: String explaining why the action was denied
- `db_path`: Optional custom database path
"""
function ingest_denial_into_memory(failed_action::Dict, reason::String; db_path::String=DEFAULT_DB_PATH)
    pattern = get(failed_action, "pattern", JSON3.write(failed_action))
    confidence = 0.95  # High initial severity for denials
    
    try
        db = SQLite.DB(db_path)
        
        timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
        
        # Use MAX() logic to always keep highest confidence for this pattern
        SQLite.execute(db, """
            INSERT INTO learnings (timestamp, pattern, context, outcome, confidence, usage_count)
            VALUES (?, ?, ?, ?, ?, 1)
            ON CONFLICT(pattern) 
            DO UPDATE SET confidence = MAX(learnings.confidence, excluded.confidence)
        """, (timestamp, pattern, "DENIED_BY_WARDEN: $reason", "denied", confidence))
        
        @info "[LEARNING] Compliance constraint integrated" pattern=pattern reason=reason
        return true
    catch e
        @warn "[LEARNING] Failed to ingest denial" error=e pattern=pattern
        return false
    end
end

"""
    load_compliance_constraints(; min_confidence::Float64=0.9, db_path::String=DEFAULT_DB_PATH)

Load high-confidence compliance restrictions from the learnings table.
These are used to proactively prune reasoning branches before asking Warden.

# Arguments
- `min_confidence`: Minimum confidence threshold for restrictions
- `db_path`: Database path

# Returns
- Vector of pattern strings representing restricted actions
"""
function load_compliance_constraints(; min_confidence::Float64=0.9, db_path::String=DEFAULT_DB_PATH)
    try
        db = SQLite.DB(db_path)
        
        patterns = String[]
        for row in SQLite.execute(db, """
            SELECT pattern FROM learnings 
            WHERE confidence >= ? AND context LIKE '%DENIED_BY_WARDEN%'
            ORDER BY confidence DESC, usage_count DESC
        """, (min_confidence,))
            push!(patterns, row.pattern)
        end
        
        @debug "[LEARNING] Loaded compliance constraints" count=length(patterns)
        return patterns
    catch e
        @warn "[LEARNING] Failed to load compliance constraints" error=e
        return String[]
    end
end

"""
    get_high_confidence_restrictions(; min_confidence::Float64=0.9, db_path::String=DEFAULT_DB_PATH)

Get all high-confidence restrictions with their full details.

# Returns
- Vector of Dicts with pattern, context, confidence, usage_count
"""
function get_high_confidence_restrictions(; min_confidence::Float64=0.9, db_path::String=DEFAULT_DB_PATH)
    try
        db = SQLite.DB(db_path)
        
        restrictions = Dict[]
        for row in SQLite.execute(db, """
            SELECT pattern, context, confidence, usage_count FROM learnings 
            WHERE confidence >= ? AND context LIKE '%DENIED_BY_WARDEN%'
            ORDER BY confidence DESC, usage_count DESC
        """, (min_confidence,))
            push!(restrictions, Dict(
                "pattern" => row.pattern,
                "context" => row.context,
                "confidence" => row.confidence,
                "usage_count" => row.usage_count
            ))
        end
        
        return restrictions
    catch e
        @warn "[LEARNING] Failed to get restrictions" error=e
        return Dict[]
    end
end

"""
    is_action_restricted(action::Dict, restrictions::Vector{String})

Check if an action matches any restricted pattern.

# Arguments
- `action`: Dict containing action to check
- `restrictions`: Vector of restricted pattern strings

# Returns
- Tuple (is_restricted::Bool, matched_pattern::Union{Nothing, String})
"""
function is_action_restricted(action::Dict, restrictions::Vector{String})
    action_str = JSON3.write(action)
    
    for pattern in restrictions
        if occursin(pattern, action_str) || occursin(lowercase(pattern), lowercase(action_str))
            return (true, pattern)
        end
    end
    
    return (false, nothing)
end

"""
    filter_plan_by_constraints(plan_steps::Vector, restrictions::Vector{String})

Filter plan steps against compliance constraints before execution.

# Returns
- Vector of allowed steps (pruned of restricted actions)
"""
function filter_plan_by_constraints(plan_steps::Vector, restrictions::Vector{String})
    allowed_steps = []
    
    for step in plan_steps
        step_dict = step isa Dict ? step : Dict("command" => string(step))
        is_restricted, _ = is_action_restricted(step_dict, restrictions)
        
        if !is_restricted
            push!(allowed_steps, step)
        else
            @debug "[LEARNING] Pruned restricted action from plan" step=step
        end
    end
    
    return allowed_steps
end

end # module OnlineLearning