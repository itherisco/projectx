# ItherisLoader.jl - Path Normalization and Module Loading for ITHERIS
#
# Provides:
#   - ITHERIS_HOME environment variable with fallback to project root
#   - path_normalize() for converting relative paths to absolute
#   - load_module() for conditional loading of modules
#   - Module loading status tracking
#   - load_offensive_security_modules() for loading offensive security tools
#   - load_defensive_modules() for loading defensive security tools
#   - get_registered_claws() to list available modules

module ItherisLoader

using Dates

# ============================================================================
# Path Configuration
# ============================================================================

"""
    ITHERIS_HOME :: String

Base directory for ITHERIS project. Uses ITHERIS_HOME environment variable
with fallback to the directory containing this file's parent (project root).
"""
const ITHERIS_HOME = let
    env_home = get(ENV, "ITHERIS_HOME", "")
    if !isempty(env_home) && isdir(env_home)
        env_home
    else
        # Fallback to project root (parent of itheris_modules/)
        joinpath(@__DIR__, "..")
    end
end

"""
    get_module_path(relative_path::String) :: String

Convert a relative module path to an absolute path using ITHERIS_HOME.
"""
function get_module_path(relative_path::String)::String
    path_normalize(relative_path)
end

# ============================================================================
# Path Normalization
# ============================================================================

"""
    path_normalize(path::String) :: String

Convert a relative path to an absolute path.

- If path is already absolute, returns it unchanged
- If path is relative, resolves it relative to ITHERIS_HOME
- Expands user home directory (~) if present

# Arguments
- `path::String`: The path to normalize (relative or absolute)

# Returns
- `String`: The absolute normalized path

# Examples
```julia
path_normalize("data/user_profile.json")  # -> /path/to/project/data/user_profile.json
path_normalize("/tmp/output.txt")          # -> /tmp/output.txt
path_normalize("~/config.toml")            # -> /home/user/config.toml
```
"""
function path_normalize(path::String)::String
    # Handle empty paths
    isempty(path) && return ITHERIS_HOME

    # Expand user home directory
    expanded = expanduser(path)

    # Check if already absolute
    if isabspath(expanded)
        return expanded
    end

    # Resolve relative to ITHERIS_HOME
    return abspath(joinpath(ITHERIS_HOME, expanded))
end

"""
    expanduser(path::String) :: String

Expand ~ to user home directory.
"""
function expanduser(path::String)::String
    if startswith(path, "~/") || path == "~"
        homedir = get(ENV, "HOME", pwd())
        return replace(path, "~" => homedir, count=1)
    end
    return path
end

# ============================================================================
# Offensive Security Gatekeeper
# ============================================================================

"""
     offensive_security_enabled() :: Bool

Check if offensive security modules are enabled via environment variable.
Defaults to false for security. Respects both CONFIG_OFFENSIVE_SECURITY_ENABLED and 
ITHERIS_DISABLE_OFFENSIVE from the offline isolation configuration.
"""
function offensive_security_enabled()::Bool
    # SECURITY: ITHERIS_DISABLE_OFFENSIVE takes precedence - if set to "true", block offensive modules
    if lowercase(get(ENV, "ITHERIS_DISABLE_OFFENSIVE", "false")) in ["1", "true", "yes"]
        return false
    end
    return get(ENV, "CONFIG_OFFENSIVE_SECURITY_ENABLED", "false") == "true"
end

"""
    OffensiveSecurityGatekeeper

Tracks the gatekeeper status for offensive security modules.
Prevents loading offensive security modules into memory address space when disabled.
"""
mutable struct OffensiveSecurityGatekeeper
    enabled::Bool
    last_check::DateTime
    block_reason::String

    function OffensiveSecurityGatekeeper()
        return new(false, now(), "Security gatekeeper active - offensive security disabled by default")
    end
end

const DEFAULT_GATEKEEPER = OffensiveSecurityGatekeeper()

