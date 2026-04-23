#!/usr/bin/env julia
println("=== Starting Minimal Test ===")

using Pkg
Pkg.activate(@__DIR__)
println("Environment activated")

using ZMQ
println("ZMQ loaded")

using JSON3
println("JSON3 loaded")

println("=== Basic imports successful ===")

# Try to load just the types
include("types.jl")
println("Types loaded")

println("=== ALL IMPORTS SUCCESSFUL - Ready to continue ===")
