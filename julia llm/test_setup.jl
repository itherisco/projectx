#!/usr/bin/env julia
"""
Test SuperNano Setup

Verifies your environment is ready for training.
Run this before starting training to catch issues early.

Usage:
    julia test_setup.jl
"""

using Pkg

println("="^60)
println("SuperNano Setup Verification")
println("="^60)
println()

# ══════════════════════════════════════════════════════════════════════════════
# 1. Check Julia Version
# ══════════════════════════════════════════════════════════════════════════════

println("[1/6] Checking Julia version...")

version_info = VERSION
println("  Julia version: $version_info")

if version_info < v"1.9"
    println("  ⚠️  WARNING: Julia 1.9+ recommended (you have $version_info)")
    println("     Training will work but may be slower")
else
    println("  ✓ Julia version OK")
end
println()

# ══════════════════════════════════════════════════════════════════════════════
# 2. Check Hardware
# ══════════════════════════════════════════════════════════════════════════════

println("[2/6] Checking hardware...")

# CPU
cpu_cores = Sys.CPU_THREADS
println("  CPU cores: $cpu_cores")

# Memory
function get_memory_gb()
    if Sys.islinux()
        try
            # Read /proc/meminfo directly
            meminfo = read("/proc/meminfo", String)
            for line in split(meminfo, '\n')
                if startswith(line, "MemTotal:")
                    # Extract number from "MemTotal:   16384000 kB"
                    parts = split(line)
                    if length(parts) >= 2
                        mem_kb = parse(Int, parts[2])
                        return mem_kb / 1e6
                    end
                end
            end
            return 8.0
        catch
            return 8.0
        end
    elseif Sys.isapple()
        try
            # Use sysctl without pipe
            result = readchomp(`sysctl hw.memsize`)
            # Parse "hw.memsize: 17179869184"
            parts = split(result, ':')
            if length(parts) >= 2
                mem_bytes = parse(Int, strip(parts[2]))
                return mem_bytes / 1e9
            end
            return 8.0
        catch
            return 8.0
        end
    else
        return 8.0
    end
end

memory_gb = get_memory_gb()
println("  Memory: $(round(memory_gb, digits=1)) GB")

# Recommendations
if memory_gb < 4
    println("  ⚠️  WARNING: Less than 4GB RAM")
    println("     Will need to use tiny model config")
elseif memory_gb < 8
    println("  ✓ Sufficient for small model (128-192d)")
else
    println("  ✓ Good for medium model (256-384d)")
end
println()

# ══════════════════════════════════════════════════════════════════════════════
# 3. Check Required Packages
# ══════════════════════════════════════════════════════════════════════════════

println("[3/6] Checking required packages...")

required = [
    "Random" => true,
    "Statistics" => true,
    "LinearAlgebra" => true,
    "JSON" => false,
    "Dates" => true,
    "NNlib" => false,
]

missing_pkgs = String[]

for (pkg, is_stdlib) in required
    try
        @eval using $(Symbol(pkg))
        println("  ✓ $pkg")
    catch e
        println("  ✗ $pkg - needs installation")
        if !is_stdlib
            push!(missing_pkgs, pkg)
        end
    end
end

if !isempty(missing_pkgs)
    println()
    println("  Installing missing packages...")
    for pkg in missing_pkgs
        println("    Installing $pkg...")
        try
            Pkg.add(pkg)
            println("    ✓ $pkg installed")
        catch e
            println("    ✗ Failed to install $pkg: $e")
        end
    end
end
println()

# ══════════════════════════════════════════════════════════════════════════════
# 4. Check File Structure
# ══════════════════════════════════════════════════════════════════════════════

println("[4/6] Checking SuperNano files...")

required_files = [
    "SuperNano/SuperNano.jl",
    "SuperNano/tokenizer/bpe.jl",
    "SuperNano/cache/kv_cache.jl",
    "SuperNano/rag/retrieval.jl",
    "SuperNano/tools/registry.jl",
    "SuperNano/reasoning/chain_of_thought.jl",
    "SuperNano/ensemble/specialists.jl",
    "SuperNano/moe/mixture_of_experts.jl",
    "SuperNano/training/pipeline.jl",
    "SuperNano/integration/itheris_bridge.jl",
]

base_dir = @__DIR__
all_present = true

for file in required_files
    path = joinpath(base_dir, file)
    if isfile(path)
        println("  ✓ $file")
    else
        println("  ✗ $file - MISSING")
        all_present = false
    end
end

if !all_present
    println()
    println("  ⚠️  Some files are missing!")
    println("     Please ensure all SuperNano modules are present")
else
    println()
    println("  ✓ All SuperNano files present")
end
println()

# ══════════════════════════════════════════════════════════════════════════════
# 5. Test Imports
# ══════════════════════════════════════════════════════════════════════════════

println("[5/6] Testing module imports...")

try
    include("SuperNano/SuperNano.jl")
    println("  ✓ SuperNano.jl loads successfully")
catch e
    println("  ✗ Error loading SuperNano.jl: $e")
end

try
    include("SuperNano/training/pipeline.jl")
    println("  ✓ training/pipeline.jl loads successfully")
catch e
    println("  ✗ Error loading pipeline.jl: $e")
end

println()

# ══════════════════════════════════════════════════════════════════════════════
# 6. Quick Functionality Test
# ══════════════════════════════════════════════════════════════════════════════

println("[6/6] Testing basic functionality...")

try
    # Test hardware detection
    hw = SuperNano.detect_hardware()
    println("  ✓ Hardware detection works")
    
    # Test config creation
    config = SuperNano.adaptive_config(hw)
    println("  ✓ Adaptive config generation works")
    println("    Config: $(config.embed_dim)d, $(config.num_layers)L")
    
    # Test parameter counting
    params = SuperNano.count_params(config)
    println("  ✓ Model has $(round(params / 1e6, digits=1))M parameters")
    
    # Test initialization
    rng = Random.default_rng()
    ps = SuperNano.init_params(rng, config)
    println("  ✓ Model initialization works")
    
catch e
    println("  ✗ Error during functionality test: $e")
    println("  Stacktrace:")
    showerror(stdout, e, catch_backtrace())
end

println()

# ══════════════════════════════════════════════════════════════════════════════
# Summary
# ══════════════════════════════════════════════════════════════════════════════

println("="^60)
println("Setup Verification Complete")
println("="^60)
println()

println("Summary:")
println("  Julia version: $version_info")
println("  Hardware: $(cpu_cores) cores, $(round(memory_gb, digits=1))GB RAM")
println("  Files: $(all_present ? "All present ✓" : "Some missing ✗")")
println()

if all_present && memory_gb >= 4
    println("✓ Your system is ready for SuperNano training!")
    println()
    println("Next steps:")
    println("  1. Prepare corpus: julia train_supernano.jl prepare")
    println("  2. Train model:   julia train_supernano.jl base")
    println()
    println("See TRAINING_QUICKSTART.md for detailed instructions.")
else
    println("⚠️  Some issues detected. Please review above.")
    println()
    if memory_gb < 4
        println("Memory recommendation:")
        println("  Your system has <4GB RAM")
        println("  Edit train_supernano.jl and use tiny config:")
        println("    embed_dim = 128")
        println("    num_layers = 4")
    end
end

println()
