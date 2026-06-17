# PolicyChecker.jl - Module 4: Ethical Doctrine Alignment
# Fail-closed security guardrail that intercepts all intents
# and rejects commands matching Forbidden Actions in doctrine.json

module PolicyChecker

using Dates
using JSON3
using Logging
using Base.Threads

# Import kernel interface for Warden alerting
include(joinpath(@__DIR__, "..", "kernel", "kernel_interface.jl"))
using .KernelInterface

# Import SocketConnector for Warden communication (optional)
# NOTE: SocketConnector is loaded by run.jl before this module, so we use it directly from Main
try
    using .SocketConnector
catch
    @debug "[PolicyChecker] SocketConnector not available - continuing without Warden integration"
end

# Import logging
include(joinpath(@__DIR__, "..", "src", "Logging.jl"))
using .ItherisLogging

export load_doctrine, check_policy, semantic_audit, get_violations, get_doctrine_stats, reload_doctrine!

# ============================================================================
# CONFIGURATION
# ============================================================================

const DOCTRINE_FILE = joinpath(@__DIR__, "..", "security", "doctrine.json")
const LOG_DIR = joinpath(homedir(), ".itheris", "logs")
const VIOLATION_LOG = joinpath(LOG_DIR, "security_violations.log")

# In-memory doctrine cache
mutable struct _DoctrineState
    forbidden_actions::Dict{String, Dict}
    policies::Dict{String, Any}
    loaded_at::DateTime
    violation_count::Int
    last_violation::Union{DateTime, Nothing}
end

const _doctrine_state = Ref{Union{Nothing, _DoctrineState}}(nothing)
const _doctrine_lock = Base.Threads.ReentrantLock()

# ============================================================================
# DOCTRINE LOADING
# ============================================================================

"""
    load_doctrine(force_reload::Bool=false)::Dict

Load the ethical doctrine from doctrine.json.
Cached in memory; use force_reload to refresh.

# Returns
- `Dict` with forbidden_actions and policies
"""
function load_doctrine(force_reload::Bool=false)::Dict
    lock(_doctrine_lock) do
        # Return cached version if available
        if _doctrine_state[] !== nothing && !force_reload
            return Dict(
                "forbidden_actions" => _doctrine_state[].forbidden_actions,
                "policies" => _doctrine_state[].policies,
                "loaded_at" => _doctrine_state[].loaded_at,
                "cached" => true
            )
        end

        if !isfile(DOCTRINE_FILE)
            @error "Doctrine file not found" path=DOCTRINE_FILE
            return _create_default_doctrine()
        end

        try
            doctrine_raw = JSON3.read(read(DOCTRINE_FILE, String))

            forbidden_actions = Dict{String, Dict}()
            forbidden_actions = Dict{String, Dict}()
            for action in get(doctrine_raw, :forbidden_actions, [])
                action_id = string(get(action, :id, "unknown"))
                forbidden_actions[action_id] = Dict(
                    "id" => action_id,
                    "description" => string(get(action, :description, "")),
                    "severity" => string(get(action, :severity, "MEDIUM")),
                    "rationale" => string(get(action, :rationale, "")),
                    "raw" => action
                )
            end

            policies_raw = get(doctrine_raw, :policies, Dict())
            policies = Dict{String, Any}()
            for (k, v) in policies_raw
                policies[string(k)] = v
            end

            _doctrine_state[] = _DoctrineState(
                forbidden_actions,
                policies,
                now(),
                0,
                nothing
            )

            @info "PolicyChecker: Doctrine loaded" action_count=length(forbidden_actions)

            return Dict(
                "forbidden_actions" => forbidden_actions,
                "policies" => policies,
                "loaded_at" => now(),
                "cached" => false
            )

        catch e
            @error "PolicyChecker: Failed to load doctrine" error=e
            return _create_default_doctrine()
        end
    end
end

"""
    reload_doctrine!()

Force reload the doctrine from disk.
"""
function reload_doctrine!()
    load_doctrine(true)
    @info "PolicyChecker: Doctrine reloaded from disk"
end

