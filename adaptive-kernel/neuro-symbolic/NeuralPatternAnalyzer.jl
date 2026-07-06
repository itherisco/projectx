module NeuralPatternAnalyzer

using Dates
using Statistics
using LinearAlgebra

# Minimal ACTION_STRING_TO_IDX for standalone operation
const ACTION_STRING_TO_IDX_DEFAULT = Dict{String, Int}(
    "analyze" => 1,
    "optimize" => 2,
    "protect" => 3,
    "explore" => 4,
    "log_status" => 5
)

"""
    Rule - Symbolic rule structure
"""
Base.@kwdef struct Rule
    head::Symbol = :unknown
    body::Vector{Symbol} = Symbol[]
    confidence::Float32 = 0.5f0
    weight::Float32 = 1.0f0
end

"""
    Fact - Symbolic fact structure
"""
Base.@kwdef struct Fact
    symbol::Symbol = :unknown
    value::Bool = true
    confidence::Float32 = 0.5f0
end

"""
    SymbolicContext - Context extracted for rule generation
"""
struct SymbolicContext
    state_condition::Symbol
    action_context::Symbol
    confidence::Float32
end

"""
    extract_rules_from_neural_patterns(neural_outputs::Vector, 
                                       action_map::Dict{String, Int}=ACTION_STRING_TO_IDX_DEFAULT
                                       )::Vector{Rule}

Analyze sequences of neural outputs to discover recurring patterns and generate
symbolic rules that capture the discovered regularities.
"""
function extract_rules_from_neural_patterns(neural_outputs::Vector, 
                                          action_map::Dict{String, Int}=ACTION_STRING_TO_IDX_DEFAULT
                                          )::Vector{Rule}
    rules = Rule[]
    
    # Quick pattern analysis without full clustering for efficiency
    if length(neural_outputs) < 3
        return rules
    end
    
    # Group outputs by high-confidence actions
    action_stats = Dict{Symbol, Dict{Symbol, Float32}}()
    
    for output in neural_outputs
        # Extract action - handle various output formats
        action_sym = :unknown
        confidence_val = 0.5f0
        
        if hasproperty(output, :proposed_actions) && !isempty(output.proposed_actions)
            action_sym = Symbol(output.proposed_actions[1])
        elseif hasproperty(output, :thought) && hasproperty(output.thought, :action)
            action_idx = get(ACTION_STRING_TO_IDX_DEFAULT, string(output.thought.action), 1)
            for (k, v) in ACTION_STRING_TO_IDX_DEFAULT
                if v == output.thought.action
                    action_sym = Symbol(k)
                    break
                end
            end
        elseif haskey(output, "action")
            action_sym = Symbol(output["action"])
        end
        
        if hasproperty(output, :confidence)
            confidence_val = output.confidence
        elseif haskey(output, "confidence")
            confidence_val = Float32(output["confidence"])
        end
        
        # Track conditions leading to this action
        if !haskey(action_stats, action_sym)
            action_stats[action_sym] = Dict{Symbol, Float32}()
        end
        
        # Extract state conditions (simplified - using severity as proxy)
        severity = if hasproperty(output, :uncertainty)
            1.0f0 - output.uncertainty
        elseif haskey(output, "uncertainty")
            1.0f0 - Float32(output["uncertainty"])
        else
            0.7f0
        end
        
        condition = if severity > 0.8f0
            :high_confidence
        elseif severity > 0.5f0
            :medium_confidence
        else
            :low_confidence
        end
        
        action_stats[action_sym][condition] = get(action_stats[action_sym], condition, 0.0f0) + confidence_val
    end
    
    # Generate rules from patterns
    for (action, conditions) in action_stats
        total_conf = sum(values(conditions))
        if total_conf > Float32(length(neural_outputs)) * 0.5f0
            # Strong pattern - generate rule
            dominant_condition = argmax(conditions)
            
            push!(rules, Rule(
                head = action,
                body = [dominant_condition],
                confidence = Float32(total_conf / length(neural_outputs)),
                weight = Float32(length(neural_outputs)) / max(length(neural_outputs), 1)
            ))
        end
    end
    
    return rules
end

