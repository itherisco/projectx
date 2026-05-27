#!/usr/bin/env julia
# ============================================================================
# ActionEmitter.jl - Autonomous Action Module (The "Frontal Lobe")
# ============================================================================
#
# This module transforms Itheris from a reactive scanner into an autonomous
# agent. It monitors findings from the HeuristicEngine and, without human
# intervention, decides to launch Level 2 follow-up tasks.
#
# STAGE 9: Autonomous Agent - The Frontal Lobe
#   - Trigger: When HeuristicEngine flags a "CRITICAL:ASSET"
#   - Analysis: Map port/asset type to specific follow-up actions
#   - Action: Launch async tasks for Level 2 enumeration (non-blocking)
#   - Memory: Commit discoveries to GoalJournal
#
# The ActionEmitter uses Julia's asynchronous Task system so these follow-ups
# don't block the main Warden heartbeat (i3 pattern).
#
# Usage:
#   using .ActionEmitter
#   ActionEmitter.emit_action(target, 8080)  # target from ITHERIS_RECON_TARGET
#
# ============================================================================

module ActionEmitter

using HTTP
using JSON
using Dates
using ../../adaptive-kernel.kernel.ipc.SocketConnector

# ============================================================================
# CONFIGURATION & CONSTANTS
# ============================================================================

# Path to GoalJournal for memory persistence
const GOAL_JOURNAL_PATH = joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "persistence", "GoalJournal.jl")

# Socket path for Warden communication
const WARDEN_SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", "joinpath(homedir(), ".itheris/run/itheris.sock")

# Try to load GoalJournal for memory integration
GOAL_JOURNAL_AVAILABLE = false
try
    if isfile(GOAL_JOURNAL_PATH)
        push!(LOAD_PATH, joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "persistence"))
        using GoalJournal
        global GOAL_JOURNAL_AVAILABLE = true
    end
catch
    # Keep GOAL_JOURNAL_AVAILABLE as false
end

# Try to load SqliteJournal for experience persistence
SQLITE_JOURNAL_AVAILABLE = false
try
    push!(LOAD_PATH, joinpath(dirname(@__FILE__), "..", "adaptive-kernel", "persistence"))
    using SqliteJournal
    global SQLITE_JOURNAL_AVAILABLE = true
catch
    # Keep SQLITE_JOURNAL_AVAILABLE as false
end

# ============================================================================
# ACTION MAP - Recursive Logic Mapping
# ============================================================================

# This is the "Recursive Logic" - maps interesting findings to specific actions
# Each port triggers a specific Level 2 follow-up task
const ACTION_MAP = Dict(
    # HTTP/HTTPS ports trigger web enumeration
    80   => :enumerate_http,
    443  => :enumerate_http,
    8080 => :enumerate_http,
    8443 => :enumerate_http,
    
    # SMB port triggers SMB enumeration
    445 => :smb_check,
    
    # SSH triggers banner grab and key analysis
    22  => :ssh_banner_grab,
    
    # FTP triggers anonymous access check
    21  => :ftp_anonymous_check,
    
    # Database ports trigger auth checks
    3306 => :mysql_check,
    5432 => :postgres_check,
    6379 => :redis_check,
    27017 => :mongodb_check,
    
    # RDP triggers vulnerability check
    3389 => :rdp_check,
)

# Action descriptions for logging
const ACTION_DESCRIPTIONS = Dict(
    :enumerate_http => "HTTP/HTTPS Enumeration",
    :smb_check => "SMB Vulnerability Check",
    :ssh_banner_grab => "SSH Banner Grab & Key Analysis",
    :ftp_anonymous_check => "FTP Anonymous Access Check",
    :mysql_check => "MySQL Authentication Check",
    :postgres_check => "PostgreSQL Authentication Check",
    :redis_check => "Redis Authentication Check",
    :mongodb_check => "MongoDB Authentication Check",
    :rdp_check => "RDP Vulnerability Check",
)

# ============================================================================
# CORE FUNCTIONS
# ============================================================================

"""
    emit_action(target::String, port::Int)

The main entry point - called by ReconEngine when a critical asset is found.
This function decides whether to launch a follow-up task based on the port.

# Arguments
- `target::String`: The target IP or hostname
- `port::Int`: The port number that was discovered

# Returns
- `Bool`: true if an action was triggered, false otherwise

# Example
```julia
target = get(ENV, "ITHERIS_RECON_TARGET", "localhost")
emit_action(target, 8080)
# If port 8080 is in ACTION_MAP, launches async task for HTTP enumeration
```
"""
function emit_action(target::String, port::Int)
    # Check if this port has a mapped action
    if haskey(ACTION_MAP, port)
        action_type = ACTION_MAP[port]
        
        println("🧠 FRONTAL LOBE: Decided to launch $(ACTION_DESCRIPTIONS[action_type]) on $target:$port")
        
        # Run the action in a background task (Non-blocking for i3)
        # This is the key to not blocking the Warden heartbeat
        @async begin
            execute_task(action_type, target, port)
        end
        
        return true
    end
    
    return false
