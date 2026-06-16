# Simulation harness for neuro-symbolic testing
# Provides mock environment and synthetic data generation

module MockEnvironment

using Dates
using Random
using Statistics

export MockEnvironment, generate_synthetic_perception, generate_synthetic_experience

"""
    MockEnvironment - Test harness for neuro-symbolic integration

Provides controlled environment for testing without Rust daemon.
"""
mutable struct MockEnvironment
    seed::Int
    cycle_count::Int
    system_state::Dict{String, Float32}
    rng::Random.MersenneTwister
end

MockEnvironment(seed::Int=42) = MockEnvironment(seed, 0, Dict{String, Float32}(), Random.MersenneTwister(seed))

function generate_synthetic_perception(env::MockEnvironment; size::Int=12)::Vector{Float32}
    # Generate synthetic perception based on simulated system state
    perception = Float32[
        rand(env.rng, Float32[0.1:0.05:0.9])...,  # cpu_load
        rand(env.rng, Float32[0.2:0.05:0.8])...,    # memory_usage
        rand(env.rng, Float32[0.0:0.01:0.5])...,   # disk_io
        rand(env.rng, Float32[10.0:5.0:100.0]) ./ 100.0f0...,  # network_latency normalized
    ]
    
    # Ensure we have enough values
    while length(perception) < size
        push!(perception, rand(env.rng, Float32[0.0:0.1:1.0])...)
    end
    
    env.cycle_count += 1
    return perception[1:size]
end

function generate_synthetic_logits(env::MockEnvironment; size::Int=5)::Vector{Float32}
    # Generate random logits for action distribution
    logits = Float32[randn(env.rng) * 0.5f0 for _ in 1:size]
    return logits
end

function generate_synthetic_attention(env::MockEnvironment; size::Int=4)::Vector{Float32}
    # Generate attention weights focused on different modalities
    base_attention = Float32[rand(env.rng, Float32[0.1:0.1:1.0]) for _ in 1:size]
    total = sum(base_attention)
    return base_attention ./ total
end

function generate_synthetic_experience(env::MockEnvironment, 
                                     action::String="analyze",
                                     reward::Float32=0.5f0)::Dict{String, Any}
    return Dict{String, Any}(
        "state" => generate_synthetic_perception(env),
        "action" => action,
        "reward" => reward,
        "next_state" => generate_synthetic_perception(env),
        "success" => reward > 0.3f0,
        "timestamp" => now()
    )
end

function run_simulation_steps(env::MockEnvironment, steps::Int=10)
    # Run multiple simulation steps and collect results
    results = []
    for _ in 1:steps
        push!(results, generate_synthetic_experience(env))
    end
    return results
end

end # module MockEnvironment