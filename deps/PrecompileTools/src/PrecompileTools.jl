module PrecompileTools
export @compile_workload, @recompile_invalidations, @setup_workload
macro compile_workload(args...) nothing end
macro recompile_invalidations(expr) nothing end
macro setup_workload(args...) nothing end
end
