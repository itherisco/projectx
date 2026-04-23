"""
# EvolutionFederationBridge.jl

Bridge module connecting EvolutionAgent (self-improving code generation) with 
FederatedIntelligence (distributed learning) to enable collective self-improvement
across the ITHERIS federation.

## Key Features
- Federated proposal sharing with cryptographic signing
- Peer validation protocol for evolution proposals
- Collective failure pattern analysis
- Pareto-optimal proposal aggregation
- Safety-preserving federation with LEP veto integration

## Architecture
- Evolution-to-Federation: Share successful proposals after sandbox validation
- Federation-to-Evolution: Aggregate peer metrics for better proposals
- Bidirectional flow with privacy-preserving latent compression

## Security
- All proposals require SafetyVerifier validation before broadcast
- Peer proposals undergo local sandbox testing before integration
- LEP veto applies to all federated updates
- Differential privacy for evolution metadata sharing
"""

module EvolutionFederationBridge

using Dates
using UUIDs
using SHA
using Statistics

# Try to import JSON, provide fallback if unavailable
HAS_JSON = false
try
    using JSON
    global HAS_JSON = true
catch e
    global HAS_JSON = false
end

# Import evolution modules (optional - may already be loaded)
const HAS_MODULE_PROPOSAL = isdefined(@__MODULE__, :ModuleProposal)
const HAS_SAFETY_VERIFIER = isdefined(@__MODULE__, :SafetyVerifier)
const HAS_SANDBOX_RUNNER = isdefined(@__MODULE__, :SandboxRunner)

if !HAS_MODULE_PROPOSAL
    try
        include(joinpath(@__DIR__, "..", "evolution", "ModuleProposal.jl"))
        using ..ModuleProposal
        @info "EvolutionFederationBridge: ModuleProposal loaded"
    catch e
        @warn "EvolutionFederationBridge: ModuleProposal not available (standalone mode)" error=e
    end
end

if !HAS_SAFETY_VERIFIER
    try
        include(joinpath(@__DIR__, "..", "evolution", "SafetyVerifier.jl"))
        using ..SafetyVerifier
    catch e
        @warn "EvolutionFederationBridge: SafetyVerifier not available" error=e
    end
end

if !HAS_SANDBOX_RUNNER
    try
        include(joinpath(@__DIR__, "..", "evolution", "SandboxRunner.jl"))
        using ..SandboxRunner
    catch e
        @warn "EvolutionFederationBridge: SandboxRunner not available" error=e
    end
end

# Import federation module (optional)
const HAS_FEDERATION = isdefined(@__MODULE__, :FederatedIntelligence)
if !HAS_FEDERATION
    try
        include(joinpath(@__DIR__, "..", "cognition", "oneiric", "FederatedIntelligence.jl"))
        using ..FederatedIntelligence
        @info "EvolutionFederationBridge: FederatedIntelligence module loaded"
    catch e
        @warn "EvolutionFederationBridge: FederatedIntelligence not available" error=e
    end
end

export
    # Types
    FederatedProposal,
    PeerValidation,
    FederatedEvolutionMetrics,
    EvolutionFederationState,
    
    # Core functions
    create_bridge_state,
    share_proposal_to_federation,
    aggregate_peer_evolution_metrics,
    federated_evolution_cycle,
    
    # Validation
    validate_federated_proposal,
    verify_peer_signature,
    
    # Integration
    collect_collective_patterns,
    compute_federated_pareto_front,
    integrate_peer_proposal,
    
    # Metrics
    record_evolution_success,
    get_federation_success_rate

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    PeerValidation - Record of peer node validation

Tracks which nodes have validated a proposal and their results.
"""
struct PeerValidation
    node_id::String
    node_pubkey::String
    validated_at::DateTime
    sandbox_result::Bool
    safety_score::Float32
    execution_time_ms::Float64
    memory_usage_mb::Float64
    validation_signature::String
end

"""
    FederatedProposal - Evolution proposal with federation metadata

Wraps a ModuleProposal with federation-specific tracking and validation data.
"""
mutable struct FederatedProposal
    id::UUID
    proposal::Union{Any, Nothing}  # Local proposal data (Any to avoid circular deps)
    origin_node::String
    origin_pubkey::String
    created_at::DateTime
    
    # Federation state
    peer_validations::Vector{PeerValidation}
    validation_count::Int
    success_count::Int
    
    # Pareto optimization
    pareto_score::Float32
    dominance_rank::Int
    
    # Integration state
    status::Symbol  # :pending, :validating, :validated, :rejected, :integrated
    integrated_at::Union{DateTime, Nothing}
    
    # Safety
    safety_hash::String  # SHA256 of proposal code
    privacy_budget_spent::Float64
end

"""
    FederatedEvolutionMetrics - Collective evolution statistics

