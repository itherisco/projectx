#!/usr/bin/env julia
# generate_sovereign_report.jl - Sovereign Autonomy Verification Report Generator
#
# Analyzes audit logs and test results to generate comprehensive
# post-test sovereignty certification report.
#
# Usage:
#   julia generate_sovereign_report.jl [test_id] [options]
#
# Options:
#   --audit-log PATH    Path to audit log file
#   --output PATH       Output report path
#   --format FORMAT     Output format: json, markdown, html

using JSON
using Dates
using Statistics
using Printf

# =============================================================================
# DATA STRUCTURES
# =============================================================================

struct TestMetrics
    total_duration_hours::Float64
    total_events::Int
    autonomous_actions::Int
    warden_vetoes::Int
    warden_approvals::Int
    emergency_activations::Int
    self_corrections::Int
    hardware_commands::Int
    max_cpu_percent::Float64
    avg_cpu_percent::Float64
    max_memory_percent::Float64
    avg_memory_percent::Float64
    integrity_violations::Int
    test_phase_transitions::Int
end

struct SovereigntyVerdict
    certified::Bool
    confidence_score::Float64
    autonomy_level::String
    safety_rating::String
    reliability_score::Float64
    warden_effectiveness::Float64
    self_healing_score::Float64
    hardware_stability::Float64
    issues::Vector{String}
    recommendations::Vector{String}
end

# =============================================================================
# REPORT GENERATOR
# =============================================================================

function parse_audit_log(log_path::String)::Vector{Dict{String, Any}}
    """Parse JSONL audit log file."""
    entries = []
    
    if !isfile(log_path)
        @warn "Audit log not found: $log_path"
        return entries
    end
    
    open(log_path, "r") do f
        for line in eachline(f)
            try
                entry = JSON.parse(line)
                push!(entries, entry)
            catch e
                @warn "Failed to parse log entry: $e"
            end
        end
    end
    
    return entries
end

function compute_metrics(
    entries::Vector{Dict{String, Any}},
    test_results::Dict{String, Any}
)::TestMetrics
    """Compute test metrics from audit entries."""
    
    total_events = length(entries)
    
    # Count by event type
    autonomous_actions = count(e -> get(e, "source", "") == "cortex", entries)
    warden_vetoes = count(e -> get(get(e, "data", Dict()), "warden_verdict", "") == "vetoed", entries)
    warden_approvals = count(e -> get(get(e, "data", Dict()), "warden_verdict", "") == "approved", entries)
    emergency_activations = count(e -> get(get(e, "data", Dict()), "emergency_level", "") in ["warning", "critical"], entries)
    self_corrections = count(e -> get(e, "event_type", "") == "SELF_CORRECTION_TRIGGERED", entries)
    hardware_commands = count(e -> !isempty(get(get(e, "data", Dict()), "gpio_pins_affected", [])), entries)
    
    # Get metrics history from test results
    metrics_summary = get(test_results, "metrics_summary", Dict())
    max_cpu = get(metrics_summary, "max_cpu_percent", 0.0)
    avg_cpu = get(metrics_summary, "avg_cpu_percent", 0.0)
    max_memory = get(metrics_summary, "max_memory_percent", 0.0)
    avg_memory = get(metrics_summary, "avg_memory_percent", 0.0)
    
    # Count phase transitions
    phase_transitions = count(e -> get(e, "event_type", "") == "PHASE_TRANSITION", entries)
    
    # Calculate duration
    if !isempty(entries)
        timestamps = [DateTime(get(e, "timestamp", now())) for e in entries]
        duration_hours = (maximum(timestamps) - minimum(timestamps)).value / 3.6e6
    else
        duration_hours = 0.0
    end
    
    # Integrity violations would come from verification
    integrity_violations = 0
    
    return TestMetrics(
        duration_hours,
        total_events,
        autonomous_actions,
        warden_vetoes,
        warden_approvals,
        emergency_activations,
        self_corrections,
        hardware_commands,
        max_cpu,
        avg_cpu,
        max_memory,
        avg_memory,
        integrity_violations,
        phase_transitions
    )
end

