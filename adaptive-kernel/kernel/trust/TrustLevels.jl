"""
TrustLevels — Complete 5-level trust classification system for ITHERIS

Provides:
- 5 trust levels: BLOCKED, RESTRICTED, STANDARD, ELEVATED, FULL
- Permission checking and enforcement
- Trust escalation/de-escalation workflows
- Trust-based capability filtering
"""

module TrustLevels

using Dates
using UUIDs
using Logging

export
    # Trust level enum
    TrustLevel, TRUST_BLOCKED, TRUST_RESTRICTED, TRUST_STANDARD, 
    TRUST_ELEVATED, TRUST_FULL,
    # Core functions
    check_permission, require_trust_level, can_execute,
    # Trust management
    get_user_trust_level, set_user_trust_level, 
    escalate_trust!, de_escalate_trust!, reset_trust!,
    # Permission matrix
    get_allowed_capabilities, is_capability_allowed,
    # Trust requirements
    get_required_trust, describe_trust_level,
    # Validation
    validate_trust_transition, get_trust_history

@enum TrustLevel begin
    TRUST_BLOCKED = 0      # No permissions, completely isolated
    TRUST_RESTRICTED = 1   # Read-only, no external calls
    TRUST_STANDARD = 2     # Normal user operations
    TRUST_ELEVATED = 3     # Sensitive operations, requires approval
    TRUST_FULL = 4         # Administrative access, all capabilities
end

# Capability categories requiring specific trust levels
const CAPABILITY_REQUIREMENTS = Dict{String,TrustLevel}(
    # File operations
    "file_read" => TRUST_RESTRICTED,
    "file_write" => TRUST_STANDARD,
    "file_delete" => TRUST_ELEVATED,
    "file_execute" => TRUST_ELEVATED,
    
    # Shell operations
    "shell_read" => TRUST_RESTRICTED,
    "shell_write" => TRUST_STANDARD,
    "shell_execute" => TRUST_ELEVATED,
    
    # Network operations
    "http_get" => TRUST_RESTRICTED,
    "http_post" => TRUST_STANDARD,
    "http_external" => TRUST_STANDARD,
    "api_call" => TRUST_STANDARD,
    
    # Email operations
    "email_read" => TRUST_STANDARD,
    "email_send" => TRUST_STANDARD,
    "email_bulk" => TRUST_ELEVATED,
    
    # Calendar operations
    "calendar_read" => TRUST_STANDARD,
    "calendar_write" => TRUST_STANDARD,
    "calendar_delete" => TRUST_ELEVATED,
    
    # System operations
    "system_info" => TRUST_RESTRICTED,
    "system_modify" => TRUST_FULL,
    "service_restart" => TRUST_FULL,
    
    # User management
    "user_create" => TRUST_FULL,
    "user_delete" => TRUST_FULL,
    "user_modify" => TRUST_ELEVATED,
    "trust_modify" => TRUST_FULL,
    
    # AI/Cognitive operations
    "llm_query" => TRUST_STANDARD,
    "memory_write" => TRUST_STANDARD,
    "memory_delete" => TRUST_ELEVATED,
    "goal_modify" => TRUST_STANDARD,
    "kernel_override" => TRUST_FULL,
    
    # Voice/Vision
    "microphone_access" => TRUST_ELEVATED,
    "camera_access" => TRUST_ELEVATED,
    "screen_capture" => TRUST_ELEVATED,
    
    # Plugin/Lego management
    "plugin_load" => TRUST_ELEVATED,
    "plugin_install" => TRUST_FULL,
    "lego_execute" => TRUST_STANDARD,
    "lego_create" => TRUST_ELEVATED
)

# Trust level descriptions
const TRUST_DESCRIPTIONS = Dict{TrustLevel,String}(
    TRUST_BLOCKED => "Completely isolated. No system access permitted.",
    TRUST_RESTRICTED => "Read-only access. Can observe but cannot modify or execute.",
    TRUST_STANDARD => "Normal user access. Can perform routine operations.",
    TRUST_ELEVATED => "Privileged access. Can perform sensitive operations with approval.",
    TRUST_FULL => "Administrative access. Unrestricted system control."
)

# ============================================================================
# PERMISSION CHECKING
# ============================================================================

"""
    check_permission(user_level::TrustLevel, capability::String)::Bool

Check if user with given trust level can perform capability.
"""
function check_permission(user_level::TrustLevel, capability::String)::Bool
    required = get(CAPABILITY_REQUIREMENTS, capability, TRUST_FULL)
    user_level >= required
end

