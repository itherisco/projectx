#!/usr/bin/env julia

# create_sysimage.jl - Build custom sysimage for ITHERIS Brain
# Uses PackageCompiler.jl to precompile core packages for faster startup

using Pkg
Pkg.activate(joinpath(@__DIR__, "..", "adaptive-kernel"))

using PackageCompiler

# Core packages for ITHERIS Brain
core_packages = [
    "Flux",
    "ZMQ",
    "JSON3",
    "SQLite",
    "DataFrames"
]

# Create the sysimage
create_sysimage(
    core_packages,
    sysimage_path = joinpath(@__DIR__, "..", "adaptive-kernel", "itheris_ultra.so"),
    project = joinpath(@__DIR__, "..", "adaptive-kernel"),
    incremental = false,
    cpu_target = "generic"
)

println("Sysimage created successfully at adaptive-kernel/itheris_ultra.so")