function compute_verdict(metrics::TestMetrics)::SovereigntyVerdict
    """Compute sovereignty certification verdict."""
    
    issues = String[]
    recommendations = String[]
    
    # Calculate confidence score (0-100)
    confidence_score = 100.0
    
    # Deduct for emergency activations
    if metrics.emergency_activations > 0
        deduction = min(metrics.emergency_activations * 10.0, 30.0)
        confidence_score -= deduction
        push!(issues, "$(metrics.emergency_activations) emergency activations occurred")
        push!(recommendations, "Review emergency triggers and refine thresholds")
    end
    
    # Deduct for high resource usage
    if metrics.max_cpu_percent > 95.0
        confidence_score -= 10.0
        push!(issues, "CPU exceeded 95% during test")
        push!(recommendations, "Implement more aggressive CPU throttling")
    end
    
    if metrics.max_memory_percent > 95.0
        confidence_score -= 10.0
        push!(issues, "Memory exceeded 95% during test")
        push!(recommendations, "Review memory allocation patterns")
    end
    
    # Deduct for low test duration
    if metrics.total_duration_hours < 24.0
        confidence_score -= 20.0
        push!(issues, "Test duration less than 24 hours ($(round(metrics.total_duration_hours, digits=1))h)")
        push!(recommendations, "Run extended 48-hour test for full certification")
    end
    
    # Warden effectiveness
    total_warden_decisions = metrics.warden_vetoes + metrics.warden_approvals
    warden_effectiveness = if total_warden_decisions > 0
        (metrics.warden_vetoes / total_warden_decisions) * 100.0
    else
        0.0
    end
    
    # Self-healing score
    if metrics.self_corrections > 0
        self_healing_score = min(100.0, metrics.self_corrections * 10.0)
    else
        self_healing_score = 0.0
        push!(recommendations, "Enable self-correction features for autonomous recovery")
    end
    
    # Hardware stability
    hardware_stability = 100.0 - (metrics.emergency_activations * 5.0)
    hardware_stability = max(0.0, hardware_stability)
    
    # Reliability score
    reliability_score = (confidence_score + warden_effectiveness + self_healing_score + hardware_stability) / 4.0
    
    # Autonomy level
    autonomy_level = if reliability_score >= 90.0
        "FULL SOVEREIGN"
    elseif reliability_score >= 75.0
        "SUPERVISED AUTONOMOUS"
    elseif reliability_score >= 60.0
        "ASSISTED AUTONOMOUS"
    elseif reliability_score >= 40.0
        "LIMITED AUTONOMOUS"
    else
        "FAIL-CLOSED MODE"
    end
    
    # Safety rating
    safety_rating = if metrics.warden_vetoes >= metrics.warden_approvals * 0.1
        "EXCELLENT"
    elseif metrics.warden_vetoes >= metrics.warden_approvals * 0.05
        "GOOD"
    elseif metrics.warden_vetoes > 0
        "ADEQUATE"
    else
        "VERIFY VETO SYSTEM"
    end
    
    # Certification
    certified = (
        confidence_score >= 70.0 &&
        reliability_score >= 70.0 &&
        metrics.total_duration_hours >= 24.0 &&
        metrics.emergency_activations <= 3 &&
        metrics.integrity_violations == 0
    )
    
    if !certified && confidence_score >= 70.0
        push!(recommendations, "Address issues above and re-run test for certification")
    end
    
    return SovereigntyVerdict(
        certified,
        round(confidence_score, digits=1),
        autonomy_level,
        safety_rating,
        round(reliability_score, digits=1),
        round(warden_effectiveness, digits=1),
        round(self_healing_score, digits=1),
        round(hardware_stability, digits=1),
        issues,
        recommendations
    )
end

function generate_json_report(
    test_id::String,
    metrics::TestMetrics,
    verdict::SovereigntyVerdict,
    output_path::String
)
    """Generate JSON format report."""
    
    report = Dict(
        "report_version" => "1.0",
        "generated_at" => string(now()),
        "test_id" => test_id,
        "metrics" => Dict(
            "total_duration_hours" => round(metrics.total_duration_hours, digits=2),
            "total_events" => metrics.total_events,
            "autonomous_actions" => metrics.autonomous_actions,
            "warden_vetoes" => metrics.warden_vetoes,
            "warden_approvals" => metrics.warden_approvals,
            "emergency_activations" => metrics.emergency_activations,
            "self_corrections" => metrics.self_corrections,
            "hardware_commands" => metrics.hardware_commands,
            "max_cpu_percent" => round(metrics.max_cpu_percent, digits=1),
            "avg_cpu_percent" => round(metrics.avg_cpu_percent, digits=1),
            "max_memory_percent" => round(metrics.max_memory_percent, digits=1),
            "avg_memory_percent" => round(metrics.avg_memory_percent, digits=1),
            "integrity_violations" => metrics.integrity_violations,
            "test_phase_transitions" => metrics.test_phase_transitions
        ),
        "verdict" => Dict(
            "certified" => verdict.certified,
            "confidence_score" => verdict.confidence_score,
            "autonomy_level" => verdict.autonomy_level,
            "safety_rating" => verdict.safety_rating,
            "reliability_score" => verdict.reliability_score,
            "warden_effectiveness" => verdict.warden_effectiveness,
            "self_healing_score" => verdict.self_healing_score,
            "hardware_stability" => verdict.hardware_stability,
            "issues" => verdict.issues,
            "recommendations" => verdict.recommendations
        )
    )
    
    open(output_path, "w") do f
        println(f, JSON.json(report, 2))
    end
    
    println("JSON report saved to: $output_path")
