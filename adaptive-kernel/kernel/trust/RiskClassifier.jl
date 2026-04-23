"""
    RiskClassifier - Dynamic risk classification for actions
"""

# Types are included by Trust.jl before this file
# RiskLevel and TrustLevel are available in scope

mutable struct RiskClassifier
    risk_thresholds::Dict{RiskLevel, TrustLevel}
    history::Vector{Any}  # Circular buffer of TrustEvent
    
    function RiskClassifier()
        new(
            Dict(
                READ_ONLY => TRUST_RESTRICTED,
                LOW => TRUST_LIMITED,
                MEDIUM => TRUST_STANDARD,
                HIGH => TRUST_FULL,
                CRITICAL => TRUST_FULL
            ),
            Vector{Any}()
        )
    end
end

"""
    TrustEvent - Record of trust decision
"""
struct TrustEvent
    timestamp::DateTime
    action_id::String
    risk_level::RiskLevel
    trust_level::TrustLevel
    confirmed::Bool
end

"""
    classify_action_risk(proposal_id::String, capability_id::String, params::Dict)::RiskLevel
Classify the risk level of an action
"""
function classify_action_risk(proposal_id::String, capability_id::String, params::Dict)::RiskLevel
    # Base risk from capability
    base_risk = _get_capability_risk(capability_id)
    
    # Parameter risk modifier
    param_risk = _assess_parameter_risk(params)
    
    # Context risk modifier
    context_risk = _assess_context_risk(Dict{String, Any}())
    
    # Calculate final risk (convert enum to int for calculation)
    base_risk_int = Int(base_risk)
    modifier_risk = param_risk + context_risk
    final_risk = max(base_risk_int, modifier_risk)
    
    return RiskLevel(min(final_risk, Int(CRITICAL)))
end

function classify_action_risk(
    proposal_id::String,
    capability_id::String,
    params::Dict,
    context::Dict{String, Any},
)::RiskLevel
    base_risk = _get_capability_risk(capability_id)
    param_risk = _assess_parameter_risk(params)
    context_risk = _assess_context_risk(context)
    base_risk_int = Int(base_risk)
    final_risk = max(base_risk_int, param_risk + context_risk)
    return RiskLevel(min(final_risk, Int(CRITICAL)))
end

"""
    _get_capability_risk - Get base risk from capability registry
"""
function _get_capability_risk(capability_id::String)::RiskLevel
    capability = lowercase(capability_id)
    capability_weights = Dict(
        "delete" => HIGH,
        "destroy" => HIGH,
        "shutdown" => CRITICAL,
        "reboot" => CRITICAL,
        "shell" => HIGH,
        "spawn_process" => HIGH,
        "execute" => MEDIUM,
        "write" => MEDIUM,
        "desktop_launch" => MEDIUM,
        "optimize_disk" => MEDIUM,
        "garbage_collect" => MEDIUM,
        "network" => MEDIUM,
        "http" => MEDIUM,
        "read" => READ_ONLY,
        "list_processes" => LOW,
        "log_status" => READ_ONLY,
        "observe" => READ_ONLY,
    )
    for (marker, level) in capability_weights
        if occursin(marker, capability)
            return level
        end
    end
    if occursin("read", capability) || occursin("observe", capability)
        return READ_ONLY
    elseif occursin("write", capability) || occursin("execute", capability)
        return MEDIUM
    elseif occursin("delete", capability) || occursin("destroy", capability)
        return HIGH
    end
    return LOW
end

"""
    _assess_parameter_risk - Assess risk from parameters
"""
function _assess_parameter_risk(params::Dict)::Int
    risk = 0
    
    # Check for sensitive parameters
    sensitive_keys = ["password", "secret", "key", "token", "credential"]
    for (key, value) in params
        key_lower = lowercase(key)
        for sensitive in sensitive_keys
            if occursin(sensitive, key_lower)
                risk += 2
                break
            end
        end
    end
    
    # Check for dangerous values
    dangerous_paths = ["/etc/", "/root/", "C:\\Windows\\"]
    path_value = get(params, "path", get(params, "file", ""))
    for path in dangerous_paths
        if occursin(path, path_value)
            risk += 3
            break
        end
    end
    
    return risk
