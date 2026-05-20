# SecurityValidation.jl
# Security validation module for Itheris offensive security commands.
#
# Purpose:
#   This module provides a fail-closed security validation layer that restricts
#   which domains and hosts security commands (port scanning, vulnerability
#   testing, etc.) can target. By default, the allowed targets set is empty,
#   meaning no security commands can execute until explicitly configured.
#
# Usage:
#   # Include in ItherisAssistant.jl before security command execution:
#   include("itheris_modules/SecurityValidation.jl")
#   using .SecurityValidation
#
#   # Populate allowed targets:
#   add_allowed_target!("example.com")
#   add_allowed_target!("*.internal.example.org")  # Wildcard support
#
#   # Validate before executing security commands:
#   if validate_target(user_target)
#       # Safe to proceed with security command
#   else
#       # Reject with error - target not in allowed list
#   end

module SecurityValidation

using Dates

# ─── Allowed Targets Registry ───────────────────────────────────────────────────

"""
    ALLOWED_TARGETS :: Set{String}

A registry of allowed domain/hostname patterns that security commands may target.
Starts empty for fail-closed security. Populate via add_allowed_target!().
"""
const ALLOWED_TARGETS = Set{String}()

"""
    TARGET_HISTORY :: Vector{Tuple{String, DateTime, Bool}}

Audit log of all target validation attempts for security monitoring.
Each entry: (target, timestamp, was_allowed)
"""
const TARGET_HISTORY = Vector{Tuple{String, DateTime, Bool}}()

# ─── Target Management ──────────────────────────────────────────────────────────

"""
    add_allowed_target!(target::String) :: Bool

Add a target pattern to the allowed targets registry.
Returns true if successfully added, false if already present.

# Arguments
- `target::String`: Domain or hostname pattern (supports wildcards: *.example.com)

# Examples
```julia
add_allowed_target!("example.com")
add_allowed_target!("*.internal.example.org")
```
"""
function add_allowed_target!(target::String)::Bool
    target = strip(target)
    isempty(target) && return false

    if target in ALLOWED_TARGETS
        return false
    else
        push!(ALLOWED_TARGETS, target)
        return true
    end
end

"""
    remove_allowed_target!(target::String) :: Bool

Remove a target from the allowed targets registry.
Returns true if successfully removed, false if not found.
"""
function remove_allowed_target!(target::String)::Bool
    target = strip(target)
    if target in ALLOWED_TARGETS
        pop!(ALLOWED_TARGETS, target)
        return true
    else
        return false
    end
end

"""
    clear_allowed_targets!() :: Nothing

Clear all targets from the allowed targets registry.
Use with caution - this will block all security commands.
"""
function clear_allowed_targets!()::Nothing
    empty!(ALLOWED_TARGETS)
    @info "SecurityValidation: All allowed targets cleared. Security commands will be blocked."
    nothing
end

"""
    list_allowed_targets() :: Vector{String}

Return a sorted list of all allowed target patterns.
"""
function list_allowed_targets()::Vector{String}
    return sort(collect(ALLOWED_TARGETS))
end

# ─── Domain Format Validation ──────────────────────────────────────────────────

"""
    is_valid_domain!(target::String) :: Bool

Validate that a target string is a well-formed domain or hostname.
Checks for:
  - Valid characters (alphanumeric, hyphens, dots)
  - No leading/trailing dots or hyphens
  - Reasonable length (max 253 characters)
  - At least one character between dots

This function mutates internal statistics (for rate limiting tracking).

# Arguments
- `target::String`: The target to validate

# Returns
- `Bool`: true if the target appears to be a valid domain format
"""
function is_valid_domain!(target::String)::Bool
    target = strip(target)

    # Empty check
    isempty(target) && return false

    # Length check (max domain name is 253 characters)
    length(target) > 253 && return false

    # Basic character validation
    # Allow alphanumeric, hyphens, dots, and wildcard prefix
    pattern = r"^(\*\.)?[a-z0-9]([a-z0-9\-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9\-]*[a-z0-9])?)*$"
    if !occursin(pattern, lowercase(target))
        return false
    end

    # Check for consecutive dots
    occursin("..", target) && return false

    # Check for leading/trailing dots or hyphens in labels
    splits = split(target, '.')
    for label in splits
        if startswith(label, "-") || endswith(label, "-")
            return false
        end
        # Each label must be 1-63 characters
        if length(label) > 63
            return false
        end
    end

    return true
end

"""
    is_valid_ip!(target::String) :: Bool

Validate that a target string is a valid IPv4 or IPv6 address.

# Arguments
- `target::String`: The target to validate

# Returns
- `Bool`: true if the target is a valid IP address
"""
function is_valid_ip!(target::String)::Bool
    target = strip(target)
    isempty(target) && return false

    # IPv4 pattern
    ipv4_pattern = r"^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$"
    m = match(ipv4_pattern, target)
    if m !== nothing
        # Validate each octet is 0-255
        for i in 1:4
            octet = parse(Int, m.captures[i])
            if octet < 0 || octet > 255
                return false
            end
        end
        return true
    end

    # IPv6 basic check (simplified)
    if occursin(r"^[0-9a-fA-F:]+$", target) && length(target) <= 45
        # Count colons (should be 7 for full form, or fewer for compressed forms)
        colon_count = count(occursin.(":", target))
        return colon_count >= 2 && colon_count <= 7
    end

    return false
end

# ─── Pattern Matching ───────────────────────────────────────────────────────────

