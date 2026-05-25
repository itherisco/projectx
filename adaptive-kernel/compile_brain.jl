#!/usr/bin/env julia
# compile_brain.jl - Build ITHERIS system image for AOT compilation
# Creates itheris_ultra.so for instant Julia brain boot

using PackageCompiler

println("╔════════════════════════════════════════════════════════════════╗")
println("║     ITHERIS Ultra System Image Compiler                       ║")
println("║     AOT Compilation for Instant Brain Boot                    ║")
println("╚════════════════════════════════════════════════════════════════╝")

# Define packages to include in sysimage (core dependencies)
packages = [
    :ArgParse, :Base64, :DBInterface, :DataFrames, :Dates,
    :Distributions, :Flux, :Functors, :HTTP, :JSON, :JSON3,
    :Logging, :Nettle, :Parameters, :Pkg, :Random, :SHA,
    :SQLite, :Serialization, :Sockets, :Statistics, :StatsBase,
    :URIs, :UUIDs, :WebSockets, :ZMQ
]

# Set output path matching what the Rust daemon expects
sysimage_path = joinpath(@__DIR__, "itheris_ultra.so")

println("\n[Compile] Creating system image: $sysimage_path")
println("[Compile] Packages: $(length(packages))")

# Create the system image
try
    create_sysimage(
        packages;
        sysimage_path=sysimage_path,
        precompile_execution_file=joinpath(@__DIR__, "src", "warmup.jl"),
        cpu_target="generic"
    )
    
    # Report size
    if isfile(sysimage_path)
        size_mb = round(filesize(sysimage_path) / 1024^2, digits=1)
        println("\n[Success] System image created: $sysimage_path")
        println("[Success] Size: $(size_mb) MB")
        println("\n[INFO] Usage: julia --sysimage itheris_ultra.so --project=. run.jl")
        println("[INFO] The Rust daemon will auto-detect and use this image")
    else
        error("System image file was not created")
    end
catch e
    println("[Error] Compilation failed: $e")
    rethrow(e)
end