# AdaptiveKernel.jl - Main module file for the AdaptiveKernel package
# This file is required for Julia to recognize the package structure

module AdaptiveKernel

# Import submodules using @__DIR__ for reliable path resolution
include(joinpath(@__DIR__, "..", "kernel", "Kernel.jl"))
include(joinpath(@__DIR__, "..", "persistence", "PersistenceLayer.jl"))
include(joinpath(@__DIR__, "SharedTypes", "types.jl"))
include(joinpath(@__DIR__, "CognitiveRuntime.jl"))

# Export important types and functions
export Kernel
export PersistenceLayer
export SharedTypes
export CognitiveRuntime

end # module