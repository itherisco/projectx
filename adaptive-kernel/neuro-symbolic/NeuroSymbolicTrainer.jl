module NeuroSymbolicTrainer

using Dates
using Statistics

# ACTION_STRING_TO_IDX mapping - imported from KnowledgeBase for single source of truth
const ACTION_STRING_TO_IDX = Dict{String, Int}(
    "analyze" => 1,
    "optimize" => 2,
    "protect" => 3,
    "explore" => 4,
    "log_status" => 5
)

"""
     NeuroSymbolicTrainingConfig - Configuration for joint neural-symbolic training
 """
Base.@kwdef struct NeuroSymbolicTrainingConfig
    neural_lr::Float32               # 0.001
    symbolic_lr::Float32             # 0.01
    joint_loss_weights::NamedTuple{(:neural, :symbolic, :consistency), Tuple{Float32, Float32, Float32}}
    entropy_coef::Float32              # 0.01
    curiosity_bonus::Float32         # 0.1
    batch_size::Int                  # 32
    sync_frequency::Int              # 100 cycles
end

# Default configuration
const DEFAULT_TRAINING_CONFIG = NeuroSymbolicTrainingConfig(
    neural_lr = 0.001f0,
    symbolic_lr = 0.01f0,
    joint_loss_weights = (neural = 0.5f0, symbolic = 0.3f0, consistency = 0.2f0),
    entropy_coef = 0.01f0,
    curiosity_bonus = 0.1f0,
    batch_size = 32,
    sync_frequency = 100
)

"""
    JointTrainer - Manages co-training of neural and symbolic components
"""
mutable struct JointTrainer
    config::NeuroSymbolicTrainingConfig
    cycle_count::Int
    last_sync::DateTime
    neural_metrics::Dict{String, Float32}
    symbolic_metrics::Dict{String, Float32}
end

JointTrainer() = JointTrainer(DEFAULT_TRAINING_CONFIG, 0, now(), Dict{String, Float32}(), Dict{String, Float32}())

"""
    NeuroSymbolicConsistencyLoss - Ensure neural and symbolic agree on decisions

This loss function captures disagreement between neural proposals and symbolic 
constraints, encouraging alignment during training.
"""
struct NeuroSymbolicConsistencyLoss
    disagreement::Float32
    veto_penalty::Float32
    confidence_mismatch::Float32
end

function compute_consistency_loss(neural_output::Any, 
                                   symbolic_conclusions::Vector, 
                                   action_taken::Symbol,
                                   was_vetoed::Bool=false
                                   )::NeuroSymbolicConsistencyLoss
    # Get neural confidence for taken action
    neural_conf = Float32(0.0)
    if hasproperty(neural_output, :confidence)
        neural_conf = neural_output.confidence
    elseif haskey(neural_output, "confidence")
        neural_conf = Float32(neural_output["confidence"])
    end
    
    # Get symbolic support for action
    symbolic_support = Float32(0.0)
    for conc in symbolic_conclusions
        conc_sym = if hasproperty(conc, :symbol)
            conc.symbol
        elseif haskey(conc, "symbol")
            Symbol(conc["symbol"])
        else
            continue
        end
        
        if conc_sym == action_taken
            conc_conf = if hasproperty(conc, :confidence)
                conc.confidence
            elseif haskey(conc, "confidence")
                float(conc["confidence"])
            else
                0.5f0
            end
            symbolic_support = max(symbolic_support, Float32(conc_conf))
        end
    end
    
    # Penalty for disagreement
    disagreement = abs(neural_conf - symbolic_support)
    
    # Additional penalty if action was vetoed
    veto_penalty = was_vetoed ? 1.0f0 : 0.0f0
    
    # Confidence mismatch measure
    confidence_mismatch = 0.0f0
    if neural_conf > 0.8f0 && symbolic_support < 0.3f0
        confidence_mismatch = 0.5f0  # Neural very confident, symbolic not
    elseif neural_conf < 0.3f0 && symbolic_support > 0.8f0
        confidence_mismatch = 0.5f0  # Symbolic very confident, neural not
    end
    
    return NeuroSymbolicConsistencyLoss(disagreement, veto_penalty, confidence_mismatch)
end

