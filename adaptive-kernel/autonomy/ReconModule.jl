# ReconModule.jl - Module 2: Red Team Recon Claws
# Bridges Brain logic with Warden action for cybersecurity reconnaissance
# Captures scan results and persists them to the Hippocampus

module ReconModule

using Dates
using UUIDs
using JSON3
using Logging

# Import socket connector for Warden communication
include(joinpath(@__DIR__, "..", "kernel", "ipc", "SocketConnector.jl"))
using .SocketConnector

# Import Hippocampus for persistence
include(joinpath(@__DIR__, "..", "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

# Import logging
include(joinpath(@__DIR__, "..", "src", "Logging.jl"))
using .ItherisLogging

export ReconRequest, submit_recon, exec_recon, save_recon_result

# ============================================================================
# RECONNAISSANCE REQUEST TYPE
# ============================================================================

"""
    ReconRequest

Represents a reconnaissance request from the Brain.
"""
struct ReconRequest
    id::UUID
    tool::String           # e.g., "nmap_sim", "port_scan", "vuln_scan"
    target::String         # Scan target
    parameters::Dict       # Additional scan parameters
    priority::Int          # 1-5 priority
    timestamp::DateTime
end

"""
    ReconResult

Represents the result of a reconnaissance scan.
"""
struct ReconResult
    request_id::UUID
    tool::String
    target::String
    output::Dict
    raw_output::String
    success::Bool
    scan_duration_ms::Float64
    timestamp::DateTime
end

# ============================================================================
# SUBPROCESS MANAGER (Rust-side bridge)
# ============================================================================

"""
    SubprocessManager

Manages safe subprocess execution via the Warden.
All commands are validated and sanitized before execution.
"""
module SubprocessManager

using Dates
using UUIDs
using JSON3

export execute_command, validate_command, log_execution

"""
    validate_command(cmd::String)::Tuple{Bool, String}

Validate a shell command before execution.
Checks against allowlists and dangerous patterns.

# SECURITY: This implements fail-closed validation
"""
function validate_command(cmd::String)::Tuple{Bool, String}
    # Block empty commands
    if isempty(strip(cmd))
        return (false, "Empty command")
    end

    # COMMAND ALLOWLIST - Only explicitly permitted commands
    allowed_prefixes = [
        "echo ", "date ", "hostname ", "uname ", "uptime ",
        "whoami ", "pwd ", "ls ", "cat ", "head ", "tail ",
        "wc ", "grep ", "find ", "ps ", "df ", "du ",
        "env ", "printenv ", "id ", "last ", "w ",
        "ifconfig ", "ip ", "netstat ", "ss ", "route ",
        "arp ", "hostname ", "dnsdomainname ",
        "nmap ", "nc ", "curl ", "wget ",  # Recon tools
        "python3 ", "python ", "perl ", "ruby ",
        "git ", "svn ",
    ]

    # DANGEROUS PATTERNS - Always blocked
    dangerous_patterns = [
        r"rm\s+-rf", r"rm\s+-rf\s",  # Recursive force delete
        r":\(\)\s*\{",               # Fork bomb
        r";\s*rm",                   # Chained rm
        r"\|\s*rm",                  # Piped rm
        r">\s*/dev/sd",              # Write to raw disk
        r"dd\s+if=",                 # Disk dump
        r"mkfs",                     # Make filesystem
        r"fdisk",                    # Partition editor
        r"chmod\s+-R\s+[7-9][7-9][7-9]",  # Overly permissive chmod
        r"chown\s+root",            # Change ownership to root
        r"passwd\s+root",           # Change root password
        r"usermod",                  # User modification
        r"groupmod",                 # Group modification
        r"crontab",                  # Cron modification
        r"iptables",                 # Firewall modification
        r"ufw",                      # UFW firewall
        r"systemctl\s+(stop|disable|mask)",  # System service control
        r"shutdown",                 # System shutdown
        r"reboot",                   # System reboot
        r"init\s+0|init\s+6",       # Runlevel change
        r"kill\s+-9\s+1",           # Kill PID 1
        r"\bsu\b",                   # Switch user
        r"\bsudo\b",                 # Sudo execution
        r"eval\s+",                  # Eval injection
        r"exec\s+",                  # Exec injection
        r"`.*`",                     # Backtick command substitution
        r"\$\(.*\)",                 # $( ) command substitution
        r">\s*>\s*/",               # Output redirection to root
        r"<\s*/dev/",               # Input from device
        r"<\s*\|",                   # Pipe input
        r"\\x[0-9a-fA-F]{2}",       # Hex-encoded characters
        r"\x00",                     # Null bytes
    ]

    # Check against dangerous patterns first
    for pattern in dangerous_patterns
        if occursin(pattern, cmd)
            return (false, "SECURITY: Blocked dangerous pattern: $(pattern.pattern)")
        end
    end

    # Check allowlist
    cmd_allowed = false
    for prefix in allowed_prefixes
        if startswith(strip(lowercase(cmd)), lowercase(prefix))
            cmd_allowed = true
            break
        end
    end

    if !cmd_allowed
        return (false, "SECURITY: Command not in allowlist")
    end

    # Check for command chaining attempts
    dangerous_chars = [';', '|', '&', '`', '$', '(', ')', '{', '}', '<', '>', '\n', '\r']
    for ch in dangerous_chars
        count_chars = count(c -> c == ch, cmd)
        if ch in [';', '|', '&'] && count_chars > 1
            return (false, "SECURITY: Suspicious command chaining detected")
        end
    end

    return (true, "OK")
end

"""
    execute_command(cmd::String; timeout_ms::Int=30000)::Dict

Execute a validated shell command via the Warden subprocess manager.

# Arguments
- `cmd::String`: The shell command to execute
- `timeout_ms::Int`: Timeout in milliseconds

# Returns
- `Dict` with execution results
"""
function execute_command(cmd::String; timeout_ms::Int=30000)::Dict
    # Pre-validate
    valid, reason = validate_command(cmd)
    if !valid
        return Dict(
            "success" => false,
            "error" => reason,
            "command" => cmd,
            "blocked" => true
        )
    end

    execution_id = string(uuid4())
    start_time = time_ns()

    try
        # Format request for Warden
        request = Dict(
            "intent" => "spawn_process",
            "target" => "subprocess_manager",
            "params" => Dict(
                "command" => cmd,
                "timeout_ms" => timeout_ms,
                "execution_id" => execution_id,
                "capture_output" => true
            ),
            "requested_by" => "recon_module"
        )

        # Send to Warden via socket connector (if available)
        socket_state = SocketConnector.SocketState()
        response = send_action(request, socket_state)

        elapsed_ms = (time_ns() - start_time) / 1_000_000

        if response["status"] == "sanctioned"
            result = get(response, "result", Dict())
            return Dict(
                "success" => true,
                "command" => cmd,
                "execution_id" => execution_id,
                "stdout" => get(result, "stdout", ""),
                "stderr" => get(result, "stderr", ""),
                "exit_code" => get(result, "exit_code", -1),
                "duration_ms" => round(elapsed_ms; digits=2),
                "blocked" => false
            )
        else
            return Dict(
                "success" => false,
                "command" => cmd,
                "error" => get(response, "error", "Execution failed"),
                "execution_id" => execution_id,
                "blocked" => false,
                "duration_ms" => round(elapsed_ms; digits=2)
            )
        end

    catch e
        elapsed_ms = (time_ns() - start_time) / 1_000_000
        return Dict(
            "success" => false,
            "command" => cmd,
            "error" => "Warden communication error: $(string(e))",
            "execution_id" => execution_id,
            "blocked" => false,
            "duration_ms" => round(elapsed_ms; digits=2)
        )
    end
end

"""
    log_execution(result::Dict)

Log a command execution result for audit trail.
"""
function log_execution(result::Dict)
    try
        success = get(result, "success", false)
        command = get(result, "command", "unknown")
        execution_id = get(result, "execution_id", "unknown")

        saveExperience(
            "subprocess_execution",
            command,
            success ? "Success: $(get(result, "stdout", ""))" : "Failed: $(get(result, "error", ""))";
            success=success,
            category="command",
            metadata=Dict(
                "execution_id" => execution_id,
                "duration_ms" => get(result, "duration_ms", 0),
                "exit_code" => get(result, "exit_code", -1),
                "blocked" => get(result, "blocked", false)
            )
        )
    catch e
        println("[ReconModule] Failed to log execution: $e")
    end
end

end  # module SubprocessManager

# ============================================================================
# RECONNAISSANCE EXECUTION
# ============================================================================

"""
    exec_recon(tool::String, target::String; params::Dict=Dict())::Dict

Execute a reconnaissance scan using the specified tool.

# Arguments
- `tool::String`: Recon tool name ("nmap_sim", "port_scan", "vuln_scan")
- `target::String`: Target host/IP to scan
- `params::Dict`: Additional scan parameters

# Returns
- `Dict` with recon results
"""
function exec_recon(tool::String, target::String; params::Dict=Dict())::Dict
    request_id = uuid4()
    start_time = time_ns()

    @info "ReconModule: Starting reconnaissance" tool=tool target=target

    # Create the recon request
    recon_request = ReconRequest(
        request_id,
        tool,
        target,
        params,
        get(params, "priority", 3),
        now()
    )

    # Build command based on tool type
    cmd = build_recon_command(tool, target, params)

    result = Dict()

    # Execute via subprocess manager with validation
    sub_result = SubprocessManager.execute_command(cmd)

    if sub_result["success"]
        # Parse and structure the output
        output_dict = parse_recon_output(tool, get(sub_result, "stdout", ""))

        recon_result = ReconResult(
            request_id,
            tool,
            target,
            output_dict,
            get(sub_result, "stdout", ""),
            true,
            get(sub_result, "duration_ms", 0.0),
            now()
        )

        result = Dict(
            "success" => true,
            "request_id" => string(request_id),
            "tool" => tool,
            "target" => target,
            "output" => output_dict,
            "raw_output" => get(sub_result, "stdout", ""),
            "duration_ms" => get(sub_result, "duration_ms", 0.0)
        )
    else
        result = Dict(
            "success" => false,
            "request_id" => string(request_id),
            "tool" => tool,
            "target" => target,
            "error" => get(sub_result, "error", "Unknown error"),
            "blocked" => get(sub_result, "blocked", false)
        )
    end

    # Save result to Hippocampus regardless of success/failure
    save_recon_result(recon_request, result)

    elapsed_ms = (time_ns() - start_time) / 1_000_000
    result["total_duration_ms"] = round(elapsed_ms; digits=2)

    @info "ReconModule: Reconnaissance complete" tool=tool target=target success=result["success"]

    return result
end

"""
    build_recon_command(tool::String, target::String, params::Dict)::String

Build a safe, validated shell command for the specified recon tool.
"""
function build_recon_command(tool::String, target::String, params::Dict)::String
    # Sanitize target to prevent injection
    sanitized_target = replace(target, r"[^a-zA-Z0-9.\-]" => "")

    if isempty(sanitized_target)
        return "echo 'Invalid target'"
    end

    case tool
        "nmap_sim"
            # Simulated nmap - safe, read-only
            top_ports = get(params, "top_ports", 20)
            return "echo 'Starting simulated Nmap scan of $sanitized_target'; echo 'Top $top_ports ports: 22/ssh 80/http 443/https 3306/mysql 8080/http-proxy'; echo 'Scan complete'"

        "port_scan"
            # Simple port check using bash
            ports = get(params, "ports", "22,80,443")
            return "echo 'Port scan: $sanitized_target'; for port in $(echo $ports | tr ',' ' '); do (echo > /dev/tcp/$sanitized_target/\$port) 2>/dev/null && echo \"Port \$port: open\" || echo \"Port \$port: closed\"; done 2>/dev/null || echo 'Port scan simulation complete'"

        "vuln_scan"
            return "echo 'Vulnerability scan: $sanitized_target'; echo 'Simulated CVE check: no critical vulnerabilities found'"

        "service_enum"
            return "echo 'Service enumeration: $sanitized_target'; echo 'Services: SSH(22), HTTP(80), HTTPS(443)'"

        "ping_sweep"
            return "echo 'Ping sweep: $sanitized_target - host reachable'"

        "dns_enum"
            return "echo 'DNS enumeration: $sanitized_target'; host $sanitized_target 2>/dev/null || echo 'DNS lookup simulated'"

        "whois"
            return "echo 'WHOIS lookup: $sanitized_target - registration info simulated'"

        "ssl_check"
            return "echo 'SSL/TLS check: $sanitized_target - cert validity simulated'"

        _  # Unknown tool
            return "echo 'Unknown recon tool: $tool - no action taken'"
    end
end

"""
    parse_recon_output(tool::String, output::String)::Dict

Parse raw recon tool output into structured data.
"""
function parse_recon_output(tool::String, output::String)::Dict
    result = Dict(
        "tool" => tool,
        "raw_lines" => split(output, '\n'),
        "findings" => String[],
        "timestamp" => string(now())
    )

    # Extract key findings based on tool type
    if tool == "nmap_sim" || tool == "port_scan"
        for line in split(output, '\n')
            if occursin("open", lowercase(line))
                push!(result["findings"], strip(line))
            end
        end
    elseif tool == "vuln_scan"
        for line in split(output, '\n')
            if occursin("vuln", lowercase(line)) || occursin("cve", lowercase(line))
                push!(result["findings"], strip(line))
            end
        end
    end

    result["finding_count"] = length(result["findings"])

    return result
end

"""
    save_recon_result(request::ReconRequest, result::Dict)

Save reconnaissance results to the Hippocampus database.
"""
function save_recon_result(request::ReconRequest, result::Dict)
    try
        success = get(result, "success", false)
        output_json = JSON3.write(get(result, "output", Dict()))

        saveExperience(
            "reconnaissance",
            "$(request.tool)://$(request.target)",
            success ? "Recon complete: $(get(result, "raw_output", ""))" : "Recon failed: $(get(result, "error", "Unknown"))";
            success=success,
            category="recon",
            metadata=Dict(
                "tool" => request.tool,
                "target" => request.target,
                "request_id" => string(request.id),
                "parameters" => request.parameters,
                "finding_count" => get(result, "finding_count", 0),
                "duration_ms" => get(result, "total_duration_ms", 0.0),
                "output" => output_json
            )
        )

        @info "ReconModule: Result saved to Hippocampus" request_id=request.id success=success

    catch e
        @warn "ReconModule: Failed to save recon result" error=e
    end
end

"""
    submit_recon(intent::String)::Dict

Parse a recon intent and execute the appropriate scan.
Format: "exec_recon:<tool>:<target>"

# Example
```julia
submit_recon("exec_recon:nmap_sim:192.168.1.0/24")
```
"""
function submit_recon(intent::String)::Dict
    recon_log("Recon intent received", Dict("intent" => intent))

    # Parse intent format: exec_recon:tool:target
    parts = split(intent, ':')

    if length(parts) < 2
        recon_log("Invalid recon intent format", Dict("intent" => intent, "error" => "missing parts"))
        return Dict(
            "success" => false,
            "error" => "Invalid recon intent format. Expected: exec_recon:tool:target"
        )
    end

    tool = parts[2]
    target = length(parts) >= 3 ? parts[3] : "localhost"

    # Optional parameters after target
    params = Dict{String, Any}()
    if length(parts) >= 4
        params["priority"] = parse(Int, parts[4])
    end

    recon_log("Parsed recon request", Dict("tool" => tool, "target" => target, "params" => params))

    result = exec_recon(tool, target; params=params)

    recon_log("Recon execution completed",
        Dict("tool" => tool, "target" => target, "success" => result["success"]))

    return result
end

# ============================================================================
# EXPORTS
# ============================================================================

export
    # Types
    ReconRequest,
    ReconResult,

    # Core functions
    exec_recon,
    submit_recon,
    save_recon_result,

    # Subprocess Manager
    SubprocessManager

end  # module ReconModule