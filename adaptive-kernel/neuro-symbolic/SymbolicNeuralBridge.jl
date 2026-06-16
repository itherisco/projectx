module SymbolicNeuralBridge

using Dates
using LinearAlgebra

# Shared action mapping - import from Actions module for single source of truth
const ACTION_STRING_TO_IDX = Dict{String, Int}(
    "analyze" => 1,
    "optimize" => 2,
    "protect" => 3,
    "explore" => 4,
    "log_status" => 5
)

"""
    apply_symbolic_constraints!(brain_core::Any, rules::Vector)

Apply symbolic rule conclusions as biases/priors in the neural network.
"""
function apply_symbolic_constraints!(brain_core::Any, 
                                      rules::Vector,
                                      action_map::Dict{String, Int}=ACTION_STRING_TO_IDX)
    # Create bias vector for policy network
    policy_bias = zeros(Float32, length(action_map))
    
    for rule in rules
        head_sym = if hasproperty(rule, :head)
            rule.head
        elseif haskey(rule, "head")
            Symbol(rule["head"])
        else
            continue
        end
        
        confidence = if hasproperty(rule, :confidence)
            rule.confidence
        elseif haskey(rule, "confidence")
            float(rule["confidence"])
        else
            0.5f0
        end
        
        if head_sym == :forbidden
            # Set logits to -infinity for forbidden actions
            body = if hasproperty(rule, :body)
                rule.body
            elseif haskey(rule, "body")
                rule["body"]
            else
                Symbol[]
            end
            
            for sym in body
                sym_str = string(sym)
                if sym_str in keys(action_map)
                    idx = action_map[sym_str]
                    policy_bias[idx] = -Inf32
                end
            end
        elseif head_sym == :preferred || head_sym == :boost
            # Boost preferred actions
            body = if hasproperty(rule, :body)
                rule.body
            elseif haskey(rule, "body")
                rule["body"]
            else
                Symbol[]
            end
            
            for sym in body
                sym_str = string(sym)
                if sym_str in keys(action_map)
                    idx = action_map[sym_str]
                    policy_bias[idx] += Float32(confidence) * 2.0f0
                end
            end
        end
    end
    
    # Store bias on brain core if it has policy_bias field
    if hasproperty(brain_core, :policy_bias)
        brain_core.policy_bias = policy_bias
    end
    
    return brain_core
end

"""
    compute_symbolic_priors(ontology_nodes::Vector)::Vector{Float32}

Convert ontology beliefs to neural input priors.
"""
function compute_symbolic_priors(ontology_nodes::Vector)::Vector{Float32}
    priors = zeros(Float32, 12)  # Match perception dimension
    
    # Map ontology symbols to perception dimensions
    mapping = Dict{Symbol, Int}(
        :cpu_load => 1,
        :memory_pressure => 2,
        :disk_activity => 3,
        :network_traffic => 4,
        :threat_level => 6,
        :energy => 7,
        :confidence => 8,
        :uptime => 11
    )
    
    for node in ontology_nodes
        node_id = if hasproperty(node, :id)
            node.id
        elseif haskey(node, "id")
            Symbol(node["id"])
        else
            continue
        end
        
        confidence = if hasproperty(node, :confidence)
            node.confidence
        elseif haskey(node, "confidence")
            float(node["confidence"])
        else
            0.5f0
        end
        
        if node_id in keys(mapping)
            priors[mapping[node_id]] = Float32(confidence)
        end
    end
    
    return priors
end

"""
    symbolic_attention_guided(neural_attention::Vector{Float32},
                               symbolic_focus::Vector{Symbol})::Vector{Float32}

Modulate neural attention weights based on symbolic reasoning focus.
"""
function symbolic_attention_guided(neural_attention::Vector{Float32},
                                    symbolic_focus::Vector{Symbol})::Vector{Float32}
    # Map symbols to attention channels (visual, audio, system, text)
    symbol_channel = Dict{Symbol, Int}(
        :visual => 1,
        :audio => 2,
        :system => 3,
        :text => 4
    )
    
    # Boost attention for symbolically-relevant channels
    for sym in symbolic_focus
        if sym in keys(symbol_channel)
            idx = symbol_channel[sym]
            if idx <= length(neural_attention)
                neural_attention[idx] *= 1.5f0  # 50% boost
            end
        end
    end
    
    return neural_attention
end

"""
    update_neural_priors_from_conclusions(conclusions::Vector, 
                                         priors::Vector{Float32}
                                         )::Vector{Float32}

Update neural priors based on symbolic conclusions.
"""
function update_neural_priors_from_conclusions(conclusions::Vector, 
                                               priors::Vector{Float32}
                                               )::Vector{Float32}
    for conc in conclusions
        sym = if hasproperty(conc, :symbol)
            conc.symbol
        elseif haskey(conc, "symbol")
            Symbol(conc["symbol"])
        else
            continue
        end
        
        conf = if hasproperty(conc, :confidence)
            conc.confidence
        elseif haskey(conc, "confidence")
            float(conc["confidence"])
        else
            0.5f0
        end
        
        # Map conclusion to prior
        mapping = Dict{Symbol, Int}(
            :high_cpu_load => 1,
            :low_cpu_load => 1,
            :memory_pressure => 2,
            :low_energy => 7,
            :threat_detected => 6
        )
        
        if sym in keys(mapping)
            idx = mapping[sym]
            if idx <= length(priors)
                priors[idx] = Float32(conf)
            end
        end
    end
    
    return priors
end

function apply_symbolic_constraints_to_brain!(brain_core::Any, rules::Vector)
    if brain_core === nothing
        return nothing
    end
    
    # Get or create policy_bias vector
    if !hasproperty(brain_core, :policy_bias)
        return brain_core
    end
    
    # Create a bias vector for the 4 action outputs
    # Note: BrainCore has 4 actions in policy_net, map symbolic actions to neural indices
    action_mapping = Dict{String, Int}(
        "analyze" => 1,
        "optimize" => 2,
        "protect" => 3,
        "explore" => 4
    )
    
    for rule in rules
        head_sym = if hasproperty(rule, :head)
            rule.head
        elseif haskey(rule, "head")
            Symbol(rule["head"])
        else
            continue
        end
        
        confidence = if hasproperty(rule, :confidence)
            rule.confidence
        elseif haskey(rule, "confidence")
            float(rule["confidence"])
        else
            0.5f0
        end
        
        body = if hasproperty(rule, :body)
            rule.body
        elseif haskey(rule, "body")
            rule["body"]
        else
            Symbol[]
        end
        
        if head_sym == :forbidden
            for sym in body
                sym_str = string(sym)
                if sym_str in keys(action_mapping)
                    idx = action_mapping[sym_str]
                    brain_core.policy_bias[idx] = -Inf32  # Block action
                end
            end
        elseif head_sym == :preferred || head_sym == :boost
            for sym in body
                sym_str = string(sym)
                if sym_str in keys(action_mapping)
                    idx = action_mapping[sym_str]
                    brain_core.policy_bias[idx] += Float32(confidence) * 2.0f0
                end
            end
        end
    end
    
    return brain_core
end

export apply_symbolic_constraints!, compute_symbolic_priors
export symbolic_attention_guided, update_neural_priors_from_conclusions
export apply_symbolic_constraints_to_brain!

end # module SymbolicNeuralBridge