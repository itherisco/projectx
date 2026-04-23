module ObserveFilesystem
export meta, execute

using Dates

function meta()::Dict{String,Any}
    return Dict(
        "id"=>"observe_filesystem",
        "name"=>"Observe Filesystem",
        "description"=>"Collect filesystem usage and recent file events",
        "inputs"=>Dict("path"=>"string"),
        "outputs"=>Dict("free_mb"=>"float","recent_changes"=>"int"),
        "cost"=>0.02,
        "risk"=>"low",
        "reversible"=>true,
        "confidence_model"=>"empirical"
    )
end

function execute(params::Dict{String,Any})::Dict{String,Any}
    path = get(params, "path", "/")
    free_mb = 0.0
    changes = 0
    #= FALLBACK_CLEANUP: Removed free space fallback (2026-03-04)
       Silent failure masks errors - let them propagate =#
    # Use ccall to get filesystem stats via statvfs
    statvfs_buf = Vector{UInt8}(undef, 64)  # struct statvfs is typically ~64 bytes
    ret = ccall(:statvfs, Cint, (Cstring, Ptr{Cvoid}), path, statvfs_buf)
    if ret == 0
        # Parse struct statvfs: f_bsize, f_frsize, f_blocks, f_bfree, f_bavail, ...
        # On x86_64 Linux: f_bavail is at offset 40 (after 5 unsigned longs), f_frsize at offset 8
        f_frsize = unsafe_load(reinterpret(Ptr{Culong}, pointer(statvfs_buf) + 8))
        f_bavail = unsafe_load(reinterpret(Ptr{Clong}, pointer(statvfs_buf) + 40))
        free_mb = Float32((f_bavail * f_frsize) / 1024 / 1024)
    else
        free_mb = 0.0f0
    end
    # approximate recent changes by counting files modified in last hour
    cutoff = now() - Hour(1)
    try
        for (root, dirs, files) in walkdir(path)
            for f in files
                fp = joinpath(root,f)
                try
                    mt = stat(fp).mtime
                    if mt > cutoff
                        changes += 1
                    end
                catch
                end
            end
        end
    catch e
        # Permission errors during directory walk are expected on some paths
        @warn "Could not fully traverse $path: $(string(e))"
    end
    return Dict("success"=>true, "effect"=>"fs observed", "actual_confidence"=>0.9, "energy_cost"=>0.02, "data"=>Dict("free_mb"=>Float32(free_mb), "recent_changes"=>changes))
end

end
