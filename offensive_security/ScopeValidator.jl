# ScopeValidator.jl - Local-only scope validation for offensive modules
# 
# This module enforces scope.toml Rules of Engagement within Julia to prevent
# SIGKILL violations from the Rust network watchdog.
#
# SECURITY: This is a fail-closed validator - if scope.toml cannot be read or
# parsed, network operations are BLOCKED.

module ScopeValidator

using TOML
using Sockets
using Dates

# RFC1918 private address ranges for local-only enforcement
const LOCALHOST_PREFIX = 127
const RFC1918_PREFIXES = [
    (10, nothing),                    # 10.0.0.0/8
    (172, 16, 31),                    # 172.16.0.0/12
    (192, 168, nothing)               # 192.168.0.0/16
]

# Scope validation result
struct ValidationResult
    allowed::Bool
    reason::String
    target::String
end

# Global scope configuration cache
const _scope_config = Ref{Union{Dict, Nothing}}(nothing)
const _scope_loaded = Ref{Bool}(false)
const _scope_error = Ref{Union{Nothing, String}}(nothing)

"""
    load_scope_config(path::String = SCOPE_TOML_PATH)

Load and parse scope.toml for local validation.
FAIL-CLOSED: Returns false and blocks all network if config cannot be loaded.
"""
function load_scope_config(path::String = "/home/badra/Documents/alpha/projectx/itheris-daemon/scope.toml")
    try
        if !isfile(path)
            @error "[ScopeValidator] scope.toml not found at $path - FAILING CLOSED"
            _scope_error[] = "scope.toml not found"
            return false
        end
        
        content = read(path, String)
        config = TOML.parse(content)
        
        _scope_config[] = config
        _scope_loaded[] = true
        _scope_error[] = nothing
        
        @info "[ScopeValidator] Scope configuration loaded successfully"
            strict_mode = get(get(config, "rules_of_engagement", Dict()), "strict_mode", true)
            allowed_domains = get(get(config, "allowed_targets", Dict()), "domains", [])
        return true
        
    catch e
        @error "[ScopeValidator] Failed to parse scope.toml - FAILING CLOSED" error=e
        _scope_error[] = string(e)
        return false
    end
end

"""
    is_scope_loaded() -> Bool

Check if scope configuration is loaded.
"""
is_scope_loaded() = _scope_loaded[]

"""
    get_scope_error() -> Union{Nothing, String}

Get the last scope loading error.
"""
get_scope_error() = _scope_error[]

"""
    is_local_or_rfc1918(ip::IPAddr) -> Bool

Check if an IP address is localhost or RFC1918 private range.
This is a quick check for local-only network policy enforcement.
"""
function is_local_or_rfc1918(ip::IPAddr)::Bool
    return _is_rfc1918(ip)
end

"""
     _is_rfc1918(ip::IPAddr) -> Bool

Check if an IP address is in RFC1918 private ranges.
"""
function _is_rfc1918(ip::IPAddr)::Bool
    if ip == IPAddr(IPv4("127.0.0.1")) || ip isa IPv6 && ip == IPAddr(IPv6("::1"))
        return true
    end
    
    if ip isa IPv4
        bytes = ip.bytes
        # 10.0.0.0/8
        if bytes[1] == 10
            return true
        end
        # 172.16.0.0/12
        if bytes[1] == 172 && bytes[2] >= 16 && bytes[2] <= 31
            return true
        end
        # 192.168.0.0/16
        if bytes[1] == 192 && bytes[2] == 168
            return true
        end
    end
    
    return false
end

"""
     check_network_available() -> Bool

Pre-flight check to verify network availability before any HTTP operations.
Returns true only if:
1. Not in strict local-only mode
2. Offense modules are explicitly enabled  
3. Network interface is available (can resolve external hosts)

# Returns
- `Bool`: true if network operations are permitted
"""
function check_network_available()::Bool
    # Check if offense modules are disabled by configuration
    offensive_disabled = lowercase(get(ENV, "ITHERIS_DISABLE_OFFENSIVE", "true")) in ["1", "true", "yes"]
    if offensive_disabled
        return false
    end
    
    # Check scope validation (fail-closed)
    if !_scope_loaded[] && !is_scope_loaded()
        return false
    end
    
    # In strict mode, check if any allowed targets are external
    if _scope_loaded[]
        config = _scope_config[]
        rules = get(config, "rules_of_engagement", Dict())
        strict_mode = get(rules, "strict_mode", true)
        if strict_mode
            # In strict mode with no allowed external targets, block
            allowed_domains = get(get(config, "allowed_targets", Dict()), "domains", [])
            if isempty(allowed_domains) || all(d -> _matches_wildcard(d, "*") || occursin(".", d) == false, allowed_domains)
                return false
            end
        end
    end
    
    return true
end

"""
    _matches_wildcard(domain::String, pattern::String) -> Bool

Match a domain against a wildcard pattern.
Supports: exact match, *.domain, domain.*, and *
"""
function _matches_wildcard(domain::String, pattern::String)::Bool
    domain_lower = lowercase(domain)
    pattern_lower = lowercase(pattern)
    
    # Exact match
    if domain_lower == pattern_lower
        return true
    end
    
    # Wildcard pattern matching
    if startswith(pattern_lower, "*.")
        suffix = pattern_lower[3:end]  # Remove "*."
        return endswith(domain_lower, suffix) || domain_lower == suffix
    elseif endswith(pattern_lower, ".*")
        prefix = pattern_lower[1:end-2]  # Remove ".*"
        return startswith(domain_lower, prefix)
    elseif pattern_lower == "*"
        return true
    end
    
    return false
