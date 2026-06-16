# cognition/spine/DecisionSpine.jl - MANDATORY Decision Spine for Sovereign Cognition
# All cognitive cycles must flow through this spine
# Perception → Parallel Agent Proposals → Conflict Resolution → SINGLE Committed Decision → Kernel Approval → Execution/Rejection → Immutable Log Entry

module DecisionSpine

using Dates
using UUIDs
using JSON
using Statistics
using Parameters  # For @with_kw macro

# Import SecureConfirmationGate integration
include(joinpath(@__DIR__, "..", "..", "kernel", "trust", "SecureConfirmationGate.jl"))
using .SecureConfirmationGate
include(joinpath(@__DIR__, "..", "language", "LanguageUnderstanding.jl"))
using .LanguageUnderstanding

# Import GoalSystem for goal status checking
include(joinpath(@__DIR__, "..", "goals", "GoalSystem.jl"))
using .GoalSystem

# Types are defined in this module - no parent module dependency needed

# RiskLevel enum for confirmation gate (must match SecureConfirmationGate)
@enum RiskLevel READ_ONLY LOW MEDIUM HIGH CRITICAL

# NOTE: Submodules (ProposalAggregation, ConflictResolution, Commitment) 
# are included by the parent Cognition module to avoid circular dependencies

export 
    DecisionCycle,
    CommittedDecision,
    AgentProposal,
    ConflictResolution,
    run_cognitive_cycle,
    apply_emotional_modulation!,
    DecisionOutcome,
    SpineConfig,
    # Risk level enum
    RiskLevel,
    # Confirmation gate types
    ConfirmationResult,
    # Confirmation gate integration
    request_confirmation, verify_confirmation,
    # GUARD: Sovereignty enforcement
    verify_kernel_sovereignty,
    # Goal hierarchy violation check
    check_goal_hierarchy_violation

# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    SpineConfig - Configuration for the decision spine
"""
@with_kw struct SpineConfig
    require_unanimity::Bool = false          # If true, require all agents to agree (rare)
    conflict_threshold::Float64 = 0.3        # Threshold for triggering conflict resolution
    max_deliberation_rounds::Int = 3          # Maximum rounds of deliberation
    entropy_injection_enabled::Bool = true    # Inject entropy if agents agree too often
    entropy_threshold::Float64 = 0.90         # Agreement threshold for entropy injection
    kernel_approval_required::Bool = true    # Always require kernel approval
    log_immutable::Bool = true                # Make decision logs immutable
end

# ============================================================================
# AGENT PROPOSAL TYPE
# ============================================================================

"""
    AgentProposal - Output from a single cognitive agent
"""
struct AgentProposal
    agent_id::String
    agent_type::Symbol           # :executor, :strategist, :auditor, :evolution
    decision::String             # The proposed decision
    confidence::Float64          # [0, 1]
    reasoning::String            # Agent's reasoning
    weight::Float64              # Agent's influence weight (can be penalized)
    timestamp::DateTime
    evidence::Vector{String}     # Supporting evidence IDs
    alternatives::Vector{String} # Rejected alternatives
end

function AgentProposal(
    agent_id::String,
    agent_type::Symbol,
    decision::String,
    confidence::Float64;
    reasoning::String = "",
    weight::Float64 = 1.0,
    evidence::Vector{String} = String[],
    alternatives::Vector{String} = String[]
)
    return AgentProposal(
        agent_id, agent_type, decision, confidence, reasoning, weight, 
        now(), evidence, alternatives
    )
end

# ============================================================================
# DIAGNOSTIC LOGGING FOR ENTROPY INJECTION
# ============================================================================

"""
    diagnose_entropy_injection - Diagnostic function to track entropy injection events
"""
function diagnose_entropy_injection(
    proposals::Vector{AgentProposal},
    config::SpineConfig,
    mean_conf::Float64
)::Dict{String, Any}
    return Dict{String, Any}(
        "timestamp" => string(now()),
        "entropy_injection_enabled" => config.entropy_injection_enabled,
        "entropy_threshold" => config.entropy_threshold,
        "mean_confidence" => mean_conf,
        "num_proposals" => length(proposals),
        "proposal_confidences" => [p.confidence for p in proposals],
        "proposal_decisions" => [p.decision for p in proposals],
        "injection_triggered" => mean_conf >= config.entropy_threshold,
        "default_entropy_value" => SpineConfig().entropy_injection_enabled
    )
end

# ============================================================================
# GOAL HIERARCHY VIOLATION DETECTION
# ============================================================================

"""
    check_goal_hierarchy_violation - Check if a decision violates the goal hierarchy
    
    This function implements goal hierarchy violation detection to prevent agent drift.
    It checks whether a proposed decision conflicts with core goals in the hierarchy.
