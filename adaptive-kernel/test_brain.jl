using Pkg
Pkg.activate(".")
println("Project activated")
include("src/CognitiveRuntime.jl")
using .CognitiveRuntime
try
    using .Brain.ITHERISCore
    println("Brain module loaded successfully")
    brain_config = ITHERISCore.BrainConfig(
        confidence_threshold=0.5f0,
        advisory_mode=true,
        execution_bypass_blocked=true,
        fallback_to_heuristic=false,
        enable_training=true,
    )
    println("Brain config created")
    brain = ITHERISCore.create_jarvis_brain(brain_config)
    println("Brain created successfully")
catch e
    println("Error: ", e)
    println("Backtrace: ")
    showerror(stderr, e, catch_backtrace())
end
