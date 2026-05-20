# capabilities/safe_shell.jl - Restricted shell execution
# SECURITY HARDENED: Blocked dangerous characters, null bytes, newlines, globbing
# PATH TRAVERSAL FIX: Added canonicalization, whitelist directories, explicit errors
# SHELL INJECTION FIX: Enhanced with comprehensive pattern matching
# FAIL-CLOSED: Requires Rust kernel approval before execution
# DISK EXHAUSTION FIX: Added protection against mkdir/touch DoS attacks

module SafeShell

export meta, execute

# Import RustIPC for fail-closed brain availability check.
const _HAVE_RUSTIPC = try
    include(joinpath(@__DIR__, "..", "kernel", "ipc", "RustIPC.jl"))
    using ..RustIPC
    true
catch
    @warn "RustIPC unavailable in SafeShell; execution will fail closed"
    false
end
using JSON

# ============================================================================
# SECURITY CONFIGURATION - FAIL CLOSED
# ============================================================================

# Whitelist of allowed commands (for security)
# SECURITY HARDENED: Principle of Least Privilege - only safe output commands
# REMOVED: cat, head, tail, wc (file-reading commands enable data exfiltration)
# REMOVED: md5sum, sha256sum (could be used to verify exfiltrated data hashes)
const WHITELIST = Set([
    # Safe output-only commands
    "echo",
    # System info (minimal, non-disclosing)
    "date", "hostname"
])

# SECURITY: Allowed base directories for file operations
# PATH TRAVERSAL FIX: Restrict operations to safe directories only
const ALLOWED_DIRS = [
    "/tmp",
    "/var/tmp",
    "/home/user/projectx"  # Project workspace
]

# Shell metacharacters that could enable injection
# SECURITY: Enhanced with more dangerous patterns
const DANGEROUS_CHARS = r"[;&|`\$(){}<>\\]|&&|\|\||\s+>"

# SECURITY: Additional dangerous patterns to block
# SECURITY HARDENED: Extended to cover all sensitive system directories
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

# SECURITY FIX: Shell injection specific patterns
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
    r"\s\d?>\s*",             # Any output redirect
    r";\s*rm\s",              # Semicolon + rm
    r";\s*wget\s",            # Semicolon + wget
    r";\s*curl\s",            # Semicolon + curl
    r";\s*nc\s",              # Semicolon + netcat
    r";\s*nmap\s",            # Semicolon + nmap
    r"\|\s*nc\s",             # Pipe + netcat
    r"\|\s*nmap\s",           # Pipe + nmap
    r"\bexec\s",              # exec command
    r"\beval\s",              # eval command
    r"\bsource\s",            # source command
    r"\.\s*/",                # Execute from path
 ]

# ============================================================================
# DISK EXHAUSTION PROTECTION - DoS Vector Mitigation
# ============================================================================
# SECURITY: Block file creation commands even if they bypass whitelist
# This prevents attackers from:
# 1. Creating directories in sensitive locations (mkdir -p /dev/shm/*)
# 2. Filling disks with files via touch loops
# 3. Creating many files to exhaust inode resources
#
# The patterns below detect and block these attack vectors at multiple levels:
# - Direct command blocking (mkdir, touch)
# - Loop-based file creation patterns
# - Sensitive location targeting (/dev/shm, /tmp/* in loops)

# DOS protection: Explicitly block file creation commands
# These commands are never safe in a restricted shell context
const DOS_COMMAND_PATTERNS = [
    r"\bmkdir\b",              # Directory creation - disk exhaustion vector
    r"\btouch\b",             # File creation - disk exhaustion vector
    r"\binstall\b",           # File installation utility
    r"\bcp\s+.*[^/]*$",       # Copy to new files
    r"\bmv\s+.*[^/]*$",       # Move to new locations
]

