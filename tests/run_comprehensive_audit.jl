#!/usr/bin/env julia
# run_comprehensive_audit.jl - Master Test Orchestrator
# Runs all audit tests and generates unified report with priority-ranked fixes
# Run: julia tests/run_comprehensive_audit.jl

module ComprehensiveAudit

using Dates
using UUIDs

# Simple JSON functions
function simple_json_write(d::Dict)::String
    items = String[]
    for (k, v) in d
        key = "\"$k\""
        val = if v isa Dict
            simple_json_write(v)
        elseif v isa Vector
            "[" * join([if x isa Dict simple_json_write(x) elseif x isa String "\"$x\"" else string(x) end for x in v], ",") * "]"
        elseif v isa String
            "\"$v\""
        elseif v isa Bool
            v ? "true" : "false"
        elseif v === nothing
            "null"
        else
            string(v)
        end
        push!(items, "$key:$val")
    end
    return "{" * join(items, ",") * "}"
end

function simple_json_parse(s::String)::Dict{String, Any}
    result = Dict{String, Any}()
    pattern = r"\"([^\"]+)\":\s*(true|false|null|\d+\.?\d*|\"[^\"]*\"|\{[^}]*\})"
    for m in eachmatch(pattern, s)
        key = m[1]
        val_str = m[2]
        val = if val_str == "true"
            true
        elseif val_str == "false"
            false
        elseif val_str == "null"
            nothing
        elseif val_str[1] == '"'
            val_str[2:end-1]
        elseif occursin(".", val_str)
            parse(Float64, val_str)
        else
            parse(Int, val_str)
        end
        result[key] = val
    end
    return result
end

const AUDIT_TIMESTAMP = now()
const REPORT_DIR = joinpath(@__DIR__, "test_results")
const MASTER_REPORT_FILE = joinpath(REPORT_DIR, "system_audit_report_$(Dates.format(AUDIT_TIMESTAMP, "yyyy-mm-dd")).json")
const FIXES_FILE = joinpath(@__DIR__, "..", "FIXES_REQUIRED.md")

# Test scripts to run
const TEST_SCRIPTS = [
    ("system_audit_test.jl", "Functional Capability Audit"),
    ("performance_audit_test.jl", "Performance & Stress Audit"),
    ("security_boundary_test.jl", "Security Boundary Verification"),
    ("e2e_workflow_test.jl", "End-to-End Integration Workflows")
]

# Priority levels
const PRIORITY_CRITICAL = "CRITICAL"
const PRIORITY_HIGH = "HIGH"
const PRIORITY_MEDIUM = "MEDIUM"
const PRIORITY_LOW = "LOW"

# =============================================================================
# Main Orchestrator
# =============================================================================

function run_comprehensive_audit()
    println("╔════════════════════════════════════════════════════════════════╗")
    println("║     ITHERIS COMPREHENSIVE SYSTEM AUDIT                       ║")
    println("║     $(string(AUDIT_TIMESTAMP))                    ║")
    println("╚════════════════════════════════════════════════════════════════╝")
    
    # Ensure results directory exists
    if !isdir(REPORT_DIR)
        mkdir(REPORT_DIR)
    end
    
    # Check daemon is running - use stat for Unix sockets - UPDATED: Use itheris_actions.sock
    socket_path = joinpath(homedir(), ".itheris", "run", "itheris_actions.sock")
    socket_exists = try
        s = stat(socket_path)
        ispath(s)
    catch
        false
    end
    
    if !socket_exists
        println("\n❌ ERROR: Daemon socket not found at $socket_path")
        println("   Start with: ./run_itheris.sh --no-tui")
        exit(1)
    end
    
    println("\n✅ Daemon running - starting comprehensive audit")
    println("   This will take approximately 2-3 minutes...\n")
    
    # Run all test scripts
    all_results = Dict{String, Any}[]
    
    for (script, description) in TEST_SCRIPTS
        script_path = joinpath(@__DIR__, script)
        if !isfile(script_path)
            println("⚠️  Skipping $script (not found)")
            continue
        end
        
        println("\n" * "━"^64)
        println("📋 Running: $description")
        println("   Script: $script")
        println("━"^64)
        
        result = run_test_script(script_path, description)
        push!(all_results, result)
    end
    
    # Generate unified report
    generate_master_report(all_results)
    
    # Generate fixes document
    generate_fixes_document(all_results)
    
    # Print final summary
    print_final_summary(all_results)