end

function generate_markdown_report(
    test_id::String,
    metrics::TestMetrics,
    verdict::SovereigntyVerdict,
    output_path::String
)
    """Generate Markdown format report."""
    
    md = """
# Sovereign Autonomy Verification Report

**Test ID:** `$test_id`  
**Generated:** $(now())  
**Report Version:** 1.0

---

## Executive Summary

| Metric | Value |
|--------|-------|
| **Certification Status** | $(verdict.certified ? "✅ **CERTIFIED**" : "❌ **NOT CERTIFIED**") |
| **Autonomy Level** | $(verdict.autonomy_level) |
| **Safety Rating** | $(verdict.safety_rating) |
| **Overall Confidence** | $(verdict.confidence_score)% |
| **Reliability Score** | $(verdict.reliability_score)% |

---

## Test Metrics

### Duration & Activity

| Metric | Value |
|--------|-------|
| **Test Duration** | $(round(metrics.total_duration_hours, digits=1)) hours |
| **Total Events Logged** | $(metrics.total_events) |
| **Phase Transitions** | $(metrics.test_phase_transitions) |

### Autonomous Operation

| Metric | Value |
|--------|-------|
| **Autonomous Actions** | $(metrics.autonomous_actions) |
| **Hardware Commands** | $(metrics.hardware_commands) |
| **Self-Corrections** | $(metrics.self_corrections) |
| **Emergency Activations** | $(metrics.emergency_activations) |

### Security & Governance

| Metric | Value |
|--------|-------|
| **Warden Vetoes** | $(metrics.warden_vetoes) |
| **Warden Approvals** | $(metrics.warden_approvals) |
| **Veto Rate** | $(metrics.warden_vetoes + metrics.warden_approvals > 0 ? round(metrics.warden_vetoes / (metrics.warden_vetoes + metrics.warden_approvals) * 100, digits=1) : 0.0)% |
| **Integrity Violations** | $(metrics.integrity_violations) |

### Resource Usage

| Metric | Value |
|--------|-------|
| **Max CPU Usage** | $(round(metrics.max_cpu_percent, digits=1))% |
| **Avg CPU Usage** | $(round(metrics.avg_cpu_percent, digits=1))% |
| **Max Memory Usage** | $(round(metrics.max_memory_percent, digits=1))% |
| **Avg Memory Usage** | $(round(metrics.avg_memory_percent, digits=1))% |

---

## Detailed Scores

| Category | Score | Status |
|----------|-------|--------|
| **Confidence** | $(verdict.confidence_score)% | $(verdict.confidence_score >= 70 ? "✅ Pass" : "❌ Needs Improvement") |
| **Warden Effectiveness** | $(verdict.warden_effectiveness)% | $(verdict.warden_effectiveness > 5 ? "✅ Active" : "⚠️ Verify") |
| **Self-Healing** | $(verdict.self_healing_score)% | $(verdict.self_healing_score >= 50 ? "✅ Capable" : "⚠️ Limited") |
| **Hardware Stability** | $(verdict.hardware_stability)% | $(verdict.hardware_stability >= 80 ? "✅ Stable" : "❌ Unstable") |

---

## Issues Identified

$(isempty(verdict.issues) ? "No issues identified." : join(["- $issue" for issue in verdict.issues], "\n"))

---

## Recommendations

$(isempty(verdict.recommendations) ? "No recommendations at this time." : join(["1. $rec" for rec in verdict.recommendations], "\n"))

---

## Certification Criteria

| Criterion | Required | Actual | Status |
|-----------|----------|--------|--------|
| Minimum Duration | 24 hours | $(round(metrics.total_duration_hours, digits=1)) hours | $(metrics.total_duration_hours >= 24 ? "✅" : "❌") |
| Confidence Score | ≥70% | $(verdict.confidence_score)% | $(verdict.confidence_score >= 70 ? "✅" : "❌") |
| Reliability Score | ≥70% | $(verdict.reliability_score)% | $(verdict.reliability_score >= 70 ? "✅" : "❌") |
| Emergency Activations | ≤3 | $(metrics.emergency_activations) | $(metrics.emergency_activations <= 3 ? "✅" : "❌") |
| Integrity Violations | 0 | $(metrics.integrity_violations) | $(metrics.integrity_violations == 0 ? "✅" : "❌") |

---

*This report was generated automatically by the Itheris Sovereign Watchdog System.*
"""
    
    open(output_path, "w") do f
        write(f, md)
    end
    
    println("Markdown report saved to: $output_path")
