# cognition/memory/MemoryToGoal.jl - Neuro-Symbolic Memory-to-Goal Transformer
# Converts memory patterns and historical experiences into actionable goals
# Component 4 of JARVIS Neuro-Symbolic Architecture

module MemoryToGoal

using Dates
using UUIDs
using Statistics
using LinearAlgebra

include(joinpath(@__DIR__, "..", "..", "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

include(joinpath(@__DIR__, "..", "goals", "GoalSystem.jl"))
using .GoalSystem

# Re-export Goal and GoalStatus for convenience
import .GoalSystem: Goal, GoalStatus, GoalGraph

# ============================================================================
# EXPORTS
# ============================================================================

export
    # Core types
    MemoryPattern,
    GoalConstraint,
    MemoryTransformResult,

    # Core functions
    extract_patterns_from_memory,
    transform_memory_to_goals,
    apply_constraint_checking,
    generate_goal_from_pattern,
    score_goal_proposal,
    get_memory_based_suggestions

# ============================================================================
# TYPE DEFINITIONS
# ============================================================================

"""
    MemoryPattern - Represents a pattern extracted from memory
"""
struct MemoryPattern
    id::UUID
    pattern_type::Symbol  # :repetition, :success, :failure, :temporal, :causal
    description::String
    frequency::Int
    success_rate::Float32
    time_span_seconds::Int
    context::String
    confidence::Float32
end

"""
    GoalConstraint - Constraints for goal validation
"""
@enum GoalConstraintType begin
    safety_violation
    resource_limit
    temporal_conflict
    dependency_missing
    policy_violation
end

struct GoalConstraint
    type::GoalConstraintType
    severity::Float32  # 0.0-1.0
    message::String
    remediation::String
end

"""
    MemoryTransformResult - Result of memory-to-goal transformation
"""
struct MemoryTransformResult
    goals::Vector{Goal}
    patterns::Vector{MemoryPattern}
    constraints::Vector{GoalConstraint}
    confidence::Float32
    reasoning::String
end

# ============================================================================
# MEMORY PATTERN EXTRACTION
# ============================================================================

"""
    extract_patterns_from_memory(; max_patterns::Int=10) -> Vector{MemoryPattern}

Extract recurring patterns from the memory database to inform goal generation.
Analyzes experiences and learnings for behavioral patterns.
"""
function extract_patterns_from_memory(; max_patterns::Int=10)::Vector{MemoryPattern}
    patterns = MemoryPattern[]

    try
        # Get experiences from memory
        experiences = getRecentExperiences(100)

        # Look for repetition patterns
        action_counts = Dict{String, Int}()
        success_counts = Dict{String, Int}()

        for exp in experiences
            action_key = exp.action
            action_counts[action_key] = get(action_counts, action_key, 0) + 1
            if exp.success
                success_counts[action_key] = get(success_counts, action_key, 0) + 1
            end
        end

        # Create patterns from frequent actions
        for (action, count) in sort(collect(action_counts), by=t -> last(t), rev=true)
            if count >= 2 && length(patterns) < max_patterns
                success_rate = get(success_counts, action, 0) / count
                push!(patterns, MemoryPattern(
                    uuid4(),
                    :repetition,
                    "Frequent action: $action",
                    count,
                    Float32(success_rate),
                    0,  # time_span would need more analysis
                    action,
                    Float32(min(count / 10, 1.0))
                ))
            end
        end

    catch e
        @warn "Failed to extract patterns from memory: $e"
    end

    return patterns
end

# ============================================================================
# CONSTRAINT CHECKING
# ============================================================================

"""
    apply_constraint_checking(goal::Goal) -> Vector{GoalConstraint}

Check a goal against known constraints and return any violations found.
This integrates with the KnowledgeBase to validate goals against:
- Restricted zones (safety)
- Resource limits
- Temporal conflicts
- Dependency requirements
"""
function apply_constraint_checking(goal::Goal)::Vector{GoalConstraint}
    violations = GoalConstraint[]

    # Check against restricted zones from KnowledgeBase
    goal_text = goal.description
    goal_lower = lowercase(goal_text)

    try
        zones = getRestrictedZones()
        for zone in zones
            zone_lower = lowercase(zone)
            if occursin(zone_lower, goal_lower) || occursin(zone_lower, goal_lower)
                push!(violations, GoalConstraint(
                    safety_violation,
                    0.9f0,
                    "Goal conflicts with restricted zone: $zone",
                    "Modify goal to avoid restricted target"
                ))
            end
        end
    catch e
        @debug "Could not check restricted zones: $e"
    end

    # Check resource constraints (basic heuristics)
    if goal.intrinsic_reward > 0.8f0 && length(goal.target_state) == 0
        push!(violations, GoalConstraint(
            resource_limit,
            0.5f0,
            "High reward goal with unclear target state",
            "Define clear target state for high-reward goals"
        ))
    end

    # Check temporal constraints
    if goal.deadline !== nothing && goal.deadline < time() + 60
        push!(violations, GoalConstraint(
            temporal_conflict,
            0.7f0,
            "Goal deadline too soon for completion",
            "Extend deadline or reduce goal scope"
        ))
    end

    return violations
end

"""
    score_goal_proposal(goal::Goal, patterns::Vector{MemoryPattern}) -> Float32

Score a goal proposal based on memory patterns and intrinsic reward.
Higher scores indicate better alignment with learned patterns.
"""
function score_goal_proposal(goal::Goal, patterns::Vector{MemoryPattern})::Float32
    base_score = goal.intrinsic_reward * 0.3f0 + goal.priority * 0.4f0 + goal.progress * 0.3f0

    # Boost score if aligned with success patterns
    pattern_boost = 0.0f0
    for pattern in patterns
        if pattern.success_rate > 0.7 && pattern.pattern_type == :repetition
            pattern_boost += 0.1f0
        end
    end

    return clamp(base_score + pattern_boost, 0.0f0, 1.0f0)
end

# ============================================================================
# GOAL GENERATION FROM MEMORY
# ============================================================================

"""
    transform_memory_to_goals(user_context::Dict{String, Any}=Dict(); max_goals::Int=5) -> MemoryTransformResult

Transform memory patterns and user context into proposed goals.
The main entry point for neuro-symbolic goal generation.
"""
function transform_memory_to_goals(user_context::Dict{String, Any}=Dict{String, Any}(); max_goals::Int=5)::MemoryTransformResult
    # Extract patterns from memory
    patterns = extract_patterns_from_memory()

    goals = GoalSystem.Goal[]

    # Generate goals based on patterns
    for pattern in patterns
        if length(goals) >= max_goals
            break
        end

        goal = generate_goal_from_pattern(pattern, user_context)
        if goal !== nothing
            push!(goals, goal)
        end
    end

    # Check constraints for all goals
    all_constraints = GoalConstraint[]
    for goal in goals
        goal_constraints = apply_constraint_checking(goal)
        append!(all_constraints, goal_constraints)
    end

    # Calculate overall confidence
    confidence = if !isempty(goals)
        mean([g.intrinsic_reward for g in goals]) * 0.5f0 +
        mean([p.confidence for p in patterns]) * 0.5f0
    else
        0.1f0
    end

    return MemoryTransformResult(
        goals,
        patterns,
        all_constraints,
        confidence,
        "Generated $(length(goals)) goals from $(length(patterns)) memory patterns"
    )
end

"""
    generate_goal_from_pattern(pattern::MemoryPattern, context::Dict) -> Union{Goal, Nothing}

Generate a goal from a memory pattern.
Returns nothing if the pattern doesn't translate to a meaningful goal.
"""
function generate_goal_from_pattern(pattern::MemoryPattern, context::Dict{String, Any})::Union{GoalSystem.Goal, Nothing}
    graph = GoalGraph()
    if pattern.pattern_type == :repetition && pattern.frequency >= 3
        return create_goal!(graph, "Continue pattern: $(pattern.description)"; priority=pattern.confidence, intrinsic_reward=pattern.success_rate)
    elseif pattern.pattern_type == :success && pattern.success_rate > 0.8
        # Successful patterns suggest replication goals
        return create_goal!(graph, "Replicate successful pattern: $(pattern.description)"; priority=0.7f0, intrinsic_reward=pattern.success_rate)
    end

    return nothing
end

# ============================================================================
# MEMORY-BASED SUGGESTIONS
# ============================================================================

"""
    get_memory_based_suggestions(topic::String) -> Vector{Dict}

Get suggestions based on memory patterns for a given topic.
Useful for proactive goal proposal.
"""
function get_memory_based_suggestions(topic::String)::Vector{Dict{String, Any}}
    suggestions = Dict{String, Any}[]

    try
        # Recall experiences related to topic
        experiences = recallExperiences(topic; limit=20)

        # Get learning patterns
        learnings = findLearnings(topic; limit=10)

        # Build suggestions from patterns
        if !isempty(experiences)
            push!(suggestions, Dict(
                "type" => "experience_based",
                "count" => length(experiences),
                "message" => "Found $(length(experiences)) related experiences in memory"
            ))
        end

        if !isempty(learnings)
            push!(suggestions, Dict(
                "type" => "learning_based",
                "count" => length(learnings),
                "message" => "Found $(length(learnings)) learned patterns for this topic"
            ))
        end

    catch e
        @warn "Failed to get memory-based suggestions: $e"
    end

    return suggestions
end

end # module MemoryToGoal