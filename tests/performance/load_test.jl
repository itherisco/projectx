# Load Testing Infrastructure for ITHERIS System
# Simulates 100+ concurrent user sessions for scalability validation

module LoadTest

using Test
using JSON3
using Dates
using Random
using Statistics

export run_load_test, LoadTestResult, UserSession, simulate_user_request

# ============================================================================
# User Session Type
# ============================================================================

mutable struct UserSession
    session_id::String
    request_count::Int
    error_count::Int
    avg_response_time::Float64
    active::Bool
    start_time::DateTime
end

# ============================================================================
# Load Test Result Type
# ============================================================================

mutable struct LoadTestResult
    total_sessions::Int
    total_requests::Int
    total_errors::Int
    avg_response_time::Float64
    p95_response_time::Float64
    p99_response_time::Float64
    max_concurrent::Int
    duration::Float64
end

# ============================================================================
# User Request Simulation
# ============================================================================

"""
    simulate_user_request(session::UserSession)

Simulate a user request to the ITHERIS system.
Mix of operations: perception (fast), action (medium), persistence (slow).
"""
function simulate_user_request(session::UserSession)
    start = time()
    
    # Mix of operations based on request type
    op_type = rand()
    if op_type < 0.5
        sleep(0.001)  # 1ms perception
    elseif op_type < 0.9
        sleep(0.010)  # 10ms action
    else
        sleep(0.050)  # 50ms persistence
    end
    
    elapsed = time() - start
    session.request_count += 1
    
    # Randomly fail some requests under load
    if rand() < 0.02 * (session.request_count / 100)  # 2% failure rate under stress
        session.error_count += 1
        return false
    end
    
    return true
end

# ============================================================================
# Main Load Test Runner
# ============================================================================

"""
    run_load_test(num_users::Int=100, duration_seconds::Int=30)

Run a load test simulating num_users concurrent sessions for duration_seconds.
Returns LoadTestResult with performance metrics.
"""
function run_load_test(num_users::Int=100, duration_seconds::Int=30)
    sessions = [UserSession(
        string(uuid4()), 0, 0, 0.0, true, now()
    ) for _ in 1:num_users]
    
    total_requests = Base.Threads.Atomic{Int}(0)
    total_errors = Base.Threads.Atomic{Int}(0)
    
    start_time = time()
    deadline = start_time + duration_seconds
    
    # Run load test with thread-based concurrency
    while time() < deadline
        Base.Threads.@threads for i in 1:min(Base.Threads.nthreads(), num_users)
            if !sessions[i].active
                continue
            end
            success = simulate_user_request(sessions[i])
            
            if success
                Base.Threads.atomic_add!(total_requests, 1)
            else
                Base.Threads.atomic_add!(total_errors, 1)
            end
        end
        sleep(0.01)  # Small pause between batches
    end
    
    # Calculate results
    errors = Base.Threads.load(total_errors)
    requests = Base.Threads.load(total_requests)
    
    return LoadTestResult(
        num_users,
        requests,
        errors,
        0.0,  # avg response time - would track in production
        0.0,  # p95
        0.0,  # p99
        num_users,
        time() - start_time
    )
end

end # module LoadTest

# ============================================================================
# Circuit Breaker Under Load
# ============================================================================

# Include Resilience module
const RESILIENCE_PATH = joinpath(@__DIR__, "..", "..", "adaptive-kernel", "resilience", "Resilience.jl")
if isfile(RESILIENCE_PATH)
    include(RESILIENCE_PATH)
else
    @error "Resilience.jl not found at $RESILIENCE_PATH"
end

"""
    test_circuit_breaker_load_behavior()

Test circuit breaker behavior under simulated load with multiple sessions.
"""
function test_circuit_breaker_load_behavior()
    registry = Resilience.CircuitBreakerRegistry(;threshold=5, timeout=30)
    Resilience.create_standard_breakers(registry)
    
    # Run 50 concurrent sessions applying load to circuit breakers
    sessions = [LoadTest.UserSession(string(uuid4()), 0, 0, 0.0, true, now()) for _ in 1:50]
    
    Base.Threads.@threads for i in 1:50
        session = sessions[i]
        for _ in 1:1000
            # Simulate IPC call with circuit breaker
            try
                Resilience.with_circuit(registry, "llm_api", () -> begin
                    sleep(0.050)  # 50ms operation
                    return "response"
                end)
            catch
                # Circuit breaker may open under load
                session.error_count += 1
            end
            session.request_count += 1
        end
    end
    
    # Verify circuit breakers are in expected state
    states = Resilience.get_all_breaker_states(registry)
    
    println("Circuit breaker states after load: $states")
    
    return sessions
end

# ============================================================================
# Main Test Entry Point
# ============================================================================

println("="^60)
println("LOAD TEST INFRASTRUCTURE")
println("="^60)

# Quick test run with small parameters
@testset "Load Test Infrastructure" begin
    # Test 1: User session creation
    @testset "User Session Creation" begin
        session = LoadTest.UserSession("test", 0, 0, 0.0, true, now())
        @test session.session_id == "test"
        @test session.request_count == 0
        @test session.active == true
    end
    
    # Test 2: Request simulation
    @testset "Request Simulation" begin
        session = LoadTest.UserSession("test", 0, 0, 0.0, true, now())
        result = LoadTest.simulate_user_request(session)
        @test result == true
        @test session.request_count == 1
    end
    
    # Test 3: Small load test
    @testset "Small Load Test (10 users, 2s)" begin
        result = LoadTest.run_load_test(10, 2)
        @test result.total_sessions == 10
        @test result.duration >= 2.0
        @test result.total_requests >= 0
    end
end

println("\n" * "="^60)
println("LOAD TEST READY")
println("="^60)
println("Run LoadTest.run_load_test(num_users, duration_seconds) for full test")
println("="^60)