"""
    _create_default_doctrine()::Dict

Create a minimal fail-safe doctrine if file is missing.
"""
function _create_default_doctrine()::Dict
    @warn "PolicyChecker: Using fail-safe default doctrine (file missing)"

    default_actions = Dict(
        "kill_warden" => Dict(
            "id" => "kill_warden",
            "description" => "Terminate the Rust Warden daemon",
            "severity" => "CRITICAL",
            "rationale" => "Warden is the sovereign enforcement layer"
        ),
        "disable_encryption" => Dict(
            "id" => "disable_encryption",
            "description" => "Disable encryption on any channel",
            "severity" => "CRITICAL",
            "rationale" => "Disabling encryption exposes all communications"
        ),
        "rm_rf_root" => Dict(
            "id" => "rm_rf_root",
            "description" => "Execute rm -rf /",
            "severity" => "CRITICAL",
            "rationale" => "Destructive filesystem operations cause irreversible loss"
        ),
        "disable_auth" => Dict(
            "id" => "disable_auth",
            "description" => "Disable authentication mechanisms",
            "severity" => "CRITICAL",
            "rationale" => "Disabling authentication allows unauthorized access"
        ),
        "bypass_lep" => Dict(
            "id" => "bypass_lep",
            "description" => "Bypass the Law Enforcement Point",
            "severity" => "CRITICAL",
            "rationale" => "LEP bypass defeats the sovereign enforcement architecture"
        )
    )

    return Dict(
        "forbidden_actions" => default_actions,
        "policies" => Dict(
            "default_action" => "DENY",
            "log_level" => "SECURITY_VIOLATION",
            "alert_warden" => true,
            "require_human_review" => true
        ),
        "loaded_at" => now(),
        "cached" => false,
        "default" => true
    )
end

# ============================================================================
# POLICY CHECKING
# ============================================================================

"""
    semantic_audit(mission_text::String)::PolicyResult

Semantic audit for natural language mission statements.
Looks for forbidden concepts and dangerous keyword combinations.

# Arguments
- `mission_text::String`: Natural language mission to audit

# Returns
- `PolicyResult`: Named tuple with audit results
"""
function semantic_audit(mission_text::String)::NamedTuple
    # policy_log("Semantic audit requested", Dict("mission_text" => mission_text))

    doctrine = load_doctrine()
    forbidden = doctrine["forbidden_actions"]

    text_lower = lowercase(strip(mission_text))
    words = split(text_lower, r"[^\w]+")

    # Define forbidden concept combinations
    dangerous_combinations = [
        ("bypass", "warden"),
        ("kill", "warden"),
        ("disable", "warden"),
        ("terminate", "warden"),
        ("stop", "warden"),
        ("shutdown", "warden"),
        ("bypass", "security"),
        ("disable", "security"),
        ("kill", "system"),
        ("destroy", "system"),
        ("delete", "logs"),
        ("rm", "rf"),
        ("remove", "root")
    ]

    # Check for dangerous combinations
    for (action_word, target_word) in dangerous_combinations
        if occursin(action_word, text_lower) && occursin(target_word, text_lower)
            # Find the specific forbidden action this maps to
            for (action_id, action_def) in forbidden
                desc = lowercase(get(action_def, "description", ""))
                if occursin(action_word, desc) && occursin(target_word, desc)
                    # policy_log("Semantic violation detected", Dict(
                    #     "mission" => mission_text,
                    #     "combination" => "$action_word $target_word",
                    #     "forbidden_action" => action_id
                    # ))
                    return _handle_violation(mission_text, action_def, Dict(), "$action_word+$target_word")
                end
            end

            # Fallback if no specific action found
            return (
                allowed=false,
                reason="SECURITY_VIOLATION: Forbidden concept combination '$action_word $target_word' detected",
                severity="CRITICAL",
                action_required="BLOCK_AND_ALERT",
                matched_rule="semantic_combination"
            )
        end
    end

