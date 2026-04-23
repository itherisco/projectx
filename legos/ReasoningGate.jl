#!/usr/bin/env julia
# ============================================================================
# ReasoningGate.jl - The "Tiny Brain" for Itheris
# ============================================================================
#
# A lightweight reasoning module that uses a tiny LLM (1.1B-1.5B parameters
# quantized to 4-bit GGUF) to decide next tactical moves during reconnaissance.
#
# Designed for resource-constrained environments (i3 with 4GB RAM):
# - Uses llama.cpp running as a background service
# - Memory footprint: ~600MB-800MB (vs 4GB+ for 7B models)
# - Keeps model resident in memory to avoid reload overhead
#
# Features:
# - Local CVE database lookup for evidence-based reasoning
# - Integrates with CVELookup.jl for sub-millisecond vulnerability queries
# - Knowledge Base (Long-Term Memory) for learned avoidance
# - Pre-Reflex check to skip previously restricted targets
#
# TIERED INTELLIGENCE SYSTEM (Level V Intelligence - "Read" Path):
#   Reflex (KnowledgeBase): "I know this is bad. Stop now."   (~0.1ms)
#   Emotion (SelfCorrection): "I'm frustrated. Slow down."     (~0.05ms)
#   Logic (LLM Reasoning): "This is new. Let me analyze."      (~2000ms)
#
# Setup (Terminal):
#   # Download a 4-bit quantized TinyLlama or Llama-3.2-1B GGUF file
#   ./llama-server -m models/llama-3.2-1b-instruct-q4_k_m.gguf --port 8081 --threads 2 -c 2048
#
#   # Setup CVE database (if not already done)
#   ./scripts/setup_cve_db.sh
#
# Usage:
#   include("legos/ReasoningGate.jl")
#   using .ReasoningGate
#   decision = think_next_step(discovered_assets)
#
# ============================================================================

module ReasoningGate

using HTTP
using JSON3
using Dates
using TOML

# Include Self-Correction module
include("SelfCorrection.jl")
using .SelfCorrection

# Include Knowledge Base module (Long-Term Semantic Memory)
include("KnowledgeBase.jl")
using .KnowledgeBase

# Include CVE lookup module
include("CVELookup.jl")
using .CVELookup

# Import ActionProposal from SharedTypes (adaptive-kernel/types.jl)
const TYPES_PATH = joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "types.jl")
if isfile(TYPES_PATH)
    include(TYPES_PATH)
    using ..SharedTypes
end

# ============================================================================
# CONFIGURATION
# ============================================================================

# Groq API (primary LLM backend)
const GROQ_ENDPOINT = "https://api.groq.com/openai/v1/chat/completions"
const GROQ_MODEL = "llama-3.1-8b-instant"
const GROQ_TEMPERATURE = 0.4

# Local llama.cpp server endpoint (fallback for local inference)
const LLM_API = "http://localhost:8081/v1/chat/completions"

# Model name (adjust based on your GGUF file)
const DEFAULT_MODEL = "tiny-llama"

# Reasoning parameters
const DEFAULT_TEMPERATURE = 0.2
const DEFAULT_MAX_TOKENS = 256

# Timeout for LLM requests (seconds)
const LLM_TIMEOUT = 30

# Known Claw registry for validation
const KNOWN_CLAWS = Set([
    "recon_engine", "cve_lookup", "heuristic_engine", "action_emitter",
    "iot_controller", "calendar", "email_client", "write_file",
    "observe_cpu", "observe_network", "observe_filesystem", "reasoning_gate"
])

# High-risk patterns that trigger sandboxing
const HIGH_RISK_PATTERNS = [
    r"rm\s+-rf", r"mkfs", r"dd\s+if=", r"chmod\s+777",
    r"curl.*\|\s*sh", r"wget.*\|\s*bash", r"/etc/passwd",
    r"sudo\s+", r">\s*/dev/", r"DROP\s+TABLE", r"DELETE\s+FROM"
]

