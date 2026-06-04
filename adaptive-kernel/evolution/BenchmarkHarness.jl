# BenchmarkHarness.jl - The benchmark harness for A/B comparison
#
# The sandbox replays real historical cognitive cycles against both the 
# existing module and the candidate. This gives you an honest A/B comparison
# — not a toy benchmark, but actual performance on your actual data.

module BenchmarkHarness

using Statistics
# Import types - support both relative (submodule) and Main scope loading
try
    using ..ModuleProposal: Proposal
    using ..SandboxRunner: SandboxResult, CognitiveCycleSnapshot
catch
    import ModuleProposal: Proposal
    import SandboxRunner: SandboxResult, CognitiveCycleSnapshot
end

export BenchmarkReport, run_benchmark, run_benchmark_simple, format_benchmark_report, is_benchmark_acceptable

# ============================================================================
# TYPES
# ============================================================================

"""
    BenchmarkReport

Comprehensive A/B comparison report between baseline and candidate.
"""
struct BenchmarkReport
    proposal_id::String
    n_cycles_tested::Int

    # Performance comparison
    baseline_avg_ms::Float64
    candidate_avg_ms::Float64
    latency_delta_pct::Float64      # negative = candidate is faster

    # Quality comparison
    output_agreement_pct::Float64   # how often they agree
    candidate_better_pct::Float64   # when they disagree, candidate wins
    candidate_worse_pct::Float64

    # Failure modes
    candidate_error_rate::Float64
    novel_failure_modes::Vector{String}

    # Memory
    candidate_peak_mb::Float64
    baseline_peak_mb::Float64
end

# ============================================================================
# BENCHMARK EXECUTION
# ============================================================================

"""
    run_benchmark(proposal::Proposal,
                  sandbox_result::SandboxResult,
                  historical_cycles::Vector{CognitiveCycleSnapshot}) -> BenchmarkReport

Run benchmark comparing candidate against baseline using historical data.
"""
function run_benchmark(proposal::Proposal,
                     sandbox_result::SandboxResult,
                     historical_cycles::Vector{CognitiveCycleSnapshot})::BenchmarkReport

    # Extract results from sandbox
    if !sandbox_result.succeeded
        error("Cannot benchmark failed sandbox run: $(sandbox_result.error)")
    end

    results = sandbox_result.outputs["results"]
    n = length(results)
    n == 0 && error("No results from sandbox")

    # Separate errors from successes
    errors     = filter(r -> haskey(r, :error), results)
    successes  = filter(r -> !haskey(r, :error), results)

    # Calculate baseline statistics from historical data
    base_ms = isempty(historical_cycles) ? 0.0 : mean(c.baseline_elapsed_ms for c in historical_cycles)
    
    # Calculate candidate latency
    cand_ms = isempty(successes) ? Inf64 : mean(r.elapsed_ms for r in successes)
    
    # Calculate latency delta
    latency_δ = base_ms > 0 ? (cand_ms - base_ms) / base_ms * 100 : 0.0

    # Quality: compare outputs to baseline
    agreements = 0
    cand_better = 0
    cand_worse  = 0

    for (r, c) in zip(successes, historical_cycles)
        if haskey(r, :matched_expected) && r[:matched_expected]
            agreements += 1
        elseif haskey(r, :output_score)
            baseline_score = get(c.baseline_output, "score", 0.0)
            if r[:output_score] > baseline_score
                cand_better += 1
            else
                cand_worse  += 1
            end
        end
    end

    # Extract novel failure modes
    novel_failures = extract_novel_failures(errors)

    # Calculate baseline peak memory
    base_peak = isempty(historical_cycles) ? 0.0 : mean(c.baseline_memory_mb for c in historical_cycles)

    return BenchmarkReport(
        proposal_id           = proposal.id,
        n_cycles_tested       = n,
        baseline_avg_ms       = base_ms,
        candidate_avg_ms      = cand_ms,
        latency_delta_pct     = latency_δ,
        output_agreement_pct  = n > 0 ? agreements / n * 100 : 0.0,
        candidate_better_pct  = n > 0 ? cand_better / n * 100 : 0.0,
        candidate_worse_pct   = n > 0 ? cand_worse / n * 100 : 0.0,
        candidate_error_rate  = n > 0 ? length(errors) / n : 1.0,
        novel_failure_modes   = novel_failures,
        candidate_peak_mb     = sandbox_result.memory_peak_mb,
        baseline_peak_mb      = base_peak,
    )