"""
    is_offensive_security_blocked(gatekeeper::OffensiveSecurityGatekeeper=DEFAULT_GATEKEEPER) :: Bool

Returns true if offensive security modules are blocked by the gatekeeper.
Checks the gatekeeper's enabled status and the CONFIG_OFFENSIVE_SECURITY_ENABLED env var.
"""
function is_offensive_security_blocked(gatekeeper::OffensiveSecurityGatekeeper=DEFAULT_GATEKEEPER)::Bool
    return !(offensive_security_enabled() || gatekeeper.enabled)
end

# ============================================================================
# Module Loading Status
# ============================================================================

"""
    ModuleStatus

Tracks the loading status of modules.
"""
@enum ModuleLoadStatus begin
    STATUS_NOT_LOADED
    STATUS_LOADED
    STATUS_LOAD_ERROR
    STATUS_DISABLED
end

struct ModuleInfo
    name::Symbol
    path::String
    status::ModuleLoadStatus
    error::String
    load_time::DateTime
    module_obj::Union{Nothing, Module}
end

# Registry of loaded modules
const LOADED_MODULES = Dict{Symbol, ModuleInfo}()

# Registry mapping friendly names to actual module definitions
const MODULE_REGISTRY = Dict{Symbol, Symbol}()

"""
    resolve_module_name(name::Symbol) :: Symbol

Resolve a friendly module name to the actual module name using the MODULE_REGISTRY.
If the name is not in the registry, returns the name unchanged.
"""
function resolve_module_name(name::Symbol)::Symbol
    return get(MODULE_REGISTRY, name, name)
end

# ============================================================================
# Conditional Module Loading
# ============================================================================

"""
    load_module(name::Symbol, module_path::String; enabled::Bool=true) :: Tuple{Bool, Union{Module, Nothing}}

Conditionally load a Julia module with status tracking.

# Arguments
- `name::Symbol`: Module name (must be a valid Julia identifier)
- `module_path::String`: Relative path to the module file from ITHERIS_HOME
- `enabled::Bool`: Whether this module is enabled (default: true)

# Returns
- `Tuple{Bool, Union{Module, Nothing}}`: (success, module) - module is the loaded module or nothing

# Examples
```julia
# Load offensive security modules conditionally
success, ps_module = load_module(:PortScanner, "offensive_security/PortScanner.jl",
                                  enabled=offensive_security_enabled)
```
"""
function load_module(name::Symbol, module_path::String; enabled::Bool=true)
    # Resolve the module name using the registry
    resolved_name = resolve_module_name(name)

    # Normalize the path
    abs_path = get_module_path(module_path)

    # Check if disabled by configuration
    if !enabled
        info = ModuleInfo(name, abs_path, STATUS_DISABLED, "Module disabled by configuration", now(), nothing)
        LOADED_MODULES[name] = info
        @info "ItherisLoader: Module $name is disabled by configuration"
        return (false, nothing)
    end

    # Check if already loaded (using original name for LOADED_MODULES lookup)
    if haskey(LOADED_MODULES, name) && LOADED_MODULES[name].status == STATUS_LOADED
        # Module was previously loaded - check for stale binding
        existing_mod = LOADED_MODULES[name].module_obj
        if existing_mod !== nothing
            # Verify the module is still valid by checking if it's still defined in Main
            if isdefined(Main, resolved_name) && getfield(Main, resolved_name) === existing_mod
                return (true, existing_mod)
            end
            # Binding is invalid/missing, ensure we do not return.
            # Falling through allows the loader to enter the include() block.
            @debug "Stale/Missing binding detected for $resolved_name. Proceeding to reload."
        else
            # No module_obj stored, binding may be stale - fall through to re-load
            @debug "No module_obj stored for $name. Proceeding to reload."
        end
    end

    # Check if file exists
    if !isfile(abs_path)
        info = ModuleInfo(name, abs_path, STATUS_LOAD_ERROR, "Module file not found: $abs_path", now(), nothing)
        LOADED_MODULES[name] = info
        @error "ItherisLoader: Module file not found: $abs_path"
        return (false, nothing)
    end

    # Load the module
    try
        # Use include to load the module code (it defines the module in Main scope)
        include(abs_path)

        # Verify the module was defined with the expected name
        if !isdefined(Main, resolved_name)
            error_msg = "Module file loaded successfully but no module named '$resolved_name' was defined. " *
                        "Ensure the file contains: module $resolved_name"
            info = ModuleInfo(name, abs_path, STATUS_LOAD_ERROR, error_msg, now(), nothing)
            LOADED_MODULES[name] = info
            @error "ItherisLoader: Module definition mismatch" error_msg
            return (false, nothing)
        end

        # The module should now be available in Main
        mod = getfield(Main, resolved_name)

        # Verify we got a Module type back
        if !(mod isa Module)
            error_msg = "Expected module '$resolved_name' but got $(typeof(mod))"
            info = ModuleInfo(name, abs_path, STATUS_LOAD_ERROR, error_msg, now(), nothing)
            LOADED_MODULES[name] = info
            @error "ItherisLoader: Invalid module type" error_msg
            return (false, nothing)
        end

        info = ModuleInfo(name, abs_path, STATUS_LOADED, "", now(), mod)
        LOADED_MODULES[name] = info
        @info "ItherisLoader: Loaded module $name from $abs_path"
        return (true, mod)
    catch e
        error_msg = string(e)
        info = ModuleInfo(name, abs_path, STATUS_LOAD_ERROR, error_msg, now(), nothing)
        LOADED_MODULES[name] = info
        @error "ItherisLoader: Failed to load module $name" exception=(e, catch_backtrace())
        return (false, nothing)
    end