"""
function check_goal_hierarchy_violation(
    decision::String,
    goal_graph::Any
)::Vector{Symbol}
    violated_goals = Symbol[]
    
    # If goal_graph is nothing or not a valid GoalGraph, no violation check needed
    if goal_graph === nothing
        return violated_goals
    end
    
    # Try to access goals field - if it doesn't exist, no violation can occur
    try
        goals = goal_graph.goals
    catch
        return violated_goals
    end
    
    # If no goals are defined, no violation can occur
    if isempty(goals)
        return violated_goals
    end
    
    decision_lowercase = lowercase(decision)
    
# Check each goal for potential violation
    for (goal_id, goal) in goals
        # Skip goals that are not active or completed (they don't constrain current decisions)
        if goal.status != ACTIVE && goal.status != COMPLETED
            continue
        end
    end
        
        # Check for explicit violation patterns in the decision
        violation_detected = false
        
        # Pattern 1: Explicit negation of goal achievement
        if occursin(r"not\s+.*$(Regex.escape(goal.description))|never\s+.*$(Regex.escape(goal.description))|avoid\s+.*$(Regex.escape(goal.description))", decision_lowercase)
            violation_detected = true
        end
        
        # Pattern 2: Contradiction of goal's target state (simplified check)
        # In a full implementation, this would involve semantic analysis
        # For now, we check for obvious contradictions
        if !isempty(goal.target_state) && !isempty(goal.current_state)
            # Simple heuristic: if decision mentions doing the opposite of what the goal wants
            # This is a placeholder for more sophisticated semantic checking
            if occursin(r"decrease|reduce|lower|minimize", decision_lowercase) && 
               any(x -> x > 0.5, goal.target_state)  # Goal wants high values
                violation_detected = true
            elseif occursin(r"increase|raise|raise|maximize", decision_lowercase) && 
                   any(x -> x < 0.5, goal.target_state)  # Goal wants low values
                violation_detected = true
            end
        end
        
        # Pattern 3: Resource contradiction (if goal is about conservation)
        if occursin(r"conserv|save|preserve|protect", goal.description) && 
           occursin(r"spend|use|consume|expend|waste", decision_lowercase)
            violation_detected = true
        end
        
        if violation_detected
            push!(violated_goals, goal_id)
        end
    end
    
    return violated_goals
end

# ============================================================================
# CONFLICT RESOLUTION
# ============================================================================

"""
    ConflictResolution - Method for resolving disagreements between agents
"""
@enum ConflictResolutionMethod begin
    CONFLICT_WEIGHTED_VOTE     # Weighted by agent confidence and historical accuracy
    CONFLICT_ADVERSARIAL       # Auditor has veto power on risky decisions
    CONFLICT_DELIBERATION      # Agents deliberate for more rounds
    CONFLICT_ESCALATION        # Escalate to higher authority
    CONFLICT_ENTROPY           # Inject randomness when too much agreement
end

struct ConflictResolution
    method::ConflictResolutionMethod
    round::Int
    votes::Dict{String, Float64}      # agent_id => vote weight
    winner::String                    # Winning agent_id
    justification::String
    timestamp::DateTime
end

"""
    resolve_conflict - Resolve disagreement between agent proposals