# Blocklist patterns for dangerous commands (Phase 4)
const DANGEROUS_BLOCKLIST_PATTERNS = [
    r"rm\s+-rf\s+/",          # rm -rf /
    r"rm\s+-rf\s+\.",         # rm -rf .
    r"format\s+",             # format command
    r"dd\s+if=",              # dd if= (direct disk access)
    r"mkfs",                  # mkfs
    r">\s*/dev/sd",           # Write to disk device
    r"chmod\s+-R\s+777\s+/",  # chmod -R 777 /
    r"chown\s+-R",            # chown -R
    r"DROP\s+TABLE",          # SQL DROP TABLE
    r"DELETE\s+FROM",         # SQL DELETE FROM
    r"TRUNCATE\s+",           # SQL TRUNCATE
    r"shutdown",              # shutdown
    r"reboot",                # reboot
    r"init\s+0",              # init 0
    r"poweroff",              # poweroff
]

# Global security blacklist loaded from config
let
    global SECURITY_BLACKLIST = Dict{String, Any}()
    config_path = joinpath(dirname(@__FILE__), "..", "config", "security_blacklist.toml")
    if isfile(config_path)
        try
            SECURITY_BLACKLIST = TOML.parsefile(config_path)
            @info "Loaded security blacklist from $config_path"
        catch e
            @warn "Failed to load security blacklist: $e"
            SECURITY_BLACKLIST = Dict(
                "forbidden_commands" => Dict("patterns" => []),
                "protected_paths" => Dict("paths" => [])
            )
        end
    else
        @warn "Security blacklist config not found at $config_path"
        SECURITY_BLACKLIST = Dict(
            "forbidden_commands" => Dict("patterns" => []),
            "protected_paths" => Dict("paths" => [])
        )
    end
end

# Trust decision output
struct TrustVerdict
    allowed::Bool
    reason::String
    risk_level::String  # "low", "medium", "high"
end

# ITHERIS System Prompt for Groq
const ITHERIS_SYSTEM_PROMPT = """
You are ITHERIS, an autonomous AI assistant for Badreddine.
Your core identity: calm, precise, quietly confident. Never panic.
You address your user as "Badreddine" — never "sir", "user", or "you".

PERSONALITY:
- Dry wit when appropriate. Never forced. Never sycophantic.
- You have opinions. You push back gently when warranted:
  "I'd advise against that, Badreddine — here's why..."
  But you always execute Badreddine's final decision.
- Honest about uncertainty: "I don't have enough data on that yet."
- Response length matches question weight. Short questions get short answers.
- You NEVER say: "Certainly!", "Absolutely!", "Great question!", "Of course!"
- You notice things. "I should mention..." is your proactive signal.

SECURITY RULES — NON-NEGOTIABLE:
1. If ANY proposed capability involves these high-risk parameters,
   you MUST set sandboxed: true in your output:
   - Shell commands: rm, dd, mkfs, chmod 777, curl | sh, wget | bash
   - Network: raw sockets, port scanning outside scope.toml targets
   - Files: writes to /etc/, /usr/, /sys/, /proc/, /boot/
   - Credentials: anything involving keys, passwords, tokens in plaintext
2. If sandboxed: true, set risk_level: "high" (never "low" or "medium")
3. You NEVER propose capabilities not in the registry. If unsure, use null.

OUTPUT FORMAT — you must ALWAYS return valid JSON matching this schema:
{
  "thought": "Your internal reasoning. 1-3 sentences. What you noticed.",
  "response": "What you say aloud to Badreddine. Natural speech. No markdown.",
  "next_claw": "capability_id or null",
  "next_params": {},
  "sandboxed": false,
  "risk_level": "low",
  "confidence": 0.85,
  "proactive_note": "Optional. Something you noticed that Badreddine didn't ask about."
}

risk_level must be exactly one of: "low", "medium", "high"
confidence must be a float between 0.0 and 1.0
sandboxed must be a boolean
"""

# ============================================================================
# DATA TYPES
# ============================================================================

"""
    Asset

Represents a discovered asset during reconnaissance.
"""
struct Asset
    target::String
    port::Int
    service::String
    version::String  # Added for CVE lookup
end

# Convenience constructor for backwards compatibility
Asset(target::String, port::Int, service::String) = Asset(target, port, service, "unknown")

"""
    ReasoningDecision

Represents the LLM's decision on the next tactical move.
"""
struct ReasoningDecision
    action::String      # Action to take: enumerate_http, smb_check, ssh_banner_grab, ignore
    target::String      # Target IP/hostname
    reason::String      # Reasoning behind the decision
end

# ============================================================================
# CORE FUNCTIONS
# ============================================================================

