# cognition/agents/EvolutionEngine.jl - Evolution Engine Agent
# Mutates prompts, heuristics, scoring functions
# Proposes system changes (never executes directly)
# CRITICAL: All mutations are validated against security invariants
#
# INTEGRATION: Uses SharedMemoryAgentBus for internal consensus

module EvolutionEngine

using Dates
using UUIDs
using Statistics

# Import types
include("../types.jl")
using ..CognitionTypes

# Import spine
include("../spine/DecisionSpine.jl")
using ..DecisionSpine

# CRITICAL: Import PolicyValidator for security invariant checking
include("PolicyValidator.jl")
using ..PolicyValidator

# Import shared memory bus for internal agent-to-agent communication
include(joinpath(@__DIR__, "..", "..", "kernel", "ipc", "SharedMemoryAgentBus.jl"))
using .SharedMemoryAgentBus: 
    SharedMemoryAgentBusState, AgentType, AGENT_EVOLUTION, broadcast_state_update!,
    vote_on_proposal!, share_metric!

export EvolutionEngineAgent, generate_proposal, propose_mutation

# ============================================================================
# EVOLUTION ENGINE AGENT IMPLEMENTATION
# ============================================================================

"""
    create_evolution_engine - Create an Evolution Engine agent instance
"""
function create_evolution_engine(id::String = "evolution_001"; mutation_rate::Float64 = 0.1)::EvolutionEngineAgent
    return EvolutionEngineAgent(id)
end

"""
    generate_proposal - Evolution Engine proposes system mutations
    Never executes - only proposes changes
"""
function generate_proposal(
    agent::EvolutionEngineAgent,
    perception::Dict{String, Any},
    historical_performance::Dict{String, Any},
    doctrine::DoctrineMemory
)::AgentProposal
    
    # Analyze performance gaps
    performance_gaps = analyze_performance(historical_performance)
    
    # Propose mutations based on gaps
    mutations = propose_mutation(performance_gaps, agent.mutation_rate)
    
    if isempty(mutations)
        # No beneficial mutations found
        return AgentProposal(
            agent.id,
            :evolution,
            "no_mutation:system_optimal",
            0.8,
            reasoning = "System performance is optimal, no mutations proposed",
            weight = 0.5,  # Lower weight - we're not sure
            evidence = ["performance_analysis"]
        )
    end
    
    # Select best mutation
    best_mutation = select_best_mutation(mutations)
    
    # Package as proposal
    mutation_str = string(best_mutation["type"], ":", best_mutation["target"])
    
    return AgentProposal(
        agent.id,
        :evolution,
        mutation_str,
        best_mutation["expected_benefit"],
        reasoning = string("Proposing mutation: ", best_mutation["description"], 
                          ". Expected improvement: ", best_mutation["expected_benefit"]),
        weight = 0.8,  # Evolution doesn't override other agents
        evidence = ["performance_gaps", "mutation_analysis"]
    )
end

"""
    analyze_performance - Analyze historical performance to find gaps
"""
function analyze_performance(performance::Dict{String, Any})::Dict{String, Float64}
    
    gaps = Dict{String, Float64}()
    
    # Check prediction accuracy
    accuracy = get(performance, "prediction_accuracy", 0.7)
    if accuracy < 0.8
        gaps["accuracy"] = 0.8 - accuracy
    end
    
    # Check response time
    response_time = get(performance, "avg_response_time", 1.0)
    if response_time > 0.5
        gaps["speed"] = min(1.0, (response_time - 0.5) / 0.5)
    end
    
    # Check risk detection
    risk_detection = get(performance, "risk_detection_rate", 0.6)
    if risk_detection < 0.8
        gaps["risk_detection"] = 0.8 - risk_detection
    end
    
    # Check agent agreement rate (too high = not enough disagreement)
    agreement_rate = get(performance, "agent_agreement_rate", 0.9)
    if agreement_rate > 0.85
        gaps["diversity"] = (agreement_rate - 0.5)  # Need more disagreement
    end
    
    return gaps
end