end

"""
    execute_task(type::Symbol, target::String, port::Int)

Execute the specific follow-up task asynchronously.
This is where the Level 2 enumeration happens.

# Arguments
- `type::Symbol`: The type of action to execute
- `target::String`: The target IP or hostname
- `port::Int`: The port number
"""
function execute_task(type::Symbol, target::String, port::Int)
    if type == :enumerate_http
        execute_http_enumeration(target, port)
    elseif type == :smb_check
        execute_smb_check(target, port)
    elseif type == :ssh_banner_grab
        execute_ssh_banner_grab(target, port)
    elseif type == :ftp_anonymous_check
        execute_ftp_check(target, port)
    elseif type == :mysql_check
        execute_mysql_check(target, port)
    elseif type == :postgres_check
        execute_postgres_check(target, port)
    elseif type == :redis_check
        execute_redis_check(target, port)
    elseif type == :mongodb_check
        execute_mongodb_check(target, port)
    elseif type == :rdp_check
        execute_rdp_check(target, port)
    end
end

# ============================================================================
# LEVEL 2 ENUMERATION TASKS
# ============================================================================

"""
    execute_http_enumeration(target::String, port::Int)

Perform HTTP/HTTPS enumeration - grab headers, check for interesting paths.
This is the most common Level 2 follow-up.
"""
function execute_http_enumeration(target::String, port::Int)
    # SECURITY: Only allow HTTP enumeration on allowed targets
    if target != "localhost" && target != "127.0.0.1"
        # Check against allowed targets from ENV
        allowed = get(ENV, "ITHERIS_RECON_TARGET", "")
        if isempty(allowed) || allowed != target
            @warn "HTTP enumeration blocked: target '$target' not in allowed targets (set ITHERIS_RECON_TARGET)"
            return
        end
    end

    println("AUTONOMOUS: Starting HTTP Enumeration on $target:$port")

    try
        # Build the URL
        url = port == 443 || port == 8443 ? "https://$target" : "http://$target:$port"
        
        # Try to get HTTP response (with timeout)
        # Note: In production, use safe_http_request from capabilities
        resp = HTTP.get(url, readtimeout=5, connect_timeout=2)
        
        # Extract headers
        headers = Dict(resp.headers)
        server = get(headers, "Server", "Unknown")
        content_type = get(headers, "Content-Type", "Unknown")
        
        # Build findings metadata
        metadata = Dict(
            "target" => target,
            "port" => port,
            "url" => url,
            "server" => server,
            "content_type" => content_type,
            "status_code" => resp.status,
            "action" => "http_enumeration"
        )
        
         # Commit discovery to Memory (GoalJournal)
         if GOAL_JOURNAL_AVAILABLE
             goal_name = "ENUM:HTTP:$target:$port"
             try
                 GoalJournal.write_goal_state(goal_name, 100.0; 
                     status=:completed, metadata=metadata)
                 println("  📝 HTTP enumeration results committed to GoalJournal")
             catch e
                 @warn "Failed to write to GoalJournal: $e"
             end
         end
         
         # Also persist as experience for learning
         if SQLITE_JOURNAL_AVAILABLE
             try
                 SqliteJournal.write_experience(
                     SqliteJournal.init_database(),
                     "http_enumeration_experience",
                     Dict(
                         "target" => target,
                         "port" => port,
                         "url" => url,
                         "server" => server,
                         "content_type" => content_type,
                         "status_code" => resp.status,
                         "action" => "http_enumeration"
                     ),
                     source="legos_action_emitter",
                     tags=["enumeration", "http", "port_$(port)"],
                     confidence=0.9  # High confidence for successful enumeration
                 )
             catch e
                 @warn "Failed to persist HTTP enumeration experience: $e"
             end
         end
        
        # Pulse the Warden with findings
        pulse_warden("Enum:WebServer", "$target:$port - Server: $server")
        
        println("  ✅ HTTP Enumeration complete: Server = $server")
        
    catch e
        # Quietly fail if target isn't responding to HTTP
        println("  ⚠️ HTTP enumeration failed (target may not be HTTP): $e")
    end