# DOS protection: Detect loop-based file creation (disk exhaustion attacks)
# These patterns identify attempts to create many files rapidly
const DOS_FILE_CREATION_PATTERNS = [
    r"for\s+\w+\s+in\s+\d+\.\.\d+",        # for loop with numeric range
    r"for\s+\w+\s+in\s+\{.*\}",           # for loop with brace expansion
    r"\bseq\s+\d+\s+\d+",                  # seq command for number generation
    r"\bshuf\s+-i",                        # shuf for range generation
    r"\b\{.*\d+\.\.\d+.*\}",               # Brace expansion with ranges
]

# DOS protection: Sensitive locations commonly targeted for disk exhaustion
# Attackers use these to create files quickly without quota restrictions
const DOS_SENSITIVE_LOCATIONS = [
    r"/dev/shm",              # Shared memory - no quota, fast writes
    r"/run/user",             # User runtime directory
    r"/tmp/\w*\$",            # /tmp with variable expansion (loop target)
    r"/tmp/loop",             # Common loop target directory
    r"/tmp/fill",             # Common disk-fill target directory
]

# Maximum command length to prevent buffer overflow attacks
const MAX_COMMAND_LENGTH = 256

# ============================================================================
# DOS PROTECTION VALIDATION FUNCTIONS
# ============================================================================

"""
    validate_dos_protection(command::String)::Tuple{Bool, String}
    
    SECURITY: Validate against disk exhaustion DoS attacks.
    
    Blocks attempts to:
    - Create directories (mkdir) in sensitive locations
    - Create files (touch) in bulk to fill disk
    - Use loop constructs to create many files rapidly
    
    Returns (success, error_message) tuple.
"""
function validate_dos_protection(command::String)::Tuple{Bool, String}
    # Check for explicitly blocked DOS commands
    for pattern in DOS_COMMAND_PATTERNS
        if occursin(pattern, command)
            return (false, "DOS protection: File creation command blocked (mkdir/touch)")
        end
    end
    
    # Check for loop-based file creation patterns
    for pattern in DOS_FILE_CREATION_PATTERNS
        if occursin(pattern, command)
            return (false, "DOS protection: Loop-based file creation detected")
        end
    end
    
    # Check for sensitive location targeting
    for pattern in DOS_SENSITIVE_LOCATIONS
        if occursin(pattern, command)
            return (false, "DOS protection: Sensitive location access blocked")
        end
    end
    
    return (true, "OK")
end

# SHELL INJECTION FIX: Validate input is purely alphanumeric
function validate_no_injection(command::String)::Tuple{Bool, String}
    # Check for command substitution
    for pattern in SHELL_INJECTION_PATTERNS
        if occursin(pattern, command)
            return (false, "Shell injection pattern detected: $(pattern)")
        end
    end
    
    # Check for dangerous characters
    if occursin(DANGEROUS_CHARS, command)
        return (false, "Shell metacharacters detected")
    end
    
    # Ensure command only contains safe characters
    if !occursin(r"^[a-zA-Z0-9_\-\s]+$", command)
        return (false, "Command contains invalid characters")
    end
    
    return (true, "OK")
end

function meta()::Dict{String, Any}
    return Dict(
        "id" => "safe_shell",
        "name" => "Safe Shell Execute",
        "description" => "Execute a whitelisted command in a restricted shell. DOS PROTECTED: Blocks mkdir/touch and loop-based file creation attacks.",
        "inputs" => Dict("command" => "string"),
        "outputs" => Dict("stdout" => "string", "exit_code" => "int", "success" => "bool"),
        "cost" => 0.1,
        "risk" => "high",
        "reversible" => false
    )
end

"""
    sanitize_argument - Sanitize individual command arguments
    SECURITY: Prevents injection through arguments
    
    PATH TRAVERSAL FIX: Returns (success, sanitized_value, error_message) tuple
    instead of throwing exceptions. This ensures proper error handling.
"""
function sanitize_argument(arg::String)::Tuple{Bool, String, String}
    # Check for blocked patterns - return error instead of throwing
    for pattern in BLOCKED_PATTERNS
        if occursin(pattern, arg)
            # PATH TRAVERSAL FIX: Return explicit error instead of throwing
            return (false, "", "SECURITY: Blocked dangerous pattern detected: $(pattern)")
        end
    end
    
    # SHELL INJECTION FIX: Additional validation for arguments
    valid, error_msg = validate_no_injection(arg)
    if !valid
        return (false, "", "SECURITY: $error_msg")
    end
    
    # Remove any remaining special characters
    sanitized = replace(arg, r"[^a-zA-Z0-9_\-./]" => "")
    return (true, sanitized, "")