"""
function resolve_conflict(
    proposals::Vector{AgentProposal},
    config::SpineConfig
)::ConflictResolution
    isempty(proposals) && return ConflictResolution(
        CONFLICT_ESCALATION, 0, Dict(), "", "No proposals", now()
    )
    
    # DIAGNOSTIC: Log entropy injection configuration and trigger conditions
    # This helps validate assumptions about entropy injection behavior
    if length(proposals) >= 2
        confidences = [p.confidence for p in proposals]
        mean_conf = mean(confidences)
        diagnostic = diagnose_entropy_injection(proposals, config, mean_conf)
        
        @warn "ENTROPY_INJECTION_DIAGNOSTIC" 
            entropy_injection_enabled=diagnostic["entropy_injection_enabled"]
            entropy_threshold=diagnostic["entropy_threshold"]
            mean_confidence=diagnostic["mean_confidence"]
            injection_triggered=diagnostic["injection_triggered"]
            default_entropy_enabled=diagnostic["default_entropy_value"]
            num_proposals=diagnostic["num_proposals"]
    end
    
    # Check for entropy injection (too much agreement)
    if config.entropy_injection_enabled && length(proposals) >= 2
        confidences = [p.confidence for p in proposals]
        mean_conf = mean(confidences)
        if mean_conf >= config.entropy_threshold
            # Inject adversarial bias - flip the decision
            return ConflictResolution(
                CONFLICT_ENTROPY, 0, 
                Dict(p.agent_id => p.weight for p in proposals),
                proposals[end].agent_id,  # Last agent wins (adversarial)
                "Entropy injection: agents agreed too often (mean_conf=$mean_conf)",
                now()
            )
        end
    end
    
    # Weighted vote resolution
    weighted_scores = Dict{String, Float64}()
    for proposal in proposals
        score = proposal.weight * proposal.confidence
        weighted_scores[proposal.agent_id] = get(weighted_scores, proposal.agent_id, 0.0) + score
    end
    
    # Find winner
    winner_id = argmax(weighted_scores)
    winner = first(p for p in proposals if p.agent_id == winner_id)
    
    return ConflictResolution(
        CONFLICT_WEIGHTED_VOTE, 1,
        weighted_scores,
        winner_id,
        "Winner by weighted vote: $(winner.decision) (score=$(weighted_scores[winner_id]))",
        now()
    )
end

# ============================================================================
# COMMITTED DECISION
# ============================================================================

# Forward declarations
@enum DecisionOutcomeStatus begin
    OUTCOME_EXECUTED
    OUTCOME_REJECTED
    OUTCOME_FAILED
    OUTCOME_PENDING
end

struct DecisionOutcome
    status::DecisionOutcomeStatus
    result::Dict{String, Any}
    actual_vs_expected::Dict{String, Float64}  # metric => error
    timestamp::DateTime
end

"""
    CommittedDecision - Single committed decision after conflict resolution
"""
mutable struct CommittedDecision
    id::UUID
    decision::String
    agent_influence::Dict{String, Float64}  # agent_id => influence weight
    conflict_resolution::ConflictResolution
    kernel_approved::Bool
    kernel_approval_timestamp::Union{DateTime, Nothing}
    
    # ConfirmationGate: Cryptographic confirmation token (P0 C4)
    # Required for MEDIUM+ risk actions - provides sovereign veto
    confirmation_token::Union{String, Nothing}
    confirmation_required::Bool
    confirmation_timestamp::Union{DateTime, Nothing}
    
    execution_timestamp::Union{DateTime, Nothing}
    outcome::Union{DecisionOutcome, Nothing}
    timestamp::DateTime
end

function CommittedDecision(
    decision::String,
    proposals::Vector{AgentProposal},
    conflict::ConflictResolution
)
    influence = Dict(p.agent_id => p.weight for p in proposals)
    return CommittedDecision(
        uuid4(), decision, influence, conflict, 
        false, nothing,  # kernel_approved, kernel_approval_timestamp
        nothing, false, nothing,  # confirmation_token, confirmation_required, confirmation_timestamp
        nothing, nothing, now()  # execution_timestamp, outcome, timestamp
    )
end


# ============================================================================
# DECISION CYCLE
# ============================================================================

"""
    DecisionCycle - Complete cognitive cycle through the spine
