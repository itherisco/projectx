#!/usr/bin/env julia
# ============================================================================
# EnumerationEmitter.jl - Autonomous HTTP Enumeration Cascade
# ============================================================================
#
# This module implements Stage 9: The "Enumeration Cascade" - Autonomous Action
# It watches HeuristicEngine outputs and autonomously spawns Level 2 enumeration
# tasks when HTTP/HTTPS services are discovered.
#
# The Workflow:
#   1. HeuristicEngine flags 192.168.1.100:80 as HIGH priority
#   2. EnumerationEmitter catches that flag and spawns Level 2 Task: "Enumerate HTTP"
#   3. Uses HTTP.jl to grab server headers and robots.txt
#   4. Writes findings back to GoalJournal as ENUMERATION memory
#
# This creates a Cascade: One manual API command results in autonomous unpacking
# of the target layer by layer.
#
# Usage:
#   using .EnumerationEmitter
#   check_and_enumerate("192.168.1.100", "80", "HTTP")
#   enumerate_http("example.com", 80)
#
# ============================================================================

module EnumerationEmitter

using HTTP
using JSON3
using Dates
using ..kernel.ipc.SocketConnector

# Try to include GoalJournal for ENUMERATION memory persistence
const GOAL_JOURNAL_PATH = joinpath(dirname(@__FILE__), "..", "persistence", "GoalJournal.jl")
const HEURISTIC_ENGINE_PATH = joinpath(dirname(@__FILE__), "..", "..", "legos", "HeuristicEngine.jl")

# Try to load GoalJournal
GOAL_JOURNAL_AVAILABLE = false
try
    if isfile(GOAL_JOURNAL_PATH)
        push!(LOAD_PATH, joinpath(dirname(@__FILE__), "..", "persistence"))
        using GoalJournal
        global GOAL_JOURNAL_AVAILABLE = true
    end
catch
end

# Try to load HeuristicEngine
HEURISTIC_ENGINE_AVAILABLE = false
try
    if isfile(HEURISTIC_ENGINE_PATH)
        push!(LOAD_PATH, joinpath(dirname(@__FILE__), "..", "..", "legos"))
        using HeuristicEngine
        global HEURISTIC_ENGINE_AVAILABLE = true
    end
catch
end

# ============================================================================
# CONSTANTS & CONFIGURATION
# ============================================================================

# HTTP timeout in seconds
const HTTP_TIMEOUT = 10

# Maximum body size to fetch (1MB)
const MAX_BODY_SIZE = 1024 * 1024

# const ACTION_SOCKET = "/home/badra/.itheris/run/itheris_actions.sock"  # No longer used - communication via SocketConnector

# ============================================================================
# CORE FUNCTIONS
# ============================================================================

"""
    check_and_enumerate(target::String, port::String, service::String; flow_token::Union{Dict, Nothing}=nothing)

Check if the discovered asset should trigger enumeration cascade and execute if needed.

# Arguments
- `target::String`: The target IP or hostname
- `port::String`: The port number as string
- `service::String`: The detected service name
- `flow_token::Union{Dict, Nothing}`: Optional flow token for security

# Returns
- `Dict`: Contains `enumeration_triggered::Bool`, `findings::Dict`

# Example
```julia
result = check_and_enumerate("192.168.1.100", "80", "HTTP")
```
"""
function check_and_enumerate(target::String, port::String, service::String; flow_token::Union{Dict, Nothing}=nothing)
    result = Dict{String, Any}(
        "target" => target,
        "port" => port,
        "service" => service,
        "enumeration_triggered" => false,
        "findings" => Dict()
    )
    
    # Check if this is an HTTP port
    port_int = tryparse(Int, port)
    if port_int === nothing
        return result
    end
    
    # Check if it's an HTTP port that should trigger enumeration
    if HEURISTIC_ENGINE_AVAILABLE
        if HeuristicEngine.is_http_port(port_int)
            @info "🎯 HTTP port detected: $target:$port - triggering enumeration cascade"
            
            # Execute enumeration
            findings = enumerate_http(target, port_int; flow_token=flow_token)
            result["enumeration_triggered"] = true
            result["findings"] = findings
            
            # Write to GoalJournal as ENUMERATION memory
            if GOAL_JOURNAL_AVAILABLE
                write_enumeration_memory(target, port, service, findings)
            end
        end
    else
        # Fallback: check against known HTTP ports
        if port_int in [80, 443, 8080, 8443]
            @info "🎯 HTTP port detected: $target:$port - triggering enumeration cascade"
            
            findings = enumerate_http(target, port_int; flow_token=flow_token)
            result["enumeration_triggered"] = true
            result["findings"] = findings
            
            if GOAL_JOURNAL_AVAILABLE
                write_enumeration_memory(target, port, service, findings)
            end
        end
    end
    
    return result
