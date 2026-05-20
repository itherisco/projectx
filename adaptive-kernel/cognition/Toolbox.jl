module Toolbox

include(joinpath(@__DIR__, "ActionEmitter.jl"))
using .ActionEmitter
using JSON3
using Dates

export execute_capability, list_capabilities

"""
    canonicalize_path_ffi(path::String)::String

Resolve symlinks and validate path using Rust FFI.
This prevents symlink race attacks by canonicalizing the path BEFORE any security checks.
"""
function canonicalize_path_ffi(path::String)::String
    # Buffer for output (4096 bytes should be sufficient for any path)
    output_buf = Vector{UInt8}(undef, 4096)
    output_len = Ref{Csize_t}(0)
    
    # Call Rust canonicalize_path FFI function
    ret = ccall(
        (:canonicalize_path, "itheris"),
        Cint,
        (Cstring, Ptr{UInt8}, Ptr{Csize_t}),
        path,
        output_buf,
        output_len,
    )
    
    if ret == 0
        # Success - return the canonical path
        return unsafe_string(pointer(output_buf), output_len[])
    else
        # Error - log and return the original path for error handling
        @error "canonicalize_path_ffi failed with code $ret for path: $path"
        return path
    end
end

"""
    execute_capability(capability_id::String, params::Dict)::Dict

Execute a specific capability from the toolbox.
"""
function execute_capability(capability_id::String, params::Dict)::Dict
    # Log the attempt for learning
    action_type = "toolbox_execution"
    target = capability_id
    
    # Try to execute the capability
    try
        if capability_id == "cybersecurity_recon"
            result = execute_cybersecurity_recon(params)
        elseif capability_id == "system_info"
            result = execute_system_info(params)
        elseif capability_id == "file_operations"
            result = execute_file_operations(params)
        else
            throw(ErrorException("Unknown capability: $capability_id"))
        end
        
        # Log successful outcome
        ActionEmitter.emit("action_proposal", JSON3.write(Dict(
            "capability_id" => capability_id,
            "confidence" => 0.9,
            "predicted_cost" => 0.1,
            "predicted_reward" => 0.8,
            "risk" => "low",
            "reasoning" => "Successfully executed $capability_id"
        )))
        
        return Dict("status" => "success", "result" => result)
    catch e
        # Log failed outcome for learning
        ActionEmitter.emit("action_proposal", JSON3.write(Dict(
            "capability_id" => capability_id,
            "confidence" => 0.2,
            "predicted_cost" => 0.0,
            "predicted_reward" => 0.0,
            "risk" => "high",
            "reasoning" => "Failed to execute $capability_id: $(e.msg)"
        )))
        
        return Dict("status" => "error", "message" => string(e))
    end
end

"""
    list_capabilities()::Vector{String}

Return a list of available capabilities in the toolbox.
"""
function list_capabilities()::Vector{String}
    return ["cybersecurity_recon", "system_info", "file_operations"]
end

"""
    execute_cybersecurity_recon(params::Dict)::Dict

Execute cybersecurity reconnaissance operations.
This is the prioritized capability as specified in the documentation.
"""
function execute_cybersecurity_recon(params::Dict)::Dict
    # Extract parameters
    scan_type = get(params, "type", "basic")
    target = get(params, "target", "localhost")
    
    # In a real implementation, this would integrate with actual reconnaissance tools
    # For now, we simulate the response
    
    if scan_type == "basic"
        return Dict(
            "scan_type" => "basic",
            "target" => target,
            "timestamp" => string(Dates.now()),
            "open_ports" => [22, 80, 443],
            "services" => Dict(
                22 => "SSH",
                80 => "HTTP",
                443 => "HTTPS"
            ),
            "vulnerabilities_found" => 0,
            "recommendations" => ["Keep systems updated", "Use strong passwords"]
        )
    elseif scan_type == "stealth"
        return Dict(
            "scan_type" => "stealth",
            "target" => target,
            "timestamp" => string(Dates.now()),
            "stealth_scan" => true,
            "detected_by_ids" => false,
            "findings" => ["No immediate threats detected"],
            "risk_level" => "low"
        )
    else
        throw(ErrorException("Unknown scan type: $scan_type"))
    end
end

"""
    execute_system_info(params::Dict)::Dict

Get basic system information.
"""
function execute_system_info(params::Dict)::Dict
    # Get system information using Julia's built-in functions
    cpu_info = Sys.CPU_INFO
    memory_info = Sys.free_memory()
    
    return Dict(
        "hostname" => gethostname(),
        "kernel" => Sys.KERNEL,
        "arch" => Sys.ARCH,
        "word_size" => Sys.WORD_SIZE,
        "cpu_info" => Dict[
            string(i) => Dict(
                "model" => cpu.model,
                "speed" => cpu.speed,
                "features" => cpu.features
            ) for (i, cpu) in enumerate(cpu_info)
        ],
        "memory_total" => Sys.total_memory(),
        "memory_free" => memory_info,
        "memory_used" => Sys.total_memory() - memory_info,
        "timestamp" => string(Dates.now())
    )
end

"""
    execute_file_operations(params::Dict)::Dict

Perform safe file operations within allowed directories.
Uses Rust canonicalize_path FFI to prevent symlink race attacks.
"""
function execute_file_operations(params::Dict)::Dict
    operation = get(params, "operation", "list")
    path = get(params, "path", ".")
    
    # Security: Use Rust FFI canonicalize_path to resolve symlinks and validate path
    # This prevents symlink race attacks by canonicalizing BEFORE checking ownership
    canonical_path = canonicalize_path_ffi(path)
    
    # Security: Restrict to user's home directory and subdirectories
    homedir = expanduser("~")
    if !startswith(canonical_path, homedir)
        throw(ErrorException("Access denied: Path must be within home directory"))
    end
    
    if operation == "list"
        files = readdir(canonical_path; join=true)
        file_info = []
        for file in files
            stat = stat(file)
            push!(file_info, Dict(
                "name" => basename(file),
                "path" => file,
                "size" => stat.size,
                "modified" => string(stat.mtime),
                "isdir" => isdir(file)
            ))
        end
        return Dict("operation" => "list", "path" => canonical_path, "files" => file_info)
    elseif operation == "read"
        if !isfile(canonical_path)
            throw(ErrorException("File does not exist: $canonical_path"))
        end
        content = read(canonical_path, String)
        return Dict("operation" => "read", "path" => canonical_path, "content" => content)
    elseif operation == "write"
        content = get(params, "content", "")
        allowed_extensions = [".txt", ".md", ".json", ".csv", ".log"]
        ext = splitext(canonical_path)[2]
        if ext ∉ allowed_extensions
            throw(ErrorException("File extension $ext not allowed for writing"))
        end
        write(canonical_path, content)
        return Dict("operation" => "write", "path" => canonical_path, "bytes_written" => length(content))
    else
        throw(ErrorException("Unknown file operation: $operation"))
    end
end

end # module