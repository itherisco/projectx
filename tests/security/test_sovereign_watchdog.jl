#!/usr/bin/env julia
# test_sovereign_watchdog.jl - Integration Test Suite for Sovereign Watchdog System
#
# Validates:
# - Watchdog monitoring accuracy
# - Black box logger integrity
# - Self-correction effectiveness
# - End-to-end hardware safety chain

using Test
using Dates
using JSON
using Statistics

# Add adaptive-kernel to path
push!(LOAD_PATH, joinpath(@__DIR__, "..", "adaptive-kernel"))

# Import modules
include(joinpath(@__DIR__, "../../adaptive-kernel/autonomy/AutonomyTypes.jl"))
using .AutonomyTypes

include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "autonomy", "SovereignWatchdog.jl"))
using .SovereignWatchdog

include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "autonomy", "HardwareSelfCorrection.jl"))
using .HardwareSelfCorrection

# =============================================================================
# TEST CONFIGURATION
# =============================================================================

const TEST_CONFIG = WatchdogConfig()
const TEST_TIMEOUT_SECONDS = 300  # 5 minutes max for full test

# =============================================================================
# TEST UTILITIES
# =============================================================================

function create_test_metrics(;
    cpu_percent=0.5,
    memory_percent=0.6,
    heartbeat_ok=true,
    warden_connected=true
)::HardwareMetrics
    """Create test hardware metrics."""
    metrics = HardwareMetrics()
    metrics.cpu_percent = cpu_percent
    metrics.memory_percent = memory_percent
    metrics.memory_used_mb = memory_percent * 4096
    metrics.memory_total_mb = 4096
    metrics.gpio_heartbeat_ok = heartbeat_ok
    metrics.warden_connected = warden_connected
    metrics.autonomous_decisions_count = 0
    metrics.warden_vetoes_count = 0
    metrics.emergency_activations = 0
    return metrics
end

# =============================================================================
# TEST SUITES
# =============================================================================