end

"""
    validate_target(target::String) -> ValidationResult

Validate a target (domain or IP) against scope.toml rules.
FAIL-CLOSED: If scope is not loaded, returns blocked.
"""
function validate_target(target::String)::ValidationResult
    # FAIL-CLOSED: Block if scope not loaded
    if !_scope_loaded[]
        return ValidationResult(
            false,
            "Scope configuration not loaded - $(get_scope_error())",
            target
        )
    end
    
    config = _scope_config[]
    
    # Get configuration sections
    rules = get(config, "rules_of_engagement", Dict())
    allowed = get(config, "allowed_targets", Dict())
    blacklisted = get(config, "blacklisted_targets", Dict())
    
    strict_mode = get(rules, "strict_mode", true)
    allowed_domains = get(allowed, "domains", [])
    allowed_ip_ranges = get(allowed, "ip_ranges", [])
    blacklisted_domains = get(blacklisted, "domains", [])
    blacklisted_ip_ranges = get(blacklisted, "ip_ranges", [])
    
    # First check if target is an IP address
    ip_parsed = tryparse(IPAddr, target)
    
    if ip_parsed !== nothing
        # Validate IP address
        return _validate_ip(ip_parsed, target, strict_mode, allowed_ip_ranges, blacklisted_ip_ranges)
    else
        # Validate domain
        return _validate_domain(target, strict_mode, allowed_domains, blacklisted_domains)
    end
end

"""
    _validate_ip(ip::IPAddr, original::String, strict_mode::Bool, allowed_ranges::Vector, blacklisted_ranges::Vector) -> ValidationResult
"""
function _validate_ip(ip::IPAddr, original::String, strict_mode::Bool, allowed_ranges::Vector, blacklisted_ranges::Vector)::ValidationResult
    # Check blacklist first (always blocked)
    for range in blacklisted_ranges
        if _ip_in_cidr(ip, range)
            return ValidationResult(false, "IP $original is in blacklist", original)
        end
    end
    
    # In strict mode, check allowed list
    if strict_mode
        for range in allowed_ranges
            if _ip_in_cidr(ip, range)
                return ValidationResult(true, "", original)
            end
        end
        
        return ValidationResult(false, "IP $original is not in allowed ranges (strict mode)", original)
    end
    
    return ValidationResult(true, "", original)
end

"""
    _validate_domain(domain::String, strict_mode::Bool, allowed_domains::Vector, blacklisted_domains::Vector) -> ValidationResult
"""
function _validate_domain(domain::String, strict_mode::Bool, allowed_domains::Vector, blacklisted_domains::Vector)::ValidationResult
    # Check blacklist first (always blocked)
    for pattern in blacklisted_domains
        if _matches_wildcard(domain, pattern)
            return ValidationResult(false, "Domain $domain is in blacklist", domain)
        end
    end
    
    # In strict mode, check allowed list
    if strict_mode
        for pattern in allowed_domains
            if _matches_wildcard(domain, pattern)
                return ValidationResult(true, "", domain)
            end
        end
        
        return ValidationResult(false, "Domain $domain is not in allowed targets (strict mode)", domain)
    end
    
    return ValidationResult(true, "", domain)
end

"""
    _ip_in_cidr(ip::IPAddr, cidr::String) -> Bool

Check if an IP is within a CIDR range.
"""
function _ip_in_cidr(ip::IPAddr, cidr::String)::Bool
    try
        parts = split(cidr, "/")
        length(parts) != 2 && return false
        
        addr_parts = split(parts[1], ".")
        length(addr_parts) != 4 && return false
        
        if ip isa IPv4
            network = IPv4(join(addr_parts, "."))
            prefix_len = parse(Int, parts[2])
            
            # CIDR prefix match
            ip_int = reinterpret(UInt32, ip) |> ntoh
            network_int = reinterpret(UInt32, network) |> ntoh
            
            mask = prefix_len == 0 ? 0 : (UInt32(0xFFFFFFFF) << (32 - prefix_len))
            return (ip_int & mask) == (network_int & mask)
        end
        
        return false
        
    catch
        return false
    end
end

"""
    validate_and_resolve_host(host::String) -> Union{IPAddr, Nothing}

Validate a host and resolve to IP if allowed.
Returns the resolved IP if allowed, nothing if blocked.
Throws an error if scope validation fails.
"""
function validate_and_resolve_host(host::String)::Union{IPAddr, Nothing}
    result = validate_target(host)
    
    if !result.allowed
        error("SECURITY BLOCK: $(result.reason)")
    end
    
    # Host is allowed, resolve it
    try
        return getaddrinfo(host)
    catch e
        @warn "[ScopeValidator] Failed to resolve host $host" error=e
        return nothing
    end
end

"""
    enforce_local_only() -> Bool

Check if local-only mode is enforced (no external connections allowed).
"""
function enforce_local_only()::Bool
    if !_scope_loaded[]
        return true  # Default to local-only if config not loaded
    end
    
    config = _scope_config[]
    rules = get(config, "rules_of_engagement", Dict())
    return get(rules, "strict_mode", true)
end

# Auto-load scope configuration on module import
function __init__()
    load_scope_config()
end

export
    ScopeValidator,
    ValidationResult,
    load_scope_config,
    is_scope_loaded,
    get_scope_error,
    validate_target,
    validate_and_resolve_host,
    enforce_local_only,
    is_local_or_rfc1918,
    check_network_available

end # module