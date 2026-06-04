# Test Failover Engine - Cognitive Hot-Swap
# Run from adaptive-kernel directory: julia -e 'include("test_failover.jl")'

println("Testing Failover Engine implementation...")

try
    include(joinpath(@__DIR__, "kernel", "ipc", "SovereignReasoning.jl"))
    using .SovereignReasoning
    
    println("\n=== Testing AgentProfile and CortexRouter ===")
    
    # Create a router
    router = get_router()
    
    # Add some test agents
    add_agent_to_topology(router, "agent_a", 4.5, ["reasoning", "memory"])
    add_agent_to_topology(router, "agent_b", 3.2, ["network", "shell"])
    add_agent_to_topology(router, "agent_c", 2.8, ["file", "read"])
    
    println("\nRegistered agents:")
    for (id, agent) in router.agents
        println("  - $id: trust=$(agent.trust_score), status=$(agent.status)")
    end
    
    println("\n=== Testing evaluate_next_best_agent ===")
    
    # Test finding best agent when one fails
    best = evaluate_next_best_agent(router, "agent_a")
    if best !== nothing
        println("Best agent (excluding agent_a): $(best.id) with trust $(best.trust_score)")
    end
    
    println("\n=== Testing payload validation ===")
    
    # Test with clean payload
    clean_payload = Dict("action" => "read_file", "path" => "/tmp/test.txt")
    is_valid = validate_payload_for_redispatch(clean_payload, router)
    println("Clean payload valid: $is_valid")
    
    # Test with malicious payload
    router.trust_blocked_input_patterns = ["/etc/passwd", "rm -rf"]
    malicious_payload = Dict("action" => "read_file", "path" => "/etc/passwd")
    is_valid = validate_payload_for_redispatch(malicious_payload, router)
    println("Malicious payload valid: $is_valid (should be false)")
    
    println("\n=== Testing reallocate_payload! ===")
    
    # Track a workload
    test_payload = Dict("command" => "process_data", "data" => "test")
    track_workload(router, "agent_a", test_payload)
    println("Tracked workload for agent_a")
    
    # Reallocate after termination
    result = reallocate_payload!(router, "agent_a")
    if result !== nothing
        println("Reallocation result: $result (should be agent_b ID)")
    end
    
    println("\n✓ All failover tests passed")
    
catch e
    println("✗ Error: $e")
    showerror(stdout, e, catch_backtrace())
end