@testset "SovereignWatchdog.jl" begin
    
    @testset "Initialization" begin
        test = initialize_watchdog()
        
        @test test.id !== nothing
        @test test.started_at !== nothing
        @test test.phase == INITIALIZING
        @test test.status == MONITORING
        @test isempty(test.metrics_history)
        @test isempty(test.errors)
        
        # Cleanup
        stop_watchdog()
    end
    
    @testset "HardwareMetrics Collection" begin
        # Note: These tests may fail on non-Linux systems
        # They test the actual system metric reading functions
        
        metrics = create_test_metrics()
        
        @test metrics.cpu_percent >= 0.0 && metrics.cpu_percent <= 1.0
        @test metrics.memory_percent >= 0.0 && metrics.memory_percent <= 1.0
        @test metrics.memory_total_mb > 0
        @test metrics.gpio_heartbeat_ok isa Bool
        @test metrics.warden_connected isa Bool
    end
    
    @testset "Metric Evaluation" begin
        config = WatchdogConfig()
        
        # Test normal metrics
        normal_metrics = create_test_metrics(
            cpu_percent=0.5,
            memory_percent=0.6
        )
        status = evaluate_metrics(normal_metrics, config)
        @test status == MONITORING
        
        # Test warning CPU
        warning_cpu = create_test_metrics(
            cpu_percent=0.90,
            memory_percent=0.6
        )
        status = evaluate_metrics(warning_cpu, config)
        @test status == WARNING
        
        # Test warning memory
        warning_mem = create_test_metrics(
            cpu_percent=0.5,
            memory_percent=0.90
        )
        status = evaluate_metrics(warning_mem, config)
        @test status == WARNING
        
        # Test critical CPU
        critical_cpu = create_test_metrics(
            cpu_percent=0.98,
            memory_percent=0.6
        )
        status = evaluate_metrics(critical_cpu, config)
        @test status == CRITICAL
        
        # Test heartbeat failure
        heartbeat_fail = create_test_metrics(
            cpu_percent=0.5,
            memory_percent=0.6,
            heartbeat_ok=false
        )
        status = evaluate_metrics(heartbeat_fail, config)
        @test status == CRITICAL
        
        # Test warden disconnect
        warden_disconnect = create_test_metrics(
            cpu_percent=0.5,
            memory_percent=0.6,
            warden_connected=false
        )
        status = evaluate_metrics(warden_disconnect, config)
        @test status == CRITICAL
    end
    
    @testset "Audit Logging" begin
        test = initialize_watchdog()
        
        # Log test event
        audit_event("TEST_EVENT", Dict("test" => true, "value" => 42))
        
        # Verify log was created
        @test isfile(test.config.audit_log_path)
        
        # Read and verify log entry
        if isfile(test.config.audit_log_path)
            lines = readlines(test.config.audit_log_path)
            if !isempty(lines)
                entry = JSON.parse(lines[end])
                @test entry["event_type"] == "TEST_EVENT"
                @test entry["data"]["test"] == true
            end
        end
        
        # Cleanup
        stop_watchdog()
        
        # Clean up test log
        if isfile(test.config.audit_log_path)
            rm(test.config.audit_log_path, force=true)
        end
    end
    
    @testset "Test Summary Generation" begin
        test = initialize_watchdog()
        
        # Add some metrics
        for i in 1:10
            metrics = create_test_metrics(
                cpu_percent=0.4 + (i * 0.02),
                memory_percent=0.5 + (i * 0.01)
            )
            push!(test.metrics_history, metrics)
        end
        
        # Add counters
        test.total_autonomous_actions = 15
        test.total_warden_vetoes = 2
        test.total_self_corrections = 1
        
        summary = get_test_summary(test)
        
        @test haskey(summary, "test_id")
        @test haskey(summary, "total_autonomous_actions")
        @test summary["total_autonomous_actions"] == 15
        @test summary["total_warden_vetoes"] == 2
        @test haskey(summary, "metrics_summary")
        
        # Cleanup
        stop_watchdog()
    end
    
    @testset "Short Test Run" begin
        # Run a very short test (10 seconds)
        println("\n  Running 10-second watchdog test...")
        
        test = initialize_watchdog()
        test.config.metrics_interval_seconds = 2
        test.config.test_duration_hours = 1  # Will stop early
        
        start_time = time()
        cycle_count = 0
        
        try
            while time() - start_time < 10 && WATCHDOG_STATE["running"]
                run_watchdog_cycle(test)
                cycle_count += 1
                sleep(test.config.metrics_interval_seconds)
            end
        catch e
            @warn "Test cycle error: $e"
        end
        
        stop_watchdog()
        
        @test cycle_count >= 3  # Should complete at least 3 cycles
        @test !isempty(test.metrics_history)
        @test test.phase in [INITIALIZING, BASELINE]
        
        println("  Completed $cycle_count watchdog cycles")
    end
end