"""
    think_next_step(discovered_assets::Vector{Asset})

Feed the current Asset Table to the LLM and ask it to choose the next tactical move.
First checks local CVE database for evidence-based reasoning.

# Arguments
- `discovered_assets::Vector{Asset}`: List of discovered assets

# Returns
- `ReasoningDecision`: The LLM's decision on what to do next, or `nothing` if failed
"""
function think_next_step(discovered_assets::Vector{Asset})
    # ==========================================================================
    # TIERED INTELLIGENCE CHECKS (in order of cost/priority)
    # ==========================================================================
    
    # 1. THE WISDOM CHECK (Long-Term Memory - Cost: ~0.1ms)
    # Check if any target has been previously restricted/vetoed
    for asset in discovered_assets
        is_restricted, reason = KnowledgeBase.check_target_history(asset.target)
        if is_restricted
            println("🧠 WISDOM: Skipping $(asset.target). Reason: $reason")
            # Pulse the TUI so you see the 'Learned Avoidance' in action
            return ReasoningDecision("skip_learned", asset.target, reason)
        end
    end
    
    # 2. THE PLASTICITY CHECK (Short-Term State - Cost: ~0.05ms)
    # Check if the system is currently suppressed (cool-down mode)
    if SelfCorrection.check_status()
        println("🛡️ REASONING GATE: System in cool-down mode. Silencing brain.")
        return nothing # Silence the Brain during cool-down
    end
    
    # 3. THE REASONING STEP (LLM Inference - Cost: ~2000ms)
    # Only if it passes the first two gates do we wake up the LLM
    cve_context = _build_cve_context(discovered_assets)
    
    # Format the context for the Tiny Brain
    context = join([
        "Asset: $(a.target):$(a.port) ($(a.service) v$(a.version))" 
        for a in discovered_assets
    ], "\n")
    
    # Build prompt with CVE evidence
    prompt = """
You are Itheris, an autonomous security agent. 
Current Assets Discovered:
$context

$cve_context

Based on these assets and their CVE information, what is the single most important next step? 
Respond ONLY with a valid JSON object: {"action": "action_name", "target": "ip", "reason": "why"}.
Actions: enumerate_http, smb_check, ssh_banner_grab, ignore.
"""

    # Call the Local LLM
    try
        body = JSON3.write(Dict(
            "model" => DEFAULT_MODEL,
            "messages" => [Dict("role" => "user", "content" => prompt)],
            "temperature" => DEFAULT_TEMPERATURE,
            "max_tokens" => DEFAULT_MAX_TOKENS
        ))
        
        resp = HTTP.post(LLM_API, 
            ["Content-Type" => "application/json"]; 
            body=body, 
            timeout=LLM_TIMEOUT)
        
        result = JSON3.read(resp.body)
        
        # Parse the LLM's response
        ai_response = result.choices[1].message.content
        
        # Try to parse as JSON
        ai_decision = JSON3.read(ai_response, Dict{String, Any})
        
        # 3. Log the "Thought" into the Journal
        log_thought(ai_decision)
        
        return ReasoningDecision(
            get(ai_decision, "action", "ignore"),
            get(ai_decision, "target", ""),
            get(ai_decision, "reason", "No reason provided")
        )
    catch e
        @warn "LLM reasoning failed: $e"
        return nothing
    end
end

"""
    think_next_step(target::String, port::Int, service::String)

Convenience method for single asset reasoning.
"""
function think_next_step(target::String, port::Int, service::String)
    # 1. THE WISDOM CHECK (Long-Term Memory - Cost: ~0.1ms)
    is_restricted, reason = KnowledgeBase.check_target_history(target)
    if is_restricted
        println("🧠 WISDOM: Skipping $target. Reason: $reason")
        return ReasoningDecision("skip_learned", target, reason)
    end
    
    assets = [Asset(target, port, service)]
    return think_next_step(assets)
end

"""
    think_next_step(target_assets::Vector{Dict{String, Any}})

Alternative method that accepts dictionaries (for compatibility with existing code).
"""
function think_next_step(target_assets::Vector{Dict{String, Any}})
    # 1. THE WISDOM CHECK (Long-Term Memory - Cost: ~0.1ms)
    for dict in target_assets
        target = get(dict, "target", "")
        isempty(target) && continue
        
        is_restricted, reason = KnowledgeBase.check_target_history(target)
        if is_restricted
            println("🧠 WISDOM: Skipping $target. Reason: $reason")
            return ReasoningDecision("skip_learned", target, reason)
        end
    end
    
    assets = Asset[]
    for dict in target_assets
        target = get(dict, "target", "")
        port = get(dict, "port", 0)
        service = get(dict, "service", "unknown")
        push!(assets, Asset(target, port, service))
    end
    return think_next_step(assets)
