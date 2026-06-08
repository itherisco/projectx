module PrecompileTools
export @compile_workload, @recompile_invalidations
macro compile_workload(args...) nothing end
macro recompile_invalidations(expr) nothing end
end