end

"""
    enumerate_http(target::String, port::Int; flow_token::Union{Dict, Nothing}=nothing)

Perform Level 2 HTTP enumeration on the target.
Fetches server headers and robots.txt.

# Arguments
- `target::String`: The target IP or hostname
- `port::Int`: The port number
- `flow_token::Union{Dict, Nothing}`: Optional flow token for security

# Returns
- `Dict`: Contains server_headers, robots_txt, and metadata

# Example
```julia
findings = enumerate_http("example.com", 80)
```
"""
function enumerate_http(target::String, port::Int; flow_token::Union{Dict, Nothing}=nothing)
    findings = Dict{String, Any}(
        "target" => target,
        "port" => port,
        "timestamp" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS"),
        "server_headers" => Dict(),
        "robots_txt" => "",
        "favicon" => "",
        "tech_stack" => String[],
        "errors" => String[]
    )
    
    # Determine protocol
    protocol = (port == 443 || port == 8443) ? "https" : "http"
    base_url = "$protocol://$target:$port"
    
    @info "🔍 Starting HTTP enumeration on $base_url"
    
    # 1. Fetch server headers
    headers_result = fetch_server_headers(base_url)
    merge!(findings, headers_result)
    
    # 2. Fetch robots.txt
    robots_result = fetch_robots_txt(base_url)
    if haskey(robots_result, "robots_txt")
        findings["robots_txt"] = robots_result["robots_txt"]
    end
    if haskey(robots_result, "errors")
        findings["errors"] = vcat(findings["errors"], robots_result["errors"])
    end
    
    # 3. Fetch favicon (for tech stack detection)
    favicon_result = fetch_favicon(base_url)
    if haskey(favicon_result, "favicon")
        findings["favicon"] = favicon_result["favicon"]
    end
    
    # 4. Analyze tech stack from headers
    findings["tech_stack"] = analyze_tech_stack(findings["server_headers"])
    
    # 5. Emit enumeration complete action
    emit_enumeration_action(target, port, findings; flow_token=flow_token)
    
    @info "✅ HTTP enumeration complete for $base_url"
    return findings
end

"""
    fetch_server_headers(url::String)::Dict

Fetch HTTP server headers from the target URL.

# Arguments
- `url::String`: The base URL to check

# Returns
- `Dict`: Contains server_headers or error information
"""
function fetch_server_headers(url::String)::Dict
    result = Dict{String, Any}(
        "server_headers" => Dict(),
        "errors" => String[]
    )
    
    try
        response = HTTP.request("HEAD", url; timeout=HTTP_TIMEOUT, redirect=false)
        
        # Extract headers
        for (key, value) in response.headers
            result["server_headers"][lowercase(key)] = string(value)
        end
        
        # Also try GET to get more headers (but don't read body)
        response = HTTP.request("GET", url; timeout=HTTP_TIMEOUT, readtimeout=1)
        for (key, value) in response.headers
            result["server_headers"][lowercase(key)] = string(value)
        end
        
        @info "📋 Server headers fetched from $url"
        
    catch e
        push!(result["errors"], "Failed to fetch headers: $(string(e))")
        @warn "Failed to fetch headers from $url: $e"
    end
    
    return result
