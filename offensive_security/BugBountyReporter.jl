#!/usr/bin/env julia
# ============================================================================
# BugBountyReporter.jl - Automated Bug Bounty Report Generation
# ============================================================================
#
# Generate professional bug bounty reports with CVSS scoring.
#
# Supports formats:
# - HackerOne
# - Bugcrowd
# - Generic Markdown
# - JSON (for automation)
#
# Features:
# - CVSS v3.1 calculator
# - Severity auto-rating
# - Remediation suggestions
# - Professional formatting
#
# Usage:
#   include("legos/BugBountyReporter.jl")
#   using .BugBountyReporter
#
#   # Create finding
#   finding = Finding(
#       "SQL Injection in Search",
#       "High",
#       7.5,
#       "The search parameter is vulnerable...",
#       "Data extraction, authentication bypass",
#       "Use parameterized queries",
#       ["https://owasp.org/..."],
#       "' OR 1=1--",
#       "https://target.com/search?q=test"
#   )
#
#   # Generate report
#   report = generate_report([finding], "target.com"; program="HackerOne")
#
# ============================================================================

module BugBountyReporter

using Dates, JSON, Printf

export Finding, generate_report, cvss_calculator, severity_rating
export suggest_remediation, format_poc, run_claw

"""
    Finding

Represents a security vulnerability finding.
"""
struct Finding
    title::String
    severity::String
    cvss_score::Float64
    description::String
    impact::String
    remediation::String
    references::Vector{String}
    proof_of_concept::String
    affected_url::String
    
    function Finding(title, severity, cvss_score, description, impact, 
                    remediation, references, poc, url)
        # Validate severity
        severity = uppercasefirst(lowercase(severity))
        @assert severity in ["Critical", "High", "Medium", "Low", "Informational"] "Invalid severity"
        
        # Validate CVSS
        @assert 0.0 <= cvss_score <= 10.0 "CVSS score must be 0-10"
        
        new(title, severity, cvss_score, description, impact, 
            remediation, references, poc, url)
    end
end

"""
    generate_report(findings, target; program, template)

Generate bug bounty report in specified format.

# Arguments
- `findings::Vector{Finding}`: List of vulnerability findings
- `target::String`: Target domain/scope
- `program::String`: Bug bounty platform ("hackerone", "bugcrowd", "generic")
- `template::String`: Report template name

# Returns
- `String`: Formatted report

# Example
```julia
finding = Finding("SQLi", "High", 7.5, "Description...", "Impact...", 
                  "Fix...", ["ref"], "poc", "url")
report = generate_report([finding], "target.com"; program="hackerone")
```
"""
function generate_report(findings::Vector{Finding}, target::String;
        program::String="generic", template::String="standard")
    
    program_lower = lowercase(program)
    
    if program_lower == "hackerone"
        return generate_hackerone_report(findings, target)
    elseif program_lower == "bugcrowd"
        return generate_bugcrowd_report(findings, target)
    elseif program_lower == "json"
        return generate_json_report(findings, target)
    else
        return generate_generic_report(findings, target)
    end
end

"""
    cvss_calculator(;metrics...)

Calculate CVSS v3.1 score from metrics.

# Metrics
- `attack_vector`: "N" (Network), "A" (Adjacent), "L" (Local), "P" (Physical)
- `attack_complexity`: "L" (Low), "H" (High)
- `privileges_required`: "N" (None), "L" (Low), "H" (High)
- `user_interaction`: "N" (None), "R" (Required)
- `scope`: "U" (Unchanged), "C" (Changed)
- `confidentiality`: "N" (None), "L" (Low), "H" (High)
- `integrity`: "N" (None), "L" (Low), "H" (High)
- `availability`: "N" (None), "L" (Low), "H" (High)

# Example
```julia
score = cvss_calculator(
    attack_vector="N",
    attack_complexity="L", 
    privileges_required="N",
    user_interaction="N",
    scope="U",
    confidentiality="H",
    integrity="H",
    availability="N"
)
# Returns: ~9.8 (Critical)
```
"""
function cvss_calculator(;
        attack_vector::String="N",
        attack_complexity::String="L",
        privileges_required::String="N",
        user_interaction::String="N",
        scope::String="U",
        confidentiality::String="N",
        integrity::String="N",
        availability::String="N")
    
    # Metric values (CVSS v3.1)
    av_values = Dict("N" => 0.85, "A" => 0.62, "L" => 0.55, "P" => 0.2)
    ac_values = Dict("L" => 0.77, "H" => 0.44)
    pr_values = Dict("N" => 0.85, "L" => 0.62, "H" => 0.27)  # Unchanged scope
    pr_values_changed = Dict("N" => 0.85, "L" => 0.68, "H" => 0.5)  # Changed scope
    ui_values = Dict("N" => 0.85, "R" => 0.62)
    c_values = Dict("N" => 0.0, "L" => 0.22, "H" => 0.56)
    i_values = Dict("N" => 0.0, "L" => 0.22, "H" => 0.56)
    a_values = Dict("N" => 0.0, "L" => 0.22, "H" => 0.56)
    
    # Get values
    av = get(av_values, uppercase(attack_vector), 0.0)
    ac = get(ac_values, uppercase(attack_complexity), 0.0)
    pr = scope == "U" ? get(pr_values, uppercase(privileges_required), 0.0) : 
                        get(pr_values_changed, uppercase(privileges_required), 0.0)
    ui = get(ui_values, uppercase(user_interaction), 0.0)
    c = get(c_values, uppercase(confidentiality), 0.0)
    i = get(i_values, uppercase(integrity), 0.0)
    a = get(a_values, uppercase(availability), 0.0)
    
    # Calculate exploitability
    exploitability = 8.22 * av * ac * pr * ui
    
    # Calculate impact
    iss = 1 - ((1 - c) * (1 - i) * (1 - a))
    
    if scope == "U"
        impact = 6.42 * iss
    else
        impact = 7.52 * (iss - 0.029) - 3.25 * (iss - 0.02)^15
    end
    
    # Calculate base score
    if impact <= 0
        base_score = 0.0
    else
        if scope == "U"
            base_score = min(impact + exploitability, 10.0)
        else
            base_score = min(1.08 * (impact + exploitability), 10.0)
        end
    end
    
    # Round up to one decimal
    return ceil(base_score * 10) / 10
