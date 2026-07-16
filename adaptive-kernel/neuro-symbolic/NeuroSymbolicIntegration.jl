module NeuroSymbolicIntegration

using Dates

# Include all sub-modules
include("NeuralSymbolicTranslator.jl")
include("PerceptionPipeline.jl")
include("NeuralPatternAnalyzer.jl")
include("SymbolicNeuralBridge.jl")
include("NeuroSymbolicTrainer.jl")

using .NeuralSymbolicTranslator
using .PerceptionPipeline
using .NeuralPatternAnalyzer
using .SymbolicNeuralBridge
using .NeuroSymbolicTrainer

"""
    NeuroSymbolicSystem - Main integration point for neuro-symbolic architecture
"""
mutable struct NeuroSymbolicSystem
    translator::NeuralSymbolicBridge
    processor::PerceptualProcessor
    trainer::JointTrainer
    action_map::Dict{String, Int}
    initialized::Bool
end

NeuroSymbolicSystem() = NeuroSymbolicSystem(
    create_neural_symbolic_bridge(["analyze", "optimize", "protect", "explore", "log_status"]),
    PerceptualProcessor(),
    JointTrainer(),
    ACTION_STRING_TO_IDX_DEFAULT,
    false
)

"""
    initialize!(system::NeuroSymbolicSystem)

Initialize the neuro-symbolic integration system.
"""
function initialize!(system::NeuroSymbolicSystem)
    system.initialized = true
    @info "Neuro-Symbolic Integration initialized"
    return system
end

"""
    process_neural_output!(system::NeuroSymbolicSystem,
                           logits::Vector{Float32},
                           attention::Vector{Float32}
                           )::Vector{SymbolicAssertion}

Process neural output and generate symbolic assertions.
"""
function process_neural_output!(system::NeuroSymbolicSystem,
                                logits::Vector{Float32},
                                attention::Vector{Float32}
                                )::Vector{SymbolicAssertion}
    return translate_neural_to_symbolic(system.translator, logits, attention)
end

"""
    apply_symbolic_to_neural!(system::NeuroSymbolicSystem,
                              brain_core::Any,
                              rules::Vector
                              )::Any

Apply symbolic constraints to neural inference.
Uses apply_symbolic_constraints_to_brain! for BrainCore integration.
"""
function apply_symbolic_to_neural!(system::NeuroSymbolicSystem,
                                    brain_core::Any,
                                    rules::Vector
                                    )::Any
    return apply_symbolic_constraints_to_brain!(brain_core, rules)
end

"""
    train_step!(system::NeuroSymbolicSystem,
                brain::Any,
                experience::Dict,
                kb::Any
                )::Dict

Perform one joint training step.
"""
function train_step!(system::NeuroSymbolicSystem,
                      brain::Any,
                      experience::Dict,
                      kb::Any
                      )::Dict{String, Float32}
    return train_joint_step!(system.trainer, brain, experience, kb)
end

export NeuroSymbolicSystem, initialize!, process_neural_output!, apply_symbolic_to_neural!
export train_step!, ACTION_STRING_TO_IDX_DEFAULT, NeuralSymbolicBridge
export SymbolicAssertion, NeuralBias, apply_symbolic_constraints_to_brain!
export Perception, update_neural_priors_from_conclusions

end # module NeuroSymbolicIntegration