end

"""
    fetch_robots_txt(url::String)::Dict

Fetch and parse robots.txt from the target.

# Arguments
- `url::String`: The base URL

# Returns
- `Dict`: Contains robots_txt content or error
"""
function fetch_robots_txt(url::String)::Dict
    result = Dict{String, Any}(
        "robots_txt" => "",
        "errors" => String[]
    )
    
    try
        robots_url = "$url/robots.txt"
        response = HTTP.get(robots_url; timeout=HTTP_TIMEOUT)
        
        if response.status == 200
            body = String(response.body)
            result["robots_txt"] = body
            
            # Parse interesting directives
            parse_robots_directives(body, result)
            
            @info "📄 robots.txt fetched from $robots_url"
        else
            push!(result["errors"], "robots.txt returned status $(response.status)")
        end
        
    catch e
        push!(result["errors"], "Failed to fetch robots.txt: $(string(e))")
    end
    
    return result
end

"""
    parse_robots_directives(content::String, result::Dict)

Parse robots.txt content for interesting paths and directives.
"""
function parse_robots_directives(content::String, result::Dict)
    # Extract disallowed paths
    disallowed = String[]
    for line in split(content, "\n")
        line = strip(lowercase(line))
        if startswith(line, "disallow:")
            path = strip(split(line, ":")[2])
            if !isempty(path)
                push!(disallowed, path)
            end
        end
    end
    
    if !isempty(disallowed)
        result["disallowed_paths"] = disallowed
    end
    
    # Extract sitemap
    if occursin("sitemap:", lowercase(content))
        for line in split(content, "\n")
            if startswith(lowercase(strip(line)), "sitemap:")
                result["sitemap"] = strip(split(line, ":")[2])
                break
            end
        end
    end
end

"""
    fetch_favicon(url::String)::Dict

Fetch favicon.ico for tech stack fingerprinting.

# Arguments
- `url::String`: The base URL

# Returns
- `Dict`: Contains favicon hash or error
"""
function fetch_favicon(url::String)::Dict
    result = Dict{String, Any}(
        "favicon" => "",
        "errors" => String[]
    )
    
    try
        favicon_url = "$url/favicon.ico"
        response = HTTP.get(favicon_url; timeout=HTTP_TIMEOUT)
        
        if response.status == 200
            # Calculate simple hash for fingerprinting
            body = response.body
            hash_val = hash(body)
            result["favicon"] = string(hash_val)
        end
        
    catch e
        # Favicon is optional, don't add to errors
    end
    
    return result
end

"""
    analyze_tech_stack(headers::Dict)::Vector{String}

Analyze server headers to identify technology stack.

# Arguments
- `headers::Dict`: Server headers dictionary

# Returns
- `Vector{String}`: List of detected technologies
"""
function analyze_tech_stack(headers::Dict)::Vector{String}
    tech_stack = String[]
    
    # Check server header
    server = get(headers, "server", "")
    if !isempty(server)
        push!(tech_stack, "server: $server")
        
        # Parse common server types
        lowercase_server = lowercase(server)
        if occursin("nginx", lowercase_server)
            push!(tech_stack, "nginx")
        elseif occursin("apache", lowercase_server)
            push!(tech_stack, "apache")
        elseif occursin("iis", lowercase_server)
            push!(tech_stack, "iis")
        elseif occursin("cloudflare", lowercase_server)
            push!(tech_stack, "cloudflare")
        end
    end
    
    # Check X-Powered-By
    powered_by = get(headers, "x-powered-by", "")
    if !isempty(powered_by)
        push!(tech_stack, "x-powered-by: $powered_by")
    end
    
    # Check X-AspNet-Version
    if haskey(headers, "x-aspnet-version")
        push!(tech_stack, "aspnet")
    end
    
    # Check for common frameworks
    for header in keys(headers)
        value = lowercase(headers[header])
        if occursin("laravel", value)
            push!(tech_stack, "laravel")
        elseif occursin("django", value)
            push!(tech_stack, "django")
        elseif occursin("express", value)
            push!(tech_stack, "express")
        elseif occursin("spring", value)
            push!(tech_stack, "spring")
        end
    end
    
    return tech_stack