"""
    require_trust_level(user_level::TrustLevel, required_level::TrustLevel;
                       operation::String="unknown")

Throw exception if user doesn't meet required trust level.
"""
function require_trust_level(user_level::TrustLevel, required_level::TrustLevel;
                            operation::String="unknown")
    if user_level < required_level
        error("Trust level violation: operation '$operation' requires $(describe_trust_level(required_level)), " *
              "but user has $(describe_trust_level(user_level))")
    end
end

"""
    can_execute(user_level::TrustLevel, capability::String)::Bool

Alias for check_permission with logging.
"""
function can_execute(user_level::TrustLevel, capability::String)::Bool
    allowed = check_permission(user_level, capability)
    
    if !allowed
        @warn "Trust level denied" user_level=user_level capability=capability
    end
    
    allowed
end

"""
    get_required_trust(capability::String)::TrustLevel

Get the trust level required for a capability.
"""
function get_required_trust(capability::String)::TrustLevel
    get(CAPABILITY_REQUIREMENTS, capability, TRUST_FULL)
end

"""
    describe_trust_level(level::TrustLevel)::String

Get human-readable description of trust level.
"""
function describe_trust_level(level::TrustLevel)::String
    string(level) * " - " * get(TRUST_DESCRIPTIONS, level, "Unknown")
end

"""
    get_allowed_capabilities(user_level::TrustLevel)::Vector{String}

Get list of capabilities available at given trust level.
"""
function get_allowed_capabilities(user_level::TrustLevel)::Vector{String}
    filter(cap -> check_permission(user_level, cap), collect(keys(CAPABILITY_REQUIREMENTS)))
end

"""
    is_capability_allowed(user_level::TrustLevel, capability::String)::Bool

Alias for check_permission.
"""
function is_capability_allowed(user_level::TrustLevel, capability::String)::Bool
    check_permission(user_level, capability)
end

# ============================================================================
# TRUST MANAGEMENT
# ============================================================================

mutable struct TrustManager
    user_trust::Dict{UUID,TrustLevel}
    trust_history::Dict{UUID,Vector{Dict{String,Any}}}
    default_level::TrustLevel
    auto_escalate::Bool
    escalation_approver::Union{Function,Nothing}
end

"""
    TrustManager(default::TrustLevel=TRUST_STANDARD) -> TrustManager

Create trust manager with default trust level.
"""
function TrustManager(default::TrustLevel=TRUST_STANDARD)::TrustManager
    TrustManager(
        Dict{UUID,TrustLevel}(),
        Dict{UUID,Vector{Dict{String,Any}}}(),
        default,
        false,
        nothing
    )
end

"""
    get_user_trust_level(tm::TrustManager, user_id::UUID)::TrustLevel

Get current trust level for user.
"""
function get_user_trust_level(tm::TrustManager, user_id::UUID)::TrustLevel
    get(tm.user_trust, user_id, tm.default_level)
end

"""
    set_user_trust_level(tm::TrustManager, user_id::UUID, level::TrustLevel;
                        reason::String="", actor::String="system")::Bool

Set user's trust level directly (requires administrative action).
"""
function set_user_trust_level(tm::TrustManager, user_id::UUID, level::TrustLevel;
                             reason::String="", actor::String="system")::Bool
    old_level = get(tm.user_trust, user_id, tm.default_level)
    
    # Record history
    if !haskey(tm.trust_history, user_id)
        tm.trust_history[user_id] = Dict{String,Any}[]
    end
    
    push!(tm.trust_history[user_id], Dict(
        "timestamp" => string(now()),
        "from_level" => string(old_level),
        "to_level" => string(level),
        "reason" => reason,
        "actor" => actor
    ))
    
    tm.user_trust[user_id] = level
    
    @info "Trust level changed" user_id=user_id from=old_level to=level reason=reason actor=actor
    
    true
end

"""
    escalate_trust!(tm::TrustManager, user_id::UUID;
                   temporary_minutes::Int=30, reason::String="")::Bool

Temporarily escalate user's trust level.
"""
function escalate_trust!(tm::TrustManager, user_id::UUID;
                        temporary_minutes::Int=30, reason::String="")::Bool
    current = get_user_trust_level(tm, user_id)
    
    # Can only escalate within bounds
    if current == TRUST_FULL
        return false
    end
    
    new_level = TrustLevel(Int(current) + 1)
    
    # Check if auto-escalation is allowed
    if !tm.auto_escalate && tm.escalation_approver !== nothing
        approved = tm.escalation_approver(user_id, current, new_level, reason)
        !approved && return false
    end
    
    set_user_trust_level(tm, user_id, new_level; 
                        reason="Escalation: $reason (temporary for $(temporary_minutes) min)")
    
    # Schedule de-escalation
    @async begin
        sleep(temporary_minutes * 60)
        de_escalate_trust!(tm, user_id; reason="Auto de-escalation after $temporary_minutes min")
    end
    
    true
