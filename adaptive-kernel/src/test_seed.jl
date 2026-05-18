# src/test_seed.jl
using Pkg
Pkg.activate(".")

include("../persistence/SQLiteMemory.jl")
using .SQLiteMemory

function seed_test_data()
    println("[TEST] Manually seeding an experience...")
    
    # Add a successful experience
    SQLiteMemory.saveExperience(
        "Initial kernel handshake",
        "Load adaptive kernel",
        "Successfully loaded Itheris system with IPC and Warden active",
        success=true,
        metadata=Dict("phase" => "PHASE2", "memory_mb" => 6000),
        category="system"
    )
    
    # Check the count
    stats = SQLiteMemory.getExperienceStats()
    println("[TEST] Experience added. Stats: ", stats)
    
    # Also check direct count
    exps = SQLiteMemory.getAllExperiences()
    println("[TEST] Total experiences via getAll: ", length(exps))
end

seed_test_data()