end

function run_test_script(script_path::String, description::String)::Dict{String, Any}
    start_time = time()
    
    result = Dict{String, Any}(
        "script" => basename(script_path),
        "description" => description,
        "start_time" => string(now()),
        "passed" => false,
        "duration_sec" => 0.0,
        "report_file" => nothing,
        "summary" => Dict{String, Any}(),
        "error" => nothing
    )
    
    try
        # Run the test script
        cmd = `julia $script_path`
        run(cmd)
        
        result["passed"] = true
        
        # Load the generated report
        report_filename = get_report_filename(basename(script_path))
        report_path = joinpath(REPORT_DIR, report_filename)
        
        if isfile(report_path)
            result["report_file"] = report_path
            result["summary"] = load_report_summary(report_path)
        end
        
    catch e
        result["passed"] = false
        result["error"] = string(e)
    end
    
    result["duration_sec"] = round(time() - start_time, digits=2)
    
    return result
end

function get_report_filename(script_name::String)::String
    mapping = Dict(
        "system_audit_test.jl" => "system_audit_report.json",
        "performance_audit_test.jl" => "performance_audit_report.json",
        "security_boundary_test.jl" => "security_boundary_report.json",
        "e2e_workflow_test.jl" => "e2e_workflow_report.json"
    )
    return get(mapping, script_name, "unknown_report.json")
end

function load_report_summary(report_path::String)::Dict{String, Any}
    try
        content = read(report_path, String)
        data = simple_json_parse(content)
        
        # Extract key metrics
        summary = Dict{String, Any}()
        
        if haskey(data, "summary")
            summary = data["summary"]
        end
        
        if haskey(data, "recommendations")
            summary["recommendations"] = data["recommendations"]
        end
        
        return summary
    catch e
        return Dict("error" => "Failed to load report: $e")
    end
end

# =============================================================================
# Master Report Generation
# =============================================================================

function generate_master_report(all_results::Vector{Dict{String, Any}})
    println("\n" * "="^64)
    println("📊 GENERATING MASTER AUDIT REPORT...")
    
    # Aggregate findings
    total_tests = 0
    total_passed = 0
    total_failed = 0
    
    for result in all_results
        if haskey(result, "summary")
            summary = result["summary"]
            if haskey(summary, "total_tests")
                total_tests += summary["total_tests"]
            elseif haskey(summary, "total_benchmarks")
                total_tests += summary["total_benchmarks"]
            elseif haskey(summary, "total_scenarios")
                total_tests += summary["total_scenarios"]
            end
            
            if haskey(summary, "passed")
                total_passed += summary["passed"]
            end
            if haskey(summary, "failed")
                total_failed += summary["failed"]
            end
        end
    end
    
    # Collect all recommendations
    all_recommendations = String[]
    for result in all_results
        if haskey(result, "summary") && haskey(result["summary"], "recommendations")
            append!(all_recommendations, result["summary"]["recommendations"])
        end
    end
    
    # Categorize recommendations by priority
    categorized_fixes = categorize_fixes(all_recommendations)
    
    # System health assessment
    health_score = calculate_health_score(total_passed, total_tests)
    
    master_report = Dict(
        "audit_metadata" => Dict(
            "timestamp" => string(AUDIT_TIMESTAMP),
            "report_file" => MASTER_REPORT_FILE,
            "fixes_file" => FIXES_FILE,
            "tests_executed" => length(all_results),
            "daemon_socket" => joinpath(homedir(), ".itheris", "run", "itheris_actions.sock")
        ),
        "executive_summary" => Dict(
            "overall_status" => health_score >= 80 ? "HEALTHY" : (health_score >= 60 ? "DEGRADED" : "CRITICAL"),
            "health_score" => health_score,
            "total_tests_executed" => total_tests,
            "tests_passed" => total_passed,
            "tests_failed" => total_failed,
            "pass_rate" => total_tests > 0 ? round(total_passed / total_tests * 100, digits=1) : 0.0
        ),
        "categorized_issues" => categorized_fixes,
        "individual_test_results" => all_results,
        "system_status_by_category" => extract_category_status(all_results),
        "next_steps" => generate_next_steps(categorized_fixes, health_score)
    )
    
    # Write master report
    open(MASTER_REPORT_FILE, "w") do f
        write(f, simple_json_write(master_report))
    end
    
    println("   ✅ Master report saved: $MASTER_REPORT_FILE")