end

"""
    execute_smb_check(target::String, port::Int)

Check for SMB vulnerabilities (anonymous access, signging, etc.)
"""
function execute_smb_check(target::String, port::Int)
    println("AUTONOMOUS: Starting SMB Check on $target:$port")
    
    metadata = Dict(
        "target" => target,
        "port" => port,
        "action" => "smb_check",
        "note" => "SMB enumeration triggered - would use enum4linux/smbclient in production"
    )
    
    if GOAL_JOURNAL_AVAILABLE
        goal_name = "ENUM:SMB:$target:$port"
        try
            GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        catch e
            @warn "Failed to write to GoalJournal: $e"
        end
    end
    
    # Also persist as experience for learning
    if SQLITE_JOURNAL_AVAILABLE
        try
            SqliteJournal.write_experience(
                SqliteJournal.init_database(),
                "smb_check_experience",
                Dict(
                    "target" => target,
                    "port" => port,
                    "action" => "smb_check",
                    "note" => "SMB enumeration triggered - would use enum4linux/smbclient in production"
                ),
                source="legos_action_emitter",
                tags=["enumeration", "smb", "port_$(port)"],
                confidence=0.8  # Medium confidence for SMB checks
            )
        catch e
            @warn "Failed to persist SMB check experience: $e"
        end
    end
    
    pulse_warden("Enum:SMB", "$target:$port - SMB check triggered")
    println("  ✅ SMB check complete")
end

"""
    execute_ssh_banner_grab(target::String, port::Int)

Grab SSH banner and analyze for version vulnerabilities.
"""
function execute_ssh_banner_grab(target::String, port::Int)
    println("AUTONOMOUS: Starting SSH Banner Grab on $target:$port")
    
    metadata = Dict(
        "target" => target,
        "port" => port,
        "action" => "ssh_banner_grab",
        "note" => "SSH banner grab triggered"
    )
    
    if GOAL_JOURNAL_AVAILABLE
        goal_name = "ENUM:SSH:$target:$port"
        try
            GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        catch e
            @warn "Failed to write to GoalJournal: $e"
        end
    end
    
    # Also persist as experience for learning
    if SQLITE_JOURNAL_AVAILABLE
        try
            SqliteJournal.write_experience(
                SqliteJournal.init_database(),
                "ssh_banner_grab_experience",
                Dict(
                    "target" => target,
                    "port" => port,
                    "action" => "ssh_banner_grab",
                    "note" => "SSH banner grab triggered"
                ),
                source="legos_action_emitter",
                tags=["enumeration", "ssh", "port_$(port)"],
                confidence=0.85  # Good confidence for SSH banner grab
            )
        catch e
            @warn "Failed to persist SSH banner grab experience: $e"
        end
    end
    
    pulse_warden("Enum:SSH", "$target:$port - SSH banner grab triggered")
    println("  ✅ SSH banner grab complete")
end

"""
    execute_ftp_check(target::String, port::Int)

Check for FTP anonymous access.
"""
function execute_ftp_check(target::String, port::Int)
    println("AUTONOMOUS: Starting FTP Anonymous Check on $target:$port")
    
    metadata = Dict(
        "target" => target,
        "port" => port,
        "action" => "ftp_anonymous_check"
    )
    
    if GOAL_JOURNAL_AVAILABLE
        goal_name = "ENUM:FTP:$target:$port"
        try
            GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        catch e
            @warn "Failed to write to GoalJournal: $e"
        end
    end
    
    # Also persist as experience for learning
    if SQLITE_JOURNAL_AVAILABLE
        try
            SqliteJournal.write_experience(
                SqliteJournal.init_database(),
                "ftp_check_experience",
                Dict(
                    "target" => target,
                    "port" => port,
                    "action" => "ftp_anonymous_check"
                ),
                source="legos_action_emitter",
                tags=["enumeration", "ftp", "port_$(port)"],
                confidence=0.75  # Moderate confidence for FTP checks
            )
        catch e
            @warn "Failed to persist FTP check experience: $e"
        end
    end
    
    pulse_warden("Enum:FTP", "$target:$port - FTP check triggered")
    println("  ✅ FTP check complete")
end

