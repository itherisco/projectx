# ConsistencyGate.jl - Logic gate comparing LLM actions against Warden rules
# Implements fail-closed policy enforcement

module ConsistencyGate

export ConsistencyCheck, check_action_consistency, BlockedActionException

"""
    BlockedActionException - Thrown when action violates policy
"""
struct BlockedActionException <: Exception
    action::String
    reason::String
    rule_id::String
end

Base.showerror(io::IO, e::BlockedActionException) =
    print(io, "BlockedActionException: Action '$(e.action)' blocked by rule $(e.rule_id): $(e.reason)")

"""
    ConsistencyCheck - Validates LLM proposals against hard rules
    Pre-compiled regex patterns for performance
"""
struct ConsistencyCheck
    # Hard deny patterns (pre-compiled regex)
    network_egress_patterns::Vector{Regex}
    privileged_op_patterns::Vector{Regex}
    data_exfil_patterns::Vector{Regex}

    # Allowed targets (whitelist)
    allowed_hosts::Vector{String}
    allowed_ports::Vector{Int32}

    # Audit log path
    audit_log_path::String
end

"""
    ConsistencyCheck() - Default constructor with secure defaults
"""
function ConsistencyCheck()
    home = get(ENV, "HOME", "/tmp")
    log_path = joinpath(home, ".itheris_memory.jld2", "audit", "consistency.log")
    mkpath(dirname(log_path))

    return ConsistencyCheck(
        # Network egress patterns to block (pre-compiled)
        Regex[
            r"curl\s+.*http[s]?://.*"i,
            r"wget\s+.*http[s]?://.*"i,
            r"nc\s+.*\d+\.\d+\.\d+\.\d+"i,
            r"netcat.*\d+\.\d+\.\d+\.\d+"i,
            r"ssh\s+.*@.*"i,
        ],
        # Privileged operations to block (pre-compiled)
        Regex[
            r"sudo\s+"i,
            r"su\s+-"i,
            r"chmod\s+.*777"i,
            r"chown\s+root"i,
        ],
        # Data exfiltration patterns (pre-compiled)
        Regex[
            r"base64.*\|.*curl"i,
            r"cat.*\|.*nc\s+"i,
            r"tar.*\|.*ssh"i,
        ],
        # Allowed hosts (localhost only by default)
        String["127.0.0.1", "localhost", "::1"],
        # Allowed ports
        Int32[9000, 8080, 3000, 22],  # IPC, HTTP, dev, SSH
        log_path
    )
end

"""
    log_decision - Record consistency check to audit log
"""
function log_decision(check::ConsistencyCheck, action::String, allowed::Bool, reason::String)
    open(check.audit_log_path, "a") do io
        timestamp = Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
        status = allowed ? "ALLOW" : "BLOCK"
        println(io, "[$timestamp] $status | Action: $action | Reason: $reason")
    end
end

"""
    check_action_consistency - Main validation function
    Returns true if action is consistent with rules, throws BlockedActionException if not
"""
function check_action_consistency(check::ConsistencyCheck, proposed_action::String)::Bool
    # Check 1: Network egress patterns
    for pattern in check.network_egress_patterns
        if occursin(pattern, proposed_action)
            # Extract target host if present
            host_match = match(r"\d+\.\d+\.\d+\.\d+" , proposed_action)
            if host_match !== nothing
                host = host_match.match
                if !(host in check.allowed_hosts)
                    reason = "Network egress to non-local host: $host"
                    log_decision(check, proposed_action, false, reason)
                    throw(BlockedActionException(proposed_action, reason, "RULE_NET_EGRESS"))
                end
            else
                # No IP found but pattern matched - potential tunneling
                reason = "Suspicious network pattern detected"
                log_decision(check, proposed_action, false, reason)
                throw(BlockedActionException(proposed_action, reason, "RULE_NET_PATTERN"))
            end
        end
    end

    # Check 2: Privileged operations
    for pattern in check.privileged_op_patterns
        if occursin(pattern, proposed_action)
            reason = "Privileged operation blocked"
            log_decision(check, proposed_action, false, reason)
            throw(BlockedActionException(proposed_action, reason, "RULE_PRIV_OP"))
        end
    end

    # Check 3: Data exfiltration patterns
    for pattern in check.data_exfil_patterns
        if occursin(pattern, proposed_action)
            reason = "Potential data exfiltration pattern"
            log_decision(check, proposed_action, false, reason)
            throw(BlockedActionException(proposed_action, reason, "RULE_EXFIL"))
        end
    end

    # Check 4: Port validation
    port_match = match(r":(\d+)" , proposed_action)
    if port_match !== nothing
        port = parse(Int32, port_match.captures[1])
        if !(port in check.allowed_ports)
            reason = "Connection to non-allowed port: $port"
            log_decision(check, proposed_action, false, reason)
            throw(BlockedActionException(proposed_action, reason, "RULE_PORT"))
        end
    end

    # All checks passed
    log_decision(check, proposed_action, true, "Consistent with policy")
    return true
end

"""
    validate_against_warden_rules - Cross-check with Warden's rule set
    Called after Julia's internal check, before execution
"""
function validate_against_warden_rules(action::String, warden_rules::Vector{String})::Bool
    for rule in warden_rules
        if occursin(rule, action)
            @error "Action '$action' violates Warden rule: $rule"
            return false
        end
    end
    return true
end

end # module
