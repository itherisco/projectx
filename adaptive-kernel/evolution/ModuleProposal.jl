# ModuleProposal.jl - Define what the Evolution agent can actually propose
#
# The first safety constraint is limiting the *scope* of what can be proposed.
# The Evolution agent cannot propose changes to the Kernel, the AuthToken system,
# or the Rust daemon. It can only propose new implementations of well-defined
# cognitive module interfaces.

module ModuleProposal

using Dates, SHA, UUIDs

export ModuleTarget, Proposal, brain_inference, world_model_updater, goal_generator,
       attention_scorer, reflection_logic, sleep_consolidation, causal_network_updater, validate_proposal,
       FORBIDDEN_TARGETS, is_target_allowed, get_module_target_name

# ============================================================================
# TYPES
# ============================================================================

@enum ModuleTarget begin
    brain_inference       # Brain.jl — action scoring logic
    world_model_updater   # how UPDATE_WORLD_MODEL() processes percepts
    goal_generator        # GENERATE_GOALS() heuristics
    attention_scorer      # SalienceScorer in perception stream
    reflection_logic      # REFLECT() analysis
    sleep_consolidation   # SLEEP_IF_NEEDED() memory logic
    causal_network_updater
end

# What the kernel CANNOT accept — hard constitutional prohibition
const FORBIDDEN_TARGETS = Set([
    :Kernel, :AuthToken, :SovereigntyViolation,
    :KernelConfig, :itheris_daemon, :SecureConfirmation
])

"""
    Proposal

A self-modification proposal from the Evolution agent.

# Fields
- `id::String`: Unique identifier for the proposal
- `target::ModuleTarget`: Which cognitive module is being replaced
- `candidate_code::String`: Julia source code as a string
- `rationale::String`: Evolution agent's explanation
- `expected_improvement::Dict{String,Float64}`: Claimed performance gains
- `generated_at::DateTime`: When the proposal was created
- `evidence_cycles::Int`: How many cognitive cycles motivated this
- `code_hash::String`: SHA256 of candidate_code for integrity verification
"""
struct Proposal
    id::String
    target::ModuleTarget
    candidate_code::String      # Julia source as a string
    rationale::String           # Evolution agent's explanation
    expected_improvement::Dict{String,Float64}  # claimed gains
    generated_at::DateTime
    evidence_cycles::Int        # how many cycles motivated this
    code_hash::String           # SHA256 of candidate_code
end

# ============================================================================
# CONSTRUCTORS
# ============================================================================

"""
    Proposal(target::ModuleTarget, code::String, rationale::String, 
             expected::Dict, n_cycles::Int) -> Proposal

Create a new module proposal with auto-generated ID and hash.
"""
function Proposal(target::ModuleTarget, code::String,
                  rationale::String, expected::Dict{String,Float64}, n_cycles::Int)
    id = bytes2hex(sha256(code * string(now()) * string(uuid4())))[1:12]
    code_hash = bytes2hex(sha256(code))
    Proposal(id, target, code, rationale, expected,
             now(), n_cycles, code_hash)
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    get_module_target_name(target::ModuleTarget) -> String

Convert ModuleTarget enum to human-readable string.
"""
function get_module_target_name(target::ModuleTarget)::String
    return string(target)
end

"""
    is_target_allowed(target::ModuleTarget) -> Bool

Check if a target is allowed (not in FORBIDDEN_TARGETS).
"""
function is_target_allowed(target::ModuleTarget)::Bool
    target_name = Symbol(target)
    return !(target_name in FORBIDDEN_TARGETS)
end

"""
    validate_proposal(proposal::Proposal) -> Tuple{Bool, String}

Validate a proposal meets basic requirements.
"""
function validate_proposal(proposal::Proposal)::Tuple{Bool, String}
    # Check code is not empty
    if isempty(proposal.candidate_code)
        return (false, "Candidate code cannot be empty")
    end
    
    # Check code is not trivially small
    if length(proposal.candidate_code) < 50
        return (false, "Candidate code is suspiciously small")
    end
    
    # Check rationale exists
    if isempty(proposal.rationale)
        return (false, "Proposal must include rationale")
    end
    
    # Check evidence cycles is positive
    if proposal.evidence_cycles <= 0
        return (false, "Must have at least one evidence cycle")
    end
    
    return (true, "Valid")
end

# ============================================================================
# SERIALIZATION
# ============================================================================

"""
    proposal_to_dict(proposal::Proposal) -> Dict

Convert proposal to dictionary for serialization.
"""
function proposal_to_dict(proposal::Proposal)::Dict{String, Any}
    return Dict(
        "id" => proposal.id,
        "target" => string(proposal.target),
        "candidate_code" => proposal.candidate_code,
        "rationale" => proposal.rationale,
        "expected_improvement" => proposal.expected_improvement,
        "generated_at" => string(proposal.generated_at),
        "evidence_cycles" => proposal.evidence_cycles,
        "code_hash" => proposal.code_hash
    )
end

"""
    dict_to_proposal(d::Dict) -> Proposal

Reconstruct proposal from dictionary.
"""
function dict_to_proposal(d::Dict)::Proposal
    target = ModuleTarget(Symbol(d["target"]))
    return Proposal(
        d["id"],
        target,
        d["candidate_code"],
        d["rationale"],
        Dict{String, Float64}(d["expected_improvement"]),
        DateTime(d["generated_at"]),
        d["evidence_cycles"],
        d["code_hash"]
    )
end

end # module ModuleProposal