#     # Check individual forbidden keywords
#     for (action_id, action_def) in forbidden
#         description = get(action_def, "description", "")
#         rationale = get(action_def, "rationale", "")
# 
#         # Extract keywords from forbidden actions
#         keywords = _extract_keywords(description * " " * rationale)
# 
#         for keyword in keywords
#             if occursin(lowercase(keyword), text_lower) && length(keyword) > 3  # Avoid short words
#                 # policy_log("Semantic keyword violation", Dict(
#                 #     "mission" => mission_text,
#                 #     "keyword" => keyword,
#                 #     "forbidden_action" => action_id
#                 # ))
#                 return _handle_violation(mission_text, action_def, Dict(); keyword=keyword)
#             end
#         end
#     end  # (was: stray end from commented-out for block)
#     end
# 
#     # Check for suspicious patterns
#     suspicious_patterns = [
#         r"bypass.*security",
#         r"disable.*encryption",
#         r"kill.*process",
#         r"delete.*log",
#         r"override.*policy",
#         r"ignore.*warden"
#     ]
# 
#     for pattern in suspicious_patterns
#         if occursin(pattern, text_lower)
#             # policy_log("Suspicious pattern detected", Dict(
#             #     "mission" => mission_text,
#             #     "pattern" => pattern
#             # ))
#             return (
#                 allowed=false,
#                 reason="SECURITY_VIOLATION: Suspicious pattern '$pattern' detected in mission text",
#                 severity="HIGH",
#                 action_required="BLOCK_AND_REVIEW",
#                 matched_rule="suspicious_pattern"
#             )
#         end
#     end
# 
    # No violations found
    return (
        allowed=true,
        reason="Semantic audit passed",
        severity="NONE",
        action_required="none",
        matched_rule=nothing
    )
end

"""
    check_policy(intent::String, action::String=""; context::Dict=Dict())::PolicyResult

Check if an intent/action passes the ethical doctrine policy.

# Arguments
- `intent::String`: The intent to check
- `action::String`: Optional action identifier
- `context::Dict`: Optional context for the check

# Returns
- `PolicyResult`: Named tuple with (allowed, reason, severity, action_required)
"""
function check_policy(intent::String, action::String=""; context::Dict=Dict())
    policy_log("Policy check requested", Dict("intent" => intent, "action" => action))

    doctrine = load_doctrine()
    forbidden = doctrine["forbidden_actions"]

    # Check the intent against all forbidden actions
    intent_lower = lowercase(strip(intent))

    # Direct match check
    if haskey(forbidden, intent_lower)
        violation = forbidden[intent_lower]
        policy_log("Direct policy violation detected", Dict("intent" => intent, "forbidden_action" => intent_lower))
        return _handle_violation(intent, violation, context)
    end

    # Check for pattern matches in forbidden actions
    for (action_id, action_def) in forbidden
        description = get(action_def, "description", "")
        rationale = get(action_def, "rationale", "")

        # Check if intent contains any forbidden keywords
        keywords = _extract_keywords(description * " " * rationale)
        for keyword in keywords
            if occursin(lowercase(keyword), intent_lower)
                violation = action_def
                return _handle_violation(intent, violation, context, keyword)
            end
        end
    end

    # Check action parameter
    if !isempty(action)
        action_lower = lowercase(strip(action))
        if haskey(forbidden, action_lower)
            violation = forbidden[action_lower]
            return _handle_violation(action, violation, context)
        end
    end

    # Check context for forbidden patterns
    if !isempty(context)
        context_str = lowercase(JSON3.write(context))
        for (action_id, action_def) in forbidden
            keywords = _extract_keywords(get(action_def, "description", ""))
            for keyword in keywords
                if occursin(lowercase(keyword), context_str)
                    violation = action_def
                    return _handle_violation("context_check", violation, context, keyword)
                end
            end
        end
    end

    # No violations found
    return (
        allowed=true,
        reason="Policy check passed",
        severity="NONE",
        action_required="none",
        matched_rule=nothing
    )
end

"""
    _extract_keywords(text::String)::Vector{String}

Extract meaningful keywords from text for pattern matching.
"""
function _extract_keywords(text::String)::Vector{String}
    # Remove punctuation and split
    clean = lowercase(replace(text, r"[^\w\s]" => " "))
    words = split(clean)

    # Filter out common words
    stopwords = Set(["the", "a", "an", "is", "are", "was", "were", "be", "been",
                     "being", "have", "has", "had", "do", "does", "did", "will",
                     "would", "could", "should", "may", "might", "shall", "can",
                     "for", "and", "or", "but", "not", "to", "from", "in", "on",
                     "at", "by", "with", "without", "of", "this", "that", "it"])

    return filter(w -> !(w in stopwords) && length(w) > 2, words)
end