"""
    joint_loss_function(config::NeuroSymbolicTrainingConfig,
                        neural_loss::Float32,
                        symbolic_loss::Float32,
                        consistency::NeuroSymbolicConsistencyLoss
                        )::Float32

Combine neural, symbolic, and consistency losses.
"""
function joint_loss_function(config::NeuroSymbolicTrainingConfig,
                               neural_loss::Float32,
                               symbolic_loss::Float32,
                               consistency::NeuroSymbolicConsistencyLoss
                               )::Float32
    total_consistency = consistency.disagreement + consistency.veto_penalty + consistency.confidence_mismatch
    
    return config.joint_loss_weights.neural * neural_loss + 
           config.joint_loss_weights.symbolic * symbolic_loss + 
           config.joint_loss_weights.consistency * total_consistency
end

"""
    train_joint_step!(trainer::JointTrainer,
                      brain::Any,
                      experience::Experience,
                      kb::KnowledgeBase
                      )::Dict{String, Float32}

Perform one step of joint neuro-symbolic training.
"""
function train_joint_step!(trainer::JointTrainer,
                             brain::Any,
                             experience::Any,
                             kb::Any
                             )::Dict{String, Float32}
    # 1. Update neural (simplified - in real implementation would use Flux)
    neural_loss = Float32(0.0)  # Placeholder
    
    # 2. Update symbolic knowledge
    symbolic_loss = Float32(0.0)
    try
        # Try KnowledgeBase integration first
        if hasproperty(kb, :rules)
            evolve_rules_from_experience!(kb, experience)
        end
    catch
        # Fallback to standalone
        symbolic_loss = update_symbolic_from_experience!(kb, experience, trainer.config.symbolic_lr)
    end
    
    # 3. Compute consistency loss
    brain_output = infer_brain_simple(experience)
    symbolic_conclusions = query_symbolic_simple(kb, experience)
    action_sym = Symbol(get(experience, "action", "log_status"))
    
    consistency = compute_consistency_loss(brain_output, symbolic_conclusions, action_sym)
    
    # 4. Track metrics
    trainer.neural_metrics["last_loss"] = neural_loss
    trainer.symbolic_metrics["last_loss"] = symbolic_loss
    trainer.symbolic_metrics["rules_updated"] = get(trainer.symbolic_metrics, "rules_updated", 0.0f0) + 1.0f0
    
    trainer.cycle_count += 1
    
    return Dict{String, Float32}(
        "neural_loss" => neural_loss,
        "symbolic_loss" => symbolic_loss,
        "consistency_penalty" => consistency.disagreement + consistency.veto_penalty,
        "cycle" => Float32(trainer.cycle_count)
    )
end

"""
    evolve_rules_from_experience!(kb::Any, experience::Dict)

Placeholder - calls KnowledgeBase.evolve_rules_from_experience! if available.
"""
function evolve_rules_from_experience!(kb::Any, experience::Dict)
    # This will be dispatched to KnowledgeBase.evolve_rules_from_experience!
    # when kb is a SymbolicKnowledgeBase
    return nothing
end

# Helper functions for standalone operation

function infer_brain_simple(experience::Dict)::Dict
    # Simplified brain inference for standalone operation
    return Dict(
        "confidence" => 0.5f0 + rand() * 0.4f0,
        "uncertainty" => rand() * 0.3f0
    )
end

function query_symbolic_simple(kb::Any, experience::Dict)::Vector{Dict}
    # Simplified symbolic query
    return [
        Dict("symbol" => :forbidden, "confidence" => 0.1f0),
        Dict("symbol" => Symbol(get(experience, "action", "unknown")), "confidence" => 0.7f0)
    ]
end

function update_symbolic_from_experience!(kb::Any, experience::Dict, lr::Float32)::Float32
    # Simplified rule update - returns a loss value
    success = get(experience, "success", false)
    return success ? Float32(0.1) : Float32(0.5)
end

export NeuroSymbolicTrainer, NeuroSymbolicTrainingConfig, JointTrainer
export NeuroSymbolicConsistencyLoss, compute_consistency_loss, joint_loss_function
export train_joint_step!, DEFAULT_TRAINING_CONFIG, evolve_rules_from_experience!

end # module NeuroSymbolicTrainer