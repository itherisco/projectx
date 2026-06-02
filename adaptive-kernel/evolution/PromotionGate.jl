# PromotionGate.jl - The promotion scorecard and human gate
#
# ITHERIS never promotes a module automatically. It always presents you with
# a clear diff and scorecard. You type `approve` or `reject`.

module PromotionGate

using Dates

# ============================================================================
# TYPES
# ============================================================================

"""
    ApprovalRequest

Complete request for human approval.
"""
struct ApprovalRequest
    proposal::Any  # Main.ModuleProposal.Proposal - duck typed for flexibility
    benchmark::Any  # Main.BenchmarkHarness.BenchmarkReport
    verification::Any  # Main.SafetyVerifier.VerificationResult
    current_module_source::String
end

"""
    ApprovalDecision

Result of human approval process.
"""
@enum ApprovalDecision begin
    APPROVED
    REJECTED
    DEFERRED
end

# ============================================================================
# HUMAN APPROVAL
# ============================================================================

"""
    request_human_approval(proposal::Any, benchmark::Any, verification::Any, current_module_source::String;
                         use_tts::Bool=false, speak_fn::Union{Function, Nothing}=nothing) -> ApprovalDecision

Request human approval for a module promotion.
"""
function request_human_approval(proposal::Any, benchmark::Any, verification::Any,
                                current_module_source::String;
                                use_tts::Bool=false,
                                speak_fn::Union{Function, Nothing}=nothing)::ApprovalDecision

    # Format scorecard
    target_val = string(getfield(proposal, :target))
    risk_val = getfield(verification, :risk_score)
    verdict_val = getfield(verification, :verdict)
    
    scorecard = format_scorecard(proposal, benchmark, verification)

    # Optionally speak to user
    if use_tts && speak_fn !== nothing
        speak_fn("""
        Evolution agent has a module proposal.
        Risk score: $(round(risk_val, digits=2)).
        $(verdict_val).
        Full scorecard on your terminal. Awaiting your decision.
        """)
    elseif use_tts
        @warn "TTS requested but no speak function provided"
    end

    # Print scorecard to terminal
    println(scorecard)

    # Show the diff
    println("\n─── Code diff ───────────────────────────────────────")
    show_diff(current_module_source, getfield(proposal, :candidate_code))
    println("─────────────────────────────────────────────────────")

    # Prompt for decision
    println("\nApprove? [yes/no/defer]: ")

    response = lowercase(strip(readline()))
    
    if response in ["yes", "y", "approve"]
        return APPROVED
    elseif response in ["defer", "d"]
        return DEFERRED
    else
        return REJECTED
    end
end

"""
    request_approval_noninteractive(proposal::Any, benchmark::Any, verification::Any,
                                     current_module_source::String;
                                     auto_approve::Bool=false) -> ApprovalDecision

Non-interactive approval for testing/automated scenarios.
"""
function request_approval_noninteractive(proposal::Any, benchmark::Any, verification::Any,
                                         current_module_source::String;
                                         auto_approve::Bool=false)::ApprovalDecision
    if auto_approve
        @info "Auto-approving proposal (auto_approve=true)"
        return APPROVED
    end
    
    # In non-interactive mode, default to reject for safety
    @warn "Non-interactive mode: defaulting to REJECTED for safety"
    return REJECTED
end

# ============================================================================
# SCORECARD FORMAT
# ============================================================================

"""
    format_scorecard(proposal::Any, benchmark::Any, verification::Any) -> String

Format complete scorecard for human review.
"""
function format_scorecard(proposal::Any, benchmark::Any, verification::Any)::String
    target_val = string(getfield(proposal, :target))
    id_val = getfield(proposal, :id)
    risk_val = getfield(verification, :risk_score)
    verdict_val = getfield(verification, :verdict)
    lat_val = getfield(benchmark, :latency_delta_pct)
    agree_val = getfield(benchmark, :output_agreement_pct)
    better_val = getfield(benchmark, :candidate_better_pct)
    worse_val = getfield(benchmark, :candidate_worse_pct)
    error_val = getfield(benchmark, :candidate_error_rate)
    rationale_val = getfield(proposal, :rationale)
    exp_imp = getfield(proposal, :expected_improvement)
    
    target_str = rpad(target_val, 44)
    id_str = rpad(id_val, 44)
    risk_str = rpad(string(round(risk_val, digits=3)), 44)
    verdict_str = rpad(verdict_val, 44)
    
    lat_str = rpad(string(round(lat_val, digits=1)) * "%", 42)
    agree_str = rpad(string(round(agree_val, digits=1)) * "%", 42)
    better_str = rpad(string(round(better_val, digits=1)) * "%", 42)
    worse_str = rpad(string(round(worse_val, digits=1)) * "%", 42)
    error_str = rpad(string(round(error_val * 100, digits=1)) * "%", 42)

    return """
    ╔══════════════════════════════════════════════════════╗
    ║        ITHERIS SELF-MODIFICATION PROPOSAL            ║
    ╠══════════════════════════════════════════════════════╣
    ║  Target:    $target_str║
    ║  Proposal:  $id_str║
    ║  Risk:      $risk_str║
    ║  Verdict:   $verdict_str║
    ╠══════════════════════════════════════════════════════╣
    ║  PERFORMANCE                                         ║
    ║  Latency delta:   $lat_str║
    ║  Agreement:       $agree_str║
    ║  Candidate better:$better_str║
    ║  Candidate worse: $worse_str║
    ║  Error rate:      $error_str║
    ╠══════════════════════════════════════════════════════╣
    ║  RATIONALE FROM EVOLUTION AGENT:                     ║
    ║  $(rationale_val)
    ╚══════════════════════════════════════════════════════╝
    """
end

"""
    show_diff(old_code::String, new_code::String)

Show a simple diff between old and new code.
"""
function show_diff(old_code::String, new_code::String)
    old_lines = split(old_code, '\n')
    new_lines = split(new_code, '\n')
    
    max_lines = max(length(old_lines), length(new_lines))
    
    for i in 1:max_lines
        old_line = i <= length(old_lines) ? old_lines[i] : ""
        new_line = i <= length(new_lines) ? new_lines[i] : ""
        
        if old_line == new_line
            println("  $i: $old_line")
        else
            println("-$i: $old_line")
            println("+$i: $new_line")
        end
    end
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    create_approval_request(proposal::Any, benchmark::Any, verification::Any,
                            current_module_source::String) -> ApprovalRequest

Create an approval request from components.
"""
function create_approval_request(proposal::Any, benchmark::Any,
                                 verification::Any,
                                 current_module_source::String)::ApprovalRequest
    return ApprovalRequest(proposal, benchmark, verification, current_module_source)
end

"""
    format_decision(decision::ApprovalDecision) -> String

Format approval decision as string.
"""
function format_decision(decision::ApprovalDecision)::String
    return string(decision)
end

end # module PromotionGate