end

"""
    _assess_context_risk - Assess risk from current context
"""
function _assess_context_risk(context::Dict{String, Any})::Int
    risk = 0
    failure_count = Int(get(context, "recent_failures", 0))
    if failure_count >= 3
        risk += 2
    elseif failure_count > 0
        risk += 1
    end

    system_load = Float64(get(context, "system_load", 0.0))
    if system_load > 0.9
        risk += 2
    elseif system_load > 0.75
        risk += 1
    end

    actor_trust = uppercase(string(get(context, "actor_trust", "TRUST_STANDARD")))
    if actor_trust in ("TRUST_NONE", "TRUST_RESTRICTED")
        risk += 2
    elseif actor_trust == "TRUST_LIMITED"
        risk += 1
    end

    session_age_seconds = Int(get(context, "session_age_seconds", 3600))
    if session_age_seconds < 30
        risk += 1
    end

    return risk
end

"""
    get_required_trust(classifier::RiskClassifier, risk_level::RiskLevel)::TrustLevel
Get the trust level required for a given risk level
"""
function get_required_trust(classifier::RiskClassifier, risk_level::RiskLevel)::TrustLevel
    return get(classifier.risk_thresholds, risk_level, TRUST_FULL)
end

"""
    record_decision!(classifier::RiskClassifier, event::TrustEvent)
Record a trust decision in history
"""
function record_decision!(classifier::RiskClassifier, event::TrustEvent)
    push!(classifier.history, event)
    
    # Keep history bounded
    if length(classifier.history) > 1000
        popfirst!(classifier.history)
    end
end

# ============================================================================
# TRUST VERIFICATION (Finding 8 - HMAC Verification)
# ============================================================================

"""
    verify_and_get_trust(secure_level::SecureTrustLevel, required_trust::TrustLevel)::Tuple{Bool, TrustLevel}
Verify a secure trust level and return if it's sufficient for the required trust.

# Arguments
- `secure_level::SecureTrustLevel`: The HMAC-verified trust level
- `required_trust::TrustLevel`: The minimum trust level required

# Returns
- `Tuple{Bool, TrustLevel}`: (is_valid_and_sufficient, actual_trust_level)
"""
function verify_and_get_trust(secure_level::SecureTrustLevel, required_trust::TrustLevel)::Tuple{Bool, TrustLevel}
    # First verify the HMAC
    if !verify_trust(secure_level)
        @warn "Trust level HMAC verification failed - possible tampering detected"
        return (false, TRUST_NONE)
    end
    
    # Then check if trust level is sufficient
    actual_level = get(secure_level)
    is_sufficient = Int(actual_level) >= Int(required_trust)
    
    return (is_sufficient, actual_level)
end

"""
    require_verified_trust(secure_level::SecureTrustLevel, required_trust::TrustLevel)::Bool
Require verified trust level for an operation. Throws error if verification fails.
"""
function require_verified_trust(secure_level::SecureTrustLevel, required_trust::TrustLevel)::Bool
    is_valid, _ = verify_and_get_trust(secure_level, required_trust)
    if !is_valid
        error("Trust verification failed - operation denied")
    end
    return true
end

"""
    check_trust_transition_valid(current_level::TrustLevel, new_level::TrustLevel)::Bool
Check if a trust level transition is valid (can only increase by one level at a time).
"""
function check_trust_transition_valid(current_level::TrustLevel, new_level::TrustLevel)::Bool
    current_int = Int(current_level)
    new_int = Int(new_level)
    
    # Cannot decrease trust
    if new_int < current_int
        return false
    end
    
    # Can only increase by one level at a time
    if new_int - current_int > 1
        return false
    end
    
    return true
end