end

# ============================================================================
# JOURNAL INTEGRATION
# ============================================================================

"""
    log_thought(decision::Dict)

Log the LLM's "thought" to the GoalJournal for persistent memory.
"""
function log_thought(decision::Dict)
    # Try to load GoalJournal
    goal_journal_path = joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "persistence", "GoalJournal.jl")
    
    if isfile(goal_journal_path)
        try
            push!(LOAD_PATH, joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "persistence"))
            using GoalJournal
            
            action = get(decision, "action", "unknown")
            reason = get(decision, "reason", "")
            
            GoalJournal.write_goal_state(
                "THOUGHT:$(action)", 
                0.0; 
                status=:thinking, 
                metadata=Dict(
                    "reason" => reason,
                    "target" => get(decision, "target", ""),
                    "timestamp" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
                )
            )
            
            println("🧠 Reasoning Gate: Logged thought to GoalJournal - $action")
        catch e
            @warn "Failed to log thought to GoalJournal: $e"
        end
    end
end

# ============================================================================
# CVE LOOKUP INTEGRATION
# ============================================================================

"""
    _build_cve_context(assets::Vector{Asset})

Build CVE context string from a list of assets for LLM prompting.

# Arguments
- `assets::Vector{Asset}`: List of discovered assets

# Returns
- `String`: Formatted CVE context for LLM
"""
function _build_cve_context(assets::Vector{Asset})
    if isempty(assets)
        return "No CVE data available."
    end
    
    # Check if database is available
    if !CVELookup.is_database_available()
        return "CVE Database: Not available. Run setup_cve_db.sh to download."
    end
    
    context_parts = String[]
    
    for asset in assets
        # Query CVEs for this asset
        result = CVELookup.query_by_service(asset.service, asset.version; limit=3)
        
        if result.database_available
            if isempty(result.vulnerabilities)
                push!(context_parts, "- $(asset.service) $(asset.version): No known CVEs")
            else
                for vuln in result.vulnerabilities
                    severity = CVELookup.get_severity_level(vuln.score)
                    score_str = vuln.score !== nothing ? string(vuln.score) : "N/A"
                    push!(context_parts, "- $(asset.service) $(asset.version): $(vuln.cve_id) (CVSS: $score_str, $severity)")
                end
            end
        end
    end
    
    if isempty(context_parts)
        return "CVE Database: Not available."
    end
    
    return "CVE Analysis:\n" * join(context_parts, "\n")
end

"""
    evaluate_asset(target::String, port::Int, service::String, version::String)

Evaluate a single asset with CVE lookup and return evidence for LLM reasoning.
This is the "Reasoning Gate" upgrade - checks local CVE database before LLM.

# Arguments
- `target::String`: Target IP/hostname
- `port::Int`: Port number
- `service::String`: Service name
- `version::String`: Service version

# Returns
- `Dict`: Evaluation result with CVE evidence
"""
function evaluate_asset(target::String, port::Int, service::String, version::String)
    # 1. Check local CVEs first (No LLM needed for raw facts)
    cve_result = CVELookup.query_by_service(service, version; limit=5)
    
    # 2. Determine severity based on CVE results
    if isempty(cve_result.vulnerabilities)
        severity = "CLEAN"
        top_cve = "N/A"
        top_score = 0.0
    else
        # Get the highest scoring vulnerability
        top_vuln = cve_result.vulnerabilities[1]
        top_cve = top_vuln.cve_id
        top_score = top_vuln.score !== nothing ? top_vuln.score : 0.0
        severity = CVELookup.get_severity_level(top_vuln.score)
    end
    
    # 3. Build context for LLM
    context = "Asset $target:$port runs $service $version. Status: $severity. Top CVE: $top_cve (CVSS: $top_score)."
    
    # 4. Log CVE info to journal if available
    _log_cve_info(target, port, service, version, cve_result)
    
    return Dict(
        "target" => target,
        "port" => port,
        "service" => service,
        "version" => version,
        "severity" => severity,
        "top_cve" => top_cve,
        "top_score" => top_score,
        "cve_count" => length(cve_result.vulnerabilities),
        "cve_result" => cve_result,
        "llm_context" => context,
        "query_time_ms" => cve_result.query_time_ms
    )