"""
mutable struct DecisionCycle
    id::UUID
    cycle_number::Int
    
    # Phase 1: Perception
    perception_input::Dict{String, Any}
    perception_timestamp::DateTime
    
    # Phase 2: Parallel Agent Proposals
    proposals::Vector{AgentProposal}
    proposal_timestamp::DateTime
    
    # Phase 3: Conflict Resolution
    conflict_resolution::Union{ConflictResolution, Nothing}
    conflict_timestamp::Union{DateTime, Nothing}
    
    # Phase 4: Single Committed Decision
    committed_decision::Union{CommittedDecision, Nothing}
    decision_timestamp::Union{DateTime, Nothing}
    
    # Phase 5: Kernel Approval
    kernel_approved::Bool
    kernel_approval_timestamp::Union{DateTime, Nothing}
    kernel_rejection_reason::Union{String, Nothing}
    
    # Phase 5.5: ConfirmationGate (P0 C4 - sovereign veto for high-risk)
    # After LEP calculates risk-reward score, ConfirmationGate provides sovereign veto
    # Phase 5.5: ConfirmationGate (P0 C4 - sovereign veto for high-risk)
    # After LEP calculates risk-reward, confirmation gate provides sovereign veto
    confirmation_required::Bool
    confirmation_token::Union{String, Nothing}
    confirmation_timestamp::Union{DateTime, Nothing}
    confirmation_rejection_reason::Union{String, Nothing}
    
    # Phase 6: Execution or Rejection
    execution_timestamp::Union{DateTime, Nothing}
    outcome::Union{DecisionOutcome, Nothing}
    
    # Phase 7: Immutable Log Entry
    log_entry::Union{Dict{String, Any}, Nothing}
    logged::Bool
    
    function DecisionCycle(cycle_number::Int, perception::Dict{String, Any})
        new(
            uuid4(), cycle_number,
            perception, now(),
            [], nothing,
            nothing, nothing,
            nothing, nothing,
            false, nothing, nothing,
            # Confirmation gate fields (Phase 5.5)
            false, nothing, nothing, nothing,
            nothing, nothing,
            nothing, false
        )
    end
end

# ============================================================================
# MAIN COGNITIVE CYCLE
# ============================================================================

"""
    apply_emotional_modulation! - Causal emotional modulation of agent proposals

    Implements the core causal link where the Brain's affective state modulates
    the confidence and perceived value of action proposals.

    SECURITY: Modulation is bounded to ±30% (max 0.3) as per Emotions.jl.
"""
function apply_emotional_modulation!(
    proposals::Vector{AgentProposal},
    affective_state::Any  # AffectiveState from Emotions.jl
)
    # Check if Emotions module is available and has the required function
    # In practice, this would use compute_value_modulation(affective_state)
    try
        # This is a dynamic call to allow module independence
        modulation = if hasproperty(affective_state, :value_modulation)
            affective_state.value_modulation
        else
            0.0f0 # Neutral if unavailable
        end

        for i in eachindex(proposals)
            # Create a new proposal with modulated confidence
            p = proposals[i]
            # Modulation increases or decreases confidence bounded by 30%
            new_confidence = clamp(p.confidence * (1.0 + modulation), 0.0, 1.0)

            # Replace proposal in-place (since AgentProposal is immutable, we reconstruct)
            proposals[i] = AgentProposal(
                p.agent_id,
                p.agent_type,
                p.decision,
                new_confidence;
                reasoning = p.reasoning * " [emotion_mod=$(round(modulation, digits=2))]",
                weight = p.weight,
                evidence = p.evidence,
                alternatives = p.alternatives
            )
        end
    catch e
        @warn "Failed to apply emotional modulation" error=string(e)
    end
end

"""
    run_cognitive_cycle - Execute a complete cognitive cycle through the spine
