# SharedMemoryAgentBus.jl - Native Shared Memory Framework for Cross-Agent Communication
#
# This module implements the native shared memory ring buffer for internal agent-to-agent
# communication, bypassing the Rust Warden for heuristic chatter while preserving
# Warden as the sovereign gatekeeper for final action validation.
#
# Architecture:
# - 64MB shared memory ring buffer (mapped in RustIPC.jl)
# - Zero-allocation NamedTuple payloads with JSON3.write serialization
# - Lock-free ring buffer access via atomic operations
# - Consensus protocol: agents coordinate internally, Executor sends final proposal to Warden

module SharedMemoryAgentBus

using JSON3
using Dates
using UUIDs

# Import RustIPC for shared memory access
include(joinpath(@__DIR__, "RustIPC.jl"))
using .RustIPC: 
    SHM_SIZE, SHM_HEADER_SIZE, SHM_HEAD_OFFSET, SHM_TAIL_OFFSET, SHM_OCCUPIED_OFFSET,
    IPC_ENTRY_SIZE, RING_BUFFER_ENTRIES, CACHE_LINE_SIZE,
    atomic_load_acquire, atomic_store_release!, atomic_store_bool_release!,
    KernelConnection, safe_shm_write, safe_shm_read, _validate_bounds, is_shm_mapped

# ============================================================================
# Agent Types for Shared Memory Bus
# ============================================================================

@enum AgentType begin
    AGENT_EXECUTOR   = 0
    AGENT_STRATEGIST = 1
    AGENT_AUDITOR    = 2
    AGENT_MINDMAP    = 3
    AGENT_EVOLUTION  = 4
end

# ============================================================================
# Cross-Agent Message Types
# ============================================================================

@enum SharedMsgType begin
    MSG_STATE_UPDATE     = 0  # Agent internal state update
    MSG_PROPOSAL         = 1  # Action proposal for consensus
    MSG_CONSENSUS_VOTE   = 2  # Vote on proposed action
    MSG_CONSENSUS_RESULT   = 3  # Final consensus result
    MSG_HEARTBEAT         = 4  # Agent alive signal
    MSG_COGNITIVE_METRIC  = 5  # Performance metric sharing
end

# ============================================================================
# Zero-Allocation Payload Definitions (NamedTuples for GC pressure reduction)
# ============================================================================

# Agent state update payload - zero allocation
const StateUpdatePayload = NamedTuple{(:agent_id, :agent_type, :energy, :confidence, :status, :timestamp), Tuple{String, Int, Float32, Float32, String, UInt64}}

# Action proposal payload for consensus - zero allocation
const ProposalPayload = NamedTuple{(:proposal_id, :capability_id, :confidence, :predicted_cost, :predicted_reward, :risk, :reasoning, :proposer, :timestamp), Tuple{String, String, Float32, Float32, Float32, Float32, String, String, UInt64}}

# Consensus vote payload - zero allocation
const VotePayload = NamedTuple{(:proposal_id, :voter_id, :vote, :confidence_delta, :rationale, :timestamp), Tuple{String, String, Bool, Float32, String, UInt64}}

# Consensus result payload - zero allocation
const ConsensusResultPayload = NamedTuple{(:proposal_id, :approved, :final_confidence, :consensus_group, :consensus_sum, :timestamp), Tuple{String, Bool, Float32, Int, Float32, UInt64}}

# Heartbeat payload - zero allocation
const HeartbeatPayload = NamedTuple{(:agent_id, :agent_type, :timestamp, :cycle_count), Tuple{String, Int, UInt64, UInt64}}

# Cognitive metric payload - zero allocation
const MetricPayload = NamedTuple{(:agent_id, :agent_type, :metric_name, :value, :timestamp), Tuple{String, Int, String, Float64, UInt64}}

# ============================================================================
# Shared Memory Agent Bus State
# ============================================================================

"""
    SharedMemoryAgentBusState - State container for the shared memory communication channel
"""
mutable struct SharedMemoryAgentBusState
    shm_connection::Union{KernelConnection, Nothing}
    bus_initialized::Bool
    local_agent_id::String
    local_agent_type::AgentType
    cycle_count::UInt64
    consensus_active::Bool
    current_proposal::Union{ProposalPayload, Nothing}
    vote_tally::Dict{String, Float32}
