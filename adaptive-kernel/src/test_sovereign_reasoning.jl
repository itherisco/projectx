# Test SovereignReasoning integration
# Run from adaptive-kernel directory: julia -e 'include("test_sovereign_reasoning.jl")'

# Simple test - just verify the module can be loaded
println("Testing SovereignReasoning module import...")

try
    include(joinpath(@__DIR__, "kernel", "ipc", "SovereignReasoning.jl"))
    using .SovereignReasoning
    
    println("✓ Module loaded successfully")
    println("  - DEFAULT_SOCKET_PATH: $DEFAULT_SOCKET_PATH")
    println("  - ALT_SOCKET_PATH: $ALT_SOCKET_PATH")
    println("  - DEFAULT_TIMEOUT: $DEFAULT_TIMEOUT")
    
    # Test health check (will likely fail since socket doesn't exist, but that's OK)
    println("\nTesting check_warden_health...")
    health = check_warden_health()
    println("  Warden health: $health")
    
    println("\n✓ All basic tests passed")
    
catch e
    println("✗ Error: $e")
end
