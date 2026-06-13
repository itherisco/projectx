#!/usr/bin/env julia
# Simple test to check if SuperNano generation works

# Add the SuperNano directory to the load path
push!(LOAD_PATH, "/home/badra/Documents/alpha/projectx/julia llm/SuperNano")

# Include the SuperNano module directly
include("/home/badra/Documents/alpha/projectx/julia llm/SuperNano/SuperNano.jl")

# Import the module - we need to use the module name as defined in the file
import .SuperNano

using Random
using LinearAlgebra

println("SuperNano module loaded successfully!")

# Test basic functionality
println("\n[1] Testing hardware detection...")
hw = SuperNano.detect_hardware()
println("   Hardware: $hw")

println("\n[2] Testing adaptive configuration...")
config = SuperNano.adaptive_config(hw)
println("   Config: $config")

println("\n[3] Testing parameter initialization...")
rng = Random.MersenneTwister(42)
params = SuperNano.init_params(rng, config)
println("   Parameters initialized successfully!")
println("   Model size: $(SuperNano.count_params(config)/1e6)M parameters")

println("\n[4] Testing forward pass...")
# Create a simple input tensor (seq_len=4, batch=1)
input_tokens = reshape([1, 5, 10, 15], 4, 1)  # (seq_len, batch)
try
    logits = SuperNano.forward(input_tokens, params, config)
    println("   Forward pass successful!")
    println("   Logits size: $(size(logits))")
catch e
    println("   Forward pass failed: $e")
end

println("\n[5] Testing text generation (short)...")
prompt = "Hello"
try
    # Use byte-level fallback tokenizer
    result = SuperNano.generate_with_tokenizer(params, config, nothing, prompt; max_tokens=5)
    println("   Generation successful!")
    println("   Input: \"$prompt\"")
    println("   Output: \"$result\"")
catch e
    println("   Generation failed: $e")
    println("   Exception type: $(typeof(e))")
end

println("\nTest completed!")