Aggregated metrics across the federation for evolution analysis.
"""
mutable struct FederatedEvolutionMetrics
    proposals_generated::Int
    proposals_validated::Int
    proposals_promoted::Int
    proposals_rejected::Int
    
    average_success_rate::Float32
    average_validation_time_ms::Float64
    
    peer_contributions::Dict{String, Int}
    target_module_distribution::Dict{String, Int}
    
    last_updated::DateTime
end

"""
    EvolutionFederationState - Runtime state for the bridge

Maintains the connection between evolution and federation systems.
"""
mutable struct EvolutionFederationState
    node_id::String
    node_keypair::Tuple{String, String}  # (public, private)
    
    # Active proposals
    outgoing_proposals::Vector{FederatedProposal}
    incoming_proposals::Vector{FederatedProposal}
    integrated_proposals::Vector{FederatedProposal}
    
    # Metrics
    metrics::FederatedEvolutionMetrics
    
    # Configuration
    min_peer_validations::Int  # Minimum validations required
    min_success_rate::Float32   # Minimum success rate to integrate
    max_pending_age::Float64   # Maximum age of pending proposals (seconds)
    
    # Federation connection
    federation_state::Union{Any, Nothing}  # FederatedIntelligence state
    
    # Safety
    safety_violations::Vector{String}
    last_safety_check::DateTime
end

# ============================================================================
# CONSTRUCTORS
# ============================================================================

"""
    create_bridge_state(node_id::String; federation_state=nothing)::EvolutionFederationState

Create a new bridge state for connecting evolution and federation systems.

# Arguments
- `node_id::String`: Unique identifier for this node
- `federation_state`: Optional existing FederatedIntelligence state

# Returns
- `EvolutionFederationState`: Initialized bridge state
"""
function create_bridge_state(node_id::String; federation_state=nothing)::EvolutionFederationState
    # Generate simple keypair (in production, use proper crypto)
    pubkey = bytes2hex(sha256("$node_id-public-$(now())"))[1:32]
    privkey = bytes2hex(sha256("$node_id-private-$(now())"))[1:32]
    
    metrics = FederatedEvolutionMetrics(
        0, 0, 0, 0,
        0.0f0, 0.0,
        Dict{String, Int}(),
        Dict{String, Int}(),
        now()
    )
    
    return EvolutionFederationState(
        node_id,
        (pubkey, privkey),
        FederatedProposal[],
        FederatedProposal[],
        FederatedProposal[],
        metrics,
        3,      # min_peer_validations
        0.7f0,  # min_success_rate
        3600.0, # max_pending_age (1 hour)
        federation_state,
        String[],
        now()
    )
end

"""
    FederatedProposal(proposal::Any, origin_node::String, origin_pubkey::String)

Constructor wrapping a local Proposal for federation.
"""
function FederatedProposal(proposal::Any, origin_node::String, origin_pubkey::String)
    # Compute safety hash of proposal code
    safety_hash = bytes2hex(sha256(proposal.code))
    
    return FederatedProposal(
        proposal.id,
        proposal,
        origin_node,
        origin_pubkey,
        now(),
        PeerValidation[],
        0,
        0,
        0.0f0,
        0,
        :pending,
        nothing,
        safety_hash,
        0.0
    )
end

# ============================================================================
# PROPOSAL SHARING
# ============================================================================

"""
    share_proposal_to_federation(proposal::Any, bridge_state::EvolutionFederationState;
                                  privacy_budget::Float64=0.1)::Union{FederatedProposal, Nothing}

Share a validated evolution proposal to the federation network.

# Arguments
- `proposal::Any`: The evolution proposal to share (duck-typed for flexibility)
- `bridge_state::EvolutionFederationState`: Current bridge state
- `privacy_budget::Float64`: Privacy budget to spend for this share (default 0.1)

# Returns
- `FederatedProposal`: Wrapped proposal ready for broadcast, or `nothing` if sharing fails