end

"""
    load_offensive_security_modules(; enabled::Bool=false, gatekeeper::OffensiveSecurityGatekeeper=DEFAULT_GATEKEEPER) :: Dict{Symbol, Bool}

Conditionally load all offensive security modules.

# Arguments
- `enabled::Bool`: Whether offensive security is explicitly enabled (default: false). Overrides env var when true.
- `gatekeeper::OffensiveSecurityGatekeeper`: Gatekeeper instance for security control (default: DEFAULT_GATEKEEPER)

# Returns
- `Dict{Symbol, Bool}`: Dictionary mapping module names to load success status

Throws an error early if gatekeeper blocks the load, preventing any filesystem access.
"""
function load_offensive_security_modules(; enabled::Bool=false, gatekeeper::OffensiveSecurityGatekeeper=DEFAULT_GATEKEEPER)
    # Update gatekeeper status based on env var (allow override via enabled parameter)
    should_load = offensive_security_enabled() || enabled

    # Check gatekeeper BEFORE attempting any symbol resolution or filesystem access
    if !should_load
        error_msg = "Offensive security modules are blocked by gatekeeper: Security gatekeeper active - offensive security disabled by default"
        @error "ItherisLoader: $error_msg"
        throw(ArgumentError(error_msg))
    end

    gatekeeper.enabled = true
    gatekeeper.last_check = now()

    results = Dict{Symbol, Bool}()

    offensive_modules = [
        (:PortScanner, "offensive_security/PortScanner.jl"),
        (:SubdomainEnumerator, "offensive_security/SubdomainEnumerator.jl"),
        (:WebFuzzer, "offensive_security/WebFuzzer.jl"),
        (:ExploitDB, "offensive_security/ExploitDB.jl"),
        (:BugBountyReporter, "offensive_security/BugBountyReporter.jl"),
        (:CVELookup, "offensive_security/CVELookup.jl"),
    ]

    for (mod_name, mod_path) in offensive_modules
        success, _ = load_module(mod_name, mod_path, enabled=true)
        results[mod_name] = success
        if success
            MODULE_REGISTRY[mod_name] = mod_name
        end
    end

    return results
end

