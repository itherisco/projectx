using Pkg
Pkg.activate(".")

# Import the Brain module
include("brain/Brain.jl.fixed")
using .Brain

println("Testing Brain module...")

# Try to create a brain
try
    brain = create_brain()
    println("✓ Brain created successfully")
    
    # Test basic functions
    perception = BrainInput(rand(Float32, 12))  # 12D perception vector
    output = infer_brain(brain, perception)
    println("✓ Brain inference successful")
    
    health = get_brain_health(brain)
    println("✓ Brain health check successful")
    
    # Test experience learning
    experience = Dict{String, Any}("state" => [1.0, 2.0, 3.0], "action" => "test", "reward" => 0.5, "next_state" => [1.1, 2.1, 3.1])
    learned = learn_from_experience(brain, experience)
    println("✓ Learning from experience successful")
    
    println("All tests passed!")
catch e
    println("✗ Error: ", e)
    println("Backtrace:")
    showerror(stderr, e, catch_backtrace())
end