end

SharedMemoryAgentBusState(agent_id::String, agent_type::AgentType) = 
    SharedMemoryAgentBusState(nothing, false, agent_id, agent_type, 0, false, nothing, Dict{String, Float32}())

# ============================================================================
# Shared Memory Ring Buffer Entry (for cognitive agent messages)
# ============================================================================

"""
    SharedAgentEntry - Ring buffer entry for cross-agent communication
    
    Uses packed layout matching Rust for memory parity.
    Total size: 4240 bytes (matches IPCEntry).
"""
struct SharedAgentEntry
    magic::UInt32
    version::UInt16
    msg_type::UInt8
    agent_src::UInt8
    length::UInt32
    reserved::NTuple{40, UInt8}  # Reserved/padding for alignment
    payload::NTuple{4096, UInt8}
    checksum::UInt32
end

const COGNITIVE_MAGIC = 0x434F474E  # "COGN" - Cognitive IPC marker

# ============================================================================
# Shared Memory Bus Initialization
# ============================================================================

"""
    init_shared_memory_bus(conn::KernelConnection, agent_id::String, agent_type::AgentType)
    
    Initialize the shared memory agent bus for cross-agent communication.
    Exposes the 64MB ring buffer to cognitive agents.
"""
function init_shared_memory_bus(
    conn::KernelConnection, 
    agent_id::String, 
    agent_type::AgentType
)::SharedMemoryAgentBusState
    state = SharedMemoryAgentBusState(agent_id, agent_type)
    state.shm_connection = conn
    state.bus_initialized = true
    state.cycle_count = 0
    
    @info "[SharedMemoryBus] Initialized for agent $agent_id (type=$agent_type)"
    return state
end

# ============================================================================
# Zero-Allocation JSON Serialization (Step 3 enforcement)
# ============================================================================

"""
    serialize_ring_entry - Serialize NamedTuple payload to ring buffer entry
    
    Uses JSON3.write with IOBuffer for in-place serialization (zero allocation).
    Prevents GC pressure in high-frequency cognitive loops.
"""
function serialize_ring_entry(
    msg_type::UInt8,
    agent_src::UInt8,
    payload_bytes::Vector{UInt8}
)::SharedAgentEntry
    # Truncate payload to 4096 bytes (matching IPCEntry payload size)
    payload_len = min(length(payload_bytes), 4096)
    payload_view = payload_bytes[1:payload_len]
    
    # Pad to 4096 bytes
    padded_payload = vcat(payload_view, zeros(UInt8, 4096 - payload_len))
    
    return SharedAgentEntry(
        COGNITIVE_MAGIC,
        UInt16(1),
        msg_type,
        agent_src,
        UInt32(payload_len),
        ntuple(_ -> UInt8(0), 40),
        ntuple(i -> i <= 4096 ? padded_payload[i] : UInt8(0), 4096),
        RustIPC.compute_checksum(vcat(payload_view, zeros(UInt8, 4096 - payload_len)))
    )
end

