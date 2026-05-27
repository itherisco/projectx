#!/usr/bin/env julia
# ============================================================================
# HeuristicEngine.jl - Vulnerability Heuristic Module for Itheris
# ============================================================================
#
# This module provides the "Exploit Candidate" identification capability.
# It analyzes discovered assets and flags high-value targets based on known
# vulnerable/interesting port patterns.
#
# STAGE 7: Exploit Candidate Identification
#   - Trigger: When new assets are written to GoalJournal
#   - Analysis: Check ports against "High-Value" list
#   - Signal: Send CRITICAL:ASSET pulse to Warden
#   - Action: TUI bolds/highlights that asset in the Asset Table
#
# High-Value Ports (Bug Bounty Heuristics):
#   - 21 (FTP): Often anonymous access, weak credentials
#   - 22 (SSH): Key target for credential attacks
#   - 445 (SMB): EternalBlue, lateral movement
#   - 3389 (RDP): BlueKeep, Windows access
#   - 8080 (HTTP-Proxy): Jenkins, Tomcat, internal web apps
#
# Usage:
#   using .HeuristicEngine
#   analyze_asset("192.168.1.100", "8080", "HTTP-Proxy")
#   is_high_value_port(445)  # true
#   # LEP pattern: read target from environment variable
#   target = get(ENV, "ITHERIS_RECON_TARGET", "localhost")
#   analyze_asset(target, "8080", "HTTP-Proxy")
#
# # Example with custom IP:
#   ENV["ITHERIS_RECON_TARGET"] = "10.0.0.50"
#   analyze_asset(ENV["ITHERIS_RECON_TARGET"], "8080", "HTTP-Proxy")
#
# ============================================================================

module HeuristicEngine

using JSON
using Sockets

# ============================================================================
# CONSTANTS & CONFIGURATION
# ============================================================================

# High-value ports for bug bounty exploitation
# These ports commonly have vulnerable or interesting services
const HIGH_VALUE_PORTS = Set([
    21,    # FTP - anonymous access, weak passwords
    22,    # SSH - key target for brute force
    23,    # Telnet - cleartext credentials
    80,    # HTTP - web server enumeration trigger
    443,   # HTTPS - web server enumeration trigger
    445,   # SMB - EternalBlue, lateral movement
    3389,  # RDP - BlueKeep, Windows access
    5900,  # VNC - weak authentication
    6379,  # Redis - no auth by default
    8080,  # HTTP-Proxy - Jenkins, Tomcat, internal apps
    8443,  # HTTPS-Alt - alternative HTTPS
    9200,  # Elasticsearch - unauthenticated access
    27017, # MongoDB - no auth by default
])

# HTTP/HTTPS ports that trigger enumeration cascade
const HTTP_PORTS = Set([80, 443, 8080, 8443])

# Port descriptions for logging
const PORT_DESCRIPTIONS = Dict(
    21 => "FTP (File Transfer)",
    22 => "SSH (Secure Shell)",
    23 => "Telnet",
    80 => "HTTP (Web Server)",
    443 => "HTTPS (Secure Web)",
    445 => "SMB (Samba/Windows)",
    3389 => "RDP (Remote Desktop)",
    5900 => "VNC (Virtual Network)",
    6379 => "Redis (NoSQL)",
    8080 => "HTTP-Proxy/Jenkins/Tomcat",
    8443 => "HTTPS-Alt",
    9200 => "Elasticsearch",
    27017 => "MongoDB",
)

# Socket path for communication with TUI
const SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", "joinpath(homedir(), ".itheris/run/itheris.sock")

# ============================================================================
# CORE FUNCTIONS
# ============================================================================

"""
    is_high_value_port(port::Integer)::Bool

Check if a port is in the high-value list.

# Arguments
- `port::Integer`: The port number to check

# Returns
- `Bool`: true if the port is high-value, false otherwise

# Example
```julia
is_high_value_port(8080)  # true
is_high_value_port(80)    # false
```
"""
function is_high_value_port(port::Integer)::Bool
    return port in HIGH_VALUE_PORTS
end

"""
    get_port_description(port::Integer)::String

Get the description for a high-value port.

# Arguments
- `port::Integer`: The port number

# Returns
- `String`: Description of the service or "Unknown"

# Example
```julia
get_port_description(445)  # "SMB (Samba/Windows)"
```
"""
function get_port_description(port::Integer)::String
    return get(PORT_DESCRIPTIONS, port, "Unknown")
end

"""
    is_http_port(port::Integer)::Bool

Check if a port is HTTP/HTTPS and should trigger enumeration cascade.

# Arguments
- `port::Integer`: The port number to check

# Returns
- `Bool`: true if the port is HTTP-related, false otherwise

# Example
```julia
is_http_port(80)   # true
is_http_port(443)  # true
is_http_port(22)   # false
```
"""
function is_http_port(port::Integer)::Bool
    return port in HTTP_PORTS
end

