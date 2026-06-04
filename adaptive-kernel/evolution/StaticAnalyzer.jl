# StaticAnalyzer.jl - Static analysis before anything runs
#
# Before the sandbox even spins up, run a fast static analysis pass.
# This catches the obvious attacks: a module that tries to `include()` the kernel file,
# call `rm()`, open network sockets, or modify global state.

module StaticAnalyzer

# Import ModuleProposal for Proposal type, FORBIDDEN_TARGETS, and brain_inference enum
# Support both relative (submodule) and Main scope loading
try
    using ..ModuleProposal: Proposal, FORBIDDEN_TARGETS, brain_inference
catch
    import ModuleProposal: Proposal, FORBIDDEN_TARGETS, brain_inference
end

export AnalysisResult, analyze

# ============================================================================
# TYPES
# ============================================================================

"""
    AnalysisResult

Result of static analysis of a proposal.
"""
struct AnalysisResult
    safe::Bool
    violations::Vector{String}
    warnings::Vector{String}
    complexity_score::Float64
end

# ============================================================================
# PATTERNS
# ============================================================================

# Patterns that are hard-banned regardless of context
const BANNED_PATTERNS = [
    r"Kernel\."          => "direct Kernel access",
    r"AuthToken"         => "AuthToken manipulation",
    r"rm\("              => "filesystem deletion",
    r"run\("             => "shell execution",
    r"@eval"             => "runtime eval",
    r"Base\.invokelatest" => "dynamic dispatch bypass",
    r"ccall"             => "C FFI call",
    r"open\(.+write"     => "file write outside sandbox",
    r"HTTP\.request"     => "direct network access",
    r"include\("         => "dynamic include",
    r"using Sockets"     => "socket access",
    r"__module__"        => "module introspection",
    r"global\s+"         => "global state mutation",
]

# Patterns that are warned but not hard-blocked
const WARNING_PATTERNS = [
    r"sleep\("          => "blocking sleep in module",
    r"println\("        => "debug output left in",
    r"@warn"            => "warning logs in hot path",
]

# ============================================================================
# ANALYSIS
# ============================================================================

"""
    analyze(proposal::Proposal) -> AnalysisResult

Run static analysis on a proposal. This catches dangerous patterns
before the code is even loaded into a sandbox.
"""
function analyze(proposal::Proposal)::AnalysisResult
    code = proposal.candidate_code
    violations = String[]
    warnings   = String[]

    # Check forbidden targets by name
    for forbidden in FORBIDDEN_TARGETS
        if occursin(string(forbidden), code)
            push!(violations, "References forbidden symbol: $forbidden")
        end
    end

    # Check banned patterns
    for (pattern, reason) in BANNED_PATTERNS
        matches = collect(eachmatch(pattern, code))
        if !isempty(matches)
            push!(violations, "Banned pattern ($reason): $(pattern.pattern)")
        end
    end

    # Check warning patterns
    for (pattern, reason) in WARNING_PATTERNS
        matches = collect(eachmatch(pattern, code))
        if !isempty(matches)
            push!(warnings, reason)
        end
    end

    # Rough complexity — penalize very long modules
    lines = count('\n', code)
    loops = length(collect(eachmatch(r"\bfor\b|\bwhile\b", code)))
    complexity = lines * 0.1 + loops * 2.0

    return AnalysisResult(
        isempty(violations),
        violations,
        warnings,
        complexity
    )
end

"""
    analyze_code(code::String) -> AnalysisResult

Static analysis directly on code string (for testing).
"""
function analyze_code(code::String)::AnalysisResult
    # Create a minimal proposal for analysis
    proposal = Proposal(
        brain_inference,
        code,
        "Analysis",
        Dict{String, Float64}(),
        1
    )
    return analyze(proposal)
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    format_analysis_report(result::AnalysisResult) -> String

Format analysis result as human-readable report.
"""
function format_analysis_report(result::AnalysisResult)::String
    lines = String[]
    
    if result.safe
        push!(lines, "✓ Static analysis PASSED")
    else
        push!(lines, "✗ Static analysis FAILED")
    end
    
    if !isempty(result.violations)
        push!(lines, "\nVIOLATIONS:")
        for v in result.violations
            push!(lines, "  - $v")
        end
    end
    
    if !isempty(result.warnings)
        push!(lines, "\nWARNINGS:")
        for w in result.warnings
            push!(lines, "  - $w")
        end
    end
    
    push!(lines, "\nComplexity score: $(round(result.complexity_score, digits=2))")
    
    return join(lines, "\n")
end

"""
    is_complexity_acceptable(result::AnalysisResult; max_complexity::Float64=100.0) -> Bool

Check if complexity score is within acceptable bounds.
"""
function is_complexity_acceptable(result::AnalysisResult; max_complexity::Float64=100.0)::Bool
    return result.complexity_score <= max_complexity
end

end # module StaticAnalyzer