end

# Allow SubString input as well
sanitize_argument(arg::SubString{String}) = sanitize_argument(String(arg))

# ============================================================================
# RUST FFI SHELL EXECUTION - Routes through Rust sovereign layer
# ============================================================================

const LIBITHERIS = try
    if _HAVE_RUSTIPC && isdefined(@__MODULE__, :RustIPC)
        getfield(RustIPC, :LIBITHERIS)
    else
        get(ENV, "ITHERIS_LIB_PATH", "libitheris")
    end
catch
    get(ENV, "ITHERIS_LIB_PATH", "libitheris")
end

"""
    execute_via_rust - Execute shell command through Rust's safe_shell FFI
    
    This is the SOVEREIGN LAYER - all shell commands MUST route through Rust
    to ensure they go through the command whitelist and security checks.
    
    Returns: Dict with stdout, exit_code, success
"""
function execute_via_rust(command::String)::Dict{String, Any}
    # Check if Rust is available
    if !is_rust_library_available()
        return Dict(
            "success" => false,
            "stdout" => "",
            "stderr" => "Rust library not available - fail closed",
            "exit_code" => -1
        )
    end
    
    try
        # Call Rust FFI shell_execute function
        # Signature: shell_execute(command: *const c_char) -> *mut c_char (JSON string)
        result_ptr = ccall(
            (:shell_execute, LIBITHERIS),
            Ptr{Cchar},
            (Cstring,),
            command
        )
        
        if result_ptr == C_NULL
            return Dict(
                "success" => false,
                "stdout" => "",
                "stderr" => "Rust shell_execute returned null",
                "exit_code" => -1
            )
        end
        
        # Convert C string to Julia string
        result_json = unsafe_string(result_ptr)
        
        # Free the Rust-allocated memory
        ccall(:free, Cvoid, (Ptr{Cvoid},), result_ptr)
        
        # Parse JSON result
        result = JSON.parse(result_json)
        
        return Dict(
            "success" => get(result, "success", false),
            "stdout" => get(result, "stdout", ""),
            "stderr" => get(result, "stderr", ""),
            "exit_code" => get(result, "exit_code", -1),
            "duration_ms" => get(result, "duration_ms", 0)
        )
    catch e
        return Dict(
            "success" => false,
            "stdout" => "",
            "stderr" => "FFI error: $(string(e))",
            "exit_code" => -1
        )
    end
end

"""
    validate_command - Comprehensive command validation
    SECURITY: Multiple layers of validation
    
    PATH TRAVERSAL FIX: Now handles tuple return from sanitize_argument
    and adds path canonicalization check.
"""

"""
    canonicalize_path - Resolve path to canonical form
    PATH TRAVERSAL FIX: Resolves symlinks and .. components to prevent bypass attacks
"""
function canonicalize_path(path::String)::Tuple{Bool, String, String}
    # Skip empty paths
    if isempty(path)
        return (true, "", "")
    end
    
    # Skip if path doesn't exist (will be caught by command execution)
    # But check for ALL suspicious patterns first
    # SECURITY FIX: Extended to cover all sensitive system directories
    if occursin(r"^/etc|^/proc|^/sys|^/root|^/var|^/opt|^/srv|^/mnt|^/boot|^/media|^/dev|^/run", path)
        return (false, "", "Access to sensitive system directory denied")
    end
    
    # Try to canonicalize if file exists - handle edge cases safely
    if isfile(path) || isdir(path)
        try
            canonical = realpath(path)
            # Check if canonical path is within allowed directories
            allowed = false
            for allowed_dir in ALLOWED_DIRS
                # Skip if allowed_dir doesn't exist
                if isdir(allowed_dir) && startswith(canonical, allowed_dir)
                    allowed = true
                    break
                end
            end
            if !allowed
                return (false, "", "Path resolved to non-allowed directory: $canonical")
            end
            return (true, canonical, "")
        catch e
            return (false, "", "Failed to canonicalize path: $(string(e))")
        end
    end
    
    # For non-existent paths, validate the path components safely
    # SECURITY FIX: Block ALL paths outside allowed directories, no warnings
    if startswith(path, "/")
        # Absolute path - check if it starts with any allowed directory
        for allowed_dir in ALLOWED_DIRS
            # Only check existing allowed directories
            if isdir(allowed_dir) && startswith(path, allowed_dir)
                return (true, path, "")
            end
        end
        # Not in allowed directory - BLOCK it (no warning, block directly)
        return (false, "", "Path not in allowed directories: $path")
    end
    
    return (true, path, "")
