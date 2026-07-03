# Post-Launch Testing Gaps Implementation Plan

**Date:** 2026-07-03  
**Priority:** P2 (Medium - Post-Launch)

## Overview

Four critical post-launch testing gaps identified in TEST_COVERAGE_REVIEW.md that require implementation for production readiness:

1. Concurrent circuit breaker registry access tests
2. Chaos engineering with live daemon
3. Performance baselining + regression tracking
4. Load testing (100+ concurrent users)

---

## Gap 1: Concurrent Circuit Breaker Registry Access

### Objective
Add tests for parallel task spawning with circuit breaker registry to detect race conditions.

### Current State
- T-PERF-003 design exists but not implemented (TEST_COVERAGE_REVIEW.md:100)
- Current test in `test_circuit_breaker.jl:242-255` only tests sequential failures
- `Resilience.jl` uses `Dict{String, CircuitBreaker}` without thread safety

### Implementation Plan

#### Rust Layer Tests (`itheris-daemon/src/ffi.rs`)
Add concurrent FFI tests for brick registry operations:

```rust
#[cfg(test)]
mod concurrent_registry_tests {
    use super::*;
    use std::thread;
    use std::sync::Arc;

    #[test]
    #[serial]
    fn test_concurrent_brick_registration() {
        clear_brick_registry();
        let barrier = Arc::new(Barrier::new(10));
        let mut handles = vec![];

        for i in 0..10 {
            let barrier = barrier.clone();
            handles.push(thread::spawn(move || {
                barrier.wait();
                let brick_id = CString::new(format!("concurrent_brick_{}", i)).unwrap();
                let device_type = CString::new("sensor").unwrap();
                register_lego_brick(brick_id.as_ptr(), device_type.as_ptr())
            }));
        }

        for handle in handles {
            handle.join().unwrap();
        }

        assert_eq!(get_registered_brick_count(), 10);
    }

    #[test]
    #[serial]
    fn test_concurrent_lookup_and_unregister() {
        clear_brick_registry();
        // Pre-register bricks
        for i in 0..5 {
            let brick_id = CString::new(format!("shared_brick_{}", i)).unwrap();
            let device_type = CString::new("shared").unwrap();
            register_lego_brick(brick_id.as_ptr(), device_type.as_ptr());
        }

        let barrier = Arc::new(Barrier::new(20));
        let mut handles = vec![];

        // 10 threads reading, 10 threads unregistering
        for i in 0..20 {
            let barrier = barrier.clone();
            handles.push(thread::spawn(move || {
                barrier.wait();
                let brick_id = CString::new(format!("shared_brick_{}", i % 5)).unwrap();
                if i < 10 {
                    lookup_lego_brick(brick_id.as_ptr())
                } else {
                    unregister_lego_brick(brick_id.as_ptr())
                }
            }));
        }

        for handle in handles {
            handle.join().unwrap();
        }
    }
}
```

#### Julia Layer Tests (`tests/performance/test_circuit_breaker.jl`)
Add concurrent registry access test using `Threads.@threads`:

```julia
# Add to test_circuit_breaker.jl after Test 11
using Base.Threads: @threads, Atomic

@testset "Concurrent Registry Access (T-PERF-003)" begin
    registry = CircuitBreakerRegistry(;threshold=5, timeout=60)
    
    # Pre-populate breakers
    for i in 1:5
        get_breaker(registry, "breaker_$i"; threshold=3)
    end
    
    # Atomic counter for tracking concurrent operations
    success_count = Atomic{Int}(0)
    failure_count = Atomic{Int}(0)
    
    # Concurrent access test
    @threads for thread_id in 1:Threads.nthreads()
        for i in 1:100
            # Mix of read/write operations
            breaker_name = "breaker_$(rand(1:5))"
            cb = get_breaker(registry, breaker_name)
            
            # Record success/failure
            if cb !== nothing
                atomic_add!(success_count, 1)
            else
                atomic_add!(failure_count, 1)
            end
        end
    end
    
    @test load(success_count) > 0
    @test load(failure_count) == 0
    
    # Verify no corruption to existing breakers
    states = get_all_breaker_states(registry)
    @test length(states) == 5
end
```

