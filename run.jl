#!/usr/bin/env julia
"""
# ITHERIS - Main Entry Point
# Delegates to the harness/run.jl for the adaptive kernel execution loop
"""

# Check for help flag first (before loading modules)
if abspath(PROGRAM_FILE) == @__FILE__
    if "--help" in ARGS || "-h" in ARGS
        println("Usage: julia --project=. run.jl [OPTIONS]")
        println("")
        println("Options:")
        println("  --cycles N       Number of cognitive cycles to run (default: 20)")
        println("  --unsafe         Allow high-risk actions (default: false)")
        println("  --registry PATH  Path to capability registry JSON (default: registry/capability_registry.json)")
        println("  --fast           Use faster sleep delays for quick testing")
        println("  --help, -h       Show this help message")
        exit(0)
    end
end

# Activate the adaptive-kernel project environment
using Pkg
Pkg.activate(joinpath(@__DIR__, "adaptive-kernel"))

# Set offline mode before loading modules
ENV["JULIA_OFFLINE"] = "true"
ENV["SKIP_TUI"] = "true"
ENV["ITHERIS_DAEMON_MODE"] = "true"

# Run the harness directly
include(joinpath(@__DIR__, "adaptive-kernel", "harness", "run.jl"))

# Call run_harness if called from CLI
if abspath(PROGRAM_FILE) == @__FILE__
    # Parse command-line args
    local cycles = 20
    local unsafe = false
    local registry_path = "registry/capability_registry.json"
    local fast_mode = false
    
    local i = 1
    while i <= length(ARGS)
        arg = ARGS[i]
        if arg == "--cycles"
            i += 1
            cycles = parse(Int, ARGS[i])
        elseif arg == "--unsafe"
            unsafe = true
        elseif arg == "--registry"
            i += 1
            registry_path = ARGS[i]
        elseif arg == "--fast"
            fast_mode = true
        end
        i += 1
    end
    
    # Use faster sleep in fast mode for quick testing
    if fast_mode
        ENV["ITHERIS_FAST_MODE"] = "true"
    end
    
    run_harness(cycles; registry_path=registry_path)
end