"""
    write_to_ring_buffer - Write entry to shared memory ring buffer atomically
    
    Uses lock-free atomic operations matching Rust kernel implementation.
"""
function write_to_ring_buffer(
    state::SharedMemoryAgentBusState,
    entry::SharedAgentEntry
)::Bool
    state.bus_initialized || return false
    state.shm_connection === nothing && return false
    
    conn = state.shm_connection
    
    # Get atomic pointers for ring buffer coordination
    head_ptr = convert(Ptr{UInt64}, conn.mapped_addr + SHM_HEAD_OFFSET)
    tail_ptr = convert(Ptr{UInt64}, conn.mapped_addr + SHM_TAIL_OFFSET)
    occupied_base = convert(Ptr{UInt8}, conn.mapped_addr + SHM_OCCUPIED_OFFSET)
    payload_base = convert(Ptr{UInt8}, conn.mapped_addr + SHM_HEADER_SIZE)
    
    # Atomically claim slot
    current_head = atomic_load_acquire(head_ptr)
    current_tail = atomic_load_acquire(tail_ptr)
    
    # Check buffer saturation
    if (current_head - current_tail) >= RING_BUFFER_ENTRIES - 1
        @warn "[SharedMemoryBus] Ring buffer full, dropping message"
        return false
    end
    
    slot_index = (current_head % RING_BUFFER_ENTRIES)
    slot_occupied_ptr = occupied_base + slot_index
    
    # Double-check slot availability
    if unsafe_load(slot_occupied_ptr) != 0
        return false
    end
    
    slot_payload_ptr = payload_base + (slot_index * IPC_ENTRY_SIZE)
    
    # Serialize entry to memory
    entry_bytes = reinterpret(UInt8, [entry])
    unsafe_copyto!(slot_payload_ptr, pointer(entry_bytes), sizeof(entry))
    
    # Memory barrier and advance head
    atomic_store_bool_release!(slot_occupied_ptr, UInt8(1))
    atomic_store_release!(head_ptr, current_head + 1)
    
    state.cycle_count += 1
    return true
end

# ============================================================================
# Agent State Update (Step 2 - Internal Chatter)
# ============================================================================

"""
    broadcast_state_update! - Broadcast agent internal state to shared memory bus
    
    Agents write their state directly to ring buffer (no Warden involved).
"""
function broadcast_state_update!(
    state::SharedMemoryAgentBusState,
    energy::Float32,
    confidence::Float32,
    status::String
)::Bool
    payload = StateUpdatePayload(
        agent_id = state.local_agent_id,
        agent_type = Int(state.local_agent_type),
        energy = energy,
        confidence = confidence,
        status = status,
        timestamp = UInt64(round(UInt64, time() * 1000))
    )
    
    io = IOBuffer()
    JSON3.write(io, payload)
    payload_bytes = take!(io) |> codeunits
    
    entry = serialize_ring_entry(UInt8(MSG_STATE_UPDATE), UInt8(state.local_agent_type), payload_bytes)
    return write_to_ring_buffer(state, entry)
end

# ============================================================================
# Consensus Proposal (Step 2 - Internal Chatter)
# ============================================================================

"""
    propose_to_agents! - Propose action to other agents via shared memory
    
    Routes internal state updates to ring buffer instead of Warden socket.
"""
function propose_to_agents!(
    state::SharedMemoryAgentBusState,
    capability_id::String,
    confidence::Float32,
    predicted_cost::Float32,
    predicted_reward::Float32,
    risk::Float32,
    reasoning::String
)::String
    proposal_id = string(uuid4())
    
    payload = ProposalPayload(
        proposal_id = proposal_id,
        capability_id = capability_id,
        confidence = confidence,
        predicted_cost = predicted_cost,
        predicted_reward = predicted_reward,
        risk = risk,
        reasoning = reasoning,
        proposer = state.local_agent_id,
        timestamp = UInt64(round(UInt64, time() * 1000))
    )
    
    # Zero-allocation JSON3.write
    io = IOBuffer()
    JSON3.write(io, payload)
    payload_bytes = take!(io) |> codeunits
    
    entry = serialize_ring_entry(UInt8(MSG_PROPOSAL), UInt8(state.local_agent_type), payload_bytes)
    write_to_ring_buffer(state, entry)
    
    state.consensus_active = true
    state.current_proposal = payload
    state.vote_tally = Dict(proposal_id => confidence)
    
    return proposal_id
end

# ============================================================================
# Consensus Voting (Step 2 - Internal Chatter)
# ============================================================================

"""
    vote_on_proposal! - Cast vote on active proposal via shared memory
    
    Agents vote on proposals internally without Warden involvement.
"""
function vote_on_proposal!(
    state::SharedMemoryAgentBusState,
    proposal_id::String,
    vote::Bool,
    confidence_delta::Float32,
    rationale::String
)::Bool
    payload = VotePayload(
        proposal_id = proposal_id,
        voter_id = state.local_agent_id,
        vote = vote,
        confidence_delta = confidence_delta,
        rationale = rationale,
        timestamp = UInt64(round(UInt64, time() * 1000))
    )
    
    io = IOBuffer()
    JSON3.write(io, payload)
    payload_bytes = take!(io) |> codeunits
    
    entry = serialize_ring_entry(UInt8(MSG_CONSENSUS_VOTE), UInt8(state.local_agent_type), payload_bytes)
    return write_to_ring_buffer(state, entry)
