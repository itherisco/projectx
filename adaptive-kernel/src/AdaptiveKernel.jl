# AdaptiveKernel.jl - Main module file for the AdaptiveKernel package
# This file is required for Julia to recognize the package structure

module AdaptiveKernel

# Import submodules
include("./Kernel/Kernel.jl")
include("./Persistence/Persistence.jl")
include("./SharedTypes/types.jl")

# Export important types and functions
export Kernel
export Persistence
export SharedTypes

end # module