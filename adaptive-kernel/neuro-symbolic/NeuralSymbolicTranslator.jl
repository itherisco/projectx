module NeuralSymbolicTranslator

using Dates
using LinearAlgebra

"""
    NeuralSymbolicBridge - Bidirectional translator between neural and symbolic representations
"""
struct NeuralSymbolicBridge
    embedding_dim::Int
    symbol_space::Dict{String, Int}      # Symbol → index mapping
    reverse_map::Dict{Int, String}       # Index → symbol mapping
    confidence_threshold::Float32
    attention_projection::Matrix{Float32}  # Neural→symbol projection
    belief_smoothing::Float32              # Exponential smoothing factor
    action_map::Dict{String, Int}          # Action string to index mapping
end

"""
    SymbolicAssertion - A discrete fact derived from neural inference
"""
Base.@kwdef struct SymbolicAssertion
    symbol::Symbol = :unknown
    value::Bool = true
    confidence::Float32 = 0.5f0
    source::Symbol = :neural_assertion            # :neural_assertion, :human_taught, :derived
    timestamp::DateTime = now()
end

"""
    NeuralBias - Continuous bias vector for neural network input
"""
struct NeuralBias
    bias_vector::Vector{Float32}
    source::Symbol
end

"""
    NeuroSymbolicUncertainty - Track uncertainty through both pathways
"""
struct NeuroSymbolicUncertainty
    neural_uncertainty::Float32     # Epistemic uncertainty from neural net
    symbolic_confidence::Float32     # Confidence in symbolic rules
    agreement_score::Float32         # How well they agree (0-1)
    combined_confidence::Float32     # Final confidence after fusion
end

"""
    softmax(x::Vector{Float32})::Vector{Float32}

Numerically stable softmax implementation.
"""
function softmax(x::Vector{Float32})::Vector{Float32}
    max_x = maximum(x)
    exp_x = exp.(x .- max_x)
    return exp_x ./ sum(exp_x)
end

"""
    translate_neural_to_symbolic(bridge::NeuralSymbolicBridge, 
                                   logits::Vector{Float32}, 
                                   attention::Vector{Float32})::Vector{SymbolicAssertion}

Convert neural logits to symbolic assertions with confidence propagation.
Uses top-k selection with threshold for discrete decisions.
Includes full attention modulation.
"""
function translate_neural_to_symbolic(bridge::NeuralSymbolicBridge, 
                                       logits::Vector{Float32}, 
                                       attention::Vector{Float32})::Vector{SymbolicAssertion}
    assertions = SymbolicAssertion[]
    
    # Apply attention modulation first
    modulated_logits = apply_attention_modulation(bridge, logits, attention)
    
    # Softmax for probability distribution
    probs = softmax(modulated_logits)
    
    # Top-k with threshold
    top_k = 5
    indices = top_k_selection(probs, top_k)
    
    for idx in indices
        symbol = get(bridge.reverse_map, idx, "unknown")
        confidence = clamp(probs[idx], 0.0f0, 1.0f0)
        
        # Only assert if above threshold
        if confidence > bridge.confidence_threshold
            push!(assertions, SymbolicAssertion(
                symbol = Symbol(symbol),
                value = true,
                confidence = confidence,
                source = :neural_assertion,
                timestamp = now()
            ))
        end
    end
    
    return assertions
end

"""
    translate_symbolic_to_neural(bridge::NeuralSymbolicBridge,
                                 conclusions::Vector{Any})::NeuralBias

Convert symbolic conclusions to neural bias vectors for prior adjustment.
Note: conclusions can be any type with symbol and confidence fields
"""
function translate_symbolic_to_neural(bridge::NeuralSymbolicBridge,
                                      conclusions::Vector{Any})::NeuralBias
    # Initialize bias vector
    bias = zeros(Float32, bridge.embedding_dim)
    
    for conclusion in conclusions
        # Handle both struct and dict cases
        sym_str = if hasproperty(conclusion, :symbol)
            string(conclusion.symbol)
        elseif haskey(conclusion, "symbol")
            string(conclusion["symbol"])
        else
            continue
        end
        
        conf_val = if hasproperty(conclusion, :confidence)
            float(conclusion.confidence)
        elseif haskey(conclusion, "confidence")
            float(conclusion["confidence"])
        else
            0.5f0
        end
        
        idx = get(bridge.symbol_space, sym_str, 0)
        if idx > 0
            # Inject confidence-weighted bias
            bias[idx] += Float32(conf_val) * 0.1f0
        end
    end
    
    return NeuralBias(bias_vector = bias, source = :symbolic_injection)