end

"""
    run_benchmark_simple(proposal::Proposal) -> BenchmarkReport

Run a simplified benchmark without historical data.
"""
function run_benchmark_simple(proposal::Proposal)::BenchmarkReport
    return BenchmarkReport(
        proposal_id           = proposal.id,
        n_cycles_tested       = 0,
        baseline_avg_ms       = 0.0,
        candidate_avg_ms      = 0.0,
        latency_delta_pct     = 0.0,
        output_agreement_pct  = 0.0,
        candidate_better_pct  = 0.0,
        candidate_worse_pct   = 100.0,
        candidate_error_rate  = 1.0,
        novel_failure_modes   = ["No benchmark data available"],
        candidate_peak_mb     = 0.0,
        baseline_peak_mb      = 0.0,
    )
end

# ============================================================================
# FAILURE ANALYSIS
# ============================================================================

"""
    extract_novel_failures(errors::Vector) -> Vector{String}

Extract novel failure modes from errors.
"""
function extract_novel_failures(errors::Vector)::Vector{String}
    failure_messages = String[]
    
    for err in errors
        if haskey(err, :error)
            msg = string(err[:error])
            # Deduplicate similar messages
            if !(msg in failure_messages)
                push!(failure_messages, msg)
            end
        end
    end
    
    return failure_messages
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    format_benchmark_report(report::BenchmarkReport) -> String

Format benchmark report as human-readable string.
"""
function format_benchmark_report(report::BenchmarkReport)::String
    lines = String[]
    
    push!(lines, "═══════════════════════════════════════════════════════")
    push!(lines, "           BENCHMARK REPORT")
    push!(lines, "═══════════════════════════════════════════════════════")
    push!(lines, "Proposal ID: $(report.proposal_id)")
    push!(lines, "Cycles tested: $(report.n_cycles_tested)")
    push!(lines, "")
    push!(lines, "PERFORMANCE")
    push!(lines, "─────────────────────────────────────────────────────────")
    push!(lines, "Baseline avg:     $(round(report.baseline_avg_ms, digits=2))ms")
    push!(lines, "Candidate avg:    $(round(report.candidate_avg_ms, digits=2))ms")
    push!(lines, "Latency delta:    $(round(report.latency_delta_pct, digits=2))%")
    push!(lines, "")
    push!(lines, "QUALITY")
    push!(lines, "─────────────────────────────────────────────────────────")
    push!(lines, "Agreement:        $(round(report.output_agreement_pct, digits=2))%")
    push!(lines, "Candidate better: $(round(report.candidate_better_pct, digits=2))%")
    push!(lines, "Candidate worse:   $(round(report.candidate_worse_pct, digits=2))%")
    push!(lines, "")
    push!(lines, "ERRORS")
    push!(lines, "─────────────────────────────────────────────────────────")
    push!(lines, "Error rate:       $(round(report.candidate_error_rate * 100, digits=2))%")
    if !isempty(report.novel_failure_modes)
        push!(lines, "Novel failures:")
        for f in report.novel_failure_modes
            push!(lines, "  - $(f)")
        end
    end
    push!(lines, "")
    push!(lines, "MEMORY")
    push!(lines, "─────────────────────────────────────────────────────────")
    push!(lines, "Baseline peak:    $(round(report.baseline_peak_mb, digits=2))MB")
    push!(lines, "Candidate peak:   $(round(report.candidate_peak_mb, digits=2))MB")
    push!(lines, "═══════════════════════════════════════════════════════")
    
    return join(lines, "\n")
end

"""
    is_benchmark_acceptable(report::BenchmarkReport;
                             max_error_rate::Float64=0.05,
                             max_worse_pct::Float64=20.0) -> Tuple{Bool, String}

Check if benchmark meets minimum quality thresholds.
"""
function is_benchmark_acceptable(report::BenchmarkReport;
                                  max_error_rate::Float64=0.05,
                                  max_worse_pct::Float64=20.0)::Tuple{Bool, String}
    
    if report.candidate_error_rate > max_error_rate
        return (false, "Error rate $(round(report.candidate_error_rate*100,digits=1))% exceeds $(max_error_rate*100)% threshold")
    end
    
    if report.candidate_worse_pct > max_worse_pct
        return (false, "Candidate performs worse in $(round(report.candidate_worse_pct,digits=1))% of cycles")
    end
    
    return (true, "Benchmark acceptable")
end

end # module BenchmarkHarness