"""
    propose_mutation - Propose mutations to fix performance gaps

Extended to include synthesis mutation type for self-evolution.
"""
function propose_mutation(
    gaps::Dict{String, Float64},
    mutation_rate::Float64;
    synthesis_count::Int = 0
)::Vector{Dict{String, Any}}
    
    mutations = Dict{String, Any}[]
    
    # Each gap generates potential mutations
    for (gap_type, gap_magnitude) in gaps
        
        if gap_type == "accuracy" && gap_magnitude > 0.05
            # Improve prediction accuracy
            push!(mutations, Dict(
                "type" => "heuristic_tuning",
                "target" => "prediction_weights",
                "description" => "Adjust prediction weights based on recent errors",
                "expected_benefit" => min(0.3, gap_magnitude * mutation_rate * 2),
                "risk" => "low"
            ))
        end
        
        if gap_type == "speed" && gap_magnitude > 0.1
            # Improve response speed
            push!(mutations, Dict(
                "type" => "heuristic_tuning",
                "target" => "caching_strategy",
                "description" => "Add caching for frequent operations",
                "expected_benefit" => min(0.4, gap_magnitude * mutation_rate * 2),
                "risk" => "medium"
            ))
        end
        
        if gap_type == "risk_detection" && gap_magnitude > 0.05
            # Improve risk detection
            push!(mutations, Dict(
                "type" => "prompt_mutation",
                "target" => "auditor_prompt",
                "description" => "Enhance auditor prompts with more risk scenarios",
                "expected_benefit" => min(0.35, gap_magnitude * mutation_rate * 2),
                "risk" => "low"
            ))
        end
        
        if gap_type == "diversity" && gap_magnitude > 0.1
            # Increase agent disagreement
            push!(mutations, Dict(
                "type" => "entropy_injection",
                "target" => "agent_bias",
                "description" => "Add adversarial bias to reduce echo chamber",
                "expected_benefit" => min(0.25, gap_magnitude * mutation_rate),
                "risk" => "high"
            ))
        end
    end
    
    # NEW: Add synthesis mutation for self-evolution
    # If system has been stuck multiple times, propose synthesizing new capabilities
    if synthesis_count >= 3
        push!(mutations, Dict(
            "type" => "synthesis",
            "target" => "script_synthesizer",
            "description" => "Synthesize new capability to handle repeated stuck states",
            "expected_benefit" => 0.5,
            "risk" => "medium",
            "synthesis_trigger" => true
        ))
    end
    
    # Always propose some exploration
    if rand() < mutation_rate
        push!(mutations, Dict(
            "type" => "exploration",
            "target" => "new_strategy",
            "description" => "Try novel approach to expand capability space",
            "expected_benefit" => 0.1,
            "risk" => "medium"
        ))
    end
    
    # CRITICAL SECURITY FIX: Filter out mutations that violate security invariants
    # All proposed mutations must pass PolicyValidator before being returned
    safe_mutations = _filter_security_violations(mutations)
    
    return safe_mutations
end

"""
    _filter_security_violations - Filter out mutations that violate security invariants
    
    CRITICAL: This prevents the Evolution Engine from proposing dangerous mutations
    that could disable security controls, bypass authentication, or weaken trust.
"""
function _filter_security_violations(mutations::Vector{Dict{String, Any}})::Vector{Dict{String, Any}}
    safe_mutations = Dict{String, Any}[]
    
    for mutation in mutations
        result = validate_mutation(mutation)
        
        if result.is_valid
            push!(safe_mutations, mutation)
        else
            @warn "Evolution Engine: Blocked security-violating mutation" 
                  reason=result.reason 
                  mutation_type=get(mutation, "type", "unknown")
                  mutation_target=get(mutation, "target", "unknown")
        end
    end
    
    return safe_mutations
end

"""
    select_best_mutation - Select highest expected benefit mutation
"""
function select_best_mutation(mutations::Vector{Dict{String, Any}})::Dict{String, Any}
    
    best = mutations[1]
    best_benefit = get(mutations[1], "expected_benefit", 0.0)
    
    for mutation in mutations
        benefit = get(mutation, "expected_benefit", 0.0)
        if benefit > best_benefit
            best = mutation
            best_benefit = benefit
        end
    end
    
    return best
end

"""
    apply_mutation - Apply an approved mutation (called after Kernel approval)
"""
function apply_mutation(
    agent::EvolutionEngineAgent,
    mutation::Dict{String, Any}
)::Bool
    
    push!(agent.proposed_changes, mutation)
    
    @info "Mutation proposed" mutation=mutation
    
    return true
end

# ============================================================================
# SHARED MEMORY BUS INTEGRATION (NEW)
# ============================================================================

"""
    evolution_vote_via_bus! - Evolution agent votes via shared memory bus
"""
function evolution_vote_via_bus!(
    agent::EvolutionEngineAgent,
    bus_state::SharedMemoryAgentBusState,
    proposal_id::String,
    vote::Bool,
    confidence_delta::Float32,
    rationale::String
)::Bool
    broadcast_state_update!(bus_state, 0.8f0, agent.confidence, "evaluating")
    return vote_on_proposal!(bus_state, proposal_id, vote, confidence_delta, rationale)
end

end # module EvolutionEngine
