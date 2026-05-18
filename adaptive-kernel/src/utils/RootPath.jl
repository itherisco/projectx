# ==============================================================================
# Utility: Deterministic Root Discovery
# Purpose: Standardize cross-modular file paths regardless of invocation origin
# Implements: ITHERIS_ROOT environment variable with fallback to project root
# ==============================================================================

module RootPath

using Logging

"""
    get_root() -> String

Get the ITHERIS project root directory.
First checks ITHERIS_ROOT environment variable, then falls back to the 
project root determined by the active project (@__DIR__ chain).

Returns the absolute path to the project root.
"""
function get_root()::String
    # First priority: ITHERIS_ROOT environment variable
    env_root = get(ENV, "ITHERIS_ROOT", nothing)
    if env_root !== nothing && isdir(env_root)
        @debug "Using ITHERIS_ROOT from environment" root=env_root
        return env_root
    end
    
    # Fallback: Determine root from the adaptive-kernel directory structure
    # Walk up from this file's directory to find project root
    current_dir = @__DIR__
    
    # Walk up: utils -> src -> adaptive-kernel -> project-root
    for _ in 1:4
        parent = dirname(current_dir)
        if parent == current_dir
            break
        end
        current_dir = parent
    end
    
    @debug "Using auto-detected project root" root=current_dir
    return current_dir
end

"""
    root_path(components::String...) -> String

Build an absolute path relative to the project root.

# Arguments
- `components::String...`: Path components to join

# Returns
- Absolute path string under the project root

# Example
```julia
root_path("logs")                    # /path/to/project/logs
root_path("runtime", "data.json")    # /path/to/project/runtime/data.json
```
"""
function root_path(components::String...)::String
    root = get_root()
    if isempty(components)
        return root
    end
    return joinpath(root, components...)
end

"""
    logs_path() -> String

Get the standard logs directory path (~/.itheris/logs/ or under ITHERIS_ROOT).
"""
function logs_path()::String
    env_root = get(ENV, "ITHERIS_ROOT", nothing)
    if env_root !== nothing && isdir(env_root)
        return joinpath(env_root, "logs")
    end
    # Default fallback
    return joinpath(homedir(), ".itheris", "logs")
end

"""
    runtime_path() -> String

Get the standard runtime directory path.
"""
function runtime_path()::String
    env_root = get(ENV, "ITHERIS_ROOT", nothing)
    if env_root !== nothing && isdir(env_root)
        return joinpath(env_root, "runtime")
    end
    # Default fallback  
    return joinpath(homedir(), ".itheris", "runtime")
end

"""
    models_path() -> String

Get the standard models directory path.
"""
function models_path()::String
    env_root = get(ENV, "ITHERIS_ROOT", nothing)
    if env_root !== nothing && isdir(env_root)
        return joinpath(env_root, "models")
    end
    # Default fallback
    return joinpath(homedir(), ".itheris", "models")
end

"""
    ensure_paths_exist() -> Nothing

Ensure all standard ITHERIS directories exist.
Creates logs, runtime, and models directories if they don't exist.
"""
function ensure_paths_exist()
    for path_fn in [logs_path, runtime_path, models_path]
        path = path_fn()
        if !isdir(path)
            mkpath(path)
            @info "Created directory" path=path
        end
    end
end

export get_root, root_path, logs_path, runtime_path, models_path, ensure_paths_exist

end # module RootPath