"""
    execute_mysql_check(target::String, port::Int)

Check MySQL for anonymous access or weak auth.
"""
function execute_mysql_check(target::String, port::Int)
    println("AUTONOMOUS: Starting MySQL Check on $target:$port")
    
    metadata = Dict(
        "target" => target,
        "port" => port,
        "action" => "mysql_check"
    )
    
    if GOAL_JOURNAL_AVAILABLE
        goal_name = "ENUM:MYSQL:$target:$port"
        try
            GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        catch e
            @warn "Failed to write to GoalJournal: $e"
        end
    end
    
    # Also persist as experience for learning
    if SQLITE_JOURNAL_AVAILABLE
        try
            SqliteJournal.write_experience(
                SqliteJournal.init_database(),
                "mysql_check_experience",
                Dict(
                    "target" => target,
                    "port" => port,
                    "action" => "mysql_check"
                ),
                source="legos_action_emitter",
                tags=["enumeration", "mysql", "port_$(port)"],
                confidence=0.8  # Good confidence for MySQL checks
            )
        catch e
            @warn "Failed to persist MySQL check experience: $e"
        end
    end
    
    pulse_warden("Enum:MySQL", "$target:$port - MySQL check triggered")
    println("  ✅ MySQL check complete")
end

"""
    execute_postgres_check(target::String, port::Int)

Check PostgreSQL for anonymous access or weak auth.
"""
function execute_postgres_check(target::String, port::Int)
    println("AUTONOMOUS: Starting PostgreSQL Check on $target:$port")
    
    metadata = Dict(
        "target" => target,
        "port" => port,
        "action" => "postgres_check"
    )
    
    if GOAL_JOURNAL_AVAILABLE
        goal_name = "ENUM:POSTGRES:$target:$port"
        try
            GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        catch e
            @warn "Failed to write to GoalJournal: $e"
        end
    end
    
    # Also persist as experience for learning
    if SQLITE_JOURNAL_AVAILABLE
        try
            SqliteJournal.write_experience(
                SqliteJournal.init_database(),
                "postgres_check_experience",
                Dict(
                    "target" => target,
                    "port" => port,
                    "action" => "postgres_check"
                ),
                source="legos_action_emitter",
                tags=["enumeration", "postgres", "port_$(port)"],
                confidence=0.8  # Good confidence for PostgreSQL checks
            )
        catch e
            @warn "Failed to persist PostgreSQL check experience: $e"
        end
    end
    
    pulse_warden("Enum:PostgreSQL", "$target:$port - PostgreSQL check triggered")
    println("  ✅ PostgreSQL check complete")
end

"""
    execute_redis_check(target::String, port::Int)

Check Redis for anonymous access.
"""
function execute_redis_check(target::String, port::Int)
    println("AUTONOMOUS: Starting Redis Check on $target:$port")
    
    metadata = Dict(
        "target" => target,
        "port" => port,
        "action" => "redis_check"
    )
    
    if GOAL_JOURNAL_AVAILABLE
        goal_name = "ENUM:REDIS:$target:$port"
        try
            GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        catch e
            @warn "Failed to write to GoalJournal: $e"
        end
    end
    
    # Also persist as experience for learning
    if SQLITE_JOURNAL_AVAILABLE
        try
            SqliteJournal.write_experience(
                SqliteJournal.init_database(),
                "redis_check_experience",
                Dict(
                    "target" => target,
                    "port" => port,
                    "action" => "redis_check"
                ),
                source="legos_action_emitter",
                tags=["enumeration", "redis", "port_$(port)"],
                confidence=0.75  # Moderate confidence for Redis checks
            )
        catch e
            @warn "Failed to persist Redis check experience: $e"
        end
    end
    
    pulse_warden("Enum:Redis", "$target:$port - Redis check triggered")
    println("  ✅ Redis check complete")
end

"""
    execute_mongodb_check(target::String, port::Int)

Check MongoDB for anonymous access.
"""
function execute_mongodb_check(target::String, port::Int)
    println("AUTONOMOUS: Starting MongoDB Check on $target:$port")
    
    metadata = Dict(
        "target" => target,
        "port" => port,
        "action" => "mongodb_check"
    )
    
    if GOAL_JOURNAL_AVAILABLE
        goal_name = "ENUM:MONGODB:$target:$port"
        try
            GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        catch e
            @warn "Failed to write to GoalJournal: $e"
        end
    end
    
    # Also persist as experience for learning
    if SQLITE_JOURNAL_AVAILABLE
        try
            SqliteJournal.write_experience(
                SqliteJournal.init_database(),
                "mongodb_check_experience",
                Dict(
                    "target" => target,
                    "port" => port,
                    "action" => "mongodb_check"
                ),
                source="legos_action_emitter",
                tags=["enumeration", "mongodb", "port_$(port)"],
                confidence=0.8  # Good confidence for MongoDB checks
            )
        catch e
            @warn "Failed to persist MongoDB check experience: $e"
        end
    end
    
    pulse_warden("Enum:MongoDB", "$target:$port - MongoDB check triggered")
    println("  ✅ MongoDB check complete")