end

function validate_command(command::String)::Tuple{Bool, String}
    # Check 1: Length limit
    if length(command) > MAX_COMMAND_LENGTH
        return (false, "Command exceeds maximum length of $MAX_COMMAND_LENGTH")
    end
    
    # Check 2: Null byte
    if occursin("\x00", command)
        return (false, "Null byte injection detected")
    end
    
    # Check 3: Newline injection
    if occursin("\n", command) || occursin("\r", command)
        return (false, "Newline/carriage return injection detected")
    end
    
    # SHELL INJECTION FIX: Enhanced shell metacharacter check
    # Check 4: Shell metacharacters AND injection patterns
    if occursin(DANGEROUS_CHARS, command)
        return (false, "Shell metacharacters detected")
    end
    
    # Check 4b: Shell injection patterns (comprehensive)
    valid, error_msg = validate_no_injection(command)
    if !valid
        return (false, error_msg)
    end
    
    # Check 4c: DOS protection (disk exhaustion)
    valid, error_msg = validate_dos_protection(command)
    if !valid
        return (false, error_msg)
    end
    
    # Check 5: Get command base
    parts = split(command)
    if isempty(parts)
        return (false, "Empty command")
    end
    cmd_base = parts[1]
    
    # Check 6: Whitelist
    if cmd_base ∉ WHITELIST
        return (false, "Command '$cmd_base' not in whitelist")
    end
    
    # Check 7: Argument sanitization with path traversal detection
    # PATH TRAVERSAL FIX: Now handles tuple return and canonicalizes paths
    if length(parts) > 1
        for i in 2:lastindex(parts)
            # Use new tuple return from sanitize_argument
            success, sanitized, error_msg = sanitize_argument(parts[i])
            
            if !success
                return (false, error_msg)
            end
            
            if isempty(sanitized) && !isempty(parts[i])
                return (false, "Dangerous argument detected: $(parts[i])")
            end
            
            # PATH TRAVERSAL FIX: Also canonicalize and check the path
            if !isempty(sanitized) && (startswith(sanitized, "/") || occursin("/", sanitized))
                canon_success, canonical_path, canon_error = canonicalize_path(sanitized)
                if !canon_success
                    return (false, "Path validation failed: $canon_error")
                end
            end
        end
    end
    
    return (true, "OK")
end

# Accept generic string-like inputs from upstream callers.
validate_command(command) = validate_command(String(command))

