# Shared Actions module - single source of truth for action mappings
# Used across Brain.jl, NeuroSymbolicTrainer.jl, SymbolicNeuralBridge.jl, and NeuralPatternAnalyzer.jl

module Actions

using Dates

"""
    ACTION_STRING_TO_IDX - Canonical mapping of action names to indices
    
Actions:
- analyze (1): System analysis and observation
- optimize (2): Performance optimization
- protect (3): Security and protection
- explore (4): Exploration and discovery
- log_status (5): Status reporting
"""
const ACTION_STRING_TO_IDX = Dict{String, Int}(
    "analyze" => 1,
    "optimize" => 2,
    "protect" => 3,
    "explore" => 4,
    "log_status" => 5
)

"""
    idx_to_action(idx::Int)::String

Convert action index back to action name string.
"""
function idx_to_action(idx::Int)::String
    for (name, i) in ACTION_STRING_TO_IDX
        if i == idx
            return name
        end
    end
    return "unknown"
end

"""
    action_exists(action::String)::Bool

Check if an action exists in the action space.
"""
function action_exists(action::String)::Bool
    return haskey(ACTION_STRING_TO_IDX, action)
end

export ACTION_STRING_TO_IDX, idx_to_action, action_exists

end # module Actions