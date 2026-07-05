module PrecompileTools

# Minimal stub that provides the package interface without StaticData dependency
# This is a compatibility shim for Julia 1.10 - used when offline/air-gap mode is active

# Export common symbols that dependents might need
export @compile_workload, @recompile_invalidations, @setup_workload

# Minimal macro definitions - return nothing (no-op stubs for offline/air-gap mode)
macro compile_workload(args...)
    esc(:(nothing))
end

macro recompile_invalidations(expr)
    esc(:(nothing))
end

macro setup_workload(args...)
    esc(:(nothing))
end

# Define empty functions that would normally exist
precompile_mi(mi) = nothing

end # module