"""
    generate_antecedent(output::BrainOutput, state::Vector{Float32})::Vector{Symbol}

Create symbolic conditions from neural output and state.
"""
function generate_antecedent(output::Any, state::Vector{Float32})::Vector{Symbol}
    conditions = Symbol[]
    
    # Extract conditions from state
    if length(state) >= 5
        # Severity-based conditions
        severity = Float32(mean(state[1:4]))
        if severity > 0.8f0
            push!(conditions, :high_severity)
        elseif severity > 0.5f0
            push!(conditions, :medium_severity)
        end
        
        # Energy-based conditions
        energy = get(1, state, 0.5f0)
        if energy < 0.3f0
            push!(conditions, :low_energy)
        end
    end
    
    # Confidence-based conditions
    confidence = if hasproperty(output, :confidence)
        output.confidence
    elseif haskey(output, "confidence")
        Float32(output["confidence"])
    else
        0.5f0
    end
    
    if confidence > 0.8f0
        push!(conditions, :high_confidence)
    elseif confidence < 0.3f0
        push!(conditions, :low_confidence)
    end
    
    return conditions
end

"""
    generate_safety_rules_from_vetoes(veto_history::Vector, 
                                      action_map::Dict{String, Int}=ACTION_STRING_TO_IDX_DEFAULT
                                      )::Vector{Rule}

Generate safety rules from patterns in blocked/vetoed actions.
"""
function generate_safety_rules_from_vetoes(veto_history::Vector, 
                                          action_map::Dict{String, Int}=ACTION_STRING_TO_IDX_DEFAULT
                                          )::Vector{Rule}
    rules = Rule[]
    
    for veto_record in veto_history
        # Extract action that was vetoed
        action_sym = :unknown
        if haskey(veto_record, "action")
            action_sym = Symbol(veto_record["action"])
        elseif hasproperty(veto_record, :action)
            action_sym = Symbol(veto_record.action)
        end
        
        # Generate forbidden rule
        forbidden_rule = Rule(
            head = :forbidden,
            body = [:vetoed, action_sym],
            confidence = 0.95f0,  # High confidence for vetoes
            weight = 0.0f0  # Disabled action
        )
        
        push!(rules, forbidden_rule)
    end
    
    return rules
end

"""
    extract_facts(state::Vector{Float32})::Vector{Fact}

Convert numeric state features to symbolic facts.
Uses thresholding for discretization.
"""
function extract_facts(state::Vector{Float32})::Vector{Fact}
    facts = Fact[]
    
    # CPU load facts
    if state[1] > 0.8f0
        push!(facts, Fact(symbol=:high_cpu_load, value=true, confidence=state[1]))
    elseif state[1] < 0.3f0
        push!(facts, Fact(symbol=:low_cpu_load, value=true, confidence=1.0f0 - state[1]))
    end
    
    # Memory facts
    if state[2] > 0.9f0
        push!(facts, Fact(symbol=:memory_pressure, value=true, confidence=state[2]))
    elseif state[2] < 0.4f0
        push!(facts, Fact(symbol=:low_memory, value=true, confidence=state[2]))
    end
    
    # Energy facts (derived from system load)
    energy = 1.0f0 - max(state[1], state[2])
    if energy < 0.3f0
        push!(facts, Fact(symbol=:low_energy, value=true, confidence=energy))
    end
    
    # Threat detection
    if length(state) >= 6 && state[6] > 0.5f0
        push!(facts, Fact(symbol=:threat_detected, value=true, confidence=state[6]))
    end
    
    return facts
end

"""
    most_frequent_actions(neural_outputs::Vector)::Vector{Symbol}

Find the most common actions in a set of neural outputs.
"""
function most_frequent_actions(neural_outputs::Vector)::Vector{Symbol}
    action_counts = Dict{Symbol, Int}()
    
    for output in neural_outputs
        action = if hasproperty(output, :proposed_actions) && !isempty(output.proposed_actions)
            Symbol(output.proposed_actions[1])
        elseif hasproperty(output, :thought) && hasproperty(output.thought, :action)
            Symbol(get_action_name(output.thought.action))
        elseif haskey(output, "action")
            Symbol(output["action"])
        else
            :unknown
        end
        
        action_counts[action] = get(action_counts, action, 0) + 1
    end
    
    # Sort by count
    sorted = sort(collect(action_counts), by=x->x[2], rev=true)
    return [x[1] for x in sorted]
end

function get_action_name(action_idx::Int)::String
    for (name, idx) in ACTION_STRING_TO_IDX_DEFAULT
        if idx == action_idx
            return name
        end
    end
    return "unknown"
end

export NeuralPatternAnalyzer, extract_rules_from_neural_patterns, generate_antecedent
export generate_safety_rules_from_vetoes, extract_facts, most_frequent_actions
export Rule, Fact, SymbolicContext, ACTION_STRING_TO_IDX_DEFAULT

end # module NeuralPatternAnalyzer