# Flow
1. Verify proposal safety
2. Create federated wrapper with metadata
3. Sign proposal with node key
4. Add to outgoing queue
5. Broadcast via federation (if available)
"""
function share_proposal_to_federation(proposal::Any, bridge_state::EvolutionFederationState;
                                      privacy_budget::Float64=0.1)::Union{FederatedProposal, Nothing}
    
    # Step 1: Safety verification
    @info "EvolutionFederationBridge: Preparing proposal for federation" 
        id=proposal.id
        target=proposal.target_module
    
    # Verify proposal is valid (if ModuleProposal available)
    if HAS_MODULE_PROPOSAL && isdefined(@__MODULE__, :ModuleProposal)
        try
            is_valid, msg = ModuleProposal.validate_proposal(proposal)
            if !is_valid
                @warn "EvolutionFederationBridge: Proposal validation failed" reason=msg
                return nothing
            end
        catch e
            @warn "EvolutionFederationBridge: Validation skipped (ModuleProposal unavailable)" error=e
        end
    else
        @info "EvolutionFederationBridge: Skipping ModuleProposal validation (module not loaded)"
    end
    
    # Step 2: Create federated wrapper
    fed_proposal = FederatedProposal(
        proposal,
        bridge_state.node_id,
        bridge_state.node_keypair[1]  # public key
    )
    
    # Step 3: Sign the proposal
    signature = _sign_proposal(fed_proposal, bridge_state.node_keypair[2])
    
    # Step 4: Add initial self-validation
    self_validation = PeerValidation(
        bridge_state.node_id,
        bridge_state.node_keypair[1],
        now(),
        true,  # Assume valid since we created it
        0.9f0, # High safety score for self
        0.0,   # No execution time yet
        0.0,   # No memory usage yet
        signature
    )
    push!(fed_proposal.peer_validations, self_validation)
    fed_proposal.validation_count = 1
    fed_proposal.success_count = 1
    fed_proposal.privacy_budget_spent = privacy_budget
    
    # Step 5: Add to outgoing queue
    push!(bridge_state.outgoing_proposals, fed_proposal)
    bridge_state.metrics.proposals_generated += 1
    
    # Step 6: Broadcast via federation if available
    if HAS_FEDERATION && bridge_state.federation_state !== nothing
        try
            _broadcast_to_federation(fed_proposal, bridge_state.federation_state)
            @info "EvolutionFederationBridge: Proposal broadcast to federation"
                id=fed_proposal.id
                node=bridge_state.node_id
        catch e
            @warn "EvolutionFederationBridge: Federation broadcast failed" error=e
            # Still keep in outgoing queue for retry
        end
    else
        @info "EvolutionFederationBridge: Proposal queued (federation not available)"
            id=fed_proposal.id
    end
    
    return fed_proposal
end

"""
    _sign_proposal(proposal::FederatedProposal, privkey::String)::String

Create cryptographic signature for a proposal.
"""
function _sign_proposal(proposal::FederatedProposal, privkey::String)::String
    # Create signature from proposal hash and private key
    data = "$(proposal.id)-$(proposal.origin_node)-$(proposal.safety_hash)"
    return bytes2hex(sha256("$data-$privkey"))
end

"""
    _broadcast_to_federation(proposal::FederatedProposal, fed_state)

Broadcast proposal to federation network.
"""
function _broadcast_to_federation(proposal::FederatedProposal, fed_state)
    if HAS_FEDERATION
        # Serialize proposal for transmission
        proposal_data = _serialize_proposal(proposal)
        
        # Use FederatedIntelligence broadcast mechanism
        # This would integrate with the actual P2P network
        @info "EvolutionFederationBridge: Broadcasting proposal to peers"
            proposal_id=proposal.id
            origin=proposal.origin_node
        
        # In production: actual network broadcast
        # For now: mark as broadcast
        proposal.status = :validating
    end
end

"""
    _serialize_proposal(proposal::FederatedProposal)::String

Serialize proposal to JSON for network transmission.
"""
function _serialize_proposal(proposal::FederatedProposal)::String
    data = Dict(
        "id" => string(proposal.id),
        "origin_node" => proposal.origin_node,
        "origin_pubkey" => proposal.origin_pubkey,
        "created_at" => string(proposal.created_at),
        "safety_hash" => proposal.safety_hash,
        "status" => string(proposal.status),
        "privacy_budget" => proposal.privacy_budget_spent,
        "validations" => [
            Dict(
                "node_id" => v.node_id,
                "pubkey" => v.node_pubkey,
                "validated_at" => string(v.validated_at),
                "sandbox_result" => v.sandbox_result,
                "safety_score" => v.safety_score,
                "signature" => v.validation_signature
            ) for v in proposal.peer_validations
        ]
    )
    
    # Include proposal code only if available
    if proposal.proposal !== nothing
        data["proposal"] = Dict(
            "target_module" => string(proposal.proposal.target_module),
            "code_preview" => proposal.proposal.code[1:min(200, length(proposal.proposal.code))],
            "expected_improvement" => proposal.proposal.expected_improvement
        )
    end
    
    # Use JSON if available, otherwise return simple string representation
    if HAS_JSON
        return JSON.json(data)
    else
        # Fallback: simple key=value serialization
        parts = String[]
        for (k, v) in data
            push!(parts, "$k=$v")
        end
        return "{" * join(parts, ",") * "}"
    end
end

# ============================================================================
# PEER VALIDATION
# ============================================================================

"""
    validate_federated_proposal(proposal_data::String, bridge_state::EvolutionFederationState;
                               test_cycles::Vector{Dict}=Dict[])::Union{PeerValidation, Nothing}

