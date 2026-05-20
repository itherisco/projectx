module IntrusionDetector

using Dates
using Sockets: IPAddr

export AttackSignature, DetectionResult, IntrusionScanResult
export load_signatures, scan_logs, detect_port_scan, detect_brute_force
export analyze_connection_patterns, get_detection_stats, reset_detections
export add_custom_signature, scan_for_signatures, is_hostile_ip

mutable struct AttackSignature
    name::String
    pattern::Regex
    severity::Float64
    description::String
end

mutable struct DetectionResult
    signature_name::String
    matched_line::String
    line_number::Int
    timestamp::DateTime
    file_path::String
    confidence::Float64
end

mutable struct HostileProfile
    ip::IPAddr
    attack_count::Int
    last_seen::DateTime
    attack_types::Vector{String}
end

mutable struct IntrusionScanner
    signatures::Vector{AttackSignature}
    detections::Vector{DetectionResult}
    hostile_hosts::Dict{IPAddr,HostileProfile}
    scan_count::Int
end

const DEFAULT_SIGNATURES = [
    AttackSignature("SQL Injection", r"(?i)(union\s+select|or\s+1\s*=\s*1|'.*or.*')", 0.9, 
                   "SQL injection attempt detected"),
    AttackSignature("XSS", r"(?i)(<script|javascript:|onerror\s*=|onload\s*=)", 0.8,
                   "Cross-site scripting attempt"),
    AttackSignature("Path Traversal", r"(\.\.\/|\.\.\\|%2e%2e%2f)", 0.85,
                   "Path traversal attack attempt"),
    AttackSignature("Command Injection", r"(;|\||&|`)(\s*)(cat|ls|wget|curl|bash|sh)\b", 0.95,
                   "Potential command injection"),
    AttackSignature("Brute Force", r"(?i)(login|auth|password).*fail(ed|ure)?", 0.7,
                   "Possible authentication failure"),
    AttackSignature("Port Scan", r"(?i)(nmap|masscan|scanning)", 0.6,
                   "Port scanning detected"),
    AttackSignature("Web Shell", r"(?i)(c99|r57|b374k|wso)\.php", 0.9,
                   "Web shell access attempt"),
    AttackSignature("Exploit Attempt", r"(?i)(exploit|payload|shellcode)", 0.85,
                   "Exploit framework detected")
]

const GLOBAL_SCANNER = IntrusionScanner(DEFAULT_SIGNATURES, DetectionResult[], 
                                         Dict{IPAddr, HostileProfile}(), 0)

function load_signatures(scanner::IntrusionScanner, signatures::Vector{AttackSignature})
    scanner.signatures = signatures
    return true
end

function load_signatures(signatures::Vector{AttackSignature})
    GLOBAL_SCANNER.signatures = signatures
    return true
end

function add_custom_signature(scanner::IntrusionScanner, sig::AttackSignature)
    push!(scanner.signatures, sig)
    return sig
end

function add_custom_signature(name::String, pattern::String, severity::Float64, 
                            description::String="")
    sig = AttackSignature(name, Regex(pattern, "i"), severity, description)
    return add_custom_signature(GLOBAL_SCANNER, sig)
end

function scan_for_signatures(scanner::IntrusionScanner, content::String, file_path::String="")
    results = DetectionResult[]
    lines = split(content, '\n')
    
    for (idx, line) in enumerate(lines)
        for sig in scanner.signatures
            if occursin(sig.pattern, line)
                result = DetectionResult(sig.name, line, idx, now(), file_path, sig.severity)
                push!(results, result)
                push!(scanner.detections, result)
                
                ip_match = match(r"(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})", line)
                if ip_match !== nothing
                    ip = parse(IPAddr, ip_match.captures[1])
                    if !haskey(scanner.hostile_hosts, ip)
                        scanner.hostile_hosts[ip] = HostileProfile(ip, 0, now(), String[])
                    end
                    profile = scanner.hostile_hosts[ip]
                    profile.attack_count += 1
                    profile.last_seen = now()
                    push!(profile.attack_types, sig.name)
                end
            end
        end
    end
    
    scanner.scan_count += 1
    return results