"""
    load_defensive_modules() :: Dict{Symbol, Bool}

Load defensive security modules for firewall rules and protective tools.
Returns a dictionary mapping module names to load success status.
"""
function load_defensive_modules()
    results = Dict{Symbol, Bool}()

    defensive_modules = [
        (:FirewallRules, "defensive/FirewallRules.jl"),
        (:NetworkMonitor, "defensive/NetworkMonitor.jl"),
        (:IntrusionDetector, "defensive/IntrusionDetector.jl"),
        (:LogAnalyzer, "defensive/LogAnalyzer.jl"),
        (:VulnerabilityScanner, "defensive/VulnerabilityScanner.jl"),
    ]

    for (mod_name, mod_path) in defensive_modules
        success, _ = load_module(mod_name, mod_path, enabled=true)
        results[mod_name] = success
        if success
            MODULE_REGISTRY[mod_name] = mod_name
        end
    end

    return results
end

"""
    get_registered_claws() :: Vector{Symbol}

Return list of available registered modules for the brain to propose.
Filters to only include successfully loaded modules.
"""
function get_registered_claws()::Vector{Symbol}
    return collect(keys(MODULE_REGISTRY))
end

"""
    load_socket_connector() :: Tuple{Bool, Union{Module, Nothing}}

Load the SocketConnector module for Warden IPC communication.
"""
function load_socket_connector()
    return load_module(:SocketConnector, "adaptive-kernel/kernel/ipc/SocketConnector.jl", enabled=true)
end

"""
    load_nano_llm() :: Tuple{Bool, Union{Module, Nothing}}

Load the NanoLLM module for sovereign AI inference.
"""
function load_nano_llm()
    return load_module(:NanoLLM, "julia llm/NanoLLM.jl", enabled=true)
end

"""
    get_module_status(name::Symbol) :: ModuleInfo

Get the loading status of a module.
"""
function get_module_status(name::Symbol)::ModuleInfo
    return get(LOADED_MODULES, name, ModuleInfo(name, "", STATUS_NOT_LOADED, "", now(), nothing))
end

"""
    is_module_loaded(name::Symbol) :: Bool

Check if a module was successfully loaded.
"""
function is_module_loaded(name::Symbol)::Bool
    info = get_module_status(name)
    return info.status == STATUS_LOADED
end

"""
    get_all_module_statuses() :: Dict{Symbol, ModuleLoadStatus}

Get loading statuses of all tracked modules.
"""
function get_all_module_statuses()::Dict{Symbol, ModuleLoadStatus}
    return Dict(name => info.status for (name, info) in LOADED_MODULES)
end

# ============================================================================
# Configuration Path Helpers
# ============================================================================

"""
    config_path(filename::String) :: String

Get an absolute path in the ITHERIS_HOME directory for a config file.
"""
function config_path(filename::String)::String
    path_normalize(filename)
end

"""
    data_path(filename::String) :: String

Get an absolute path in the ITHERIS_HOME/data directory.
"""
function data_path(filename::String)::String
    path_normalize(joinpath("data", filename))
end

"""
    log_path(filename::String) :: String

Get an absolute path in the ITHERIS_HOME/logs directory.
"""
function log_path(filename::String)::String
    path_normalize(joinpath("logs", filename))
end

# ============================================================================
# Exports
# ============================================================================

export ITHERIS_HOME
export path_normalize
export load_module
export load_offensive_security_modules
export load_defensive_modules
export load_socket_connector
export load_nano_llm
export get_module_status
export is_module_loaded
export get_all_module_statuses
export get_registered_claws
export config_path
export data_path
export log_path
export ModuleLoadStatus
export STATUS_NOT_LOADED
export STATUS_LOADED
export STATUS_LOAD_ERROR
export STATUS_DISABLED
export ModuleInfo
export resolve_module_name
export MODULE_REGISTRY
export offensive_security_enabled
export OffensiveSecurityGatekeeper
export is_offensive_security_blocked
export DEFAULT_GATEKEEPER

end # module ItherisLoader