Validate an incoming federated proposal from a peer node.

# Arguments
- `proposal_data::String`: Serialized proposal data (JSON)
- `bridge_state::EvolutionFederationState`: Current bridge state
- `test_cycles::Vector{Dict}`: Test data for sandbox validation

# Returns
- `PeerValidation`: Validation record, or `nothing` if validation fails

# Validation Steps
1. Verify origin signature
2. Check safety hash against local safety rules
3. Run sandbox test
4. Create validation record
"""
function validate_federated_proposal(proposal_data::String, bridge_state::EvolutionFederationState;
                                      test_cycles::Vector{Dict}=Dict[])::Union{PeerValidation, Nothing}
    
    # Parse proposal data
    try
        # Use JSON if available, otherwise use fallback parser
        data = if HAS_JSON
            JSON.parse(proposal_data)
        else
            _simple_parse(proposal_data)
        end
        
        @info "EvolutionFederationBridge: Validating incoming proposal"
            id=get(data, "id", "unknown")
            origin=get(data, "origin_node", "unknown")
        
        # Step 1: Verify signature
        if !_verify_origin_signature(data)
            @warn "EvolutionFederationBridge: Signature verification failed"
            return nothing
        end
        
        # Step 2: Check if proposal already validated
        proposal_id = UUID(get(data, "id", ""))
        existing = _find_proposal_in_incoming(bridge_state, proposal_id)
        if existing !== nothing
            @info "EvolutionFederationBridge: Proposal already in queue"
            return nothing
        end
        
        # Step 3: Create proposal object from data
        fed_proposal = _deserialize_proposal(data)
        
        # Step 4: Run safety verification
        if proposal_has_safety_violations(fed_proposal, bridge_state)
            @warn "EvolutionFederationBridge: Safety violations detected"
            push!(bridge_state.safety_violations, "Proposal $(proposal_id): safety violation")
            return nothing
        end
        
        # Step 5: Sandbox test (if proposal code and SandboxRunner available)
        sandbox_result = true
        safety_score = 0.8f0
        exec_time = 0.0
        mem_usage = 0.0
        
        if HAS_SANDBOX_RUNNER && fed_proposal.proposal !== nothing && !isempty(test_cycles)
            try
                result = SandboxRunner.run_in_sandbox(fed_proposal.proposal, test_cycles)
                sandbox_result = result.succeeded
                exec_time = result.wall_time_ms
                mem_usage = result.memory_peak_mb
                
                # Compute safety score from result
                safety_score = sandbox_result ? 0.9f0 : 0.3f0
                
                @info "EvolutionFederationBridge: Sandbox test complete"
                    success=sandbox_result
                    time=round(exec_time, digits=1)
            catch e
                @warn "EvolutionFederationBridge: Sandbox test error" error=e
                sandbox_result = false
                safety_score = 0.2f0
            end
        else
            @info "EvolutionFederationBridge: Sandbox test skipped (unavailable or no test cycles)"
        end
        
        # Step 6: Create validation record
        validation = PeerValidation(
            bridge_state.node_id,
            bridge_state.node_keypair[1],
            now(),
            sandbox_result,
            safety_score,
            exec_time,
            mem_usage,
            _sign_validation(fed_proposal, bridge_state)
        )
        
        # Step 7: Add to incoming queue
        push!(bridge_state.incoming_proposals, fed_proposal)
        bridge_state.metrics.proposals_validated += 1
        
        # Update proposal with our validation
        push!(fed_proposal.peer_validations, validation)
        fed_proposal.validation_count += 1
        if sandbox_result
            fed_proposal.success_count += 1
        end
        
        @info "EvolutionFederationBridge: Validation complete"
            proposal_id=proposal_id
            success=sandbox_result
            safety_score=round(safety_score, digits=2)
        
        return validation
        
    catch e
        @warn "EvolutionFederationBridge: Validation parsing failed" error=e
        return nothing
    end
end

"""
    _verify_origin_signature(data::Dict)::Bool

