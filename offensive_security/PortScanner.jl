#!/usr/bin/env julia
# ============================================================================
# PortScanner.jl - Fast TCP Port Scanner for ITHERIS
# ============================================================================
#
# Lightweight async port scanner for reconnaissance and bug bounty hunting.
# Designed for speed: 100+ ports/second with parallel connections.
#
# Features:
# - Fast multi-threaded TCP scanning
# - Service fingerprinting via banner grabbing
# - Common port database (1-65535)
# - Timeout-based connection handling
#
# Usage:
#   include("legos/PortScanner.jl")
#   using .PortScanner
#
#   # Scan specific ports
#   results = scan_target("scanme.nmap.org", [22, 80, 443])
#
#   # Scan common ports
#   results = scan_common_ports("target.com")
#
#   # Full port range (slow)
#   results = scan_target("target.com", 1:65535)
#
# ============================================================================

module PortScanner

using Sockets, Dates, JSON
using Base.Threads

# ScopeValidator is loaded before this module in ClawRunner.
# Use @eval to get access to Main.ScopeValidator functions

export scan_target, scan_common_ports, scan_service_version, aggressive_scan
export ScanResult, run_claw

struct ScanResult
    host::String
    port::Int
    state::Symbol
    service::String
    version::String
    banner::String
    response_time_ms::Float64
end

# Common port mappings for quick identification
const COMMON_PORTS = Dict(
    21 => "ftp", 22 => "ssh", 23 => "telnet", 25 => "smtp",
    53 => "dns", 80 => "http", 110 => "pop3", 143 => "imap",
    443 => "https", 445 => "smb", 3306 => "mysql", 3389 => "rdp",
    5432 => "postgresql", 5900 => "vnc", 8080 => "http-proxy",
    8443 => "https-alt", 9200 => "elasticsearch", 27017 => "mongodb"
)

# Common ports for quick scanning
const TOP_PORTS = [21, 22, 23, 25, 53, 80, 110, 143, 443, 445, 
                   3306, 3389, 5432, 5900, 8080, 8443]

"""
    scan_target(host, ports; timeout=2.0, max_concurrent=50)

Fast TCP port scanner with async I/O.

# Arguments
- `host::String`: Target hostname or IP
- `ports`: Vector of ports or range to scan
- `timeout::Float64`: Connection timeout in seconds (default: 2.0)
- `max_concurrent::Int`: Maximum concurrent connections (default: 50)

# Returns
- `Vector{ScanResult}`: Results for open/filtered ports

# Example
```julia
results = scan_target("scanme.nmap.org", [22, 80, 443])
for r in results
    println("Port (r.port): (r.service) - (r.version)")
end
```
"""
function scan_target(host::String, ports; timeout::Float64=2.0, max_concurrent::Int=50)
    results = ScanResult[]
    
    # Validate target scope before scanning
    result = Main.ScopeValidator.validate_target(host)
    if !result.allowed
        @error "[PortScanner] Target blocked by scope validation: $(result.reason)"
        return results
    end
    
    # Resolve hostname (already validated)
    ip = try
        getaddrinfo(host)
    catch e
        @warn "Failed to resolve $host: $e"
        return results
    end
    
    # Convert ports to vector
    port_list = ports isa AbstractRange ? collect(ports) : ports
    
    println("[*] Scanning $host ($(length(port_list)) ports)...")
    
    # Process in chunks to control concurrency
    for chunk in Iterators.partition(port_list, max_concurrent)
        chunk_tasks = map(chunk) do port
            @async scan_port_async(host, ip, port, timeout)
        end
        
        chunk_results = fetch.(chunk_tasks)
        for result in chunk_results
            if result !== nothing && result.state == :open
                push!(results, result)
                println("  [OPEN] $(result.host):$(result.port) - $(result.service)")
            end
        end
    end
    
    println("[*] Scan complete: $(length(results)) open ports found")
    return results
end

"""
    scan_common_ports(host; timeout=2.0)

Quick scan of most common service ports.
"""
function scan_common_ports(host::String; timeout::Float64=2.0)
    return scan_target(host, TOP_PORTS; timeout=timeout)
end

"""
    aggressive_scan(targets; top_ports=true, timeout=2.0)

Comprehensive scan with service detection.
"""
function aggressive_scan(targets::Vector{String}; top_ports::Bool=true, timeout::Float64=2.0)
    ports = top_ports ? TOP_PORTS : collect(1:1000)
    
    all_results = ScanResult[]
    for target in targets
        println("\n[+] Scanning target: $target")
        results = scan_target(target, ports; timeout=timeout)
        append!(all_results, results)
        
        # Version detection on found services
        for result in results
            if result.port in [22, 80, 443, 21, 25]
                ver = scan_service_version(target, result.port; timeout=timeout)
                if !isempty(ver)
                    println("  [VERSION] $(result.port): $ver")
                end
            end
        end
    end
    
    return all_results
end

# Internal async scanner
function scan_port_async(host::String, ip, port::Int, timeout::Float64)
    t0 = time()
    
    try
        sock = TCPSocket()
        
        # Set timeout
        sock.lock = Base.Threads.ReentrantLock()
        
        # Attempt connection
        connect(sock, ip, port)
        elapsed = (time() - t0) * 1000
        
        # Grab banner
        banner = ""
        try
            # Send probe based on service
            probe = get_probe_string(port)
            if !isempty(probe)
                write(sock, probe)
            end
            
            # Read response
            sleep(0.1)
            banner = String(readavailable(sock))
        catch
        end
        
        close(sock)
        
        # Identify service
        service, version = fingerprint_service(banner, port)
        
        return ScanResult(
            host, port, :open, service, version, banner, elapsed
        )
        
    catch e
        # Connection failed or timeout
        return ScanResult(host, port, :closed, "", "", "", 0.0)
    end
