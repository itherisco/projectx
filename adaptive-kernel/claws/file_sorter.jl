#!/usr/bin/env julia
# ============================================================================
# FileSorter.jl - File Organization Claw
# ============================================================================
#
# Organizes files in a directory by extension/type.
# Uses MCP filesystem server when available, falls back to safe_shell.
#
# Usage via ClawRunner:
#   claw = FileSorter
#   result = claw.run_claw(task, token)
#
# ============================================================================

module FileSorter

using JSON
using Dates
using SHA

# Try to load SocketConnector for Warden communication
const SOCKET_STATE = try
    include(joinpath(@__DIR__, "..", "kernel", "ipc", "SocketConnector.jl"))
    using .SocketConnector
    SocketConnector.SocketState()
catch
    nothing
end

# Categories for file organization
const CATEGORIES = Dict(
    "Documents" => [".pdf", ".doc", ".docx", ".txt", ".md", ".rtf"],
    "Images" => [".jpg", ".jpeg", ".png", ".gif", ".bmp", ".svg", ".webp"],
    "Audio" => [".mp3", ".wav", ".flac", ".aac", ".ogg", ".m4a"],
    "Video" => [".mp4", ".mkv", ".avi", ".mov", ".wmv", ".flv"],
    "Archives" => [".zip", ".tar", ".gz", ".rar", ".7z", ".bz2"],
    "Code" => [".jl", ".py", ".rs", ".js", ".ts", ".cpp", ".c", ".h", ".java", ".go"],
    "Data" => [".json", ".csv", ".xml", ".yaml", ".yml", ".toml"],
)

# Default target directory
const DEFAULT_TARGET = "~/Downloads"

"""
    classify_file(filename::String) -> String

Determine the category of a file based on its extension.
"""
function classify_file(filename::String)::String
    ext = lowercase(splitext(filename)[2])
    for (category, extensions) in CATEGORIES
        if ext in extensions
            return category
        end
    end
    return "Other"
end

"""
    list_files(directory::String) -> Vector{String}

List all files in a directory.
"""
function list_files(directory::String)::Vector{String}
    # TODO: Use MCP filesystem when available
    # For now, use shell command through Warden approval
    if SOCKET_STATE !== nothing
        action = Dict(
            "intent" => "execute_capability",
            "target" => "safe_shell",
            "params" => Dict(
                "command" => "ls -1 '$directory'",
                "priority" => 1.0,
                "reward" => 0.8,
                "risk" => 0.01
            )
        )
        try
            result = SocketConnector.send_action(action, SOCKET_STATE)
            if get(result, "status", "error") == "sanctioned"
                stdout = get(result, "stdout", "")
                return [strip(s) for s in split(stdout, "\n") if !isempty(strip(s))]
            end
        catch
            # Fall through to local execution
        end
    end
    
    # Fallback: list locally (only works in test/dev mode)
    try
        return readdir(directory)
    catch
        return String[]
    end
end

"""
    move_file(src::String, dst::String) -> Bool

Move a file to a destination directory.
"""
function move_file(src::String, dst::String)::Bool
    # TODO: Use MCP filesystem when available
    if SOCKET_STATE !== nothing
        action = Dict(
            "intent" => "execute_capability",
            "target" => "safe_shell",
            "params" => Dict(
                "command" => "mkdir -p '$(dirname(dst))' && mv '$src' '$dst'",
                "priority" => 1.0,
                "reward" => 0.9,
                "risk" => 0.05
            )
        )
        try
            result = SocketConnector.send_action(action, SOCKET_STATE)
            return get(result, "status", "error") == "sanctioned"
        catch
            return false
        end
    end
    return false
end

"""
    organize_directory(directory::String) -> Dict{String,Any}

Organize all files in a directory by category.
Returns a summary of files moved.
"""
function organize_directory(directory::String)::Dict{String,Any}
    files = list_files(directory)
    moved_count = 0
    categories_created = String[]
    skipped = String[]
    
    for file in files
        filepath = joinpath(directory, file)
        isfile(filepath) || continue
        
        category = classify_file(file)
        category_dir = joinpath(directory, category)
        dest_path = joinpath(category_dir, file)
        
        if move_file(filepath, dest_path)
            moved_count += 1
            if !(category in categories_created)
                push!(categories_created, category)
            end
        else
            push!(skipped, file)
        end
    end
    
    return Dict{String,Any}(
        "source_directory" => directory,
        "files_processed" => length(files),
        "files_moved" => moved_count,
        "categories_created" => categories_created,
        "skipped_files" => skipped,
        "organize_complete" => true,
        "timestamp" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
    )
end

"""
    run_claw(task, token)

Standard Claw entry point called by ClawRunner.jl.
Receives the task JSON and a verified FlowToken.
Returns a Dict that becomes the ClawResult.output.
"""
function run_claw(task, token)
    # Extract parameters
    target_dir = get(task, :target_dir, get(task, "target_dir", DEFAULT_TARGET))
    target_dir = expanduser(target_dir)
    
    # Verify scope for safety
    token.scope_verified || error("Scope not verified - refusing to organize files")
    
    # Check if target is allowed
    if !isdir(target_dir)
        return Dict{String,Any}(
            "success" => false,
            "error" => "Target directory does not exist: $(target_dir)",
            "target_dir" => target_dir
        )
    end
    
    # Run organization
    result = organize_directory(target_dir)
    
    return result
end

export classify_file, list_files, move_file, organize_directory, run_claw

end # module FileSorter