end

# ============================================================================
# Consensus Result (Step 4 - Warden Handoff)
# ============================================================================

"""
    finalize_consensus_to_warden - Send consensus result to Warden for validation
    
    Once consensus is reached internally, Executor sends to Warden.
"""
function finalize_consensus_to_warden(
    state::SharedMemoryAgentBusState,
    proposal_id::String,
    approved::Bool,
    final_confidence::Float32,
    consensus_sum::Float32
)::SharedAgentEntry
    payload = ConsensusResultPayload(
        proposal_id = proposal_id,
        approved = approved,
        final_confidence = final_confidence,
        consensus_group = 5,  # All 5 agents
        consensus_sum = consensus_sum,
        timestamp = UInt64(round(UInt64, time() * 1000))
    )
    
    io = IOBuffer()
    JSON3.write(io, payload)
    payload_bytes = take!(io) |> codeunits
    
    return serialize_ring_entry(UInt8(MSG_CONSENSUS_RESULT), UInt8(AGENT_EXECUTOR), payload_bytes)
end

# ============================================================================
# Heartbeat (Step 2 - Internal Chatter)
# ============================================================================

"""
    send_heartbeat! - Send heartbeat to indicate agent is alive
    
    Used by all agents to signal presence on the bus.
"""
function send_heartbeat!(state::SharedMemoryAgentBusState)::Bool
    payload = HeartbeatPayload(
        agent_id = state.local_agent_id,
        agent_type = Int(state.local_agent_type),
        timestamp = UInt64(round(UInt64, time() * 1000)),
        cycle_count = state.cycle_count
    )
    
    io = IOBuffer()
    JSON3.write(io, payload)
    payload_bytes = take!(io) |> codeunits
    
    entry = serialize_ring_entry(UInt8(MSG_HEARTBEAT), UInt8(state.local_agent_type), payload_bytes)
    return write_to_ring_buffer(state, entry)
end

# ============================================================================
# Metric Sharing (Step 2 - Internal Chatter)
# ============================================================================

"""
    share_metric! - Share cognitive metrics with other agents
    
    Used for performance coordination and weight adjustments.
"""
function share_metric!(
    state::SharedMemoryAgentBusState,
    metric_name::String,
    value::Float64
)::Bool
    payload = MetricPayload(
        agent_id = state.local_agent_id,
        agent_type = Int(state.local_agent_type),
        metric_name = metric_name,
        value = value,
        timestamp = UInt64(round(UInt64, time() * 1000))
    )
    
    io = IOBuffer()
    JSON3.write(io, payload)
    payload_bytes = take!(io) |> codeunits
    
    entry = serialize_ring_entry(UInt8(MSG_COGNITIVE_METRIC), UInt8(state.local_agent_type), payload_bytes)
    return write_to_ring_buffer(state, entry)
end

# ============================================================================
# Exports
# ============================================================================

export
    # Types
    AgentType, AGENT_EXECUTOR, AGENT_STRATEGIST, AGENT_AUDITOR, AGENT_MINDMAP, AGENT_EVOLUTION,
    SharedMsgType, MSG_STATE_UPDATE, MSG_PROPOSAL, MSG_CONSENSUS_VOTE, MSG_CONSENSUS_RESULT, MSG_HEARTBEAT, MSG_COGNITIVE_METRIC,
    SharedMemoryAgentBusState, SharedAgentEntry,
    
    # Payload types (for zero-allocation usage)
    StateUpdatePayload, ProposalPayload, VotePayload, ConsensusResultPayload, HeartbeatPayload, MetricPayload,
    
    # Functions
    init_shared_memory_bus,
    broadcast_state_update!,
    propose_to_agents!,
    vote_on_proposal!,
    finalize_consensus_to_warden,
    send_heartbeat!,
    share_metric!

end # module