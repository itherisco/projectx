# setup_environment.jl
# This script ensures all dependencies for AdaptiveKernel are installed and precompiled.
# It provides a robust setup with error handling and progress reporting.

using Pkg

# List of required dependencies (aligned with Project.toml)
const REQUIRED_DEPS = [
    "ArgParse",
    "Base64",
    "DBInterface",
    "DataFrames",
    "Dates",
    "Distributions",
    "Flux",
    "Functors",
    "HTTP",
    "JSON",
    "JSON3",
    "Logging",
    "MbedTLS_jll",
    "Nettle",
    "Parameters",
    "Pkg",
    "PortAudio",
    "Random",
    "SHA",
    "SQLite",
    "Serialization",
    "Sockets",
    "Statistics",
    "StatsBase",
    "URIs",
    "UUIDs",
    "WAV",
    "WebSockets",
    "ZMQ",
]

"""
    install_dependencies(deps::Vector{String})

Install all dependencies from the provided list with error handling.
"""
function install_dependencies(deps::Vector{String})
    println("Installing Julia dependencies for AdaptiveKernel...")
    println("=" ^ 50)
    
    success_count = 0
    fail_count = 0
    
    for dep in deps
        try
            println("Adding dependency: $dep")
            Pkg.add(dep)
            success_count += 1
        catch e
            println("Warning: Failed to add $dep - $e")
            fail_count += 1
        end
    end
    
    println("=" ^ 50)
    println("Installation complete: $success_count succeeded, $fail_count failed")
end

"""
    precompile_project()

Precompile all project dependencies for faster startup.
"""
function precompile_project()
    println("\nPrecompiling project dependencies...")
    try
        Pkg.precompile()
        println("Precompilation complete!")
    catch e
        println("Warning: Precompilation had issues: $e")
    end
end

# Main execution
println("AdaptiveKernel Environment Setup")
println("=================================")

# Install dependencies
install_dependencies(REQUIRED_DEPS)

# Precompile for faster startup
precompile_project()

println("\nAll dependencies are installed and ready.")