end

function scan_for_signatures(content::String, file_path::String="")
    return scan_for_signatures(GLOBAL_SCANNER, content, file_path)
end

function scan_logs(scanner::IntrusionScanner, log_path::String)
    if !isfile(log_path)
        return DetectionResult[]
    end
    
    content = read(log_path, String)
    return scan_for_signatures(scanner, content, log_path)
end

function scan_logs(log_path::String)
    return scan_logs(GLOBAL_SCANNER, log_path)
end

function is_hostile_ip(scanner::IntrusionScanner, ip::IPAddr)
    return haskey(scanner.hostile_hosts, ip)
end

function is_hostile_ip(ip::IPAddr)
    return is_hostile_ip(GLOBAL_SCANNER, ip)
end

function detect_port_scan(scanner::IntrusionScanner, connections::Vector)
    port_scans = Dict{IPAddr,Int}()
    
    for conn in connections
        if hasfield(typeof(conn), :remote_addr)
            ip = conn.remote_addr
            port_scans[ip] = get(port_scans, ip, 0) + 1
        end
    end
    
    scans = []
    for (ip, count) in port_scans
        if count > 20
            push!(scans, (ip, count))
            if !haskey(scanner.hostile_hosts, ip)
                scanner.hostile_hosts[ip] = HostileProfile(ip, 1, now(), ["Port Scan"])
            else
                scanner.hostile_hosts[ip].attack_count += 1
                push!(scanner.hostile_hosts[ip].attack_types, "Port Scan")
            end
        end
    end
    
    return scans
end

function detect_port_scan(connections::Vector)
    return detect_port_scan(GLOBAL_SCANNER, connections)
end

function detect_brute_force(scanner::IntrusionScanner, log_lines::Vector{String})
    failures = Dict{IPAddr,Int}()
    
    for line in log_lines
        if occursin(r"(?i)(fail|invalid|reject)", line)
            ip_match = match(r"(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})", line)
            if ip_match !== nothing
                ip = parse(IPAddr, ip_match.captures[1])
                failures[ip] = get(failures, ip, 0) + 1
            end
        end
    end
    
    bf_hosts = String[]
    for (ip, count) in failures
        if count >= 5
            push!(bf_hosts, "$ip: $count failed attempts")
            if !haskey(scanner.hostile_hosts, ip)
                scanner.hostile_hosts[ip] = HostileProfile(ip, count, now(), ["Brute Force"])
            else
                scanner.hostile_hosts[ip].attack_count += count
                push!(scanner.hostile_hosts[ip].attack_types, "Brute Force")
            end
        end
    end
    
    return bf_hosts
end

function detect_brute_force(log_lines::Vector{String})
    return detect_brute_force(GLOBAL_SCANNER, log_lines)
end

function analyze_connection_patterns(scanner::IntrusionScanner, connections)
    patterns = Dict{IPAddr,Int}()
    for conn in connections
        if hasfield(typeof(conn), :remote_addr)
            ip = conn.remote_addr
            patterns[ip] = get(patterns, ip, 0) + 1
        end
    end
    
    suspicious = [(ip, count) for (ip, count) in patterns if count > 50]
    return suspicious
end

function analyze_connection_patterns(connections)
    return analyze_connection_patterns(GLOBAL_SCANNER, connections)
end

function get_detection_stats(scanner::IntrusionScanner)
    return Dict{Symbol,Any}(
        :total_scans => scanner.scan_count,
        :total_detections => length(scanner.detections),
        :hostile_hosts => length(scanner.hostile_hosts),
        :signatures_loaded => length(scanner.signatures)
    )
end

function get_detection_stats()
    return get_detection_stats(GLOBAL_SCANNER)
end

function reset_detections(scanner::IntrusionScanner)
    empty!(scanner.detections)
    empty!(scanner.hostile_hosts)
    scanner.scan_count = 0
end

function reset_detections()
    reset_detections(GLOBAL_SCANNER)
end

end