end

function categorize_fixes(recommendations::Vector{String})::Dict{String, Vector{String}}
    categorized = Dict(
        PRIORITY_CRITICAL => String[],
        PRIORITY_HIGH => String[],
        PRIORITY_MEDIUM => String[],
        PRIORITY_LOW => String[]
    )
    
    for rec in recommendations
        upper_rec = uppercase(rec)
        
        if occursin("CRITICAL", upper_rec)
            push!(categorized[PRIORITY_CRITICAL], rec)
        elseif occursin("HIGH", upper_rec)
            push!(categorized[PRIORITY_HIGH], rec)
        elseif occursin("MEDIUM", upper_rec)
            push!(categorized[PRIORITY_MEDIUM], rec)
        else
            push!(categorized[PRIORITY_LOW], rec)
        end
    end
    
    return categorized
end

function calculate_health_score(passed::Int, total::Int)::Int
    total == 0 && return 0
    base_score = Int(round(passed / total * 100))
    return min(100, max(0, base_score))
end

function extract_category_status(all_results::Vector{Dict{String, Any}})::Dict{String, String}
    categories = Dict{String, String}()
    
    for result in all_results
        cat = result["description"]
        status = result["passed"] ? "PASSING" : "FAILING"
        categories[cat] = status
    end
    
    return categories
end

function generate_next_steps(categorized_fixes::Dict{String, Vector{String}}, health_score::Int)::Vector{String}
    steps = String[]
    
    critical_count = length(categorized_fixes[PRIORITY_CRITICAL])
    high_count = length(categorized_fixes[PRIORITY_HIGH])
    
    if critical_count > 0
        push!(steps, "URGENT: Address $critical_count CRITICAL issues immediately before production use")
    end
    
    if high_count > 0
        push!(steps, "Priority: Fix $high_count HIGH priority issues within 1 week")
    end
    
    if health_score < 60
        push!(steps, "System health is CRITICAL - do not deploy to production")
    elseif health_score < 80
        push!(steps, "System health is DEGRADED - hardening required before production")
    else
        push!(steps, "System health is GOOD - proceed with production deployment planning")
    end
    
    push!(steps, "Re-run this audit after fixes to verify resolution")
    push!(steps, "Schedule regular audits (weekly during active development)")
    
    return steps
end

# =============================================================================
# Fixes Document Generation
# =============================================================================

function generate_fixes_document(all_results::Vector{Dict{String, Any}})
    println("\n📝 GENERATING FIXES DOCUMENT...")
    
    # Collect all recommendations
    all_recs = String[]
    for result in all_results
        if haskey(result, "summary") && haskey(result["summary"], "recommendations")
            append!(all_recs, result["summary"]["recommendations"])
        end
    end
    
    # Remove duplicates while preserving order
    unique_recs = unique(all_recs)
    
    # Categorize
    categorized = categorize_fixes(unique_recs)
    
    # Generate markdown document
    content = """
# FIXES REQUIRED - ITHERIS System Audit

**Generated:** $(string(AUDIT_TIMESTAMP))  
**Audit Script:** `tests/run_comprehensive_audit.jl`

---

## Executive Summary

This document contains all issues identified during the comprehensive system audit, organized by priority.

| Priority | Count | Status |
|----------|-------|--------|
| 🔴 CRITICAL | $(length(categorized[PRIORITY_CRITICAL])) | Must fix before production |
| 🟠 HIGH | $(length(categorized[PRIORITY_HIGH])) | Fix within 1 week |
| 🟡 MEDIUM | $(length(categorized[PRIORITY_MEDIUM])) | Fix within 1 month |
| 🔵 LOW | $(length(categorized[PRIORITY_LOW])) | Nice-to-have improvements |

---

## 🔴 CRITICAL Issues (Fix Immediately)

$(format_issues(categorized[PRIORITY_CRITICAL]))

---

## 🟠 HIGH Priority Issues (Fix Within 1 Week)

$(format_issues(categorized[PRIORITY_HIGH]))

---

## 🟡 MEDIUM Priority Issues (Fix Within 1 Month)

$(format_issues(categorized[PRIORITY_MEDIUM]))

---

## 🔵 LOW Priority Improvements

$(format_issues(categorized[PRIORITY_LOW]))

---

## Quick Fix Commands

### Restart Daemon After Fixes
\`\`\`bash
# Stop existing daemon
pkill -f itheris-daemon

# Start fresh
./run_itheris.sh --no-tui

# Verify startup
./scripts/test_startup_validation.sh
\`\`\`

### Re-run Audit After Fixes
\`\`\`bash
cd joinpath(homedir(), "Documents/berth/projectx
julia tests/run_comprehensive_audit.jl
\`\`\`

---

## Related Documents

- Master Audit Report: `test_results/system_audit_report_$(Dates.format(AUDIT_TIMESTAMP, "yyyy-mm-dd")).json`
- System Status: `STATUS.md`
- Setup Guide: `SETUP_STATUS.md`
- Production Readiness: `docs/operations/PRODUCTION_READINESS_ASSESSMENT.md`

---

*This document is auto-generated. Do not edit manually - re-run the audit to update.*
"""

    open(FIXES_FILE, "w") do f
        write(f, content)
    end
    
    println("   ✅ Fixes document saved: $FIXES_FILE")