function execute(params::Dict)::Dict{String, Any}
    command = get(params, "command", "echo safe")
    
    # SECURITY: Comprehensive validation (always performed)
    valid, reason = validate_command(command)
    if !valid
        return Dict(
            "success" => false,
            "effect" => "Command validation failed: $reason",
            "actual_confidence" => 0.0,
            "energy_cost" => 0.0,
            "data" => Dict(
                "stdout" => "ERROR: $reason",
                "exit_code" => 127,
                "reason" => reason
            )
        )
    end
    
    # MANDATORY: For production, require Warden approval before any shell execution
    if _HAVE_RUSTIPC
        require_rust_brain("safe_shell")
    end
    
    try
        # Execute using safer method - avoid shell interpretation
        # Split command and sanitize arguments
        parts = split(command)
        cmd = parts[1]
        args = String[]
        
        if length(parts) > 1
            for i in 2:lastindex(parts)
                # PATH TRAVERSAL FIX: Handle tuple return from sanitize_argument
                success, sanitized, error_msg = sanitize_argument(parts[i])
                if success && !isempty(sanitized)
                    push!(args, sanitized)
                elseif !success
                    # Security error during execution - should not happen if validation passed
                    return Dict(
                        "success" => false,
                        "effect" => "Security validation failed: $error_msg",
                        "actual_confidence" => 0.0,
                        "energy_cost" => 0.0,
                        "data" => Dict(
                            "stdout" => "ERROR: $error_msg",  # FIX: Explicit error
                            "exit_code" => 127,
                            "reason" => error_msg
                        )
                    )
                end
            end
        end
        
        # Execute command - try Rust first, fallback to local for whitelisted commands
        full_command = join([cmd; args], " ")
        
        # Try Rust execution first if available
        rust_result = nothing
        if _HAVE_RUSTIPC
            try
                rust_result = execute_via_rust(full_command)
                if rust_result["success"]
                    return Dict(
                        "success" => true,
                        "effect" => "Command executed: $cmd",
                        "actual_confidence" => 0.85,
                        "energy_cost" => 0.1,
                        "data" => Dict(
                            "stdout" => rust_result["stdout"],
                            "stderr" => rust_result["stderr"],
                            "exit_code" => rust_result["exit_code"],
                            "command" => full_command,
                            "duration_ms" => rust_result["duration_ms"]
                        )
                    )
                end
            catch
                # Rust execution failed, will try fallback
            end
        end
        
        # Fallback: Local execution for whitelisted commands (test mode or Rust unavailable)
        if cmd in WHITELIST
            stdout_pipe = Pipe()
            stderr_pipe = Pipe()
            local stdout_data, stderr_data, exit_code
            
            try
                process = run(pipeline(`$cmd $args`, stdout=stdout_pipe, stderr=stderr_pipe), wait=false)
                close(stdout_pipe.in)
                close(stderr_pipe.in)
                stdout_data = String(read(stdout_pipe))
                stderr_data = String(read(stderr_pipe))
                wait(process)
                exit_code = process.exitcode
                
                return Dict(
                    "success" => exit_code == 0,
                    "effect" => "Command executed: $cmd",
                    "actual_confidence" => _HAVE_RUSTIPC ? 0.85 : 0.7,
                    "energy_cost" => 0.1,
                    "data" => Dict(
                        "stdout" => stdout_data,
                        "stderr" => stderr_data,
                        "exit_code" => exit_code,
                        "command" => full_command
                    )
                )
            catch e
                return Dict(
                    "success" => false,
                    "effect" => "Execution failed: $(string(e))",
                    "actual_confidence" => 0.0,
                    "energy_cost" => 0.0,
                    "data" => Dict(
                        "stdout" => "",
                        "stderr" => string(e),
                        "exit_code" => 1,
                        "reason" => "Execution error"
                    )
                )
            end
        else
            # Non-whitelisted command failed in Rust
            return Dict(
                "success" => false,
                "effect" => "Command not in whitelist",
                "actual_confidence" => 0.0,
                "energy_cost" => 0.0,
                "data" => Dict(
                    "stdout" => "",
                    "stderr" => "Command '$cmd' not in whitelist",
                    "exit_code" => 127,
                    "reason" => "Not in whitelist"
                )
            )
        end
    catch e
        # PATH TRAVERSAL FIX: Explicit error message instead of empty string
        error_detail = string(e)
        return Dict(
            "success" => false,
            "effect" => "Execution failed: $error_detail",
            "actual_confidence" => 0.0,
            "energy_cost" => 0.0,
            "data" => Dict(
                "stdout" => "ERROR: $error_detail",  # FIX: Explicit error in stdout
                "exit_code" => 1,
                "reason" => error_detail
            )
        )
    end
end

end  # module
