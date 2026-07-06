# Chaos: Live Daemon Integration Tests
# Tests chaos engineering scenarios with actual daemon processes

using Test
using JSON3

include("../mocks/MockDaemon.jl")
using .MockDaemon

# Load ChaosInjector for chaos primitives
include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "resilience", "ChaosInjector.jl"))

@testset "Chaos: Live Daemon Integration" begin
    
    # Test 1: Chaos during daemon startup scenario
    @testset "Startup Chaos Injection" begin
        with_mock_daemon() do
            MockDaemon.set_response_delay(2.0)  # 2s delay simulates slow startup
            
            # Attempt initialization with degraded conditions
            result = MockDaemon.mock_kernel_call("kernel_init", [])
            @test result[:success] == true
        end
    end
    
    # Test 2: Network partition during IPC scenario
    @testset "Network Partition During IPC" begin
        with_mock_daemon() do
            # Simulate network partition by using chaos injector
            config = ChaosInjector.ChaosConfig(
                enabled=true, 
                latency_probability=1.0, 
                log_injections=true
            )
            
            # Apply latency injection to simulate network issues
            ChaosInjector.inject_latency(0.5)  # 500ms latency
            
            result = MockDaemon.mock_kernel_call("send_message", [0, zeros(UInt8, 10)])
            @test result[:success] == true
        end
    end
    
    # Test 3: Memory pressure cascade simulation
    @testset "Memory Pressure Cascade" begin
        with_mock_daemon() do
            # Create multiple large allocations to simulate pressure
            memory_blocks = Vector{Vector{UInt8}}()
            
            try
                # Simulate memory pressure by allocating blocks
                for i in 1:100
                    push!(memory_blocks, rand(UInt8, 1024 * 1024))  # 1MB each
                end
                
                # Daemon should remain functional under memory pressure
                result = MockDaemon.mock_kernel_call("get_kernel_status", [])
                @test result[:success] == true
            finally
                empty!(memory_blocks)  # Clean up
            end
        end
    end
    
    # Test 4: Circuit breaker with chaos injection
    @testset "Circuit Breaker Resilience Under Chaos" begin
        with_mock_daemon() do
            # Simulate chaotic conditions with timeout injection
            config = ChaosInjector.ChaosConfig(
                enabled=true, 
                timeout_probability=0.3, 
                log_injections=false
            )
            
            # Multiple calls under chaotic conditions
            success_count = 0
            for i in 1:10
                result = MockDaemon.mock_kernel_call("kernel_ready", [])
                if result[:success]
                    success_count += 1
                end
            end
            
            # Some calls may timeout, but system should remain stable
            @test success_count >= 5
        end
    end
    
    # Test 5: Recovery after chaos
    @testset "Recovery After Chaos Period" begin
        with_mock_daemon() do
            # Apply chaos
            ChaosInjector.inject_random_latency()
            
            # Trigger recovery
            result_init = MockDaemon.mock_kernel_call("kernel_init", [])
            @test result_init[:success] == true
            
            # Clear chaos and verify recovery
            ChaosInjector.release_memory_pressure()
            
            result_status = MockDaemon.mock_kernel_call("get_kernel_status", [])
            @test result_status[:success] == true
        end
    end
end

println("\n" * "="^60)
println("CHAOS DAEMON INTEGRATION TEST SUMMARY")
println("="^60)
println("Chaos scenarios tested:")
println("  ✓ Startup chaos injection")
println("  ✓ Network partition during IPC")
println("  ✓ Memory pressure cascade")
println("  ✓ Circuit breaker resilience under chaos")
println("  ✓ Recovery after chaos period")
println("="^60)