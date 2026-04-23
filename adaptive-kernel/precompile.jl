#!/usr/bin/env julia
# Precompilation script for ITHERIS Adaptive Kernel
# Run this to generate a custom system image for faster startup

using PackageCompiler

println("Creating ITHERIS system image...")
println("This will take several minutes but significantly reduces startup time.")

# Define packages to precompile
packages = [
    :Kernel,
    :Cognition,
    :Brain,
    :Memory,
    :ContextGraph,
    :DirectiveExecutor,
    :Resilience
]

# Create precompile execution file
precompile_script = """
using Kernel
using Dates
using JSON
using UUIDs

# Warm up critical paths
println("Warming up kernel...")

# Precompile sovereignty gate
Kernel.get_kernel_secret()

# Precompile risk calculation
proposal = Dict(
    "id" => string(UUIDs.uuid4()),
    "capability" => "test",
    "action" => "warmup",
    "params" => Dict()
)

# Precompile JSON encoding/decoding
json_str = JSON.json(proposal)
decoded = JSON.parse(json_str)

println("Precompilation complete!")
"""

# Generate system image
try
    create_sysimage(
        packages;
        sysimage_path="itheris-sys.so",
        precompile_execution_file=precompile_script,
        cpu_target="native"
    )
    println("✓ System image created: itheris-sys.so")
    println("  Use with: julia --sysimage=itheris-sys.so --project=. src/run.jl")
catch e
    println("⚠ Precompilation failed: ", e)
    println("  Continuing with standard startup (slower)")
end