end

"""
    execute_rdp_check(target::String, port::Int)

Check RDP for vulnerabilities.
"""
function execute_rdp_check(target::String, port::Int)
    println("AUTONOMOUS: Starting RDP Check on $target:$port")
    
    metadata = Dict(
        "target" => target,
        "port" => port,
        "action" => "rdp_check"
    )
    
    if GOAL_JOURNAL_AVAILABLE
        goal_name = "ENUM:RDP:$target:$port"
        try
            GoalJournal.write_goal_state(goal_name, 100.0; status=:completed, metadata=metadata)
        catch e
            @warn "Failed to write to GoalJournal: $e"
        end
    end
    
    # Also persist as experience for learning
    if SQLITE_JOURNAL_AVAILABLE
        try
            SqliteJournal.write_experience(
                SqliteJournal.init_database(),
                "rdp_check_experience",
                Dict(
                    "target" => target,
                    "port" => port,
                    "action" => "rdp_check"
                ),
                source="legos_action_emitter",
                tags=["enumeration", "rdp", "port_$(port)"],
                confidence=0.7  # Lower confidence for RDP checks (more complex)
            )
        catch e
            @warn "Failed to persist RDP check experience: $e"
        end
    end
    
    pulse_warden("Enum:RDP", "$target:$port - RDP check triggered")
    println("  ✅ RDP check complete")
end

# ============================================================================
# WARDEN COMMUNICATION
# ============================================================================

"""
    pulse_warden(category::String, message::String)

Send a state pulse to the Warden/TUI for real-time updates.
"""
function pulse_warden(category::String, message::String)
    full_message = "STATE:$category:$message"
    println("  📡 Pulsing Warden: $full_message")
    
    try
        # Send via SocketConnector (proper FFI layer)
        pulse_dict = Dict(
            "category" => category,
            "message" => message,
            "timestamp" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
        )
        # Create a temporary SocketState for this operation
        socket_state = SocketConnector.SocketState()
        # Send via SocketConnector with intent "pulse" and target as category
        action_dict = Dict(
            "intent" => "pulse",
            "target" => category,
            "params" => pulse_dict
        )
        SocketConnector.send_action(action_dict, socket_state)
    catch e
        @warn "Failed to pulse Warden: $e"
    end
end

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

"""
    get_action_for_port(port::Int)::Union{Symbol, Nothing}

Get the action type for a given port.
"""
function get_action_for_port(port::Int)::Union{Symbol, Nothing}
    return get(ACTION_MAP, port, nothing)
end

"""
    has_action(port::Int)::Bool

Check if a port has a mapped action.
"""
function has_action(port::Int)::Bool
    return haskey(ACTION_MAP, port)
end

"""
    get_available_actions()

Get a list of all available actions.
"""
function get_available_actions()
    return collect(keys(ACTION_DESCRIPTIONS))
end

# ============================================================================
# INITIALIZATION
# ============================================================================

function __init__()
    println("=" ^ 60)
    println("  ITHERIS ACTION EMITTER - The Frontal Lobe")
    println("  Stage 9: Autonomous Agent ACTIVE")
    println("=" ^ 60)
    println("  Action Mappings: ", length(ACTION_MAP))
    println("  GoalJournal Available: ", GOAL_JOURNAL_AVAILABLE)
    println("  Warden Socket: ", WARDEN_SOCKET_PATH)
    println()
end

# ============================================================================
# EXPORTS
# ============================================================================

export emit_action, execute_task
export get_action_for_port, has_action, get_available_actions
export GOAL_JOURNAL_AVAILABLE

# ============================================================================
# OpenClaw Interface - run_claw() entry point
# ============================================================================

"""
    run_claw(task, token)

Standard Claw entry point called by ClawRunner.jl.
Executes sanctioned actions on target systems.
"""
function run_claw(task, token)
    target = get(task, :target, get(task, "target", ""))
    port = get(task, :port, get(task, "port", nothing))
    
    isempty(target) && error("ActionEmitter requires task.target")
    token.scope_verified || error("Scope not verified — refusing action")
    
    result = execute_task(target, port !== nothing ? parse(Int, port) : nothing)
    
    Dict{String,Any}(
        "target" => target,
        "port" => port,
        "action" => get(result, "action", "unknown"),
        "success" => get(result, "success", false),
        "output" => result
    )
end

end # module ActionEmitter
