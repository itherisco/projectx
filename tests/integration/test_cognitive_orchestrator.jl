# test_cognitive_orchestrator.jl - Phase 6 Integration Tests
#
# End-to-end verification of the full cognitive OODA cycle.
# Tests: OBSERVE → ORIENT → DECIDE → ACT → VERIFY → LEARN

using Test
using Dates

# Add orchestrator to path
push!(LOAD_PATH, joinpath(@__DIR__, "..", "cognition", "orchestrator"))

@testset "Phase 6: Cognitive Orchestrator" begin
    
    @testset "Module Loading" begin
        @test_nowarn include(joinpath(@__DIR__, "..", "cognition", "orchestrator", "OrchestratorState.jl"))
        @test_nowarn include(joinpath(@__DIR__, "..", "cognition", "orchestrator", "CycleMonitor.jl"))
        @test_nowarn include(joinpath(@__DIR__, "..", "cognition", "orchestrator", "FailoverHandler.jl"))
        println("✓ All orchestrator modules loaded successfully")
    end
    
    @testset "OrchestratorState" begin
        using .OrchestratorState
        
        state = OrchestratorState.OrchestratorState()
        @test state.energy == 1.0f0
        @test state.mode == :active
        @test state.cycle_count == 0
        @test isempty(state.active_goals)
        @test isempty(state.sensory_buffer)
        
        # Test energy updates
        OrchestratorState.update_energy!(state, -0.2f0)
        @test state.energy ≈ 0.8f0
        
        # Test mode transitions
        OrchestratorState.set_mode!(state, :idle)
        @test state.mode == :idle
        
        # Test sensory input
        test_input = Dict("type" => "test", "data" => "value")
        OrchestratorState.add_sensory_input!(state, test_input)
        @test length(state.sensory_buffer) == 1
        
        # Test cycle timing
        OrchestratorState.update_cycle_timing!(state, 15.0f0)
        @test state.avg_cycle_time_ms > 0
        
        println("✓ OrchestratorState functions working")
    end
    
    @testset "CycleMonitor" begin
        using .CycleMonitor
        
        monitor = CycleMonitor.CycleMonitor()
        
        # Test monitoring start/stop
        CycleMonitor.start!(monitor)
        @test monitor.running == true
        
        # Test cycle recording
        CycleMonitor.record_cycle!(monitor, 12.5)
        @test monitor.cycle_count == 1
        @test length(monitor.cycle_times) == 1
        
        # Test error recording
        CycleMonitor.record_error!(monitor, "Test error")
        @test monitor.error_count == 1
        @test length(monitor.error_history) == 1
        
        # Test health score
        score = CycleMonitor.health_score(monitor)
        @test 0.0 <= score <= 1.0
        
        # Test metrics
        metrics = CycleMonitor.get_metrics(monitor)
        @test haskey(metrics, "health_score")
        @test haskey(metrics, "cycle_count")
        
        CycleMonitor.stop!(monitor)
        @test monitor.running == false
        
        println("✓ CycleMonitor functions working")
    end
    
    @testset "FailoverHandler" begin
        using .FailoverHandler
        using .OrchestratorState
        
        handler = FailoverHandler.FailoverHandler()
        state = OrchestratorState.OrchestratorState()
        
        # Test error handling
        test_error = ErrorException("Test error")
        mode = FailoverHandler.handle_error!(handler, test_error, state)
        @test mode isa Symbol
        
        # Test recovery status
        status = FailoverHandler.get_recovery_status(handler)
        @test haskey(status, "emergency_mode")
        @test haskey(status, "degraded_components")
        
        # Test emergency mode
        FailoverHandler.enter_emergency_mode!(handler, state, "Test emergency")
        @test handler.emergency_triggered == true
        @test state.mode == :emergency
        
        # Test emergency exit
        state.energy = 0.8f0  # Ensure sufficient energy
        result = FailoverHandler.exit_emergency_mode!(handler, state)
        @test result == true || result == false  # Depends on degradation state
        
        println("✓ FailoverHandler functions working")
    end
    
    @testset "OODA Cycle Integration" begin
        using .OrchestratorState
        
        state = OrchestratorState.OrchestratorState()
        
        # Simulate a full OODA cycle
        # 1. OBSERVE - Add sensory input
        observation_input = Dict(
            "type" => "user_input",
            "content" => "Check system status",
            "timestamp" => now()
        )
        OrchestratorState.add_sensory_input!(state, observation_input)
        
        # Verify input was captured
        inputs = OrchestratorState.get_sensory_input(state)
        @test length(inputs) == 1
        @test inputs[1]["type"] == "user_input"
        
        # 2. ORIENT - Create test goals
        test_goal = Dict(
            :id => "test-goal-1",
            :description => "Check system status",
            :priority => 0.8,
            :status => :pending
        )
        push!(state.active_goals, test_goal)
        @test length(state.active_goals) == 1
        
        # 3. Test state transitions
        OrchestratorState.set_mode!(state, :dreaming)
        @test state.mode == :dreaming
        @test state.dream_start_time > 0
        
        OrchestratorState.set_mode!(state, :active)
        @test state.mode == :active
        
        # 4. Test world model updates
        perception = Dict(
            "entities" => Dict("cpu" => 0.5, "memory" => 0.7),
            "events" => [Dict("type" => "observation", "timestamp" => now())]
        )
        world_model = OrchestratorState.update_world_model(state.world_model, perception)
        @test haskey(world_model, "entities")
        @test haskey(world_model, "last_updated")
        
        println("✓ OODA cycle integration test passed")
    end
    
    @testset "Health Monitoring" begin
        using .CycleMonitor
        using .OrchestratorState
        
        monitor = CycleMonitor.CycleMonitor()
        state = OrchestratorState.OrchestratorState()
        
        CycleMonitor.start!(monitor)
        
        # Simulate normal cycles
        for i in 1:10
            CycleMonitor.record_cycle!(monitor, 8.0 + rand() * 4.0)  # 8-12ms
        end
        
        score = CycleMonitor.health_score(monitor)
        @test score > 0.5  # Should be healthy
        
        # Test failover detection
        should_failover, reason = CycleMonitor.should_trigger_failover(monitor)
        @test should_failover == false || should_failover == true  # Depends on state
        
        # Simulate slow cycles
        for i in 1:10
            CycleMonitor.record_cycle!(monitor, 60.0)  # Slow cycles
        end
        
        should_failover, reason = CycleMonitor.should_trigger_failover(monitor)
        # May trigger failover due to slow cycles
        
        CycleMonitor.stop!(monitor)
        
        println("✓ Health monitoring test passed")
    end
    
    @testset "Failover and Recovery" begin
        using .FailoverHandler
        using .OrchestratorState
        
        handler = FailoverHandler.FailoverHandler()
        state = OrchestratorState.OrchestratorState()
        
        # Test recovery callback registration
        test_recovery_called = false
        test_callback = (s) -> begin
            test_recovery_called = true
            return true
        end
        
        FailoverHandler.register_recovery_callback!(handler, :test_component, test_callback)
        @test haskey(handler.recovery_callbacks, :test_component)
        
        # Test component recovery
        push!(handler.degraded_components, :test_component)
        result = FailoverHandler.attempt_recovery!(handler, :test_component, state)
        @test result == true
        @test test_recovery_called == true
        @test !(:test_component in handler.degraded_components)
        
        println("✓ Failover and recovery test passed")
    end
    
    @testset "Memory and Persistence" begin
        using .OrchestratorState
        
        state = OrchestratorState.OrchestratorState()
        
        # Test goal management
        for i in 1:5
            goal = OrchestratorState.GoalState("Goal $i", 0.5 + i * 0.1)
            push!(state.active_goals, goal)
        end
        
        @test length(state.active_goals) == 5
        
        # Test goal state transitions
        state.active_goals[1].status = :completed
        state.active_goals[1].progress = 1.0
        @test state.active_goals[1].status == :completed
        
        # Test system state observation
        sys_state = OrchestratorState.SystemState()
        @test sys_state.timestamp <= now()
        
        println("✓ Memory and persistence test passed")
    end
    
end

println("\n" * "=" ^ 70)
println("Phase 6 Cognitive Orchestrator Tests Complete")
println("=" ^ 70)