### Files to Modify
- `itheris-daemon/src/ffi.rs` - Add concurrent tests module (lines 1628-1629 area)
- `tests/performance/test_circuit_breaker.jl` - Add concurrent test after Test 11

### Dependencies
- `parking_lot` already in Cargo.toml for Mutex
- Julia `Threads` module (built-in)

---

## Gap 2: Chaos Engineering with Live Daemon

### Objective
Extend chaos tests to work with actual daemon processes for resilience validation.

### Current State
- `test_chaos_enhanced.jl` has chaos injection framework but uses mocked functions
- Mock daemon exists in `tests/mocks/MockDaemon.jl` but not integrated
- Integration tests blocked awaiting daemon socket

### Implementation Plan

#### Extend MockDaemon for Live Chaos Integration

1. Add daemon lifecycle management to `MockDaemon.jl`:
```julia
# Add to MockDaemon.jl
mutable struct LiveDaemonController
    socket_path::String
    pid::Union{Int, Nothing}
    chaos_injections::Vector{Dict{String, Any}}
end

function start_live_daemon(socket_dir::String=".itheris/run"; no_tui::Bool=true)
    # Ensure socket directory exists
    mkpath(socket_dir)
    
    # Start daemon process with chaos configuration
    cmd = `./run_itheris.sh $no_tui --chaos-enabled`
    proc = run(pipeline(cmd), stdout="daemon_chaos.log", stderr="daemon_chaos.log")
    
    # Wait for socket
    deadline = time() + 10.0
    while !isfile(joinpath(socket_dir, "itheris.sock")) && time() < deadline
        sleep(0.1)
    end
    
    return proc
end

function inject_daemon_chaos(controller::LiveDaemonController, chaos_type::Symbol, intensity::Float64)
    # Send chaos injection command via control socket
    # Implementation varies by daemon architecture
end
```

2. Create `tests/performance/chaos_daemon_integration.jl`:
```julia
# Chaos tests that require live daemon
using Test
using JSON

include("../mocks/MockDaemon.jl")

@testset "Chaos: Live Daemon Integration" begin
    state = try
        MockDaemon.init_mock_daemon()
        
        # Test 1: Chaos during daemon startup
        @testset "Startup Chaos Injection" begin
            config = ChaosConfig(enabled=true, latency_probability=1.0, log_injections=true)
            MockDaemon.set_response_delay(2.0)  # 2s delay simulates slow startup
            
            # Attempt integration initialization
            result = MockDaemon.mock_kernel_call("kernel_init", [])
            @test result[:success] == true
        end
        
        # Test 2: Network partition during IPC
        @testset "Network Partition During IPC" begin
            config = ChaosConfig(enabled=true, timeout_probability=1.0, log_injections=false)
            # Would inject actual network partition with live daemon
        end
        
        # Test 3: Memory pressure cascade
        @testset "Memory Pressure Cascade" begin
            config = ChaosConfig(enabled=true, memory_pressure_mb=500, log_injections=false)
            # Would monitor daemon memory response
        end
    finally
        MockDaemon.shutdown_mock_daemon()
    end
end
```

### Files to Modify
- `tests/mocks/MockDaemon.jl` - Extend with live daemon control
- `tests/performance/chaos_daemon_integration.jl` - New file for daemon chaos tests

### Dependencies
- Test suite needs daemon socket at `~/.itheris/run/itheris.sock`
- `ChaosInjector.jl` already provides injection primitives

---

## Gap 3: Performance Baselining + Regression Tracking

### Objective
Establish automated performance baselines and track regressions over time.