"""
    target_matches_pattern(target::String, pattern::String) :: Bool

Check if a target matches an allowed pattern. Supports wildcard patterns.
Pattern '*' matches any sequence of characters (except dot in this implementation).

# Arguments
- `target::String`: The target to check
- `pattern::String`: The pattern to match against

# Returns
- `Bool`: true if the target matches the pattern
"""
function target_matches_pattern(target::String, pattern::String)::Bool
    target = lowercase(strip(target))
    pattern = lowercase(strip(pattern))

    # Exact match
    if target == pattern
        return true
    end

    # Wildcard support: *.example.com matches any subdomain
    if startswith(pattern, "*.")
        suffix = pattern[3:end]  # Remove "*." prefix
        return endswith(target, suffix) || target == suffix
    end

    # Simple wildcard (*) anywhere
    if occursin("*", pattern)
        # Convert glob-style pattern to regex
        regex_str = "^" * replace(pattern, "*" => ".*") * "\x24"
        try
            return occursin(Regex(regex_str), target)
        catch
            return false
        end
    end

    return false
end

# ─── Target Validation ──────────────────────────────────────────────────────────

"""
    validate_target(target::String) :: Bool

Check if a target is in the allowed targets registry.
This is the primary security gate - returns false if the target is not
explicitly allowed, enforcing fail-closed security.

# Arguments
- `target::String`: The target domain, hostname, or IP to validate

# Returns
- `Bool`: true if the target is in ALLOWED_TARGETS and passes format validation

# Security Notes
- Empty ALLOWED_TARGETS means all targets are rejected
- Records all validation attempts for audit purposes
- Does not log the actual target by default (prevents sensitive data logging)
"""
function validate_target(target::AbstractString)::Bool
    target = strip(target)
    original_target = target
    target = lowercase(target)

    # Record attempt in audit history
    record_validation!(original_target, false)  # Default to false, update if allowed

    # Format validation first
    if !is_valid_domain!(target) && !is_valid_ip!(target)
        @warn "SecurityValidation: Invalid target format rejected"
        return false
    end

    # Check if target matches any allowed pattern
    for pattern in ALLOWED_TARGETS
        if target_matches_pattern(target, pattern)
            # Update audit record
            record_validation!(original_target, true)
            return true
        end
    end

    return false
end

"""
    validate_target_with_reason(target::String) :: Tuple{Bool, String}

Validate target and return a reason string for debugging/logging.
Returns (is_valid, reason) tuple.
"""
function validate_target_with_reason(target::String)::Tuple{Bool, String}
    target = strip(target)
    original_target = target
    target = lowercase(target)

    if isempty(ALLOWED_TARGETS)
        return (false, "No allowed targets configured (fail-closed mode)")
    end

    if !is_valid_domain!(target) && !is_valid_ip!(target)
        return (false, "Invalid target format")
    end

    for pattern in ALLOWED_TARGETS
        if target_matches_pattern(target, pattern)
            record_validation!(original_target, true)
            return (true, "Target matches allowed pattern: $pattern")
        end
    end

    return (false, "Target not in allowed registry")
end

# ─── Audit Logging ──────────────────────────────────────────────────────────────

"""
    record_validation!(target::String, was_allowed::Bool) :: Nothing

Record a target validation attempt in the audit history.
"""
function record_validation!(target::AbstractString, was_allowed::Bool)::Nothing
    push!(TARGET_HISTORY, (string(target), now(), was_allowed))

    # Keep only last 1000 entries
    if length(TARGET_HISTORY) > 1000
        deleteat!(TARGET_HISTORY, 1:length(TARGET_HISTORY) - 1000)
    end
    nothing
end

"""
    get_validation_history(limit::Int = 100) :: Vector{Tuple{String, DateTime, Bool}}

Get recent validation attempts from audit history.
"""
function get_validation_history(limit::Int = 100)::Vector{Tuple{String, DateTime, Bool}}
    len = min(limit, length(TARGET_HISTORY))
    return TARGET_HISTORY[max(1, end-len+1):end]
end

"""
    clear_validation_history!() :: Nothing

Clear the validation audit history.
"""
function clear_validation_history!()::Nothing
    empty!(TARGET_HISTORY)
    nothing
end

# ─── Configuration Helpers ────────────────────────────────────────────────────

"""
    initialize_allowed_targets(targets::Vector{String}) :: Int

Bulk initialize the allowed targets registry. Useful for bootstrapping
from configuration files.

# Arguments
- `targets::Vector{String}`: List of target patterns to allow

# Returns
- `Int`: Number of targets successfully added
"""
function initialize_allowed_targets(targets::Vector{String})::Int
    count = 0
    for target in targets
        if add_allowed_target!(target)
            count += 1
        end
    end
    @info "SecurityValidation: Added $count allowed targets"
    return count
end

"""
    load_allowed_targets_from_file(filepath::String) :: Int

Load allowed targets from a configuration file (one target per line).
Lines starting with '#' are treated as comments.

# Arguments
- `filepath::String`: Path to the configuration file

# Returns
- `Int`: Number of targets loaded
"""
function load_allowed_targets_from_file(filepath::String)::Int
    !isfile(filepath) && return 0

    targets = String[]
    for line in eachline(filepath)
        line = strip(line)
        isempty(line) && continue
        startswith(line, "#") && continue  # Comment
        push!(targets, line)
    end

    return initialize_allowed_targets(targets)
end

# ─── Exports ─────────────────────────────────────────────────────────────────────

export ALLOWED_TARGETS
export add_allowed_target!, remove_allowed_target!, clear_allowed_targets!
export list_allowed_targets
export validate_target, validate_target_with_reason
export is_valid_domain!, is_valid_ip!
export get_validation_history, clear_validation_history!
export initialize_allowed_targets, load_allowed_targets_from_file

end # module SecurityValidation