end

function format_issues(issues::Vector{String})::String
    isempty(issues) && return "*No issues in this category.*\n"
    
    lines = String[]
    for (i, issue) in enumerate(issues)
        push!(lines, "$(i). **Issue:** $issue")
        push!(lines, "")
        push!(lines, "   **Action Required:** Investigate and remediate")
        push!(lines, "")
    end
    
    return join(lines, "\n")
end

# =============================================================================
# Final Summary
# =============================================================================

function print_final_summary(all_results::Vector{Dict{String, Any}})
    println("\n" * "="^64)
    println("                    COMPREHENSIVE AUDIT COMPLETE")
    println("="^64)
    
    # Calculate totals
    total_passed = 0
    total_failed = 0
    
    for result in all_results
        if haskey(result, "summary")
            summary = result["summary"]
            passed = get(summary, "passed", 0)
            failed = get(summary, "failed", 0)
            
            # Handle different report structures
            if haskey(summary, "total_tests")
                total_passed += passed
                total_failed += failed
            elseif haskey(summary, "total_benchmarks")
                total_passed += get(summary, "passed", 0)
            elseif haskey(summary, "total_scenarios")
                total_passed += get(summary, "passed_scenarios", 0)
                total_failed += get(summary, "failed_scenarios", 0)
            end
        end
    end
    
    total_tests = total_passed + total_failed
    pass_rate = total_tests > 0 ? round(total_passed / total_tests * 100, digits=1) : 0.0
    
    println("\n📊 FINAL RESULTS")
    println("   Tests Executed: $(length(all_results)) test suites")
    println("   Total Checks: ~$total_tests individual tests")
    println("   ✅ Passed: $total_passed")
    println("   ❌ Failed: $total_failed")
    println("   Pass Rate: $pass_rate%")
    
    # Status
    if pass_rate >= 90
        println("\n   🟢 SYSTEM STATUS: HEALTHY")
        println("      Ready for production deployment consideration")
    elseif pass_rate >= 70
        println("\n   🟡 SYSTEM STATUS: DEGRADED")
        println("      Hardening required before production")
    else
        println("\n   🔴 SYSTEM STATUS: CRITICAL")
        println("      Significant issues must be addressed")
    end
    
    println("\n📁 Generated Artifacts:")
    println("   • Master Report: $MASTER_REPORT_FILE")
    println("   • Fixes Document: $FIXES_FILE")
    println("   • Individual Reports: test_results/*.json")
    
    println("\n🚀 Next Steps:")
    println("   1. Review FIXES_REQUIRED.md for priority-ranked issues")
    println("   2. Address CRITICAL and HIGH priority items")
    println("   3. Re-run audit to verify fixes: julia tests/run_comprehensive_audit.jl")
    
    println("\n" * "="^64)
end

# Run the audit
if abspath(PROGRAM_FILE) == @__FILE__
    run_comprehensive_audit()
end

end # module