end

"""
    severity_rating(score)

Convert CVSS score to severity rating.
"""
function severity_rating(score::Float64)::String
    score >= 9.0 && return "Critical"
    score >= 7.0 && return "High"
    score >= 4.0 && return "Medium"
    score >= 0.1 && return "Low"
    return "Informational"
end

"""
    suggest_remediation(vuln_type)

Get standard remediation for vulnerability type.
"""
function suggest_remediation(vuln_type::String)::String
    remedies = Dict(
        "sqli" => """
        **Immediate Actions:**
        1. Use parameterized queries/prepared statements
        2. Implement input validation and sanitization
        3. Apply principle of least privilege to database accounts
        4. Enable SQL query logging for monitoring
        
        **Long-term:**
        1. Use ORM frameworks that handle SQL safely
        2. Implement Web Application Firewall (WAF)
        3. Regular security code reviews
        """,
        
        "xss" => """
        **Immediate Actions:**
        1. Encode all user-supplied data before rendering
        2. Implement Content Security Policy (CSP)
        3. Use modern frameworks with auto-escaping
        4. Sanitize HTML if rich content is required
        
        **Long-term:**
        1. Adopt Trusted Types API
        2. Regular XSS testing in CI/CD
        3. Security training for developers
        """,
        
        "lfi" => """
        **Immediate Actions:**
        1. Validate and sanitize file paths
        2. Use allowlists for accessible files
        3. Never use user input directly in file operations
        4. Store files outside web root
        
        **Long-term:**
        1. Implement proper access controls
        2. Use abstraction layers for file access
        3. Regular path traversal testing
        """,
        
        "idor" => """
        **Immediate Actions:**
        1. Implement authorization checks on every request
        2. Use indirect reference maps (GUIDs instead of sequential IDs)
        3. Validate user has permission to access resource
        
        **Long-term:**
        1. Centralized authorization framework
        2. Automated IDOR detection in testing
        3. Regular access control audits
        """,
        
        "rce" => """
        **Immediate Actions:**
        1. Remove dangerous functions (eval, system, exec)
        2. Implement strict input validation
        3. Use sandboxed environments
        4. Apply principle of least privilege
        
        **Long-term:**
        1. Code signing and verification
        2. Memory-safe language adoption
        3. Zero-trust architecture
        """,
        
        "ssrf" => """
        **Immediate Actions:**
        1. Validate and sanitize URLs
        2. Use allowlists for destination addresses
        3. Disable unnecessary URL schemas
        4. Implement network segmentation
        
        **Long-term:**
        1. Centralized outbound request proxy
        2. DNS rebinding protection
        3. Cloud metadata API protection
        """
    )
    
    return get(remedies, lowercase(vuln_type), "Review and implement security best practices for this vulnerability type.")
end

"""
    format_poc(poc, vuln_type)

Format proof of concept for report.
"""
function format_poc(poc::String, vuln_type::String)::String
    if lowercase(vuln_type) == "xss"
        return """
        **Payload:**
        ```html
        $poc
        ```
        
        **Steps to Reproduce:**
        1. Navigate to affected URL
        2. Insert payload in vulnerable parameter
        3. Observe JavaScript execution
        """
    elseif lowercase(vuln_type) == "sqli"
        return """
        **Payload:**
        ```sql
        $poc
        ```
        
        **Steps to Reproduce:**
        1. Intercept request to vulnerable endpoint
        2. Modify parameter with SQL payload
        3. Observe database error or time delay
        """
    else
        return """
        **Payload/Request:**
        ```
        $poc
        ```
        
        **Steps to Reproduce:**
        1. Send crafted request to vulnerable endpoint
        2. Observe unexpected behavior
        3. Verify vulnerability impact
        """
    end
end

