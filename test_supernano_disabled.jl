#!/usr/bin/env julia
# Test loading SuperNano with compiled modules disabled

# Add the SuperNano directory to the load path
push!(LOAD_PATH, "/home/badra/Documents/alpha/projectx/julia llm/SuperNano")

# Try to include the SuperNano module
println("Attempting to include SuperNano.jl...")
include("/home/badra/Documents/alpha/projectx/julia llm/SuperNano/SuperNano.jl")
println("SuperNano.jl included successfully!")

# Import the module
import .SuperNano
println("SuperNano module imported successfully!")

# Test basic functionality
println("\n[1] Testing hardware detection...")
hw = SuperNano.detect_hardware()
println("   Hardware: $hw")

println("\n[2] Testing adaptive configuration...")
config = SuperNano.adaptive_config(hw)
println("   Config: $config")

println("\n[3] Testing parameter initialization...")
using Random
rng = Random.MersenneTwister(42)
params = SuperNano.init_params(rng, config)
println("   Parameters initialized successfully!")
println("   Model size: $(SuperNano.count_params(config)/1e6)M parameters")

println("\nTest completed successfully!")