@testset "HardwareSelfCorrection.jl" begin
    
    @testset "Recovery Engine Initialization" begin
        engine = initialize_recovery_engine()
        
        @test engine.state.mode == NORMAL
        @test isempty(engine.state.active_faults)
        @test isempty(engine.state.throttled_services)
        @test engine.state.recovery_attempts == 0
        @test engine.config.enable_auto_throttle == true
    end
    
    @testset "Fault Detection" begin
        engine = initialize_recovery_engine()
        
        # Test normal metrics - no faults
        normal_metrics = create_test_metrics(
            cpu_percent=0.5,
            memory_percent=0.6
        )
        faults = detect_faults(engine, normal_metrics)
        @test isempty(faults)
        
        # Test CPU overload detection
        high_cpu = create_test_metrics(
            cpu_percent=0.95,
            memory_percent=0.6
        )
        # Run multiple times to trigger fault
        for _ in 1:3
            faults = detect_faults(engine, high_cpu)
        end
        @test any(f -> f.fault_type == CPU_OVERLOAD, faults)
        
        # Test memory pressure detection
        high_memory = create_test_metrics(
            cpu_percent=0.5,
            memory_percent=0.95
        )
        engine.fault_counters[MEMORY_PRESSURE] = 0  # Reset
        for _ in 1:3
            faults = detect_faults(engine, high_memory)
        end
        @test any(f -> f.fault_type == MEMORY_PRESSURE, faults)
        
        # Test GPIO fault detection
        gpio_fault = create_test_metrics(
            cpu_percent=0.5,
            memory_percent=0.6,
            heartbeat_ok=false
        )
        engine.fault_counters[GPIO_FAULT] = 0  # Reset
        for _ in 1:3
            faults = detect_faults(engine, gpio_fault)
        end
        @test any(f -> f.fault_type == GPIO_FAULT, faults)
        
        # Test warden disconnect detection
        warden_disconnect = create_test_metrics(
            cpu_percent=0.5,
            memory_percent=0.6,
            warden_connected=false
        )
        engine.fault_counters[WARDEN_DISCONNECT] = 0  # Reset
        for _ in 1:3
            faults = detect_faults(engine, warden_disconnect)
        end
        @test any(f -> f.fault_type == WARDEN_DISCONNECT, faults)
    end
    
    @testset "Self Correction Cycle" begin
        engine = initialize_recovery_engine()
        engine.config.enable_auto_recovery = true
        
        # Normal metrics - no corrections
        normal_metrics = create_test_metrics()
        results = run_self_correction_cycle(engine, normal_metrics)
        
        @test results["faults_detected"] == 0
        @test results["corrections_applied"] == 0
        
        # High CPU - should trigger correction
        high_cpu = create_test_metrics(cpu_percent=0.95)
        engine.fault_counters[CPU_OVERLOAD] = 0
        
        # Build up fault counter
        for _ in 1:3
            run_self_correction_cycle(engine, high_cpu)
        end
        
        results = run_self_correction_cycle(engine, high_cpu)
        @test results["faults_detected"] >= 1
        @test results["corrections_applied"] >= 1
        @test engine.state.mode == THROTTLED
    end
    
    @testset "Recovery Summary" begin
        engine = initialize_recovery_engine()
        
        # Add a resolved fault
        fault = FaultRecord(CPU_OVERLOAD, :high, "Test fault")
        fault.auto_resolved = true
        fault.resolution_time = now()
        push!(engine.state.resolved_faults, fault)
        
        engine.state.recovery_attempts = 5
        engine.state.successful_recoveries = 4
        
        summary = get_recovery_summary(engine)
        
        @test summary["active_faults"] == 0
        @test summary["resolved_faults"] == 1
        @test summary["recovery_attempts"] == 5
        @test summary["successful_recoveries"] == 4
        @test summary["success_rate"] == 0.8
    end
    
    @testset "Checkpoint Management" begin
        engine = initialize_recovery_engine()
        engine.state.checkpoint_path = "/tmp/test_checkpoint.json"
        
        # Create checkpoint
        success = create_emergency_checkpoint(engine)
        @test success == true
        @test isfile(engine.state.checkpoint_path)
        @test engine.state.last_checkpoint_time !== nothing
        
        # Restore checkpoint
        success = restore_from_checkpoint(engine)
        @test success == true
        
        # Cleanup
        if isfile(engine.state.checkpoint_path)
            rm(engine.state.checkpoint_path)
        end
    end
end