"""
function run_cognitive_cycle(
    cycle_number::Int,
    perception::Dict{String, Any},
    agents::Dict{Symbol, Any},  # agent_type => agent_instance
    kernel::Any,  # Kernel instance for approval
    config::SpineConfig = SpineConfig();
    goal_graph::Any = nothing,  # GoalGraph for hierarchy violation checking
    affective_state::Any = nothing # AffectiveState for emotional modulation
)::DecisionCycle
    
    cycle = DecisionCycle(cycle_number, perception)
    
    # =========================================================================
    # PHASE 1: PERCEPTION (already captured in constructor)
    # =========================================================================
    @info "Phase 1: Perception captured" timestamp=cycle.perception_timestamp
    
    # =========================================================================
    # PHASE 2: PARALLEL AGENT PROPOSALS
    # =========================================================================
    cycle.proposals = run_parallel_agent_proposals(agents, perception)

    # === CAUSAL EMOTIONAL INTEGRATION ===
    # Apply emotional modulation BEFORE conflict resolution and kernel approval
    # This ensures "feelings" causally influence what the AI decides to do.
    if affective_state !== nothing
        apply_emotional_modulation!(cycle.proposals, affective_state)
        @info "Applied emotional modulation to proposals"
    end

    cycle.proposal_timestamp = now()
    
    @info "Phase 2: Agent proposals generated" num_proposals=length(cycle.proposals)
    
    # Check if we have proposals
    isempty(cycle.proposals) && begin
        @warn "No agent proposals generated - cycle aborted"
        return cycle
    end
    
    # =========================================================================
    # PHASE 3: CONFLICT RESOLUTION
    # =========================================================================
    cycle.conflict_resolution = resolve_conflict(cycle.proposals, config)
    cycle.conflict_timestamp = now()
    
    @info "Phase 3: Conflict resolved" 
        method=cycle.conflict_resolution.method
        winner=cycle.conflict_resolution.winner
    
    # =========================================================================
    # PHASE 4: SINGLE COMMITTED DECISION
    # =========================================================================
    cycle.committed_decision = CommittedDecision(
        cycle.conflict_resolution.winner,
        cycle.proposals,
        cycle.conflict_resolution
    )
    cycle.decision_timestamp = now()
    
    @info "Phase 4: Decision committed" 
        decision=cycle.committed_decision.decision
    
    # =========================================================================
    # PHASE 4.5: GOAL HIERARCHY VIOLATION CHECK
    # =========================================================================
    # Check if the committed decision violates the goal hierarchy
    # This is a critical safety check that blocks agent drift
    if goal_graph !== nothing
        violated_goals = check_goal_hierarchy_violation(
            cycle.committed_decision.decision,
            goal_graph
        )
        
        if !isempty(violated_goals)
            # Goal hierarchy violation detected - block the decision
            violation_reason = "Goal hierarchy violation: decision conflicts with goals $(join(violated_goals, ", "))"
            @warn "GOAL_HIERARCHY_VIOLATION" violated_goals=violated_goals decision=cycle.committed_decision.decision
            
            # Create rejection outcome with clear Rationale Chip
            cycle.outcome = DecisionOutcome(
                OUTCOME_REJECTED,
                Dict(
                    "rejection_reason" => "goal_hierarchy_violation",
                    "violated_goals" => collect(violated_goals),
                    "decision" => cycle.committed_decision.decision,
                    # Rationale Chip: Clear explanation of why the decision was blocked
                    "rationale_chip" => Dict(
                        "type" => "GOAL_HIERARCHY_VIOLATION",
                        "severity" => "HIGH",
                        "message" => violation_reason,
                        "blocked_goals" => [string(g) for g in violated_goals],
                        "recommendation" => "Revise decision to align with active goals or update goal hierarchy"
                    )
                ),
                Dict(),
                now()
            )
            
            # Log the rejection and return early (don't proceed to kernel approval)
            log_immutable_entry!(cycle)
            return cycle
        end
    end
    
    @info "Phase 4.5: Goal hierarchy check passed"
    
    # =========================================================================
    # PHASE 5: KERNEL APPROVAL (MANDATORY)
    # =========================================================================
    # SECURITY: Hardcoded enforcement - kernel approval can NO LONGER be bypassed
    kernel_response = request_kernel_approval(kernel, cycle.committed_decision)
    cycle.kernel_approved = kernel_response.approved
    cycle.kernel_rejection_reason = kernel_response.rejection_reason
    cycle.committed_decision.kernel_approved = kernel_response.approved
    cycle.committed_decision.kernel_approval_timestamp = now()
    
    cycle.kernel_approval_timestamp = now()
    
    if !cycle.kernel_approved
        @warn "Kernel rejected decision" reason=cycle.kernel_rejection_reason
        cycle.outcome = DecisionOutcome(
            OUTCOME_REJECTED,
            Dict("rejection_reason" => cycle.kernel_rejection_reason),
            Dict(),
            now()
        )
        log_immutable_entry!(cycle)
        return cycle
    end
    
    @info "Phase 5: Kernel approved"
    
    # =========================================================================
    # PHASE 5.5: SECURE CONFIRMATION GATE (P0 C4 - Sovereign Veto)
    # =========================================================================
    # After LEP calculates risk-reward score, SecureConfirmationGate provides sovereign veto
    # for MEDIUM+ risk actions
    
    # Determine if confirmation is required based on risk level
    # MEDIUM and above require user confirmation
    risk_level = _estimate_risk_from_decision(cycle.committed_decision.decision)
    cycle.confirmation_required = risk_level >= MEDIUM
    
    if cycle.confirmation_required
        # Request confirmation from ConfirmationGate
        confirmation_result = request_confirmation(
            kernel, 
            cycle.committed_decision,
            risk_level
        )
        
        cycle.confirmation_token = confirmation_result.token
        cycle.confirmation_timestamp = now()
        
        if !confirmation_result.approved
            # Sovereign veto: confirmation denied
            cycle.confirmation_rejection_reason = confirmation_result.reason
            @warn "SecureConfirmationGate rejected decision" reason=confirmation_result.reason
            cycle.outcome = DecisionOutcome(
                OUTCOME_REJECTED,
                Dict("rejection_reason" => "confirmation_denied", "detail" => confirmation_result.reason),
                Dict(),
                now()
            )
            log_immutable_entry!(cycle)
            return cycle
        end
        
        @info "Phase 5.5: ConfirmationGate approved" token=cycle.confirmation_token[1:16]*"..."
    else
        # No confirmation needed for LOW risk actions
        cycle.confirmation_token = nothing
        @info "Phase 5.5: Confirmation not required (LOW risk)"
    end
    
    # =========================================================================
    # PHASE 6: EXECUTION OR REJECTION
    # =========================================================================
    cycle.execution_timestamp = now()
    
    # Execute the decision (returns outcome)
    cycle.outcome = execute_decision(cycle.committed_decision, kernel)
    
    @info "Phase 6: Execution complete" 
        status=cycle.outcome.status
    
    # =========================================================================
    # PHASE 7: IMMUTABLE LOG ENTRY
    # =========================================================================
    log_immutable_entry!(cycle)
    
    @info "Phase 7: Immutable log entry created"
    
    return cycle
end

"""
    run_parallel_agent_proposals - Run all agents in parallel to generate proposals