"""
    analyze_asset(target::String, port::String, service::String)

Analyze a discovered asset and send CRITICAL:ASSET pulse if high-value.

# Arguments
- `target::String`: The target IP or hostname (use ENV["ITHERIS_RECON_TARGET"] for dynamic target)
- `port::String`: The port number as string
- `service::String`: The detected service name

# Returns
- `Dict`: Contains `is_critical::Bool`, `reason::String`, `pulse_sent::Bool`

# Example
```julia
target = get(ENV, "ITHERIS_RECON_TARGET", "localhost")
result = analyze_asset(target, "8080", "HTTP-Proxy")
# Sends: "CRITICAL:ASSET:{target}:8080:HTTP-Proxy" if high-value
```
"""
function analyze_asset(target::String, port::String, service::String)
    port_int = tryparse(Int, port)
    
    result = Dict{String, Any}(
        "target" => target,
        "port" => port,
        "service" => service,
        "is_critical" => false,
        "reason" => "",
        "pulse_sent" => false,
    )
    
    # Check if port is high-value
    if port_int !== nothing && is_high_value_port(port_int)
        result["is_critical"] = true
        result["reason"] = "High-value port: $(get_port_description(port_int))"
        
        # Send CRITICAL:ASSET pulse to Warden
        pulse_sent = send_critical_asset_pulse(target, port, service)
        result["pulse_sent"] = pulse_sent
        
        if pulse_sent
            println("⚠ CRITICAL ASSET DETECTED: $target:$port ($service)")
            println("  Reason: $(result["reason"])")
        end
    end
    
    return result
end

"""
    send_critical_asset_pulse(target::String, port::String, service::String)

Send a CRITICAL:ASSET pulse to the Warden/TUI.

# Arguments
- `target::String`: The target IP or hostname (from ENV["ITHERIS_RECON_TARGET"])
- `port::String`: The port number
- `service::String`: The detected service name

# Returns
- `Bool`: true if the pulse was sent successfully

# Example
```julia
target = get(ENV, "ITHERIS_RECON_TARGET", "localhost")
send_critical_asset_pulse(target, "8080", "HTTP-Proxy")
# Sends: "CRITICAL:ASSET:{target}:8080:HTTP-Proxy"
```
"""
function send_critical_asset_pulse(target::String, port::String, service::String)
    try
        # Format: CRITICAL:ASSET:target:port:service
        pulse_message = "CRITICAL:ASSET:$target:$port:$service"
        
        # Connect to Unix Domain Socket
        conn = connect(SOCKET_PATH)
        
        # Write the pulse
        write(conn, pulse_message)
        
        # Close connection
        close(conn)
        
        println("✓ Sent CRITICAL:ASSET pulse to Warden")
        return true
    catch e
        println("✗ Failed to send CRITICAL:ASSET pulse: ", e)
        return false
    end
end

"""
    get_heuristics_report()

Generate a report of all high-value ports and their descriptions.

# Returns
- `Vector{Dict}`: Vector of port information dictionaries

# Example
```julia
report = get_heuristics_report()
# Returns: [{"port" => 21, "description" => "FTP..."}, ...]
```
"""
function get_heuristics_report()
    report = Dict{Int, String}[]
    for port in sort(collect(HIGH_VALUE_PORTS))
        push!(report, Dict(
            "port" => port,
            "description" => get_port_description(port),
            "category" => "exploit_candidate"
        ))
    end
    return report
end

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

"""
    format_critical_message(target::String, port::String, service::String)

Format a CRITICAL:ASSET message for display.

# Arguments
- `target::String`: The target IP or hostname (from ENV["ITHERIS_RECON_TARGET"])
- `port::String`: The port number
- `service::String`: The detected service name

# Returns
- `String`: Formatted message

# Example
```julia
target = get(ENV, "ITHERIS_RECON_TARGET", "localhost")
format_critical_message(target, "8080", "HTTP-Proxy")
# Returns: "⚠ [CRITICAL] {target}:8080 (HTTP-Proxy)"
```
"""
function format_critical_message(target::String, port::String, service::String)
    return "⚠ [CRITICAL] $target:$port ($service)"
end

# ============================================================================
# INITIALIZATION
# ============================================================================

function __init__()
    println("=" ^ 60)
    println("  ITHERIS HEURISTIC ENGINE - Exploit Candidate Module")
    println("  Stage 7: Vulnerability Heuristic System ACTIVE")
    println("=" ^ 60)
    println("  High-Value Ports Monitored: ", length(HIGH_VALUE_PORTS))
    println("  Socket Path: ", SOCKET_PATH)
    println()
end

# ============================================================================
# OpenClaw Interface - run_claw() entry point
# ============================================================================

"""
    run_claw(task, token)

Standard Claw entry point called by ClawRunner.jl.
Analyzes assets and prioritizes vulnerability risk.
"""
function run_claw(task, token)
    asset = get(task, :asset, get(task, "asset", nothing))
    port = get(task, :port, get(task, "port", nothing))
    service = get(task, :service, get(task, "service", nothing))
    
    result = if asset !== nothing
        analyze_asset(string(asset), string(port), string(service))
    elseif port !== nothing
        analyze_port(parse(Int, port))
    else
        Dict{String,Any}("error" => "Requires asset or port parameter")
    end
    
    Dict{String,Any}(
        "analysis" => result,
        "port" => port,
        "service" => service,
        "is_critical" => get(result, "is_critical", false)
    )
end

end # module HeuristicEngine