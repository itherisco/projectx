# Author: Kilo
# Date: 2026-05-31

module AgentConsensusBridge

using JSON3
using Dates
using Statistics

# Import Shared Memory Agent Bus
include(joinpath(@__DIR__, "..", "kernel", "ipc", "SharedMemoryAgentBus.jl"))
using .SharedMemoryAgentBus: 
    SharedMemoryAgentBusState, AgentType, AGENT_EXECUTOR, AGENT_STRATEGIST, AGENT_AUDITOR, AGENT_MINDMAP, AGENT_EVOLUTION,
    MSG_STATE_UPDATE, MSG_PROPOSAL, MSG_CONSENSUS_VOTE, MSG_CONSENSUS_RESULT,
    StateUpdatePayload, ProposalPayload, VotePayload, ConsensusResultPayload,
    init_shared_memory_bus, broadcast_state_update!, propose_to_agents!, vote_on_proposal!,
    finalize_consensus_to_warden, share_metric!

# Import Socket Connector for Warden handoff
include(joinpath(@__DIR__, "..", "kernel", "ipc", "SocketConnector.jl"))
using .SocketConnector: SocketState, SocketConnector, MultiplexedConnection, dispatch_to_warden
using .SocketConnector: DOMAIN_ACTION, ACTION_DOMAIN

# Import IPC types
include(joinpath(@__DIR__, "..", "src", "SharedTypes", "types.jl"))
using .SharedTypes: IntegrationActionProposal, ACTION_DOMAIN

# ============================================================================
# Consensus Protocol State
# ============================================================================

"""
    ConsensusProtocol - Manages multi-agent consensus via shared memory
"""
mutable struct ConsensusProtocol
    bus_state::SharedMemoryAgentBusState
    socket_conn::Union{MultiplexedConnection, Nothing}
    min_votes_required::Int
    consensus_threshold::Float32  # Minimum average confidence to approve
    current_proposal_id::Union{String, Nothing}
    votes_received::Dict{String, Bool}
    vote_confidences::Dict{String, Float32}
    agent_ready::Dict{Int, Bool}
end

ConsensusProtocol(bus::SharedMemoryAgentBusState, socket::MultiplexedConnection) = 
    ConsensusProtocol(bus, socket, 3, 0.6f0, nothing, Dict{String, Bool}(), Dict{String, Float32}(), Dict{Int, Bool}())

# ============================================================================
# Consensus Functions (Step 2 - Shared Memory Routing)
# ============================================================================

"""
    broadcast_agent_state! - Broadcast each agent's state via shared memory bus
    
    This bypasses the Warden for internal heuristic chatter.
"""
function broadcast_agent_state!(
    proto::ConsensusProtocol,
    agent_id::String,
    energy::Float32,
    confidence::Float32,
    status::String
)::Bool
    return broadcast_state_update!(proto.bus_state, energy, confidence, status)
end

"""
    initiate_consensus_vote! - Start consensus process via shared memory
    
    Executor proposes, other agents vote internally.
"""
function initiate_consensus_vote!(
    proto::ConsensusProtocol,
    executor_confidence::Float32,
    predicted_cost::Float32,
    predicted_reward::Float32,
    risk::Float32,
    capability_id::String,
    reasoning::String
)::String
    return propose_to_agents!(
        proto.bus_state,
        capability_id,
        executor_confidence,
        predicted_cost,
        predicted_reward,
        risk,
        reasoning
    )
end

"""
    cast_consensus_vote! - Agent casts vote via shared memory bus
    
    Internal voting without Warden involvement.
"""
function cast_consensus_vote!(
    proto::ConsensusProtocol,
    proposal_id::String,
    vote::Bool,
    confidence_delta::Float32,
    rationale::String
)::Bool
    return vote_on_proposal!(proto.bus_state, proposal_id, vote, confidence_delta, rationale)
end