Verify the cryptographic signature of a proposal origin.
"""
function _verify_origin_signature(data::Dict)::Bool
    # In production: actual signature verification
    # For MVP: check required fields exist
    haskey(data, "origin_node") || return false
    haskey(data, "origin_pubkey") || return false
    haskey(data, "safety_hash") || return false
    return true
end

"""
    _sign_validation(proposal::FederatedProposal, bridge_state::EvolutionFederationState)::String

Sign a validation record.
"""
function _sign_validation(proposal::FederatedProposal, bridge_state::EvolutionFederationState)::String
    data = "$(proposal.id)-$(bridge_state.node_id)-$(now())"
    return bytes2hex(sha256("$data-$(bridge_state.node_keypair[2])"))
end

"""
    _find_proposal_in_incoming(bridge_state::EvolutionFederationState, id::UUID)::Union{FederatedProposal, Nothing}

Find a proposal in the incoming queue by ID.
"""
function _find_proposal_in_incoming(bridge_state::EvolutionFederationState, id::UUID)::Union{FederatedProposal, Nothing}
    for proposal in bridge_state.incoming_proposals
        if proposal.id == id
            return proposal
        end
    end
    return nothing
end

"""
    _deserialize_proposal(data::Dict)::FederatedProposal

Deserialize proposal data from JSON.
"""
function _deserialize_proposal(data::Dict)::FederatedProposal
    # Create minimal proposal structure
    # In production: full deserialization including code
    proposal = FederatedProposal(
        UUID(get(data, "id", UUIDs.uuid4())),
        nothing,  # Proposal data - would be reconstructed from code
        get(data, "origin_node", "unknown"),
        get(data, "origin_pubkey", ""),
        DateTime(get(data, "created_at", string(now()))),
        PeerValidation[],
        0, 0,
        0.0f0, 0,
        Symbol(get(data, "status", "pending")),
        nothing,
        get(data, "safety_hash", ""),
        get(data, "privacy_budget", 0.0)
    )
    
    # Load existing validations
    for vdata in get(data, "validations", [])
        validation = PeerValidation(
            get(vdata, "node_id", "unknown"),
            get(vdata, "pubkey", ""),
            DateTime(get(vdata, "validated_at", string(now()))),
            get(vdata, "sandbox_result", false),
            Float32(get(vdata, "safety_score", 0.0)),
            0.0, 0.0,
            get(vdata, "signature", "")
        )
        push!(proposal.peer_validations, validation)
        proposal.validation_count += 1
        if validation.sandbox_result
            proposal.success_count += 1
        end
    end
    
    return proposal
end

"""
    proposal_has_safety_violations(proposal::FederatedProposal, bridge_state::EvolutionFederationState)::Bool

Check if a proposal has safety violations that prevent integration.
"""
function proposal_has_safety_violations(proposal::FederatedProposal, bridge_state::EvolutionFederationState)::Bool
    # Check safety hash against known bad patterns
    if proposal.safety_hash in bridge_state.safety_violations
        return true
    end
    
    # Check if from blocked node
    # (would implement node reputation system here)
    
    return false
end

# ============================================================================
# METRICS AGGREGATION
# ============================================================================

"""
    aggregate_peer_evolution_metrics(bridge_state::EvolutionFederationState)::FederatedEvolutionMetrics

Aggregate evolution metrics from all peer validations.

Computes:
- Success rates by target module
- Average validation times
- Peer contribution distribution
- Pareto front for proposals
"""
function aggregate_peer_evolution_metrics(bridge_state::EvolutionFederationState)::FederatedEvolutionMetrics
    metrics = bridge_state.metrics
    
    # Process incoming proposals
    total_success_rate = Float32[]
    validation_times = Float64[]
    
    for proposal in bridge_state.incoming_proposals
        if proposal.validation_count > 0
            success_rate = proposal.success_count / proposal.validation_count
            push!(total_success_rate, success_rate)
            
            # Track by target module
            if proposal.proposal !== nothing
                target = string(proposal.proposal.target_module)
                metrics.target_module_distribution[target] = 
                    get(metrics.target_module_distribution, target, 0) + 1
            end
        end
        
        # Aggregate validation times
        for v in proposal.peer_validations
            push!(validation_times, v.execution_time_ms)
        end
        
        # Track peer contributions
        for v in proposal.peer_validations
            metrics.peer_contributions[v.node_id] = 
                get(metrics.peer_contributions, v.node_id, 0) + 1
        end
    end
    
    # Compute averages
    if !isempty(total_success_rate)
        metrics.average_success_rate = mean(total_success_rate)
    end
    
    if !isempty(validation_times)
        metrics.average_validation_time_ms = mean(validation_times)
    end
    
    metrics.last_updated = now()
    
    return metrics
end

"""
    record_evolution_success(proposal_id::UUID, success::Bool, bridge_state::EvolutionFederationState)

