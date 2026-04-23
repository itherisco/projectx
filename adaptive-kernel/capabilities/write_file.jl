# capabilities/write_file.jl - Write to sandbox
# FAIL-CLOSED: Requires Rust kernel approval before file writes
#
# CRITICAL: Gap B4 - All file writes MUST go through Rust's sovereign layer
# This prevents Julia from directly opening/writing files via the open() syscall
# which is now blocked by seccomp.

module WriteFile

export meta, execute

const _HAVE_RUSTIPC = try
    include(joinpath(@__DIR__, "..", "kernel", "ipc", "RustIPC.jl"))
    using ..RustIPC
    true
catch
    @warn "RustIPC unavailable in WriteFile; execution will fail closed"
    false
end

const LIBITHERIS = try
    if _HAVE_RUSTIPC && isdefined(@__MODULE__, :RustIPC)
        getfield(RustIPC, :LIBITHERIS)
    else
        get(ENV, "ITHERIS_LIB_PATH", "libitheris")
    end
catch
    get(ENV, "ITHERIS_LIB_PATH", "libitheris")
end

# File write FFI function signature
# int append_file(const char *path, const char *content)
# Returns: 0 = success, -1 = null pointer, -2 = path not allowed, -3 = write failed

"""
    Call Rust's append_file FFI function for sovereign file writes
"""
function _append_file_via_rust(path::String, content::String)::Int32
    result = ccall(
        (:append_file, LIBITHERIS),  # Function name in Rust
        Int32,                       # Return type
        (Cstring, Cstring),         # (path, content) as C strings
        path,
        content
    )
    return result
end

function meta()::Dict{String, Any}
    return Dict(
        "id" => "write_file",
        "name" => "Write File",
        "description" => "Write data to a sandbox file via Rust sovereign layer (sandbox/output.txt)",
        "inputs" => Dict("content" => "string"),
        "outputs" => Dict("success" => "bool", "file_path" => "string"),
        "cost" => 0.08,
        "risk" => "medium",
        "reversible" => false
    )
end

function execute(params::Dict)::Dict{String, Any}
    # MANDATORY: Fail-closed - require Warden approval before any file write
    if !_HAVE_RUSTIPC
        return Dict(
            "success" => false,
            "effect" => "RustIPC unavailable - fail closed",
            "actual_confidence" => 0.0,
            "energy_cost" => 0.0
        )
    end
    require_rust_brain("write_file")
    
    content = get(params, "content", "Logged output")
    
    # CRITICAL: All writes confined to sandbox/ via Rust's allowlist
    # The Rust FFI will validate the path before writing
    sandbox_dir = "sandbox"
    file_path = joinpath(sandbox_dir, "output.txt")
    
    try
        # Route through Rust sovereign layer (Gap B4 fix)
        # This will fail with seccomp if Julia tries to use open() directly
        result = _append_file_via_rust(file_path, content)
        
        if result == 0
            return Dict(
                "success" => true,
                "effect" => "Wrote to $file_path via Rust sovereign layer",
                "actual_confidence" => 0.9,
                "energy_cost" => 0.08,
                "data" => Dict(
                    "file_path" => file_path,
                    "bytes_written" => length(content)
                )
            )
        else
            # Error codes from Rust FFI
            error_msg = if result == -1
                "Null pointer provided"
            elseif result == -2
                "Path not in allowlist"
            elseif result == -3
                "Write operation failed"
            else
                "Unknown error (code: $result)"
            end
            return Dict(
                "success" => false,
                "effect" => "Write failed: $error_msg",
                "actual_confidence" => 0.0,
                "energy_cost" => 0.0
            )
        end
    catch e
        # If FFI fails (e.g., library not loaded), fail-closed
        return Dict(
            "success" => false,
            "effect" => "Write failed (FFI error): $(string(e))",
            "actual_confidence" => 0.0,
            "energy_cost" => 0.0
        )
    end
end

end  # module