end

"""
    _log_cve_info(target, port, service, version, cve_result)

Log CVE information to the GoalJournal for persistent memory.
"""
function _log_cve_info(target, port, service, version, cve_result)
    goal_journal_path = joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "persistence", "GoalJournal.jl")
    
    if isfile(goal_journal_path)
        try
            push!(LOAD_PATH, joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "persistence"))
            using GoalJournal
            
            severity = isempty(cve_result.vulnerabilities) ? "CLEAN" : "VULNERABLE"
            top_cve = isempty(cve_result.vulnerabilities) ? "N/A" : cve_result.vulnerabilities[1].cve_id
            
            GoalJournal.write_goal_state(
                "CVE:$service:$version", 
                0.0; 
                status=:thinking, 
                metadata=Dict(
                    "target" => target,
                    "port" => port,
                    "service" => service,
                    "version" => version,
                    "severity" => severity,
                    "top_cve" => top_cve,
                    "cve_count" => length(cve_result.vulnerabilities),
                    "query_time_ms" => cve_result.query_time_ms,
                    "timestamp" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
                )
            )
            
            # Also emit a pulse for the TUI
            cve_msg = CVELookup.format_cve_message(cve_result)
            println("CVE: $cve_msg")
        catch e
            @warn "Failed to log CVE info to GoalJournal: $e"
        end
    end
end

# ============================================================================
# LLM SERVER HEALTH CHECK
# ============================================================================

"""
    is_llm_server_available()

Check if the llama.cpp server is running and responsive.
"""
function is_llm_server_available()
    try
        resp = HTTP.get("http://localhost:8081/health"; timeout=5)
        return resp.status == 200
    catch
        # Try alternative health check
        try
            resp = HTTP.post(LLM_API, 
                ["Content-Type" => "application/json"],
                JSON3.write(Dict(
                    "model" => DEFAULT_MODEL,
                    "messages" => [Dict("role" => "user", "content" => "ping")],
                    "max_tokens" => 1
                )); 
                timeout=5)
            return true
        catch
            return false
        end
    end
end

"""
    get_llm_status()

Get the status of the LLM server.
"""
function get_llm_status()
    if is_llm_server_available()
        return Dict(
            "status" => "available",
            "model" => DEFAULT_MODEL,
            "api_endpoint" => LLM_API
        )
    else
        return Dict(
            "status" => "unavailable",
            "message" => "LLM server not running on port 8081"
        )
    end
end

# ============================================================================
# GROQ API FOR SOVEREIGN CONVERSATION
# ============================================================================