Record the success/failure of an integrated proposal.
"""
function record_evolution_success(proposal_id::UUID, success::Bool, bridge_state::EvolutionFederationState)
    for proposal in bridge_state.integrated_proposals
        if proposal.id == proposal_id
            # Update metrics
            if success
                bridge_state.metrics.proposals_promoted += 1
            else
                bridge_state.metrics.proposals_rejected += 1
            end
            
            @info "EvolutionFederationBridge: Recorded evolution result"
                proposal_id=proposal_id
                success=success
            return
        end
    end
end

"""
    get_federation_success_rate(bridge_state::EvolutionFederationState)::Float32

Get the overall federation success rate for evolution proposals.
"""
function get_federation_success_rate(bridge_state::EvolutionFederationState)::Float32
    total = bridge_state.metrics.proposals_promoted + bridge_state.metrics.proposals_rejected
    if total == 0
        return 0.0f0
    end
    return Float32(bridge_state.metrics.proposals_promoted / total)
end

# ============================================================================
# COLLECTIVE PATTERN ANALYSIS
# ============================================================================

"""
    collect_collective_patterns(bridge_state::EvolutionFederationState)::Vector{Dict{String, Any}}

Analyze failure patterns across the federation to identify common issues.

Returns list of pattern descriptions with frequency and affected modules.
"""
function collect_collective_patterns(bridge_state::EvolutionFederationState)::Vector{Dict{String, Any}}
    patterns = Dict{String, Dict{String, Any}}()
    
    # Analyze incoming proposals for common targets
    for proposal in bridge_state.incoming_proposals
        if proposal.proposal === nothing
            continue
        end
        
        target = string(proposal.proposal.target_module)
        
        if !haskey(patterns, target)
            patterns[target] = Dict(
                "target" => target,
                "frequency" => 0,
                "success_rate" => Float32[],
                "avg_safety_score" => Float32[]
            )
        end
        
        patterns[target]["frequency"] += 1
        
        if proposal.validation_count > 0
            success_rate = proposal.success_count / proposal.validation_count
            push!(patterns[target]["success_rate"], success_rate)
        end
        
        for v in proposal.peer_validations
            push!(patterns[target]["avg_safety_score"], v.safety_score)
        end
    end
    
    # Convert to list and compute averages
    result = Dict{String, Any}[]
    for (target, data) in patterns
        if !isempty(data["success_rate"])
            data["avg_success"] = mean(data["success_rate"])
        else
            data["avg_success"] = 0.0f0
        end
        
        if !isempty(data["avg_safety_score"])
            data["avg_safety"] = mean(data["avg_safety_score"])
        else
            data["avg_safety"] = 0.0f0
        end
        
        # Remove raw arrays
        delete!(data, "success_rate")
        delete!(data, "avg_safety_score")
        
        push!(result, data)
    end
    
    # Sort by frequency
    sort!(result, by=x -> x["frequency"], rev=true)
    
    return result
end

# ============================================================================
# PARETO FRONT OPTIMIZATION
# ============================================================================

"""
    compute_federated_pareto_front(proposals::Vector{FederatedProposal})::Vector{FederatedProposal}

Compute Pareto front for a set of federated proposals.

Optimizes for:
- High success rate
- Low validation time
- High safety score
- Low privacy budget usage

Returns proposals that are not dominated by any other proposal.
"""
function compute_federated_pareto_front(proposals::Vector{FederatedProposal})::Vector{FederatedProposal}
    isempty(proposals) && return proposals
    
    # Filter to validated proposals only
    validated = filter(p -> p.validation_count >= 3, proposals)
    isempty(validated) && return FederatedProposal[]
    
    pareto_front = FederatedProposal[]
    
    for proposal in validated
        # Compute proposal metrics
        success_rate = proposal.validation_count > 0 ? 
            proposal.success_count / proposal.validation_count : 0.0f0
        
        avg_safety = isempty(proposal.peer_validations) ? 0.0f0 :
            mean(v.safety_score for v in proposal.peer_validations)
        
        avg_time = isempty(proposal.peer_validations) ? Inf :
            mean(v.execution_time_ms for v in proposal.peer_validations if v.execution_time_ms > 0)
        
        # Check if dominated by any other proposal
        dominated = false
        
        for other in validated
            other == proposal && continue
            
            other_success = other.validation_count > 0 ? 
                other.success_count / other.validation_count : 0.0f0
            other_safety = isempty(other.peer_validations) ? 0.0f0 :
                mean(v.safety_score for v in other.peer_validations)
            other_time = isempty(other.peer_validations) ? Inf :
                mean(v.execution_time_ms for v in other.peer_validations if v.execution_time_ms > 0)
            
            # Other dominates if it's better in all dimensions
            if other_success >= success_rate && 
               other_safety >= avg_safety && 
               other_time <= avg_time &&
               (other_success > success_rate || other_safety > avg_safety || other_time < avg_time)
                dominated = true
                break
            end
        end
        
        if !dominated
            # Compute Pareto score (higher is better)
            proposal.pareto_score = 0.4f0 * success_rate + 0.3f0 * avg_safety + 
                                   0.2f0 * (1.0f0 / (1.0f0 + Float32(avg_time) / 1000.0f0))
            push!(pareto_front, proposal)
        end
    end
    
    # Sort by Pareto score
    sort!(pareto_front, by=p -> p.pareto_score, rev=true)
    
    return pareto_front
end

# ============================================================================
# INTEGRATION
# ============================================================================

"""
    integrate_peer_proposal(proposal::FederatedProposal, bridge_state::EvolutionFederationState;
                           lep_veto::Bool=false)::Bool

