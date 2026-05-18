#!/usr/bin/env julia
# Test script for Julia brain instability fixes

# Include the Core.jl module directly
include(joinpath(@__DIR__, "adaptive-kernel", "brain", "itheris_core", "itheris_core_v2.jl"))

using .ITHERISCore
using Test

println("Testing Julia Brain Instability Fixes")
println("=" ^ 60)

# Test 1: GradientFailureTracker initialization
println("\n[Test 1] GradientFailureTracker initialization")
tracker = GradientFailureTracker()
@test tracker.warning_threshold == 10
@test tracker.critical_threshold == 20
@test tracker.recovery_threshold == 30
@test tracker.consecutive_failure_window == 60.0
@test tracker.safe_mode_active == false
@test tracker.backoff_count == 0
@test tracker.circuit_breaker_open == false
println("✓ GradientFailureTracker initialized with correct thresholds")

# Test 2: Gradient failure recording
println("\n[Test 2] Gradient failure recording")
status = record_gradient_failure!(tracker, network_type=:value)
@test tracker.value_failures == 1
@test tracker.consecutive_failures == 1
println("✓ Gradient failure recorded correctly")

# Test 3: Gradient success recording
println("\n[Test 3] Gradient success recording")
status = record_gradient_success!(tracker)
@test tracker.success_count == 1
@test tracker.consecutive_failures == 0
println("✓ Gradient success recorded correctly")

# Test 4: Exponential backoff calculation
println("\n[Test 4] Exponential backoff calculation")
# Reset tracker to test backoff
tracker.consecutive_failures = 5
delay = get_backoff_delay(tracker)
@test delay > 0  # Should have delay for 5+ failures
println("✓ Backoff delay calculated: $delay seconds")

# Test 5: Circuit breaker tripping
println("\n[Test 5] Circuit breaker tripping")
tracker.value_failures = 5
should_trip = should_trip_circuit_breaker(tracker, :value)
@test should_trip == true
println("✓ Circuit breaker should trip after 5 failures")

# Test 6: Circuit breaker state
println("\n[Test 6] Circuit breaker state management")
open_circuit_breaker!(tracker, :value)
@test is_circuit_breaker_open(tracker, :value) == true
close_circuit_breaker!(tracker, :value)
@test is_circuit_breaker_open(tracker, :value) == false
println("✓ Circuit breaker state management works")

# Test 7: Time-based consecutive failure window
println("\n[Test 7] Time-based consecutive failure window")
tracker.consecutive_failures = 5
tracker.first_consecutive_failure_time = time() - 120  # 2 minutes ago
# Record another failure - should reset due to time window
status = record_gradient_failure!(tracker, network_type=:value)
@test tracker.consecutive_failures == 1  # Should reset
println("✓ Time-based window resets consecutive failures")

# Test 8: Gradient status
println("\n[Test 8] Gradient status")
tracker.consecutive_failures = 15
status = get_gradient_status(tracker)
@test status == :warning  # 15 >= warning threshold (10)
println("✓ Gradient status correctly reports warning")

# Test 9: Gradient stats
println("\n[Test 9] Gradient statistics")
stats = get_gradient_stats(tracker)
@test haskey(stats, :failure_count)
@test haskey(stats, :consecutive_failures)
@test haskey(stats, :status)
println("✓ Gradient statistics returned correctly")

# Test 10: Tracker reset
println("\n[Test 10] Tracker reset")
reset_gradient_tracker!(tracker)
@test tracker.failure_count == 0
@test tracker.consecutive_failures == 0
@test tracker.safe_mode_active == false
@test tracker.backoff_count == 0
@test tracker.circuit_breaker_open == false
println("✓ Tracker reset successfully")

println("\n" * "=" ^ 60)
println("All tests passed! ✓")
println("=" ^ 60)
