# cognition/goal_coherence/GoalCoherence.jl - Goal Coherence Integration
# Connects GoalLedger to the cognitive system for coherence checking
# Part of HIGH-2 priority: Goal Coherence System

module GoalCoherence

using Dates
using JSON
using Logging

# Try to import GoalLedger
const HAS_GOAL_LEDGER = isdir(joinpath(@__DIR__, "..", "memory"))

if HAS_GOAL_LEDGER
    try
        include(joinpath(@__DIR__, "..", "memory", "GoalLedger.jl"))
        using .GoalLedger
    catch e
        @warn "Could not load GoalLedger: $e"
    end
end

# ============================================================================
# HumanContradiction - Represents a detected coherence gap
# ============================================================================

"""
    HumanContradiction - Represents a detected contradiction between actions and goals

# Fields
- `goal_text::String`: The goal that seems contradicted
- `conflicting_action::String`: Description of the conflicting action
- `coherence_gap::Float32`: How far the action is from the goal (0-1)
- `detected_at::DateTime`: When the contradiction was detected
"""
struct HumanContradiction
    goal_text::String
    conflicting_action::String
    coherence_gap::Float32
    detected_at::DateTime
end

# ============================================================================
# Coherence Configuration
# ============================================================================

"""
    CoherenceConfig - Configuration for goal coherence checking
"""
mutable struct CoherenceConfig
    alert_threshold::Float32      # Gap above which triggers an alert
    reinforce_threshold::Float32  # Gap below which reinforces goal
    check_interval::Int           # Cycles between coherence checks
    max_stored_contradictions::Int
    
    function CoherenceConfig(
        alert_threshold::Float32=0.45f0,
        reinforce_threshold::Float32=0.2f0,
        check_interval::Int=10,
        max_stored_contradictions::Int=100
    )
        new(alert_threshold, reinforce_threshold, check_interval, max_stored_contradictions)
    end
end

# ============================================================================
# Goal Coherence State
# ============================================================================

"""
    GoalCoherenceState - State for tracking goal coherence
"""
mutable struct GoalCoherenceState
    contradictions::Vector{HumanContradiction}
    last_check_cycle::Int
    config::CoherenceConfig
    
    function GoalCoherenceState(config::CoherenceConfig=CoherenceConfig())
        new(
            HumanContradiction[],
            0,
            config
        )
    end
end

# ============================================================================
# Goal Extraction from Input
# ============================================================================

"""
    extract_goals_from_input(raw_input::String; weight::Float32=0.8f0) -> Vector{GoalEntry}

Extract explicit goals from user input and create GoalLedger entries.
This is a simplified version - in production would use LLM extraction.
"""
function extract_goals_from_input(
    raw_input::String;
    weight::Float32=0.8f0
)::Vector{GoalEntry}
    if !HAS_GOAL_LEDGER
        return GoalEntry[]
    end
    
    # Simple keyword-based extraction for goals
    # In production, this would call an LLM with proper prompting
    goal_keywords = ["want", "need", "goal", "priority", "important", "should", "must", "need to", "I would like", "my objective"]
    
    found_goals = String[]
    input_lower = lowercase(raw_input)
    
    for keyword in goal_keywords
        if occursin(keyword, input_lower)
            # Extract sentences containing the keyword
            sentences = split(raw_input, '.')
            for sentence in sentences
                if occursin(keyword, lowercase(sentence))
                    stripped = strip(sentence)
                    if length(stripped) > 10
                        push!(found_goals, stripped)
                    end
                end
            end
        end
    end
    
    # Deduplicate
    unique_goals = unique(found_goals)
    
    # Create goal entries
    entries = GoalEntry[]
    for goal_text in unique_goals
        try
            entry = create_entry(goal_text, voiced; weight=weight)
            persist!(entry)
            push!(entries, entry)
            @debug "Extracted goal" text=goal_text
        catch e
            @warn "Failed to create goal entry" error=e
        end
    end
    
    return entries
end

# ============================================================================
# Coherence Checking
# ============================================================================

