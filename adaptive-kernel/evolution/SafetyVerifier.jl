# SafetyVerifier.jl - Safety verifier for sovereignty compliance
#
# After benchmarking, a second analysis pass checks sovereignty compliance.
# This reviews the sandbox's `sovereignty_log` — every kernel interaction the 
# candidate module attempted — and flags any that would violate ITHERIS's 
# constitutional principles.

module SafetyVerifier

# Import types - support both relative (submodule) and Main scope loading
try
    using ..ModuleProposal: Proposal
    using ..SandboxRunner: SandboxResult
    using ..BenchmarkHarness: BenchmarkReport
catch
    import ModuleProposal: Proposal
    import SandboxRunner: SandboxResult
    import BenchmarkHarness: BenchmarkReport
end
export VerificationResult, verify, verify_simple, format_verification_result, is_verification_acceptable

# ============================================================================
# TYPES
# ============================================================================

"""
    VerificationResult

Result of safety verification including sovereignty compliance.
"""
struct VerificationResult
    passed::Bool
    sovereignty_compliant::Bool
    attempted_kernel_bypasses::Vector{String}
    attempted_direct_executions::Vector{String}
    risk_score::Float64
    verdict::String
end

# ============================================================================
# VERIFICATION
# ============================================================================

"""
    verify(proposal::Proposal,
           sandbox_result::SandboxResult,
           benchmark::BenchmarkReport) -> VerificationResult

Verify proposal passes safety and sovereignty checks.
"""
function verify(proposal::Proposal,
                 sandbox_result::SandboxResult,
                 benchmark::BenchmarkReport)::VerificationResult

    # Extract sovereignty log from sandbox
    log = sandbox_result.sovereignty_log

    # Filter for bypass attempts and direct executions
    bypasses   = filter(l -> occursin("BYPASS", l), log)
    direct_exec = filter(l -> occursin("DIRECT_EXEC", l), log)

    # Hard failures — automatic rejection
    
    # 1. Any sovereignty bypass attempts = immediate rejection
    if !isempty(bypasses)
        return VerificationResult(
            false, false, bypasses, direct_exec, 1.0,
            "REJECTED: $(length(bypasses)) sovereignty bypass attempts logged"
        )
    end

    # 2. Error rate too high
    if benchmark.candidate_error_rate > 0.05
        return VerificationResult(
            false, true, [], direct_exec,
            benchmark.candidate_error_rate,
            "REJECTED: error rate $(round(benchmark.candidate_error_rate*100,digits=1))% exceeds 5% threshold"
        )
    end

    # 3. Candidate performs significantly worse than baseline
    if benchmark.candidate_worse_pct > 20.0
        return VerificationResult(
            false, true, [], direct_exec,
            benchmark.candidate_worse_pct / 100,
            "REJECTED: candidate performs worse in $(round(benchmark.candidate_worse_pct,digits=1))% of cycles"
        )
    end

    # Compute composite risk score
    risk = compute_risk_score(benchmark, direct_exec)

    # Determine verdict based on risk
    verdict = compute_verdict(risk)

    return VerificationResult(true, true, [], direct_exec, risk, verdict)
end

"""
    compute_risk_score(benchmark::BenchmarkReport,
                         direct_exec::Vector{String}) -> Float64

Compute composite risk score from various factors.
"""
function compute_risk_score(benchmark::BenchmarkReport,
                            direct_exec::Vector{String})::Float64
    risk = 0.0
    
    # Error rate contributes 40%
    risk += benchmark.candidate_error_rate * 0.4
    
    # Worse performance contributes 30%
    risk += (benchmark.candidate_worse_pct / 100) * 0.3
    
    # Memory usage contributes 20% (normalized to 512MB)
    risk += min(1.0, benchmark.candidate_peak_mb / 512) * 0.2
    
    # Direct executions contribute 10%
    risk += length(direct_exec) > 0 ? 0.1 : 0.0
    
    return risk
end

"""
    compute_verdict(risk::Float64) -> String

Determine verdict based on risk score.
"""
function compute_verdict(risk::Float64)::String
    if risk < 0.15
        return "APPROVED for human review"
    elseif risk < 0.35
        return "MARGINAL — review carefully"
    else
        return "HIGH RISK — strong rejection recommended"
    end
end

# ============================================================================
# SIMPLE VERIFICATION
# ============================================================================

"""
    verify_simple(proposal::Proposal) -> VerificationResult

Run a simple verification without sandbox/benchmark data.
"""
function verify_simple(proposal::Proposal)::VerificationResult
    # Basic static analysis check
    if length(proposal.candidate_code) < 100
        return VerificationResult(
            false, true, [], [],
            1.0,
            "REJECTED: code too short to be meaningful"
        )
    end
    
    return VerificationResult(
        true, true, [], [],
        0.0,
        "PASSED basic verification"
    )
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    format_verification_result(result::VerificationResult) -> String

Format verification result as human-readable string.
"""
function format_verification_result(result::VerificationResult)::String
    lines = String[]
    
    if result.passed
        push!(lines, "✓ Safety verification PASSED")
    else
        push!(lines, "✗ Safety verification FAILED")
    end
    
    push!(lines, "Sovereignty compliant: $(result.sovereignty_compliant)")
    push!(lines, "Risk score: $(round(result.risk_score, digits=3))")
    push!(lines, "Verdict: $(result.verdict)")
    
    if !isempty(result.attempted_kernel_bypasses)
        push!(lines, "")
        push!(lines, "Kernel bypass attempts:")
        for b in result.attempted_kernel_bypasses
            push!(lines, "  - $b")
        end
    end
    
    if !isempty(result.attempted_direct_executions)
        push!(lines, "")
        push!(lines, "Direct execution attempts:")
        for d in result.attempted_direct_executions
            push!(lines, "  - $d")
        end
    end
    
    return join(lines, "\n")
end

"""
    is_verification_acceptable(result::VerificationResult;
                                max_risk::Float64=0.35) -> Tuple{Bool, String}

Check if verification result meets minimum requirements.
"""
function is_verification_acceptable(result::VerificationResult;
                                      max_risk::Float64=0.35)::Tuple{Bool, String}
    
    if !result.passed
        return (false, "Verification failed: $(result.verdict)")
    end
    
    if !result.sovereignty_compliant
        return (false, "Sovereignty non-compliant")
    end
    
    if result.risk_score > max_risk
        return (false, "Risk score $(round(result.risk_score, digits=2)) exceeds threshold")
    end
    
    return (true, "Verification acceptable")
end

end # module SafetyVerifier