module PrecompileTools

# Minimal stub that provides the package interface without StaticData dependency
# This is a compatibility shim for Julia 1.10

using Preferences: @load_preference, @set_preference

# Export common symbols that dependents might need
export @compile_workload, @recompile_invalidations

# Minimal macro definitions
macro compile_workload(args...)
    esc(:(nothing))
end

macro recompile_invalidations(expr)
    esc(:(nothing))
end

# Define empty functions that would normally exist
precompile_mi(mi) = nothing

end # module