### Current State
- `neural_operations_benchmarks.jl` captures single-run benchmarks
- No historical tracking or regression detection
- No CI integration

### Implementation Plan

#### Enhanced Benchmark Suite

1. Modify `tests/performance/neural_operations_benchmarks.jl`:
```julia
# Add to NeuralBenchmarks module
const BASELINE_FILE = "neural_baseline.json"
const REGRESSION_THRESHOLD = 0.15  # 15% degradation triggers alert

struct BaselineResult
    name::String
    ops_per_sec::Float64
    timestamp::DateTime
    julia_version::String
end

function save_baseline(results::Vector{BenchmarkResult})
    baseline_data = [
        Dict(
            "name" => r.name,
            "ops_per_sec" => r.ops_per_sec,
            "timestamp" => string(now()),
            "julia_version" => string(VERSION)
        ) for r in results
    ]
    open(BASELINE_FILE, "w") do f
        JSON3.write(f, baseline_data)
    end
end

function check_regression(current::BenchmarkResult, baseline_ops::Float64)
    if baseline_ops > 0
        degradation = (baseline_ops - current.ops_per_sec) / baseline_ops
        return degradation > REGRESSION_THRESHOLD
    end
    return false
end

function run_with_regression_check(iterations::Int=1000)
    results = BenchmarkResult[]
    
    # Load baseline if exists
    baseline = if isfile(BASELINE_FILE)
        JSON3.read(read(BASELINE_FILE, String), Vector{Dict})
    else
        Dict{String, Float64}()
    end
    
    for (name, fn, iters) in benchmark_specs()
        result = run_benchmark(name, fn, iters)
        if haskey(baseline, name)
            if check_regression(result, baseline[name])
                @warn "Performance regression detected for $name" 
                    current=result.ops_per_sec baseline=baseline[name]
            end
        end
        push!(results, result)
    end
    
    save_baseline(results)
    return results
end
```

2. Add GitHub Actions workflow (`.github/workflows/performance.yml`):
```yaml
name: Performance Regression
on:
  schedule:
    - cron: '0 2 * * 1'  # Weekly Monday 2AM
  workflow_dispatch:

jobs:
  benchmark:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: julia-actions/setup-julia@v2
        with:
          version: '1.10'
      - name: Run benchmarks
        run: |
          cd /home/badra/Documents/devcopultra/projectx
          julia --project=. -e 'include("adaptive-kernel/Resilience.jl"); using .Resilience; include("tests/performance/neural_operations_benchmarks.jl")'
      - name: Check for regressions
        run: |
          # Compare against baseline stored in repo
```

### Files to Modify
- `tests/performance/neural_operations_benchmarks.jl` - Add baseline tracking
- `.github/workflows/performance.yml` - New file (requires creation)

### Dependencies
- `JSON3` already in test dependencies
- GitHub Actions for CI automation

---

## Gap 4: Load Testing (100+ Concurrent Users)

### Objective
Simulate 100+ concurrent user sessions to validate scalability.

### Current State
- No load testing infrastructure exists
- Stress tests are single-session focused
- System designed for single-user autonomous operation

### Implementation Plan

#### Load Test Simulator (`tests/performance/load_test.jl`)

