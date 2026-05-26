
using Statistics
using Random
using BenchmarkTools

# Include SuperNano
include("julia llm/SuperNano/SuperNano.jl")
using .SuperNano

function benchmark_inference()
    # Setup a small model for benchmarking
    hw = SuperNano.HardwareProfile(4.0, 4, false, 0.0, 4)
    config = SuperNano.adaptive_config(hw)

    rng = Random.MersenneTwister(42)
    params = SuperNano.init_params(rng, config)

    prompt = "System State: {\"cpu\": 0.1, \"mem\": 0.5}. Action?"

    println("--- Benchmarking SuperNano.generate ---")
    # Warmup
    SuperNano.generate(params, config, prompt; max_tokens=10)

    # Benchmark
    # We want to see allocations
    @time SuperNano.generate(params, config, prompt; max_tokens=20)

    println("\n--- Detailed Allocation Profile (10 tokens) ---")
    # Use BenchmarkTools for more stable results
    b = @benchmarkable SuperNano.generate($params, $config, $prompt; max_tokens=10)
    res = run(b, samples=1, evals=1)
    display(res)
end

if abspath(PROGRAM_FILE) == @__FILE__
    benchmark_inference()
end