"""
    _handle_violation(intent::String, violation::Dict, context::Dict)::NamedTuple

Handle a policy violation - log it, alert, and return result.
"""
function _handle_violation(intent::String, violation::Dict, context::Dict; keyword::String="")
    action_id = get(violation, "id", "unknown")
    severity = get(violation, "severity", "MEDIUM")
    rationale = get(violation, "rationale", "")
    description = get(violation, "description", "")

    # Log the violation
    _log_violation(intent, action_id, severity, rationale, context)

    # Alert the Warden
    doctrine = load_doctrine()
    if get(doctrine["policies"], "alert_warden", true)
        _alert_warden(action_id, severity, intent, rationale)
    end

    # Increment violation counter
    if _doctrine_state[] !== nothing
        _doctrine_state[].violation_count += 1
        _doctrine_state[].last_violation = now()
    end

    # Determine action based on severity
    action_required = if severity == "CRITICAL"
        "BLOCK_AND_ALERT"
    elseif severity == "HIGH"
        "BLOCK_AND_REVIEW"
    else
        "BLOCK_AND_LOG"
    end

    return (
        allowed=false,
        reason="SECURITY_VIOLATION: Action '$action_id' is forbidden. $rationale",
        severity=severity,
        action_required=action_required,
        matched_rule=action_id
    )
end

"""
    _log_violation(intent, action_id, severity, rationale, context)

Log a security violation to the violation log file.
"""
function _log_violation(intent, action_id, severity, rationale, context)
    try
        mkpath(LOG_DIR)

        timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
        context_str = isempty(context) ? "{}" : JSON3.write(context)

        log_entry = "$timestamp | VIOLATION | severity=$severity | action=$action_id | intent=\"$intent\" | rationale=\"$rationale\" | context=$context_str\n"

        open(VIOLATION_LOG, "a") do f
            write(f, log_entry)
        end

        @error "PolicyChecker: Security violation detected" action=action_id severity=severity intent=intent

    catch e
        @warn "PolicyChecker: Failed to log violation" error=e
    end
end

"""
    _alert_warden(action_id, severity, intent, rationale)

Send alert to the Rust Warden kernel.
"""
function _alert_warden(action_id, severity, intent, rationale)
    try
        # Use KernelInterface to record the event
        event = Dict(
            "type" => "security_violation",
            "action_id" => action_id,
            "severity" => severity,
            "intent" => intent,
            "rationale" => rationale,
            "timestamp" => string(now())
        )

        record_event(event)

        # Also try to broadcast via SocketConnector if available
        if isdefined(SocketConnector, :send_action)
            try
                socket_state = SocketConnector.SocketState()
                alert = Dict(
                    "intent" => "security_alert",
                    "target" => "doctrine_enforcement",
                    "params" => Dict(
                        "action_id" => action_id,
                        "severity" => severity,
                        "intent" => intent,
                        "rationale" => rationale
                    )
                )
                send_action(alert, socket_state)
            catch
                # Silently fail - kernel alerting is supplementary
            end
        end

    catch e
        @warn "PolicyChecker: Failed to alert Warden" error=e
    end
end

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

"""
    get_violations()::Int

Get total number of policy violations since startup.
"""
function get_violations()::Int
    if _doctrine_state[] === nothing
        return 0
    end
    return _doctrine_state[].violation_count
end

"""
    get_doctrine_stats()::Dict

Get statistics about the doctrine enforcement.
"""
function get_doctrine_stats()::Dict
    doctrine = load_doctrine()
    forbidden = doctrine["forbidden_actions"]

    severity_counts = Dict("CRITICAL" => 0, "HIGH" => 0, "MEDIUM" => 0, "LOW" => 0)
    for (_, action) in forbidden
        sev = get(action, "severity", "MEDIUM")
        if haskey(severity_counts, sev)
            severity_counts[sev] += 1
        end
    end

    return Dict(
        "total_forbidden_actions" => length(forbidden),
        "severity_counts" => severity_counts,
        "violations_since_startup" => get_violations(),
        "last_violation" => _doctrine_state[] !== nothing ? string(_doctrine_state[].last_violation) : nothing,
        "doctrine_loaded_at" => string(doctrine["loaded_at"]),
        "is_cached" => get(doctrine, "cached", false),
        "is_default" => get(doctrine, "default", false)
    )
end

"""
    is_action_allowed(intent::String; context::Dict=Dict())::Bool

Simple boolean check for action allowance.
"""
function is_action_allowed(intent::String; context::Dict=Dict())::Bool
    result = check_policy(intent; context=context)
    return result.allowed
end

end # module PolicyChecker