end

"""
    write_enumeration_memory(target::String, port::String, service::String, findings::Dict)

Write enumeration findings to GoalJournal as ENUMERATION memory.

# Arguments
- `target::String`: The target
- `port::String`: The port
- `service::String`: The service
- `findings::Dict`: The enumeration findings
"""
function write_enumeration_memory(target::String, port::String, service::String, findings::Dict)
    try
        goal_name = "ENUMERATION:$(target):$(port)"
        
        metadata = Dict(
            "target" => target,
            "port" => port,
            "service" => service,
            "type" => "enumeration",
            "findings" => findings,
            "enumerated_at" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
        )
        
        GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        
        @info "📝 Enumeration memory written to GoalJournal: $goal_name"
        
    catch e
        @warn "Failed to write enumeration to GoalJournal: $e"
    end
end

"""
    emit_enumeration_action(target::String, port::Int, findings::Dict; flow_token::Union{Dict, Nothing}=nothing)

Emit enumeration complete action to the action socket.

# Arguments
- `target::String`: The target
- `port::Int`: The port
- `findings::Dict`: The findings
- `flow_token::Union{Dict, Nothing}`: Optional flow token
"""
function emit_enumeration_action(target::String, port::Int, findings::Dict; flow_token::Union{Dict, Nothing}=nothing)
    # Security check
    if flow_token === nothing
        @warn "🛑 [SECURITY] Attempted to emit enumeration without FlowToken - BLOCKED"
        return
    end
    
    try
        # Format payload for Warden SocketConnector
        # Following the pattern: {"intent": "string", "target": "string", "params": object}
        wardenaction = Dict(
            "intent" => "ENUMERATION_COMPLETE",
            "target" => "enumeration_emitter",
            "params" => Dict(
                "message" => "HTTP enumeration complete for $target:$port",
                "target" => target,
                "port" => port,
                "tech_stack" => get(findings, "tech_stack", []),
                "flow_token" => flow_token
            )
        )
        
        # Create a temporary SocketState for this operation
        socket_state = SocketConnector.SocketState()
        
        # Send via SocketConnector
        response = SocketConnector.send_action(wardenaction, socket_state)
        
        if get(response, "status", "error") == "sanctioned"
            @info "✅ Enumeration action emitted with FlowToken"
        else
            @warn "Failed to emit enumeration action: $(get(response, "error", "Unknown error"))"
        end
        
    catch e
        @warn "Failed to emit enumeration action: $e"
    end
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export 
    check_and_enumerate,
    enumerate_http,
    fetch_server_headers,
    fetch_robots_txt,
    fetch_favicon,
    analyze_tech_stack,
    write_enumeration_memory,
    GOAL_JOURNAL_AVAILABLE,
    HEURISTIC_ENGINE_AVAILABLE

# ============================================================================
# INITIALIZATION
# ============================================================================

function __init__()
    println("=" ^ 60)
    println("  ITHERIS ENUMERATION EMITTER - Stage 9 ACTIVE")
    println("  Autonomous HTTP Enumeration Cascade")
    println("=" ^ 60)
    println("  GoalJournal Available: ", GOAL_JOURNAL_AVAILABLE)
    println("  HeuristicEngine Available: ", HEURISTIC_ENGINE_AVAILABLE)
    println("  HTTP Ports Tracked: [80, 443, 8080, 8443]")
    println()
end

end # module EnumerationEmitter