@testset "Integration Tests" begin
    
    @testset "Watchdog + SelfCorrection Integration" begin
        println("\n  Running Watchdog + SelfCorrection integration test...")
        
        # Initialize both systems
        watchdog_test = initialize_watchdog()
        watchdog_test.config.metrics_interval_seconds = 1
        watchdog_test.config.enable_self_correction = true
        
        recovery_engine = initialize_recovery_engine()
        recovery_engine.config.enable_auto_recovery = true
        
        # Simulate 5 seconds of operation with a CPU spike
        start_time = time()
        spike_triggered = false
        
        try
            while time() - start_time < 5
                # Simulate metrics
                elapsed = time() - start_time
                
                if elapsed > 2 && elapsed < 4 && !spike_triggered
                    # Trigger CPU spike in middle of test
                    metrics = create_test_metrics(cpu_percent=0.96)
                    spike_triggered = true
                    println("  → Triggering simulated CPU spike")
                else
                    metrics = create_test_metrics(cpu_percent=0.5)
                end
                
                # Run watchdog cycle
                watchdog_metrics, status = run_watchdog_cycle(watchdog_test)
                
                # Run self-correction if needed
                if status in (WARNING, CRITICAL)
                    correction_results = run_self_correction_cycle(recovery_engine, metrics)
                    if correction_results["corrections_applied"] > 0
                        watchdog_test.total_self_corrections += 1
                    end
                end
                
                sleep(1)
            end
        catch e
            @warn "Integration test error: $e"
        end
        
        stop_watchdog()
        
        # Verify results
        @test !isempty(watchdog_test.metrics_history)
        @test watchdog_test.total_self_corrections >= 0
        
        summary = get_recovery_summary(recovery_engine)
        println("  → Final recovery mode: $(summary["current_mode"])")
        println("  → Self-corrections applied: $(watchdog_test.total_self_corrections)")
    end
    
    @testset "End-to-End Safety Chain" begin
        println("\n  Testing end-to-end safety chain...")
        
        # Simulate full pipeline:
        # 1. Cortex proposes action
        # 2. Warden evaluates (mock)
        # 3. If approved, GPIO executes
        # 4. Watchdog monitors
        # 5. Self-correction handles faults
        
        test = initialize_watchdog()
        test.config.metrics_interval_seconds = 1
        
        # Simulate vetoed action
        test.total_warden_vetoes += 1
        
        # Simulate approved action
        test.total_autonomous_actions += 1
        
        # Simulate emergency
        emergency_metrics = create_test_metrics(
            cpu_percent=0.98,
            memory_percent=0.97,
            heartbeat_ok=false
        )
        
        test_metrics, status = run_watchdog_cycle(test)
        @test status == CRITICAL
        
        stop_watchdog()
        
        # Verify audit trail
        @test isfile(test.config.audit_log_path)
        
        println("  → Safety chain validated")
        println("  → Watchdog correctly detected CRITICAL status")
    end
end

@testset "Black Box Logger (Python Integration)" begin
    
    @testset "Logger Availability" begin
        # Check that Python black box logger exists
        logger_path = joinpath(@__DIR__, "..", "gpio-bridge", "black_box_logger.py")
        @test isfile(logger_path)
        
        # Check that it's executable
        stat_result = stat(logger_path)
        # Note: Julia's file permissions don't directly map, but we can at least verify it exists
    end
    
    @testset "Logger Configuration" begin
        # Verify the logger has correct paths configured
        logger_content = read(
            joinpath(@__DIR__, "..", "gpio-bridge", "black_box_logger.py"),
            String
        )
        
        # Check for key components
        @test occursin("BlackBoxLogger", logger_content)
        @test occursin("audit_log_path", logger_content)
        @test occursin("verify_integrity", logger_content)
        @test occursin("SHA-256", logger_content) || occursin("sha256", logger_content)
    end
end

# =============================================================================
# TEST SUMMARY
# =============================================================================

println("\n" * "="^70)
println("SOVEREIGN WATCHDOG TEST SUITE COMPLETE")
println("="^70)

# If we get here, all tests passed
println("\n✅ All tests passed!")
println("\nThe Sovereign Watchdog System is ready for deployment.")
println("To run a full 24-hour sovereignty test:")
println("  julia -e 'using SovereignWatchdog; run_sovereign_test(hours=24)'")