```julia
module LoadTest

using Test
using JSON
using Dates
using Random
using Base.Threads: @threads, nthreads, Atomic

export run_load_test, LoadTestResult, UserSession

mutable struct UserSession
    session_id::String
    request_count::Int
    error_count::Int
    avg_response_time::Float64
    active::Bool
    start_time::DateTime
end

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

function simulate_user_request(session::UserSession)
    # Simulate kernel operation for a user
    # This would call actual IPC if daemon available, or mock
    start = time()
    
    # Mix of operations:
    # - Perception encoding (fast)
    # - Action execution (medium)
    # - State persistence (slow)
    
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

function run_load_test(num_users::Int=100, duration_seconds::Int=30)
    sessions = [UserSession(
        string(uuid4()), 0, 0, 0.0, true, now()
    ) for _ in 1:num_users]
    
    total_requests = Atomic{Int}(0)
    total_errors = Atomic{Int}(0)
    response_times = Float64[]
    
    start_time = time()
    deadline = start_time + duration_seconds
    
    # Run load test
    while time() < deadline
        @threads for i in 1:min(nthreads(), num_users)
            session = sessions[i]
            success = simulate_user_request(session)
            
            if success
                atomic_add!(total_requests, 1)
            else
                atomic_add!(total_errors, 1)
            end
            
            # Track concurrent activity
            if session.request_count > 0
                push!(response_times, time() - start_time)
            end
        end
        sleep(0.01)  # Small pause between batches
    end
    
    # Calculate results
    errors = load(total_errors)
    requests = load(total_requests)
    
    sort!(response_times)
    
    return LoadTestResult(
        num_users,
        requests,
        errors,
        mean(response_times),
        response_times[max(1, floor(Int, length(response_times) * 0.95)],
        response_times[max(1, floor(Int, length(response_times) * 0.99)],
        num_users,
        time() - start_time
    )
end

end # module
```

### Integration with Circuit Breaker

Create `tests/performance/circuit_breaker_under_load.jl`:
```julia
# Test circuit breaker behavior under load
using .LoadTest
using .Resilience

function test_circuit_breaker_load_behavior()
    registry = CircuitBreakerRegistry(;threshold=5, timeout=30)
    create_standard_breakers(registry)
    
    # Run 50 concurrent sessions applying load to circuit breakers
    sessions = [UserSession(string(uuid4()), 0, 0, 0.0, true, now()) for _ in 1:50]
    
    @threads for i in 1:50
        for _ in 1:1000
            # Simulate IPC call with circuit breaker
            try
                with_circuit(registry, "llm_api", () -> begin
                    sleep(0.050)  # 50ms operation
                    return "response"
                end)
            catch e
                # Circuit breaker may open under load
                sessions[i].error_count += 1
            end
            sessions[i].request_count += 1
        end
    end
    
    # Verify circuit breakers are in expected state
    states = get_all_breaker_states(registry)
    # Under load, some breakers may have opened
    
    return sessions
end
```

### Files to Modify
- `tests/performance/load_test.jl` - New file
- `tests/performance/circuit_breaker_under_load.jl` - New file

### Dependencies
- Julia `Base.Threads` (built-in)
- `Statistics` (built-in)

---

## Execution Order

| Task | Priority | Effort | Dependencies |
|------|----------|--------|--------------|
| Concurrent circuit breaker tests | High | 2-4 hrs | Rust tests, Julia Threads |
| Load testing infrastructure | High | 4-8 hrs | Thread support, mock IPC |
| Chaos daemon integration | Medium | 1-2 days | Live daemon socket |
| Performance baselining CI | Medium | 1-2 days | GitHub Actions |

## Verification Commands

```bash
# Run Rust concurrent tests
cd /home/badra/Documents/devcopultra/projectx/itheris-daemon
cargo test --test-threads=1 concurrent_registry_tests

# Run Julia concurrent tests
julia --project=. tests/performance/test_circuit_breaker.jl

# Run load tests
julia --project=. tests/performance/load_test.jl

# Run chaos tests
julia --project=. tests/performance/chaos_daemon_integration.jl

# Run performance benchmarks with baseline check
julia --project=. tests/performance/neural_operations_benchmarks.jl
```

---

## Success Criteria

1. **Concurrent Access Tests**: No race conditions detected in registry access, all tests pass deterministically
2. **Chaos Engineering**: Tests run against live daemon, verify resilience patterns
3. **Performance Baselining**: Baseline file created, regression detection working
4. **Load Testing**: System handles 100 concurrent sessions without crash, circuit breakers activate appropriately under load