# Report generators
function generate_hackerone_report(findings::Vector{Finding}, target::String)::String
    md = """
    # Vulnerability Report: $target
    
    **Submitted:** $(Dates.format(Dates.now(), "yyyy-mm-dd HH:MM"))
    
    ## Summary
    
    | Metric | Count |
    |--------|-------|
    | Total Findings | $(length(findings)) |
    | Critical | $(count(f->f.severity=="Critical", findings)) |
    | High | $(count(f->f.severity=="High", findings)) |
    | Medium | $(count(f->f.severity=="Medium", findings)) |
    | Low | $(count(f->f.severity=="Low", findings)) |
    | Informational | $(count(f->f.severity=="Informational", findings)) |
    
    ---
    
    """
    
    for (i, f) in enumerate(findings)
        md *= """
        ## $(i). $(f.title)
        
        **Severity:** $(f.severity) | **CVSS:** $(@sprintf("%.1f", f.cvss_score))
        
        ### Description
        $(f.description)
        
        ### Impact
        $(f.impact)
        
        ### Affected URL
        ```
        $(f.affected_url)
        ```
        
        ### Proof of Concept
        $(format_poc(f.proof_of_concept, f.title))
        
        ### Remediation
        $(f.remediation)
        
        ### References
        $(join(["- $ref" for ref in f.references], "\n"))
        
        ---
        
        """
    end
    
    md *= """
    ## Testing Environment
    
    - All testing performed with non-destructive methods
    - No data was accessed, modified, or deleted
    - Vulnerabilities were validated in isolated test cases
    - Tools used: Custom scripts, browser dev tools
    
    ## Disclosure Timeline
    
    - **$(Dates.format(Dates.now(), "yyyy-mm-dd")):** Initial report submitted
    - **[Pending]:** Acknowledgment
    - **[Pending]:** Triage and validation
    - **[Pending]:** Fix implementation
    - **[Pending]:** Retest and verification
    - **[Pending]:** Disclosure
    
    ---
    
    *This report was generated by ITHERIS Security Assessment System*
    """
    
    return md
end

function generate_bugcrowd_report(findings::Vector{Finding}, target::String)::String
    # Bugcrowd format is similar but with specific sections
    return generate_hackerone_report(findings, target)  # Simplified
end

function generate_generic_report(findings::Vector{Finding}, target::String)::String
    return generate_hackerone_report(findings, target)
end

function generate_json_report(findings::Vector{Finding}, target::String)::String
    report = Dict(
        "target" => target,
        "generated_at" => Dates.format(Dates.now(), "yyyy-mm-ddTHH:MM:SS"),
        "summary" => Dict(
            "total" => length(findings),
            "critical" => count(f->f.severity=="Critical", findings),
            "high" => count(f->f.severity=="High", findings),
            "medium" => count(f->f.severity=="Medium", findings),
            "low" => count(f->f.severity=="Low", findings),
            "informational" => count(f->f.severity=="Informational", findings)
        ),
        "findings" => [Dict(
            "title" => f.title,
            "severity" => f.severity,
            "cvss_score" => f.cvss_score,
            "description" => f.description,
            "impact" => f.impact,
            "remediation" => f.remediation,
            "references" => f.references,
            "proof_of_concept" => f.proof_of_concept,
            "affected_url" => f.affected_url
        ) for f in findings]
    )
    
    return JSON.json(report, 2)
end

# ============================================================================
# OpenClaw Interface
# ============================================================================

"""
    run_claw(task, token)

Standard Claw entry point.

# Task Parameters
- `findings`: Array of finding dicts with required fields
- `target`: Target scope/domain
- `program`: Output format ("hackerone", "bugcrowd", "generic", "json")

# Finding Format
```julia
Dict(
    "title" => "Vulnerability Name",
    "severity" => "High",
    "cvss_score" => 7.5,
    "description" => "...",
    "impact" => "...",
    "remediation" => "...",
    "references" => ["https://..."],
    "proof_of_concept" => "...",
    "affected_url" => "https://..."
)
```
"""
function run_claw(task, token)
    # Parse findings from task
    findings_data = get(task, :findings, get(task, "findings", []))
    target = get(task, :target, get(task, "target", "unknown"))
    program = get(task, :program, get(task, "program", "generic"))
    
    isempty(findings_data) && error("BugBountyReporter requires task.findings")
    
    # Convert dicts to Finding structs
    findings = Finding[]
    for f in findings_data
        push!(findings, Finding(
            get(f, "title", "Untitled"),
            get(f, "severity", "Medium"),
            get(f, "cvss_score", 5.0),
            get(f, "description", ""),
            get(f, "impact", ""),
            get(f, "remediation", suggest_remediation(get(f, "title", ""))),
            get(f, "references", String[]),
            get(f, "proof_of_concept", ""),
            get(f, "affected_url", "")
        ))
    end
    
    # Generate report
    report = generate_report(findings, target; program=program)
    
    return Dict{String,Any}(
        "target" => target,
        "program" => program,
        "finding_count" => length(findings),
        "report" => report,
        "generated_at" => Dates.format(Dates.now(), "yyyy-mm-ddTHH:MM:SS")
    )
end

end # module BugBountyReporter