end

"""
    scan_service_version(host, port; timeout=2.0)

Deep service version detection with protocol-specific probes.
"""
function scan_service_version(host::String, port::Int; timeout::Float64=2.0)
    # Validate target scope before scanning
    result = validate_target(host)
    if !result.allowed
        @error "[PortScanner] Target blocked by scope validation: $(result.reason)"
        return ""
    end
    
    try
        ip = getaddrinfo(host)
        sock = TCPSocket()
        connect(sock, ip, port)
        
        # Send service-specific probe
        probe = get_deep_probe(port)
        if !isempty(probe)
            write(sock, probe)
        end
        
        # Read with timeout
        sleep(0.5)
        response = String(readavailable(sock))
        close(sock)
        
        # Extract version from banner
        return extract_version(response, port)
        
    catch e
        return ""
    end
end

# Get basic probe string for initial banner grab
function get_probe_string(port::Int)::String
    port in [80, 8080, 443, 8443] && return "HEAD / HTTP/1.0\r\n\r\n"
    port == 21 && return ""
    port == 22 && return ""
    port == 25 && return "HELO test\r\n"
    return ""
end

# Get deep probe for version detection
function get_deep_probe(port::Int)::String
    port in [80, 8080] && return "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
    port in [443, 8443] && return "\x16\x03\x01\x00\x5e\x01\x00\x00\x5a\x03\x03" # TLS ClientHello fragment
    port == 22 && return "SSH-2.0-OpenSSH_8.0\r\n"
    return ""
end

# Fingerprint service from banner
function fingerprint_service(banner::String, port::Int)::Tuple{String, String}
    # Check common ports first
    if haskey(COMMON_PORTS, port)
        service = COMMON_PORTS[port]
    else
        service = "unknown"
    end
    
    version = "unknown"
    
    # SSH detection
    ssh_regex = r"^SSH-([0-9.]+)-(.+)"
    if occursin(ssh_regex, banner)
        m = match(ssh_regex, banner)
        if m !== nothing
            service = "ssh"
            version = string(m.captures[2])
        end
    end
    
    # HTTP/HTTPS detection
    http_regex = r"HTTP/([0-9.]+)"
    if occursin(http_regex, banner)
        service = occursin("443", string(port)) ? "https" : "http"
        m = match(r"Server:\s*(.+?)[\r\n]", banner)
        if m !== nothing
            version = string(m.captures[1])
        end
    end
    
    # FTP detection
    ftp_regex = r"^220[- ].*FTP"
    if occursin(ftp_regex, banner) || occursin(r"^220[- ].*ftp", lowercase(banner))
        service = "ftp"
        m = match(r"^220[- ](.+)[\r\n]", banner)
        if m !== nothing
            version = string(m.captures[1])
        end
    end
    
    # SMTP detection
    smtp_regex = r"^220[- ].*SMTP"
    if occursin(smtp_regex, banner) || occursin(r"^220[- ].*smtp", lowercase(banner))
        service = "smtp"
    end
    
    return service, version
end

# Extract version string from response
function extract_version(response::String, port::Int)::String
    # SSH version
    m = match(r"SSH-([0-9.]+)-(.+)", response)
    m !== nothing && return "SSH $(m.captures[1]) - $(m.captures[2])"
    
    # HTTP Server header
    m = match(r"Server:\s*(.+?)[\r\n]", response)
    m !== nothing && return string(m.captures[1])
    
    # Generic banner
    m = match(r"^[0-9]+[- ](.+)[\r\n]", response)
    m !== nothing && return string(m.captures[1])
    
    return ""
end

# ============================================================================
# OpenClaw Interface - run_claw() entry point for ITHERIS integration
# ============================================================================

"""
    run_claw(task, token)

Standard Claw entry point called by ClawRunner.jl.

# Task Parameters
- `target` (required): Hostname or IP to scan
- `ports`: Port list or "common", "full", or "top100"
- `timeout`: Connection timeout in seconds (default: 2.0)
- `aggressive`: Enable version detection (default: false)

# Example Task
```julia
task = Dict(
    :target => "scanme.nmap.org",
    :ports => [22, 80, 443],
    :timeout => 2.0,
    :aggressive => true
)
```
"""
function run_claw(task, token)
    target = get(task, :target, get(task, "target", ""))
    isempty(target) && error("PortScanner requires task.target")
    
    # Parse ports parameter
    ports_param = get(task, :ports, get(task, "ports", "common"))
    ports = if ports_param isa AbstractVector
        ports_param
    elseif ports_param == "common" || ports_param == "top"
        TOP_PORTS
    elseif ports_param == "full"
        1:65535
    elseif ports_param == "top100"
        [21, 22, 23, 25, 53, 80, 110, 111, 135, 139, 143, 443, 445, 
         993, 995, 1723, 3306, 3389, 5900, 8080]
    else
        TOP_PORTS
    end
    
    timeout = get(task, :timeout, get(task, "timeout", 2.0))
    aggressive = get(task, :aggressive, get(task, "aggressive", false))
    
    # Execute scan
    if aggressive
        results = aggressive_scan([target]; top_ports=(ports isa AbstractVector), timeout=timeout)
    else
        results = scan_target(target, ports; timeout=timeout)
    end
    
    # Format output
    return Dict{String,Any}(
        "target" => target,
        "ports_scanned" => length(ports),
        "open_ports" => [r.port for r in results if r.state == :open],
        "services" => [Dict(
            "port" => r.port,
            "service" => r.service,
            "version" => r.version,
            "banner" => r.banner[1:min(100, end)]
        ) for r in results],
        "count" => length(results),
        "scan_time" => Dates.now()
    )
end

end # module PortScanner