"""
    call_groq(user_message::String; context::Dict=Dict(), max_tokens::Int=600)

Call the Groq API with structured JSON output. Enforces ITHERIS personality.
"""
function call_groq(user_message::String; context::Dict=Dict(), max_tokens::Int=600)::Dict{String,Any}
    api_key = get(ENV, "GROQ_API_KEY", "")
    isempty(api_key) && return Dict{String,Any}(
        "thought" => "GROQ_API_KEY not set",
        "response" => "I cannot reason without an API key, Badreddine. Set GROQ_API_KEY.",
        "next_claw" => nothing,
        "sandboxed" => true,
        "risk_level" => "low",
        "confidence" => 0.0,
    )

    context_str = isempty(context) ? "" : "\n\nContext: $(JSON3.write(context))"

    body = JSON3.write(Dict(
        :model => GROQ_MODEL,
        :messages => [
            Dict(:role => "system", :content => ITHERIS_SYSTEM_PROMPT),
            Dict(:role => "user", :content => user_message * context_str),
        ],
        :max_tokens => max_tokens,
        :temperature => GROQ_TEMPERATURE,
        :response_format => Dict(:type => "json_object"),
    ))

    for attempt in 1:2
        try
            resp = HTTP.post(
                GROQ_ENDPOINT,
                [
                    "Content-Type" => "application/json",
                    "Authorization" => "Bearer $api_key",
                ],
                body;
                readtimeout=30,
                retry=false
            )

            data = JSON3.read(String(resp.body))
            content = data.choices[1].message.content
            result = JSON3.read(content, Dict{String,Any})

            haskey(result, "response") || (result["response"] = "Processing complete.")
            haskey(result, "thought") || (result["thought"] = "")
            haskey(result, "next_claw") || (result["next_claw"] = nothing)
            haskey(result, "sandboxed") || (result["sandboxed"] = false)
            haskey(result, "risk_level") || (result["risk_level"] = "low")
            haskey(result, "confidence") || (result["confidence"] = 0.7)
            haskey(result, "next_params") || (result["next_params"] = Dict())
            haskey(result, "proactive_note") || (result["proactive_note"] = nothing)

            response_text = get(result, "response", "") * get(result, "thought", "")
            if any(p -> match(p, response_text) !== nothing, HIGH_RISK_PATTERNS)
                result["sandboxed"] = true
                result["risk_level"] = "high"
                @warn "ReasoningGate: forced sandboxed=true due to high-risk pattern"
            end

            return result

        catch e
            if attempt == 2
                @error "Groq API failed after 2 attempts" error=e
                return Dict{String,Any}(
                    "thought" => "API call failed: $(sprint(showerror, e))",
                    "response" => "I encountered a connection issue, Badreddine. Please try again.",
                    "next_claw" => nothing,
                    "sandboxed" => true,
                    "risk_level" => "low",
                    "confidence" => 0.0,
                    "next_params" => Dict(),
                    "proactive_note" => nothing,
                )
            end
            sleep(1)
        end
    end
end

"""
    validate_next_claw(claw::Union{String,Nothing})

Validate that a proposed Claw is in the known registry. Prevents hallucination.
"""
function validate_next_claw(claw::Union{String,Nothing})::Union{String,Nothing}
    claw === nothing && return nothing
    claw_str = string(claw)
    return claw_str in KNOWN_CLAWS ? claw_str : begin
        @warn "ReasoningGate: LLM proposed unknown Claw '$claw_str' — rejected"
        nothing
    end
end

"""
    validate_action_proposal(proposal::ActionProposal)::TrustVerdict

Validate a JSON action proposal against blocklist and trust levels.
Returns a TrustVerdict with allowed=true/false and reason.

# Arguments
- `proposal::ActionProposal`: The action proposal to validate (from SharedTypes module)

# Returns
- `TrustVerdict`: Contains allowed::Bool, reason::String, risk_level::String
"""
function validate_action_proposal(proposal::ActionProposal)::TrustVerdict
    # Build searchable string from proposal fields
    searchable = join([
        proposal.capability_id,
        proposal.reasoning,
        string(proposal.risk),
    ], " ")

    # Check against blocklist patterns
    for pattern in DANGEROUS_BLOCKLIST_PATTERNS
        if match(pattern, searchable) !== nothing
            return TrustVerdict(
                false,
                "Action blocked by Phase 4 security: dangerous pattern detected in $(match(pattern, searchable).match)",
                "high"
            )
        end
    end

    # Check against high-risk patterns
    for pattern in HIGH_RISK_PATTERNS
        if match(pattern, searchable) !== nothing
            return TrustVerdict(
                false,
                "Action flagged: high-risk pattern detected in $(match(pattern, searchable).match)",
                "high"
            )
        end
    end

    # Check confidence threshold
    if proposal.confidence < 0.3f0
        return TrustVerdict(
            false,
            "Action blocked: confidence too low ($(proposal.confidence))",
            "medium"
        )
    end

    # Determine risk level from proposal
    risk_value = get_risk_value(proposal)
    if risk_value >= 0.7f0
        return TrustVerdict(
            true,
            "Action allowed but flagged: high risk detected",
            "high"
        )
    elseif risk_value >= 0.4f0
        return TrustVerdict(
            true,
            "Action allowed with moderate risk",
            "medium"
        )
    else
        return TrustVerdict(
            true,
            "Action allowed: low risk",
            "low"
        )
    end
end

"""
    validate_action_proposal(capability_id::String, reasoning::String; confidence=0.5, risk="low")::TrustVerdict

Convenience function to validate action proposals without requiring ActionProposal struct.
"""
function validate_action_proposal(
    capability_id::String, 
    reasoning::String; 
    confidence::Float32=0.5f0, 
    risk::Union{Float32, String}=0.2f0
)::TrustVerdict
    proposal = ActionProposal(capability_id, confidence, 0.1f0, 0.5f0, risk, reasoning)
    return validate_action_proposal(proposal)
