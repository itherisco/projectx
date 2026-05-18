# adaptive-kernel/startup_procedures.jl - Startup Procedures for ITHERIS
# ============================================================================
# Called at boot time to:
# - Load goal ledger from persistent storage
# - Initialize the reasoning gate
# - Set up capability registry
# - Verify IPC connection to Warden
#
# Usage:
#   julia --project=. startup_procedures.jl
# ============================================================================

module StartupProcedures

using Dates
using JSON3
using Logging

# ============================================================================
# Configuration
# ============================================================================

const PROJECT_ROOT = joinpath(dirname(@__DIR__))
const DATA_DIR = get(ENV, "ITHERIS_DATA_DIR", joinpath(homedir(), ".itheris"))
const MEMORY_DIR = joinpath(DATA_DIR, "memory")
const GOAL_LEDGER_DIR = joinpath(MEMORY_DIR, "goal_ledger")

const LOG_FILE = joinpath(DATA_DIR, "logs", "startup_$( Dates.format(now(), "Y-m-d_HMSS" )).log")

const DEFAULT_PROVIDER_MATRIX = Dict(
    "openai" => Dict(
        "env" => ["OPENAI_API_KEY"],
        "required_profiles" => ["stage", "prod"],
    ),
    "elevenlabs" => Dict(
        "env" => ["ELEVENLABS_API_KEY"],
        "required_profiles" => ["prod"],
    ),
)

# ============================================================================
# Logging Setup
# ============================================================================

function setup_logging()
    mkpath(joinpath(DATA_DIR, "logs"))
    logging_config = ConsoleLogger(stdout, Logging.Info)
    global_logger(logging_config)
    @info "Logging initialized"
end

# ============================================================================
# Goal Ledger Persistence
# ============================================================================

"""
    load_goal_ledger() -> Vector{Dict}

Load persisted goals from the goal ledger directory.
Returns vector of goal entry dictionaries.
"""
function load_goal_ledger()::Vector{Dict}
    if !isdir(GOAL_LEDGER_DIR)
        @warn "Goal ledger directory not found: $(GOAL_LEDGER_DIR)"
        return Dict[]
    end
    
    entries = Dict[]
    
    for file in readdir(GOAL_LEDGER_DIR, join=true)
        if endswith(file, ".json")
            try
                entry = JSON3.read(read(file, String), Dict)
                push!(entries, entry)
            catch e
                @warn "Failed to load goal entry: $(file) - $(e)"
            end
        end
    end
    
    @info "Loaded $(length(entries)) goal entries from ledger"
    return entries
end

"""
    get_last_goal() -> Union{Dict, Nothing}

Get the most recently reinforced goal.
"""
function get_last_goal()::Union{Dict, Nothing}
    entries = load_goal_ledger()
    
    if isempty(entries)
        return nothing
    end
    
    # Sort by last_reinforced (most recent first)
    sort!(entries, by=e -> get(e, :last_reinforced, ""), rev=true)
    return entries[1]
end

# ============================================================================
# Reasoning Gate Permission Matrix
# ============================================================================

"""
    load_permission_matrix() -> Dict

Load permission matrix from config or defaults.
"""
function load_permission_matrix()::Dict
    # Default high-risk actions that require kernel approval
    default_matrix = Dict(
        "sudo" => Dict(:risk => 0.95, :requires_approval => true),
        "rm" => Dict(:risk => 0.80, :requires_approval => true),
        "chmod" => Dict(:risk => 0.70, :requires_approval => true),
        "chown" => Dict(:risk => 0.75, :requires_approval => true),
        "kill" => Dict(:risk => 0.85, :requires_approval => true),
        "shutdown" => Dict(:risk => 0.99, :requires_approval => true),
        "reboot" => Dict(:risk => 0.95, :requires_approval => true),
        "systemctl" => Dict(:risk => 0.60, :requires_approval => true),
        "wget" => Dict(:risk => 0.30, :requires_approval => false),
        "curl" => Dict(:risk => 0.30, :requires_approval => false),
        "apt" => Dict(:risk => 0.50, :requires_approval => true),
        "pip" => Dict(:risk => 0.40, :requires_approval => false),
    )
    
    @info "Loaded permission matrix with $(length(default_matrix)) entries"
    return default_matrix
end

# ============================================================================
# Capability Registry Check
# ============================================================================

