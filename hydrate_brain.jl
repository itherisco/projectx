#!/usr/bin/env julia

# hydrate_brain.jl - Julia Brain Hydration Script
# Ensures all required packages are installed and precompiled for ITHERIS

using Pkg

println("🔧 Activating local project environment...")
Pkg.activate(".")

println("📦 Adding required packages...")
packages = ["JSON", "StatsBase", "FileIO", "JLD2", "ZMQ", "DataStructures"]
for pkg in packages
    try
        Pkg.add(pkg)
        println("✅ Added $pkg")
    catch e
        println("❌ Failed to add $pkg: $e")
    end
end

println("🔄 Instantiating environment...")
Pkg.instantiate()

println("⚡ Precompiling packages...")
try
    Pkg.precompile()
    println("✅ Precompilation successful")
catch e
    if occursin("Artifact", string(e))
        println("⚠️  Artifact download failure during precompilation: $e")
        println("   This is common in offline environments. Core functionality should still work.")
    else
        println("❌ Precompilation failed: $e")
        rethrow(e)
    end
end

println("🧠 Brain hydration complete!")