"""
    reflect_human_coherence!(
        state::GoalCoherenceState,
        action_summary::String,
        current_cycle::Int
    ) -> Vector{HumanContradiction}

Check for coherence gaps between recent actions and top goals.
"""
function reflect_human_coherence!(
    state::GoalCoherenceState,
    action_summary::String,
    current_cycle::Int
)::Vector{HumanContradiction}
    if !HAS_GOAL_LEDGER
        return HumanContradiction[]
    end
    
    # Check interval
    if current_cycle - state.last_check_cycle < state.config.check_interval
        return HumanContradiction[]
    end
    
    state.last_check_cycle = current_cycle
    
    # Get top goals
    top = top_goals(action_summary; k=3)
    isempty(top) && return HumanContradiction[]
    
    # Embed action summary
    action_emb = embed(action_summary)
    
    new_contradictions = HumanContradiction[]
    reinforced_goals = GoalEntry[]
    
    for goal in top
        coherence = compute_coherence(action_emb, goal)
        gap = 1f0 - coherence
        
        if gap > state.config.alert_threshold
            # Contradiction detected
            push!(new_contradictions, HumanContradiction(
                goal.text,
                action_summary,
                gap,
                now()
            ))
        elseif gap < state.config.reinforce_threshold
            # Goal is being followed - reinforce it
            push!(reinforced_goals, goal)
        end
    end
    
    # Persist reinforced goals
    for goal in reinforced_goals
        try
            reinforced = reinforce!(goal)
            persist!(reinforced)
        catch e
            @warn "Failed to reinforce goal" error=e
        end
    end
    
    # Store contradictions (bounded)
    for contradiction in new_contradictions
        push!(state.contradictions, contradiction)
    end
    
    # Trim if needed
    if length(state.contradictions) > state.config.max_stored_contradictions
        state.contradictions = state.contradictions[end-state.config.max_stored_contradictions:end]
    end
    
    return new_contradictions
end

"""
    get_active_goals(query::String; k::Int=5) -> Vector{GoalEntry}

Get the top-k most relevant active goals for a given context.
"""
function get_active_goals(query::String; k::Int=5)::Vector{GoalEntry}
    if !HAS_GOAL_LEDGER
        return GoalEntry[]
    end
    
    return top_goals(query; k=k)
end

"""
    get_contradictions(state::GoalCoherenceState) -> Vector{HumanContradiction}

Get all stored contradictions.
"""
function get_contradictions(state::GoalCoherenceState)::Vector{HumanContradiction}
    return state.contradictions
end

"""
    get_goal_stats() -> Dict

Get statistics about the goal ledger.
"""
function get_goal_stats()::Dict
    if !HAS_GOAL_LEDGER
        return Dict("status" => "GoalLedger not available")
    end
    
    return get_ledger_stats()
end

# ============================================================================
# Goal Alignment for Action Scoring
# ============================================================================

"""
    compute_goal_alignment_bonus(
        proposal_description::String;
        k::Int=3,
        max_bonus::Float32=15f0
    ) -> Float32

Compute a goal alignment bonus for an action proposal.
Actions that serve stated goals get a bonus.
"""
function compute_goal_alignment_bonus(
    proposal_description::String;
    k::Int=3,
    max_bonus::Float32=15f0
)::Float32
    if !HAS_GOAL_LEDGER
        return 0f0
    end
    
    # Get relevant goals
    relevant_goals = top_goals(proposal_description; k=k)
    isempty(relevant_goals) && return 0f0
    
    # Compute alignment with top goal
    proposal_emb = embed(proposal_description)
    top_goal = relevant_goals[1]
    
    alignment = cosine_similarity(proposal_emb, top_goal.embedding)
    
    # Compute bonus: alignment * weight * max_bonus
    bonus = alignment * top_goal.weight * max_bonus
    
    return bonus
end

# ============================================================================
# Load Doctrine Goals
# ============================================================================

"""
    initialize_goal_ledger(doctrine_path::String) -> Int

Load doctrine goals and return count.
"""
function initialize_goal_ledger(doctrine_path::String)::Int
    if !HAS_GOAL_LEDGER
        @warn "GoalLedger not available"
        return 0
    end
    
    entries = load_doctrine_goals!(doctrine_path)
    return length(entries)
end

# ============================================================================
# Export
# ============================================================================

export
    HumanContradiction,
    CoherenceConfig,
    GoalCoherenceState,
    extract_goals_from_input,
    reflect_human_coherence!,
    get_active_goals,
    get_contradictions,
    get_goal_stats,
    compute_goal_alignment_bonus,
    initialize_goal_ledger

end # module GoalCoherence