"""
    verify_capabilities() -> Bool

Verify that capability handlers are available.
"""
function verify_capabilities()::Bool
    capabilities = Set([
        "observe_cpu",
        "observe_filesystem",
        "observe_network",
        "write_file",
        "safe_shell",
        "safe_http_request",
        "list_processes",
        "garbage_collect",
        "optimize_disk",
        "log_status",
    ])

    registry_path = joinpath(PROJECT_ROOT, "adaptive-kernel", "registry", "capability_registry.json")
    discovered = Set{String}()
    if isfile(registry_path)
        try
            registry = JSON3.read(read(registry_path, String))
            for cap in get(registry, :capabilities, Any[])
                cap_id = String(get(cap, :id, ""))
                !isempty(cap_id) && push!(discovered, cap_id)
            end
        catch e
            @warn "Failed to parse capability registry" error=string(e)
        end
    else
        @warn "Capability registry not found" path=registry_path
    end

    available = 0
    missing = String[]
    for cap in capabilities
        if cap in discovered
            @info "  - $(cap): available"
            available += 1
        else
            push!(missing, cap)
            @warn "  - $(cap): missing from registry"
        end
    end

    @info "Verified $(available)/$(length(capabilities)) capabilities"
    return isempty(missing)
end

# ============================================================================
# IPC Connection Test
# ============================================================================

"""
    test_ipc_connection() -> Bool

Test IPC connection to Warden daemon.
"""
function test_ipc_connection()::Bool
    socket_path = get(ENV, "ITHERIS_SOCKET_PATH", "/run/itheris/itheris.sock")
    
    if !isfile(socket_path)
        @warn "IPC socket not found: $(socket_path)"
        return false
    end
    
    @info "IPC socket ready: $(socket_path)"
    return true
end

# ============================================================================
# Provider / API Readiness Validation
# ============================================================================

"""
    validate_provider_configuration(; profile=get(ENV, "ITHERIS_DEPLOYMENT_PROFILE", "dev")) -> Bool

Validate provider credentials/config for the active deployment profile.
Profiles:
- dev: credentials optional
- stage: OpenAI required
- prod: OpenAI and ElevenLabs required
"""
function validate_provider_configuration(; profile::String=get(ENV, "ITHERIS_DEPLOYMENT_PROFILE", "dev"))::Bool
    normalized_profile = lowercase(strip(profile))
    allowed_profiles = Set(["dev", "stage", "prod", "supernano"])
    if !(normalized_profile in allowed_profiles)
        @error "Invalid ITHERIS_DEPLOYMENT_PROFILE" profile=normalized_profile allowed=collect(allowed_profiles)
        return false
    end

    # Skip provider validation for supernano profile (local-only execution)
    if normalized_profile == "supernano"
        @info "Provider validation skipped for supernano profile (local-only execution)"
        return true
    end

    missing = String[]
    for (provider, cfg_any) in DEFAULT_PROVIDER_MATRIX
        cfg = Dict(cfg_any)
        required_profiles = Set(string.(get(cfg, "required_profiles", String[])))
        if normalized_profile in required_profiles
            for env_var in get(cfg, "env", String[])
                value = get(ENV, env_var, "")
                if isempty(strip(String(value)))
                    push!(missing, "$(provider):$(env_var)")
                end
            end
        end
    end

    if !isempty(missing)
        @error "Provider configuration validation failed" profile=normalized_profile missing=missing
        return false
    end

    @info "Provider configuration validated" profile=normalized_profile
    return true
end

# ============================================================================
# Main Startup Sequence
# ============================================================================

"""
    run_startup() -> Bool

Execute full startup sequence.
Returns true if successful.
"""
function run_startup()::Bool
    @info "=== ITHERIS Startup Procedures ==="
    @info "Timestamp: $(now())"
    @info "Data directory: $(DATA_DIR)"
    
    # Setup
    setup_logging()
    
    # Load goal state
    last_goal = get_last_goal()
    if last_goal !== nothing
        @info "Resuming goal: $(get(last_goal, :text, "unknown"))"
        @info "Last reinforced: $(get(last_goal, :last_reinforced, "unknown"))"
    else
        @info "No previous goals found"
    end
    
    # Load permission matrix
    permission_matrix = load_permission_matrix()
    
    # Verify capabilities
    verify_capabilities()
    
    # Test IPC
    ipc_ready = test_ipc_connection()
    provider_ready = validate_provider_configuration()
    
    @info "=== Startup Complete ==="
    @info "Goal ledger: $(GOAL_LEDGER_DIR)"
    @info "IPC ready: $(ipc_ready)"
    @info "Provider config ready: $(provider_ready)"

    return ipc_ready && provider_ready
end

# ============================================================================
# Entry Point
# ============================================================================

if abspath(PROGRAM_FILE) == @__FILE__
    success = run_startup()
    exit(success ? 0 : 1)
end

export run_startup, load_goal_ledger, get_last_goal, load_permission_matrix, verify_capabilities, validate_provider_configuration

end # module
