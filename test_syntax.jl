#!/usr/bin/env julia
# Syntax validation for Julia brain instability fixes

println("Validating Julia syntax...")

# Test Core.jl syntax
println("\n[1] Validating Core.jl syntax...")
try
    code = read("adaptive-kernel/brain/itheris_core/Core.jl", String)
    parsed = Meta.parse(code, filename="Core.jl")
    println("✓ Core.jl syntax is valid")
catch e
    println("✗ Core.jl syntax error: $e")
    exit(1)
end

# Test Brain.jl syntax
println("\n[2] Validating Brain.jl syntax...")
try
    code = read("adaptive-kernel/brain/Brain.jl", String)
    parsed = Meta.parse(code, filename="Brain.jl")
    println("✓ Brain.jl syntax is valid")
catch e
    println("✗ Brain.jl syntax error: $e")
    exit(1)
end

println("\n" * "=" ^ 60)
println("All syntax validations passed! ✓")
println("=" ^ 60)
println("\nNote: Full functional testing requires Julia packages:")
println("  - Distributions")
println("  - Flux")
println("  - Functors")
println("  - Dates")
println("  - UUIDs")
println("  - LinearAlgebra")
println("  - Printf")
println("  - Random")
println("  - Statistics")