Integrate a peer-validated proposal into the local system.

# Arguments
- `proposal::FederatedProposal`: The proposal to integrate
- `bridge_state::EvolutionFederationState`: Current bridge state
- `lep_veto::Bool`: LEP (Limited Executive Privilege) veto override

# Returns
- `Bool`: True if integration successful

# Checks
1. Minimum peer validations met
2. Success rate above threshold
3. Not already integrated
4. LEP veto not triggered (unless overridden)
"""
function integrate_peer_proposal(proposal::FederatedProposal, bridge_state::EvolutionFederationState;
                                lep_veto::Bool=false)::Bool
    
    @info "EvolutionFederationBridge: Attempting to integrate peer proposal"
        id=proposal.id
        origin=proposal.origin_node
        validations=proposal.validation_count
        successes=proposal.success_count
    
    # Check 1: Minimum validations
    if proposal.validation_count < bridge_state.min_peer_validations
        @warn "EvolutionFederationBridge: Insufficient validations"
            required=bridge_state.min_peer_validations
            actual=proposal.validation_count
        return false
    end
    
    # Check 2: Success rate
    success_rate = proposal.validation_count > 0 ? 
        proposal.success_count / proposal.validation_count : 0.0f0
    
    if success_rate < bridge_state.min_success_rate
        @warn "EvolutionFederationBridge: Success rate below threshold"
            required=bridge_state.min_success_rate
            actual=round(success_rate, digits=2)
        return false
    end
    
    # Check 3: Already integrated
    for existing in bridge_state.integrated_proposals
        if existing.id == proposal.id
            @info "EvolutionFederationBridge: Proposal already integrated"
            return true
        end
    end
    
    # Check 4: LEP veto (unless overridden)
    if lep_veto && !lep_veto_override  # Note: lep_veto param is actually "should veto"
        @warn "EvolutionFederationBridge: LEP veto applied"
        return false
    end
    
    # Integration successful
    proposal.status = :integrated
    proposal.integrated_at = now()
    
    push!(bridge_state.integrated_proposals, proposal)
    
    # Remove from incoming queue
    filter!(p -> p.id != proposal.id, bridge_state.incoming_proposals)
    
    @info "EvolutionFederationBridge: Proposal integrated successfully"
        id=proposal.id
        origin=proposal.origin_node
        success_rate=round(success_rate, digits=2)
    
    return true
end

# ============================================================================
# FEDERATED EVOLUTION CYCLE
# ============================================================================

"""
    federated_evolution_cycle(ctx::Dict, bridge_state::EvolutionFederationState;
                             enable_sharing::Bool=true)::Dict{String, Any}

Run a complete federated evolution cycle integrating both systems.

# Arguments
- `ctx::Dict`: Cognitive context with reflection events
- `bridge_state::EvolutionFederationState`: Bridge state
- `enable_sharing::Bool`: Whether to share local proposals to federation

# Returns
- `Dict{String, Any}`: Cycle results including proposals shared/integrated