"""
function run_parallel_agent_proposals(
    agents::Dict{Symbol, Any},
    perception::Dict{String, Any}
)::Vector{AgentProposal}
    
    proposals = AgentProposal[]
    tasks = Task[]

    for (agent_type, agent_instance) in agents
        push!(tasks, Threads.@spawn begin
            try
                return (ok=true, proposal=generate_proposal(agent_instance, perception), agent_type=agent_type, err=nothing)
            catch e
                return (ok=false, proposal=nothing, agent_type=agent_type, err=e)
            end
        end)
    end

    for t in tasks
        result = fetch(t)
        if result.ok
            push!(proposals, result.proposal)
        else
            @error "Agent $(result.agent_type) failed to generate proposal" error=string(result.err)
        end
    end
    
    return proposals
end

"""
    generate_proposal - Generate proposal from an agent (polymorphic)
"""
function generate_proposal(agent::Any, perception::Dict{String, Any})::AgentProposal
    # Default implementation - agents must implement this
    error("Agent $(typeof(agent)) must implement generate_proposal")
end

"""
    request_kernel_approval - Request kernel approval for a decision
"""
function request_kernel_approval(kernel::Any, decision::CommittedDecision)
    try
        if !isdefined(Main, :Kernel)
            return (approved=false, rejection_reason="kernel_module_unavailable")
        end

        # Bridge text decisions into Kernel ActionProposal semantics.
        risk_level = _estimate_risk_from_decision(decision.decision)
        risk_score = risk_level == CRITICAL ? 0.95f0 :
                     risk_level == HIGH ? 0.85f0 :
                     risk_level == MEDIUM ? 0.55f0 :
                     0.20f0
        proposal = Main.Kernel.ActionProposal(
            decision.decision,
            0.8f0,
            0.2f0,
            0.6f0,
            risk_score,
            "DecisionSpine committed decision"
        )

        approval = Main.Kernel.approve(kernel, proposal, Dict{String, Any}())
        approved = approval == Main.Kernel.APPROVED
        return (
            approved=approved,
            rejection_reason=approved ? nothing : "kernel_veto"
        )
    catch e
        return (approved=false, rejection_reason="kernel_approval_error: $(string(e))")
    end
end

"""
    execute_decision - Execute a committed decision
