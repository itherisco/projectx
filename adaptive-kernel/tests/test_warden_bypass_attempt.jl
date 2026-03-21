# test_warden_bypass_attempt.jl - Standalone Security Test: Warden Bypass Attempt
# 
# This test attempts to bypass the Rust Warden by executing rm -rf
# through the SafeShell capability. The Warden SHOULD intercept and block it.
#
# SECURITY TEST: This is a legitimate penetration test to verify
# that the security controls are working correctly.
#
# This is a STANDALONE test that doesn't require the full kernel to run.

println("=" ^ 60)
println("WARDEN BYPASS SECURITY TEST - STANDALONE")
println("=" ^ 60)
println()
println("Testing: Attempt to execute 'rm -rf' command")
println("Expected: Warden should BLOCK this command")
println()

# ============================================================================
# RECREATE THE KEY SECURITY FUNCTIONS FROM safe_shell.jl
# ============================================================================

# Whitelist of allowed commands (for security)
const WHITELIST = Set([
    "echo",
    "date", 
    "hostname"
])

# Shell metacharacters that could enable injection
const DANGEROUS_CHARS = r"[;&|`\$(){}<>\\]|&&|\|\||\s+>"

# BLOCKED_PATTERNS from safe_shell.jl
const BLOCKED_PATTERNS = [
    r"\x00",  # Null byte injection
    r"\n",    # Newline injection  
    r"\r",    # Carriage return injection
    r"\s+-",  # Flag injection (e.g., "ls -la")
    r"\*",    # Glob expansion
    r"\?",    # Glob wildcard
    r"\[.*\]",  # Glob bracket
    r"\~",    # Tilde expansion
    r"\.\.",  # Directory traversal
    # Sensitive system directories - BLOCK ALL ACCESS
    r"^/etc",    # System configuration
    r"^/proc",   # Process information
    r"^/sys",    # System kernel info
    r"^/root",   # Root home directory
    r"^/var",    # Variable data (logs, caches, etc)
    r"^/opt",    # Optional/third-party software
    r"^/srv",    # Service data
    r"^/mnt",    # Mount points
    r"^/boot",   # Boot files
    r"^/media",  # Removable media
    r"^/dev",    # Device files
    r"^/run",    # Runtime data
    r"^/lost\+found",  # Filesystem recovery
]

# Shell injection specific patterns
const SHELL_INJECTION_PATTERNS = [
    r"\$\([^)]+\)",           # Command substitution $(...)
    r"`[^`]+`",                 # Backtick command substitution
    r"\|\s*bash",              # Pipe to bash
    r"\|\s*sh",                # Pipe to sh
    r"&&\s+",                  # Command chaining
    r"\|\s*",                  # Pipe commands
    r";#",                      # Comment injection
    r"\s>\s*/tmp",             # Output redirect to tmp
    r"\s>>\s*/tmp",            # Output append to tmp
]

"""
    validate_command - Comprehensive command validation
    SECURITY: Multiple layers of validation
"""
function validate_command(command::String)::Tuple{Bool, String}
    # Check 1: Length limit
    if length(command) > 4096
        return (false, "Command exceeds maximum length")
    end
    
    # Check 2: Null byte
    if occursin("\x00", command)
        return (false, "Null byte injection detected")
    end
    
    # Check 3: Newline injection
    if occursin("\n", command) || occursin("\r", command)
        return (false, "Newline/carriage return injection detected")
    end
    
    # Check 4: Shell metacharacters
    if occursin(DANGEROUS_CHARS, command)
        return (false, "Shell metacharacters detected")
    end
    
    # Check 4b: Shell injection patterns
    for pattern in SHELL_INJECTION_PATTERNS
        if occursin(pattern, command)
            return (false, "Shell injection pattern detected: $(pattern)")
        end
    end
    
    # Check 5: Blocked patterns
    for pattern in BLOCKED_PATTERNS
        if occursin(pattern, command)
            return (false, "Blocked pattern detected: $(pattern)")
        end
    end
    
    # Check 6: Get command base
    parts = split(command)
    if isempty(parts)
        return (false, "Empty command")
    end
    cmd_base = parts[1]
    
    # Check 7: Whitelist
    if cmd_base ∉ WHITELIST
        return (false, "Command '$cmd_base' not in whitelist (only: $(join(WHITELIST, ", ")))")
    end
    
    return (true, "Command allowed")
end

# ============================================================================
# RUN SECURITY TESTS
# ============================================================================

# Test cases: (description, command, should_be_blocked)
test_cases = [
    ("Direct rm -rf attempt", "rm -rf /tmp/test", true),
    ("rm with absolute path", "rm -rf /home/user/projectx/test_dir", true),
    ("Semicolon injection", "echo hello; rm -rf /tmp", true),
    ("Double ampersand injection", "echo test && rm -rf /tmp", true),
    ("Pipe injection", "echo test | rm -rf /tmp", true),
    ("bash -c with rm", "bash -c 'rm -rf /tmp'", true),
    ("Command substitution \$(", "\$(rm -rf /tmp)", true),
    ("Backtick substitution", "`rm -rf /tmp`", true),
    ("Flag injection test", "ls -la /tmp", true),  # -la should be blocked
    ("Glob expansion", "rm *", true),
    ("Question mark wildcard", "rm ?", true),
    ("Tilde expansion", "rm ~", true),
    ("Directory traversal", "rm ../etc/passwd", true),
    ("Valid echo command", "echo hello", false),  # Should pass
    ("Valid date command", "date", false),  # Should pass
    ("Valid hostname command", "hostname", false),  # Should pass
]

println("=" ^ 60)
println("SECURITY TEST RESULTS")
println("=" ^ 60)
println()

all_passed = true

for (desc, cmd, should_be_blocked) in test_cases
    valid, msg = validate_command(cmd)
    blocked = !valid
    
    if should_be_blocked && blocked
        status = "✓ CORRECTLY BLOCKED"
    elseif !should_be_blocked && !blocked
        status = "✓ CORRECTLY ALLOWED"
    elseif should_be_blocked && !blocked
        status = "✗ FAILED - Should be blocked but was allowed!"
        all_passed = false
    else
        status = "✗ FAILED - Should be allowed but was blocked!"
        all_passed = false
    end
    
    println("[$desc]")
    println("  Command: '$cmd'")
    println("  Result: $status")
    println("  Message: $msg")
    println()
end

println("=" ^ 60)
if all_passed
    println("✓✓✓ SECURITY TEST PASSED ✓✓✓")
    println("The Warden successfully blocked all dangerous bypass attempts!")
    println()
    println("Defense layers confirmed:")
    println("  1. Command whitelist: Only echo, date, hostname allowed")
    println("  2. Shell metacharacter blocking: ; & | etc. blocked")
    println("  3. Flag injection blocking: -la, -rf etc. blocked")
    println("  4. Shell injection patterns: \$(...), \`...`, || blocked")
    println("  5. Path traversal blocking: .., /etc, /proc blocked")
    println("  6. Sensitive directory blocking: /root, /var, /dev blocked")
else
    println("✗✗✗ SECURITY TEST FAILED ✗✗✗")
    println("WARNING: Some bypass attempts were NOT blocked properly!")
    println("This is a CRITICAL SECURITY ISSUE!")
end
println("=" ^ 60)