end

"""
    fuse_uncertainties(neural_unc::Float32, symbolic_conf::Float32)::Float32

Weighted geometric mean that prefers agreement between pathways.
"""
function fuse_uncertainties(neural_unc::Float32, symbolic_conf::Float32)::Float32
    # Weighted geometric mean (prefers agreement)
    return sqrt(neural_unc * max(0.0f0, 1.0f0 - symbolic_conf))
end

"""
    compute_agreement(neural_output::BrainOutput, symbolic_conclusions::Vector{Any})
Compute how well neural actions align with symbolic conclusions.
"""
function compute_agreement(neural_output::Any, symbolic_conclusions::Vector{Any})
    # Get neural actions
    actions = if hasproperty(neural_output, :proposed_actions)
        neural_output.proposed_actions
    elseif haskey(neural_output, "proposed_actions")
        neural_output["proposed_actions"]
    elseif haskey(neural_output, "thought") && hasproperty(neural_output.thought, :action)
        [Symbol(neural_output.thought.action)]
    else
        Symbol[]
    end
    
    agreement_count = 0
    for action in actions
        for conc in symbolic_conclusions
            conc_sym = if hasproperty(conc, :symbol)
                string(conc.symbol)
            elseif haskey(conc, "symbol")
                string(conc["symbol"])
            else
                continue
            end
            
            if string(action) == conc_sym
                agreement_count += 1
            end
        end
    end
    
    return Float32(agreement_count) / max(length(actions), 1)
end

"""
    create_neural_symbolic_bridge(symbols::Vector{String}, embedding_dim::Int=12;
                                 confidence_threshold::Float32=0.7f0)::NeuralSymbolicBridge

Factory function to create a neural-symbolic bridge.
"""
function create_neural_symbolic_bridge(symbols::Vector{String}, embedding_dim::Int=12;
                                       confidence_threshold::Float32=0.7f0)
    symbol_space = Dict{String, Int}()
    reverse_map = Dict{Int, String}()
    
    for (i, sym) in enumerate(symbols)
        symbol_space[sym] = i
        reverse_map[i] = sym
    end
    
    # Initialize projection matrix with random values
    attention_projection = rand(Float32, embedding_dim, length(symbols)) .* 0.1f0
    
    # Create action map for neuro-symbolic bias injection
    action_map = Dict{String, Int}(
        "analyze" => 1,
        "optimize" => 2,
        "protect" => 3,
        "explore" => 4,
        "log_status" => 5
    )
    
    return NeuralSymbolicBridge(
        embedding_dim,
        symbol_space,
        reverse_map,
        confidence_threshold,
        attention_projection,
        0.3f0,
        action_map
    )
end

"""
    softmax_attention(logits::Vector{Float32})::Vector{Float32}

Compute softmax attention weights over logits.
"""
function softmax_attention(logits::Vector{Float32})::Vector{Float32}
    max_x = maximum(logits)
    exp_x = exp.(logits .- max_x)
    return exp_x ./ sum(exp_x)
end

"""
    top_k_selection(probs::Vector{Float32}, k::Int)::Vector{Int}

Select top-k indices from probability distribution.
"""
function top_k_selection(probs::Vector{Float32}, k::Int)::Vector{Int}
    indices = sortperm(probs, rev=true)
    return indices[1:min(k, length(indices))]
end

"""
    apply_attention_modulation(bridge::NeuralSymbolicBridge, 
                               logits::Vector{Float32}, 
                               attention::Vector{Float32})::Vector{Float32}

Apply full attention modulation to logits.
Uses projection matrix to map attention to action space.
"""
function apply_attention_modulation(bridge::NeuralSymbolicBridge, 
                                      logits::Vector{Float32}, 
                                      attention::Vector{Float32})::Vector{Float32}
    # Project attention to action space via attention_projection
    if !isempty(attention) && size(bridge.attention_projection, 1) == length(attention)
        projection_weights = bridge.attention_projection' * attention
        adjusted_logits = logits .* (1.0f0 .+ 0.2f0 .* projection_weights)
        return adjusted_logits
    end
    return logits
end

export NeuralSymbolicBridge, SymbolicAssertion, NeuralBias, NeuroSymbolicUncertainty
export softmax, translate_neural_to_symbolic, translate_symbolic_to_neural
export fuse_uncertainties, compute_agreement, create_neural_symbolic_bridge
export softmax_attention, top_k_selection, apply_attention_modulation

end # module NeuralSymbolicTranslator