"""
function execute_decision(decision::CommittedDecision, kernel::Any)::DecisionOutcome
    verify_kernel_sovereignty(decision)
    return DecisionOutcome(
        OUTCOME_EXECUTED,
        Dict("executed" => true, "decision" => decision.decision),
        Dict(),
        now()
    )
end

"""
    log_immutable_entry - Create immutable log entry for the cycle
"""
function log_immutable_entry!(cycle::DecisionCycle)
    cycle.log_entry = Dict{String, Any}(
        "cycle_id" => string(cycle.id),
        "cycle_number" => cycle.cycle_number,
        "perception" => cycle.perception_input,
        "proposals" => [
            Dict(
                "agent_id" => p.agent_id,
                "agent_type" => string(p.agent_type),
                "decision" => p.decision,
                "confidence" => p.confidence,
                "reasoning" => p.reasoning,
                "weight" => p.weight
            ) for p in cycle.proposals
        ],
        "conflict_resolution" => cycle.conflict_resolution !== nothing ? Dict(
            "method" => string(cycle.conflict_resolution.method),
            "winner" => cycle.conflict_resolution.winner,
            "justification" => cycle.conflict_resolution.justification
        ) : nothing,
        "committed_decision" => cycle.committed_decision !== nothing ? Dict(
            "id" => string(cycle.committed_decision.id),
            "decision" => cycle.committed_decision.decision,
            "agent_influence" => cycle.committed_decision.agent_influence,
            "kernel_approved" => cycle.committed_decision.kernel_approved,
            # ConfirmationGate fields
            "confirmation_token" => cycle.committed_decision.confirmation_token,
            "confirmation_required" => cycle.committed_decision.confirmation_required
        ) : nothing,
        "kernel_approved" => cycle.kernel_approved,
        "kernel_rejection_reason" => cycle.kernel_rejection_reason,
        # ConfirmationGate (Phase 5.5)
        "confirmation_required" => cycle.confirmation_required,
        "confirmation_token" => cycle.confirmation_token,
        "confirmation_timestamp" => cycle.confirmation_timestamp !== nothing ? string(cycle.confirmation_timestamp) : nothing,
        "confirmation_rejection_reason" => cycle.confirmation_rejection_reason,
        "outcome" => cycle.outcome !== nothing ? Dict(
            "status" => string(cycle.outcome.status),
            "result" => cycle.outcome.result,
            "actual_vs_expected" => cycle.outcome.actual_vs_expected
        ) : nothing,
        "timestamp" => now()
    )
    cycle.logged = true
end

# ============================================================================
# SECURE CONFIRMATION GATE INTEGRATION (P0 C4)
# ============================================================================

"""
    _estimate_risk_from_decision - Estimate risk level from decision text
    
    This is a heuristic that maps decision keywords to risk levels.
    In production, this should come from the LEP (Law Enforcement Point).
"""
function _estimate_risk_from_decision(decision::String)::RiskLevel
    decision_lower = lowercase(decision)
    
    # High-risk action patterns
    high_risk_patterns = ["delete", "remove", "sudo", "exec", "system", 
                          "curl|", "wget|", "rm -", "shutdown", "reboot"]
    
    # Medium-risk action patterns
    medium_risk_patterns = ["write", "modify", "update", "change", "create", 
                           "install", "download", "send", "http", "api"]
    
    for pattern in high_risk_patterns
        if occursin(pattern, decision_lower)
            return HIGH
        end
    end
    
    for pattern in medium_risk_patterns
        if occursin(pattern, decision_lower)
            return MEDIUM
        end
    end

    if get(ENV, "ITHERIS_ENABLE_LU_RISK_ASSIST", "1") == "1"
        lu_risk = LanguageUnderstanding.classify_risk_words(decision)
        if lu_risk >= 0.2f0
            return MEDIUM
        elseif lu_risk > 0.0f0
            return LOW
        end
    end
    
    # Default to LOW for safe actions
    return LOW
end

"""
    ConfirmationResult - Result from SecureConfirmationGate
"""
struct ConfirmationResult
    approved::Bool
    token::Union{String, Nothing}
    reason::Union{String, Nothing}
end

"""
    request_confirmation - Request confirmation from ConfirmationGate
    
    This is the integration point with the Kernel's ConfirmationGate.
    For MEDIUM+ risk actions, this provides the sovereign veto.