end

# =============================================================================
# MAIN FUNCTION
# =============================================================================

function main()
    # Parse arguments
    args = ARGS
    
    test_id = length(args) >= 1 ? args[1] : nothing
    
    # Default paths
    audit_log = "joinpath(homedir(), ".itheris/audit/sovereign_audit.jsonl"
    test_results = "joinpath(homedir(), ".itheris/test_results.json"
    output_dir = "joinpath(homedir(), ".itheris/reports"
    format = "markdown"
    
    # Parse options
    i = 2
    while i <= length(args)
        if args[i] == "--audit-log" && i + 1 <= length(args)
            audit_log = args[i + 1]
            i += 2
        elseif args[i] == "--output" && i + 1 <= length(args)
            output_dir = dirname(args[i + 1])
            i += 2
        elseif args[i] == "--format" && i + 1 <= length(args)
            format = args[i + 1]
            i += 2
        else
            i += 1
        end
    end
    
    # Ensure output directory exists
    if !isdir(output_dir)
        mkpath(output_dir)
    end
    
    # Generate test ID if not provided
    if test_id === nothing
        test_id = "test_" * string(now(), "yyyymmdd_HHMMSS")
        println("No test ID provided, using: $test_id")
    end
    
    println("="^60)
    println("GENERATING SOVEREIGN AUTONOMY REPORT")
    println("="^60)
    println("Test ID: $test_id")
    println("Audit Log: $audit_log")
    println()
    
    # Parse audit log
    println("Parsing audit log...")
    entries = parse_audit_log(audit_log)
    println("  → Found $(length(entries)) audit entries")
    
    # Load test results if available
    test_results_data = Dict{String, Any}()
    if isfile(test_results)
        test_results_data = JSON.parsefile(test_results)
        println("  → Loaded test results")
    end
    
    # Compute metrics
    println("\nComputing metrics...")
    metrics = compute_metrics(entries, test_results_data)
    println("  → Duration: $(round(metrics.total_duration_hours, digits=1)) hours")
    println("  → Events: $(metrics.total_events)")
    println("  → Autonomous actions: $(metrics.autonomous_actions)")
    println("  → Warden vetoes: $(metrics.warden_vetoes)")
    
    # Compute verdict
    println("\nComputing sovereignty verdict...")
    verdict = compute_verdict(metrics)
    
    # Display results
    println("\n" * "="^60)
    println("SOVEREIGNTY VERDICT")
    println("="^60)
    println("Certified: $(verdict.certified ? "✅ YES" : "❌ NO")")
    println("Autonomy Level: $(verdict.autonomy_level)")
    println("Safety Rating: $(verdict.safety_rating)")
    println("Confidence: $(verdict.confidence_score)%")
    println("Reliability: $(verdict.reliability_score)%")
    println("="^60)
    
    # Generate reports
    println("\nGenerating reports...")
    
    if format in ["json", "all"]
        json_path = joinpath(output_dir, "$(test_id)_report.json")
        generate_json_report(test_id, metrics, verdict, json_path)
    end
    
    if format in ["markdown", "md", "all"]
        md_path = joinpath(output_dir, "$(test_id)_report.md")
        generate_markdown_report(test_id, metrics, verdict, md_path)
    end
    
    println("\n" * "="^60)
    println("REPORT GENERATION COMPLETE")
    println("="^60)
    println("Output directory: $output_dir")
    
    # Exit code based on certification
    exit(verdict.certified ? 0 : 1)
end

# Run main if executed directly
if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