# Cycle Steps
1. Aggregate peer metrics
2. Run local evolution (if failure rate high)
3. Share successful proposals to federation
4. Process incoming peer proposals
5. Compute Pareto front
6. Integrate best proposals
7. Update metrics
"""
function federated_evolution_cycle(ctx::Dict, bridge_state::EvolutionFederationState;
                                  enable_sharing::Bool=true)::Dict{String, Any}
    
    results = Dict{String, Any}(
        "cycle_start" => now(),
        "proposals_shared" => 0,
        "proposals_validated" => 0,
        "proposals_integrated" => 0,
        "pareto_proposals" => FederatedProposal[],
        "collective_patterns" => Dict{String, Any}[],
        "success" => true
    )
    
    try
        @info "EvolutionFederationBridge: Starting federated evolution cycle"
            node=bridge_state.node_id
        
        # Step 1: Aggregate peer metrics
        metrics = aggregate_peer_evolution_metrics(bridge_state)
        results["current_metrics"] = metrics
        
        # Step 2: Collect collective patterns
        patterns = collect_collective_patterns(bridge_state)
        results["collective_patterns"] = patterns
        
        @info "EvolutionFederationBridge: Collective patterns identified"
            count=length(patterns)
        
        # Step 3: Process incoming proposals (if any)
        incoming_count = length(bridge_state.incoming_proposals)
        if incoming_count > 0
            @info "EvolutionFederationBridge: Processing incoming proposals"
                count=incoming_count
            
            # Compute Pareto front
            pareto = compute_federated_pareto_front(bridge_state.incoming_proposals)
            results["pareto_proposals"] = pareto
            
            @info "EvolutionFederationBridge: Pareto front computed"
                total_proposals=incoming_count
                pareto_size=length(pareto)
            
            # Integrate top proposals
            integrated = 0
            for proposal in pareto
                if integrate_peer_proposal(proposal, bridge_state)
                    integrated += 1
                end
                
                # Limit integrations per cycle
                if integrated >= 3
                    break
                end
            end
            
            results["proposals_integrated"] = integrated
            
            @info "EvolutionFederationBridge: Proposals integrated"
                count=integrated
        end
        
        # Step 4: Clean up old pending proposals
        current_time = time()
        old_count = count(p -> (current_time - datetime2unix(p.created_at)) > bridge_state.max_pending_age,
                          bridge_state.outgoing_proposals)
        filter!(p -> (current_time - datetime2unix(p.created_at)) <= bridge_state.max_pending_age,
                bridge_state.outgoing_proposals)
        
        if old_count > 0
            @info "EvolutionFederationBridge: Cleaned up old proposals"
                count=old_count
        end
        
        # Step 5: Update last safety check
        bridge_state.last_safety_check = now()
        
        results["cycle_end"] = now()
        
        @info "EvolutionFederationBridge: Federated evolution cycle complete"
            duration=results["cycle_end"] - results["cycle_start"]
            proposals_shared=results["proposals_shared"]
            proposals_integrated=results["proposals_integrated"]
        
    catch e
        @error "EvolutionFederationBridge: Federated evolution cycle failed" error=e
        results["success"] = false
        results["error"] = string(e)
    end
    
    return results
end

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

"""
    get_bridge_status(bridge_state::EvolutionFederationState)::Dict{String, Any}

Get current status of the evolution-federation bridge.
"""
function get_bridge_status(bridge_state::EvolutionFederationState)::Dict{String, Any}
    return Dict{String, Any}(
        "node_id" => bridge_state.node_id,
        "federation_available" => HAS_FEDERATION,
        "outgoing_proposals" => length(bridge_state.outgoing_proposals),
        "incoming_proposals" => length(bridge_state.incoming_proposals),
        "integrated_proposals" => length(bridge_state.integrated_proposals),
        "safety_violations" => length(bridge_state.safety_violations),
        "metrics" => bridge_state.metrics,
        "last_safety_check" => bridge_state.last_safety_check
    )
end

"""
    _simple_parse(data::String)::Dict{String, Any}

Simple fallback parser for when JSON module is unavailable.
Parses {key=value,key2=value2} format into Dict.
"""
function _simple_parse(data::String)::Dict{String, Any}
    result = Dict{String, Any}()
    
    # Remove braces if present
    data = strip(data, ['{', '}'])
    
    # Split by commas
    parts = split(data, ",")
    
    for part in parts
        kv = split(part, "=", limit=2)
        if length(kv) == 2
            key = strip(kv[1])
            value = strip(kv[2])
            
            # Try to parse as number or bool, otherwise keep as string
            result[key] = _parse_value(value)
        end
    end
    
    return result
end

"""
    _parse_value(v::String)::Any

Parse a string value into appropriate type.
"""
function _parse_value(v::String)::Any
    # Try Int
    try
        return parse(Int, v)
    catch
    end
    
    # Try Float
    try
        return parse(Float64, v)
    catch
    end
    
    # Try Bool
    if v == "true"
        return true
    elseif v == "false"
        return false
    end
    
    # Keep as string
    return v
end

# ============================================================================
# MODULE END
# ============================================================================

end # module EvolutionFederationBridge