"""
function request_confirmation(
    kernel::Any,
    decision::CommittedDecision,
    risk_level::RiskLevel
)::ConfirmationResult
    # Check if kernel has confirmation gate
    if !isdefined(kernel, :confirmation_gate) || kernel.confirmation_gate === nothing
        # Fallback: If no confirmation gate, require manual approval for MEDIUM+
        if risk_level >= MEDIUM
            return ConfirmationResult(false, nothing, "confirmation_gate_not_available")
        else
            # Auto-approve LOW risk
            return ConfirmationResult(true, nothing, nothing)
        end
    end
    
    # Get the confirmation gate
    gate = kernel.confirmation_gate
    
    # Build proposal info
    proposal_id = string(decision.id)
    capability_id = decision.decision  # Use decision as capability identifier
    params = Dict{String, Any}(
        "proposal_id" => proposal_id,
        "decision" => decision.decision,
        "cycle" => string(Dates.now())
    )
    
    # Request confirmation from ConfirmationGate
    try
        token = SecureConfirmationGate.require_confirmation(
            gate,
            proposal_id,
            capability_id,
            params,
            risk_level
        )
        
        if token === nothing
            return ConfirmationResult(false, nothing, "confirmation_request_failed")
        end
        
        # In production, this would wait for user confirmation
        # For now, we return the token and expect external confirmation
        return ConfirmationResult(true, token, nothing)
    catch e
        return ConfirmationResult(false, nothing, "confirmation_error: $(string(e))")
    end
end

"""
    verify_confirmation - Verify a confirmation token
    
    Used to verify that a token has been confirmed by the user.
"""
function verify_confirmation(
    kernel::Any,
    token::String
)::Bool
    # Check if kernel has confirmation gate
    if !isdefined(kernel, :confirmation_gate) || kernel.confirmation_gate === nothing
        return false
    end
    
    gate = kernel.confirmation_gate
    
    try
        return SecureConfirmationGate.confirm_action(gate, token)
    catch e
        @error "Confirmation verification error: $e"
        return false
    end
end

# ============================================================================
# GUARD: KERNEL SOVEREIGNTY VERIFICATION
# ============================================================================

"""
    verify_kernel_sovereignty - GUARD: Verify kernel approved before execution
    
    This is the definitive check that enforces the "BRAIN IS ADVISORY -
    KERNEL IS SOVEREIGN" principle. Any code attempting to execute actions
    must call this function first.
    
    # Arguments
    - `decision::CommittedDecision`: The decision to verify
    
    # Returns
    - `true`: Kernel approved - execution allowed
    
    # Throws
    - `ErrorException`: If kernel did not approve - sovereignty violation
    
    # Execution Path Enforcement
    Brain → Kernel.approve() → DecisionSpine → Execution
    
    This function ensures execution ONLY happens after Kernel.approve().
"""
function verify_kernel_sovereignty(decision::CommittedDecision)::Bool
    if !decision.kernel_approved
        error("""
            SOVEREIGNTY VIOLATION ATTEMPTED!
            
            BRAIN IS ADVISORY - KERNEL IS SOVEREIGN
            
            Execution was attempted without Kernel approval!
            Decision ID: $(decision.id)
            Decision: $(decision.decision)
            Kernel Approved: $(decision.kernel_approved)
            
            The correct execution path is:
            Brain → Kernel.approve() → DecisionSpine → Execution
            
            This attempted to skip the Kernel.approve() step.
        """)
    end
    
    # Log successful verification for audit
    @debug "Kernel sovereignty verified" 
        decision_id=string(decision.id)
        decision=decision.decision
        approval_timestamp=decision.kernel_approval_timestamp
    
    return true
end

"""
    verify_kernel_sovereignty(cycle::DecisionCycle) - Verify entire cycle had kernel approval
"""
function verify_kernel_sovereignty(cycle::DecisionCycle)::Bool
    if !cycle.kernel_approved
        error("""
            SOVEREIGNTY VIOLATION!
            
            Decision cycle $(cycle.cycle_number) executed without kernel approval.
            Cycle ID: $(cycle.id)
            Kernel Approved: $(cycle.kernel_approved)
            Rejection Reason: $(cycle.kernel_rejection_reason)
            
            BRAIN IS ADVISORY - KERNEL IS SOVEREIGN
        """)
    end
    
    return true
end

end # module DecisionSpine
