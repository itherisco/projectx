#!/usr/bin/env julia
# Test script for SuperNano - self-contained version

# Add the SuperNano directory to the load path
push!(LOAD_PATH, "/home/badra/Documents/alpha/projectx/julia llm/SuperNano")

# Include the main file directly to avoid module issues
include("/home/badra/Documents/alpha/projectx/julia llm/SuperNano/SuperNano.jl")

using .SuperNano  # Import the module
using Random

# Initialize a simple model for testing
rng = Random.MersenneTwister(42)
config = SuperNano.SuperNanoConfig(
    embed_dim = 64,
    num_layers = 2,
    num_heads = 4,
    vocab_size = 1000,
    max_seq_len = 128,
    num_threads = 2
)

params = SuperNano.init_params(rng, config)
tokenizer = nothing  # Use byte-level fallback

# Test prompt
prompt = "Hello, how are you?"

println("Testing SuperNano generation...")
try
    result = SuperNano.generate_with_tokenizer(params, config, tokenizer, prompt; max_tokens=10)
    println("SUCCESS: Generated text: $result")
catch e
    println("ERROR: $e")
    println("Exception type: $(typeof(e))")
    @show e
    rethrow()
end