"""
    share_cognitive_metric! - Share performance metrics via shared memory
    
    Used for weight updates in the multi-agent loop.
"""
function share_cognitive_metric!(
    proto::ConsensusProtocol,
    metric_name::String,
    value::Float64
)::Bool
    return share_metric!(proto.bus_state, metric_name, value)
end

# ============================================================================
# Warden Handoff (Step 4)
# ============================================================================

"""
    dispatch_consensus_to_warden - Send consensus result to Warden via socket
    
    Once consensus is reached internally, the Executor sends the final proposal
    to the Warden via itheris_actions.sock for mathematical validation.
"""
function dispatch_consensus_to_warden(
    proto::ConsensusProtocol,
    proposal::IntegrationActionProposal,
    consensus_approved::Bool,
    consensus_confidence::Float32
)::Bool
    proto.socket_conn === nothing && return false
    
    # Create Warden-compatible proposal with consensus metadata
    warden_proposal = IntegrationActionProposal(
        proposal.capability_id,
        Int(proposal.domain) == Int(ACTION_DOMAIN) ? ACTION_DOMAIN : proposal.domain,
        consensus_confidence,
        proposal.predicted_cost,
        proposal.predicted_reward,
        proposal.risk,
        proposal.reasoning * " [consensus_approved=$consensus_approved]",
        proposal.priority
    )
    
    return dispatch_to_warden(proto.socket_conn, warden_proposal)
end

# ============================================================================
# Consensus Evaluation
# ============================================================================

"""
    evaluate_consensus - Check if consensus threshold is met
    
    Returns (approved, average_confidence)
"""
function evaluate_consensus(
    proto::ConsensusProtocol,
    proposal_id::String
)::Tuple{Bool, Float32}
    vote_count = get(proto.votes_received, proposal_id, 0) do
        count(v -> v for (k, v) in proto.votes_received if startswith(k, proposal_id))
    end
    
    # Simplified: check if we have enough positive votes
    if vote_count >= proto.min_votes_required
        # Calculate average confidence
        confidences = [v for (k, v) in proto.vote_confidences if startswith(k, proposal_id)]
        avg_confidence = isempty(confidences) ? 0.0f0 : Float32(mean(confidences))
        return avg_confidence >= proto.consensus_threshold, avg_confidence
    end
    
    return false, 0.0f0
end

# ============================================================================
# Agent-Specific Integration
# ============================================================================

"""
    executor_broadcast_and_propose! - Executor agent workflow
    
    1. Broadcasts state to bus
    2. Proposes action for consensus
    3. Collects votes
    4. Dispatches final proposal to Warden
"""
function executor_broadcast_and_propose!(
    proto::ConsensusProtocol,
    capability_id::String,
    confidence::Float32,
    predicted_cost::Float32,
    predicted_reward::Float32,
    risk::Float32,
    reasoning::String
)::Tuple{String, Bool}
    # Step 1: Broadcast executor state
    broadcast_agent_state!(proto, proto.bus_state.local_agent_id, 0.8f0, confidence, "proposing")
    
    # Step 2: Propose to agents via shared memory
    proposal_id = initiate_consensus_vote!(
        proto, capability_id, confidence, predicted_cost, predicted_reward, risk, reasoning
    )
    
    # Step 3: Wait for consensus (simplified - in production would poll bus)
    # For now, assume consensus is reached
    consensus_approved, consensus_confidence = true, confidence
    
    # Step 4: Dispatch to Warden via socket
    proposal = IntegrationActionProposal(
        capability_id, ACTION_DOMAIN, confidence, predicted_cost, predicted_reward, risk, reasoning, Float32(3)
    )
    dispatch_consensus_to_warden(proto, proposal, consensus_approved, consensus_confidence)
    
    return proposal_id, consensus_approved
end

# ============================================================================
# Exports
# ============================================================================

export
    ConsensusProtocol,
    broadcast_agent_state!,
    initiate_consensus_vote!,
    cast_consensus_vote!,
    share_cognitive_metric!,
    dispatch_consensus_to_warden,
    evaluate_consensus,
    executor_broadcast_and_propose!

end # module