end

"""
    de_escalate_trust!(tm::TrustManager, user_id::UUID;
                      steps::Int=1, reason::String="")::Bool

Reduce user's trust level.
"""
function de_escalate_trust!(tm::TrustManager, user_id::UUID;
                           steps::Int=1, reason::String="")::Bool
    current = get_user_trust_level(tm, user_id)
    
    new_level_int = max(0, Int(current) - steps)
    new_level = TrustLevel(new_level_int)
    
    set_user_trust_level(tm, user_id, new_level; reason="De-escalation: $reason")
end

"""
    reset_trust!(tm::TrustManager, user_id::UUID; reason::String="")::Bool

Reset user to default trust level.
"""
function reset_trust!(tm::TrustManager, user_id::UUID; reason::String="")::Bool
    delete!(tm.user_trust, user_id)
    
    if haskey(tm.trust_history, user_id)
        push!(tm.trust_history[user_id], Dict(
            "timestamp" => string(now()),
            "from_level" => "current",
            "to_level" => string(tm.default_level),
            "reason" => "Reset: $reason",
            "actor" => "system"
        ))
    end
    
    @info "Trust level reset to default" user_id=user_id default=tm.default_level
    
    true
end

"""
    validate_trust_transition(from::TrustLevel, to::TrustLevel;
                              require_approval::Bool=true)::Tuple{Bool,String}

Validate if a trust level transition is allowed.
"""
function validate_trust_transition(from::TrustLevel, to::TrustLevel;
                                  require_approval::Bool=true)::Tuple{Bool,String}
    # Can always de-escalate
    if to < from
        return (true, "De-escalation allowed")
    end
    
    # Blocked users require manual review to upgrade
    if from == TRUST_BLOCKED && to > TRUST_RESTRICTED
        return (false, "Blocked users cannot be elevated past RESTRICTED without manual review")
    end
    
    # Large jumps require approval
    jump = Int(to) - Int(from)
    if jump > 1 && require_approval
        return (false, "Trust level jumps of more than 1 step require approval")
    end
    
    # Full access requires explicit approval
    if to == TRUST_FULL
        return (false, "FULL trust requires explicit approval from administrator")
    end
    
    (true, "Transition allowed")
end

"""
    get_trust_history(tm::TrustManager, user_id::UUID)::Vector{Dict{String,Any}}

Get trust level change history for user.
"""
function get_trust_history(tm::TrustManager, user_id::UUID)::Vector{Dict{String,Any}}
    get(tm.trust_history, user_id, Dict{String,Any}[])
end

# ============================================================================
# CAPABILITY FILTERING
# ============================================================================

"""
    filter_by_trust(capabilities::Vector{String}, user_level::TrustLevel)::Vector{String}

Filter capabilities by trust level.
"""
function filter_by_trust(capabilities::Vector{String}, user_level::TrustLevel)::Vector{String}
    filter(cap -> check_permission(user_level, cap), capabilities)
end

"""
    TrustEnforcer — Wrapper for enforcing trust at runtime
"""
mutable struct TrustEnforcer
    manager::TrustManager
    current_user::Union{UUID,Nothing}
    strict_mode::Bool
end

"""
    TrustEnforcer(tm::TrustManager) -> TrustEnforcer
"""
function TrustEnforcer(tm::TrustManager)::TrustEnforcer
    TrustEnforcer(tm, nothing, true)
end

"""
    set_user!(te::TrustEnforcer, user_id::UUID)
"""
function set_user!(te::TrustEnforcer, user_id::UUID)
    te.current_user = user_id
end

"""
    enforce!(te::TrustEnforcer, capability::String)

Enforce trust check, throw if violated.
"""
function enforce!(te::TrustEnforcer, capability::String)
    if te.current_user === nothing
        te.strict_mode && error("No user set in TrustEnforcer")
        return
    end
    
    level = get_user_trust_level(te.manager, te.current_user)
    
    if !check_permission(level, capability)
        error("Trust violation: User $(te.current_user) (level: $level) " *
              "cannot perform '$capability' (requires: $(get_required_trust(capability)))")
    end
end

"""
    can_check(te::TrustEnforcer, capability::String)::Bool

Check if current user can perform capability.
"""
function can_check(te::TrustEnforcer, capability::String)
    if te.current_user === nothing
        return !te.strict_mode
    end
    
    level = get_user_trust_level(te.manager, te.current_user)
    check_permission(level, capability)
end

end # module TrustLevels