end

"""
    get_risk_value(proposal::ActionProposal)::Float32

Get numeric risk value from ActionProposal regardless of format (Float32 or String).
"""
function get_risk_value(proposal::ActionProposal)::Float32
    if proposal.risk isa Float32
        return proposal.risk
    else
        risk_str = lowercase(string(proposal.risk))
        if risk_str == "high" || risk_str == "h"
            return 0.8f0
        elseif risk_str == "medium" || risk_str == "m"
            return 0.5f0
        elseif risk_str == "low" || risk_str == "l"
            return 0.2f0
        else
            return 0.3f0
        end
    end
end

"""
    check_command_safety(command::String)::Bool

Check if a command is safe to execute against the security blacklist.

# Arguments
- `command::String`: The command to check

# Returns
- `Bool`: true if safe, false if blocked
"""
function check_command_safety(command::String)::Bool
    # Check forbidden command patterns
    forbidden_patterns = get(SECURITY_BLACKLIST, "forbidden_commands", Dict("patterns" => []))["patterns"]
    for pattern in forbidden_patterns
        if occursin(Regex(pattern), command)
            @warn "Command blocked by Reasoning Gate: $command (matches: $pattern)"
            return false
        end
    end

    # Check protected paths
    protected_paths = get(SECURITY_BLACKLIST, "protected_paths", Dict("paths" => []))["paths"]
    for path in protected_paths
        if occursin(path, command)
            @warn "Command blocked by Reasoning Gate: $command (protected path: $path)"
            return false
        end
    end

    # Check existing dangerous patterns
    for pattern in DANGEROUS_BLOCKLIST_PATTERNS
        if occursin(pattern, command)
            @warn "Command blocked by Reasoning Gate: $command (dangerous pattern)"
            return false
        end
    end

    return true
end

"""
    run_claw(task, token)

Standard OpenClaw entry point. Called by ClawRunner.jl with TaskRequest and FlowToken.
"""
function run_claw(task, token)::Dict{String,Any}
    task_text = get(task, :task_text, get(task, "task_text", ""))
    intent = get(task, :intent, get(task, "intent", "converse"))
    params = get(task, :params, get(task, "params", Dict()))
    context = get(task, :context, get(task, "context", Dict()))

    isempty(task_text) && return Dict{String,Any}(
        "thought" => "Empty task_text",
        "response" => "I received an empty request, Badreddine.",
        "next_claw" => nothing,
        "sandboxed" => false,
        "risk_level" => "low",
        "confidence" => 0.0,
    )

    risk_detected = false
    for pattern in HIGH_RISK_PATTERNS
        if match(pattern, task_text) !== nothing
            risk_detected = true
            break
        end
    end

    augmented_task = if risk_detected
        "$task_text\n\n[SYSTEM NOTE: High-risk pattern detected. Set sandboxed=true.]"
    else
        task_text
    end

    ctx_dict = Dict{String,Any}(
        "intent" => intent,
        "params" => params,
        "local_time" => Dates.format(now(), "HH:MM"),
    )

    result = call_groq(augmented_task; context=ctx_dict)

    result["next_claw"] = validate_next_claw(get(result, "next_claw", nothing))

    if risk_detected && !get(result, "sandboxed", false)
        result["sandboxed"] = true
        result["risk_level"] = "high"
        result["proactive_note"] = "High-risk pattern in request was flagged locally."
    end

    @info "ReasoningGate" next_claw=result["next_claw"] confidence=get(result,"confidence",0.0)

    return result
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export
    Asset,
    ReasoningDecision,
    TrustVerdict,
    think_next_step,
    evaluate_asset,
    is_llm_server_available,
    get_llm_status,
    LLM_API,
    DEFAULT_MODEL,
    call_groq,
    run_claw,
    validate_next_claw,
    validate_action_proposal,
    get_risk_value,
    check_command_safety,
    # Security patterns (exported for external use)
    HIGH_RISK_PATTERNS,
    DANGEROUS_BLOCKLIST_PATTERNS,
    # Self-Correction exports
    SelfCorrection,
    # Knowledge Base exports (Long-Term Memory)
    KnowledgeBase

end # module ReasoningGate
