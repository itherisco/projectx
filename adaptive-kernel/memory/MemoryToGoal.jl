# memory/MemoryToGoal.jl - Memory-triggered goal generation
# Transforms recalled experiences into proactive goal suggestions

module MemoryToGoal

using Dates

export MemoryToGoalTranslator, GoalSuggestion, MemoryPattern,
       analyze_memory_patterns, suggest_goal_from_memory,
       get_successful_patterns, get_problematic_patterns

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    MemoryPattern - Identified pattern in memory
"""
struct MemoryPattern
    pattern_type::Symbol  # :sequence, :failure, :success, :recurring
    actions::Vector{String}
    context::String
    frequency::Float32
    success_rate::Float32
    time_span_hours::Float32
    last_occurrence::DateTime
end

"""
    GoalSuggestion - Goal derived from memory analysis
"""
struct GoalSuggestion
    goal::String
    priority::Float32
    confidence::Float32
    source_pattern::MemoryPattern
    rationale::String
end

# ============================================================================
# TRANSLATOR STATE
# ============================================================================

mutable struct MemoryToGoalTranslator
    min_frequency::Float32
    min_success_rate::Float32
    max_goal_recency_hours::Float32
    translation_history::Vector{GoalSuggestion}
end

MemoryToGoalTranslator() = MemoryToGoalTranslator(0.3f0, 0.7f0, 72.0f0, GoalSuggestion[])

# ============================================================================
# PATTERN ANALYSIS
# ============================================================================

"""
    analyze_memory_patterns(experiences::Vector{<:Any})::Vector{MemoryPattern}
Analyze experiences to find significant patterns.
"""
function analyze_memory_patterns(experiences::Vector{<:Any})::Vector{MemoryPattern}
    patterns = MemoryPattern[]
    
    # Group experiences by time windows
    time_windows = Dict{Int, Vector{<:Any}}()
    for exp in experiences
        hour_key = Int(floor(Dates.value(exp.timestamp) / (3600 * 1000)))
        if !haskey(time_windows, hour_key)
            time_windows[hour_key] = []
        end
        push!(time_windows[hour_key], exp)
    end
    
    # Find recurring action sequences
    sequence_counts = Dict{Vector{String}, Int}()
    for (hour, exps) in time_windows
        if length(exps) >= 3
            # Sort by timestamp within window
            sorted = sort(exps, by=e -> e.timestamp)
            actions = [e.action for e in sorted]
            
            # Find subsequences
            for len in 3:length(actions)
                for i in 1:(length(actions) - len + 1)
                    seq = actions[i:i+len-1]
                    key = tuple(seq...)
                    sequence_counts[key] = get(sequence_counts, key, 0) + 1
                end
            end
        end
    end
    
    # Convert frequent sequences to patterns
    for (seq, count) in sequence_counts
        if count >= 2
            # Determine success rate
            success_count = 0
            for seq_tuple in keys(sequence_counts)
                if seq_tuple == seq && count == sequence_counts[seq_tuple]
                    success_count += 1
                end
            end
            success_rate = count > 0 ? Float32(success_count) / Float32(count) : 0.5f0
            
            push!(patterns, MemoryPattern(
                :sequence,
                collect(seq),
                "recurring_$(count)_times",
                Float32(count),
                success_rate,
                24.0f0,  # assume daily pattern
                now()
            ))
        end
    end
    
    return patterns
end

# ============================================================================
# GOAL GENERATION
# ============================================================================

"""
    suggest_goal_from_memory(translator::MemoryToGoalTranslator, patterns::Vector{MemoryPattern})::GoalSuggestion
Generate goal suggestions from identified patterns.
"""
function suggest_goal_from_memory(translator::MemoryToGoalTranslator, patterns::Vector{MemoryPattern})::GoalSuggestion
    # Find the most relevant pattern
    candidates = filter(p -> p.frequency >= translator.min_frequency && 
                             p.success_rate >= translator.min_success_rate &&
                             Dates.value(now() - p.last_occurrence) / (3600 * 1000) <= translator.max_goal_recency_hours,
                      patterns)
    
    isempty(candidates) && return nothing
    
    # Sort by frequency * success_rate
    sort!(candidates, by=p -> p.frequency * p.success_rate, rev=true)
    
    best_pattern = first(candidates)
    
    goal_str = "Reproduce successful pattern: $(join(best_pattern.actions, " -> "))"
    priority = min(1.0f0, best_pattern.frequency * best_pattern.success_rate)
    confidence = best_pattern.success_rate
    rationale = "Pattern observed $(best_pattern.frequency) times with $((round(Int, confidence * 100)))% success rate"
    
    suggestion = GoalSuggestion(goal_str, priority, confidence, best_pattern, rationale)
    push!(translator.translation_history, suggestion)
    
    return suggestion
end

"""
    get_successful_patterns(experiences::Vector{<:Any}; min_success::Bool=true)::Vector{Dict{String, Any}}
Get patterns that led to successful outcomes.
"""
function get_successful_patterns(experiences::Vector{<:Any}; min_success::Bool=true)::Vector{Dict{String, Any}}
    patterns = Dict{String, Any}[]
    
    # Group by action and count successes
    action_outcomes = Dict{String, Tuple{Int, Int}}()  # action -> (success, total)
    
    for exp in experiences
        action = exp.action
        success_key = get(exp.metadata, "success", true)
        
        success_count = get(action_outcomes, action, (0, 0))[1] + (success_key ? 1 : 0)
        total_count = get(action_outcomes, action, (0, 0))[2] + 1
        
        action_outcomes[action] = (success_count, total_count)
    end
    
    for (action, (successes, total)) in action_outcomes
        success_rate = Float32(successes) / Float32(total)
        if success_rate >= 0.5
            push!(patterns, Dict{String, Any}(
                "action" => action,
                "success_rate" => success_rate,
                "total_occurrences" => total,
                "pattern_type" => "success"
            ))
        end
    end
    
    sort!(patterns, by=p -> p["success_rate"], rev=true)
    return patterns
end

"""
    get_problematic_patterns(experiences::Vector{<:Any}; max_failures::Int=3)::Vector{Dict{String, Any}}
Get patterns that led to failures or repeated attempts.
"""
function get_problematic_patterns(experiences::Vector{<:Any}; max_failures::Int=3)::Vector{Dict{String, Any}}
    patterns = Dict{String, Any}[]
    
    failed_actions = Dict{String, Int}()
    consecutive_failures = Dict{String, Int}()
    
    for exp in experiences
        action = exp.action
        success = get(exp.metadata, "success", true)
        
        if !success
            failed_actions[action] = get(failed_actions, action, 0) + 1
            consecutive_failures[action] = get(consecutive_failures, action, 0) + 1
        else
            consecutive_failures[action] = 0
        end
    end
    
    for (action, count) in failed_actions
        if count >= max_failures || consecutive_failures[action] >= 2
            push!(patterns, Dict{String, Any}(
                "action" => action,
                "failure_count" => count,
                "consecutive_failures" => consecutive_failures[action],
                "pattern_type" => "failure"
            ))
        end
    end
    
    sort!(patterns, by=p -> p["failure_count"], rev=true)
    return patterns
end

end # module