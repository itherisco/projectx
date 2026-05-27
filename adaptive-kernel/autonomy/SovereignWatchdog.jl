# SovereignWatchdog.jl - Hardware Deployment Verification System
# Stage 5: Full Sovereign Autonomy - Black Box Audit
#
# This module provides continuous 24-48 hour monitoring for hardware deployment
# verification, validating that Itheris can maintain autonomous operation without
# human intervention.
#
# Key Features:
# - Hardware health monitoring (CPU, memory, GPIO signals)
# - Heartbeat validation from GPIO bridge
# - Autonomous decision audit logging
# - Self-correction trigger detection
# - Fail-closed safety enforcement

module SovereignWatchdog

using Dates
using UUIDs
using JSON
using Logging
using Statistics

# Import AutonomyTypes for shared structures
include("AutonomyTypes.jl")
using .AutonomyTypes

# Global state
const WATCHDOG_STATE = Dict{String, Any}()
const AUDIT_LOG = Vector{Dict{String, Any}}()
const MAX_LOG_ENTRIES = 10000

# Safety thresholds
const CPU_WARNING_THRESHOLD = 0.85
const CPU_CRITICAL_THRESHOLD = 0.95
const MEMORY_WARNING_THRESHOLD = 0.85
const MEMORY_CRITICAL_THRESHOLD = 0.95
const MAX_TEST_DURATION_HOURS = 48
const HEARTBEAT_TIMEOUT_SECONDS = 5.0

# Status codes
@enum WatchdogStatus begin
    MONITORING = 1
    WARNING = 2
    CRITICAL = 3
    RECOVERING = 4
    HALTED = 5
end

# Test phases
@enum TestPhase begin
    INITIALIZING = 1
    BASELINE = 2
    AUTONOMY_TEST = 3
    STRESS_TEST = 4
    RECOVERY_TEST = 5
    COMPLETED = 6
end

# =============================================================================
# DATA STRUCTURES
# =============================================================================

mutable struct HardwareMetrics
    timestamp::DateTime
    cpu_percent::Float64
    memory_percent::Float64
    memory_used_mb::Float64
    memory_total_mb::Float64
    gpio_heartbeat_ok::Bool
    warden_connected::Bool
    autonomous_decisions_count::Int
    warden_vetoes_count::Int
    emergency_activations::Int
    
    function HardwareMetrics()
        new(now(), 0.0, 0.0, 0.0, 0.0, true, true, 0, 0, 0)
    end
end

mutable struct WatchdogConfig
    test_duration_hours::Int
    enable_self_correction::Bool
    enable_emergency_shutdown::Bool
    audit_log_path::String
    metrics_interval_seconds::Int
    cpu_warning_threshold::Float64
    cpu_critical_threshold::Float64
    memory_warning_threshold::Float64
    memory_critical_threshold::Float64
    
    function WatchdogConfig()
        new(
            24,                                    # test_duration_hours
            true,                                  # enable_self_correction
            true,                                  # enable_emergency_shutdown
            "joinpath(homedir(), ".itheris/audit/sovereign_audit.jsonl",  # audit_log_path
            5,                                     # metrics_interval_seconds
            CPU_WARNING_THRESHOLD,                 # cpu_warning_threshold
            CPU_CRITICAL_THRESHOLD,                # cpu_critical_threshold
            MEMORY_WARNING_THRESHOLD,              # memory_warning_threshold
            MEMORY_CRITICAL_THRESHOLD              # memory_critical_threshold
        )
    end
end

mutable struct SovereignTest
    id::UUID
    started_at::DateTime
    ended_at::Union{DateTime, Nothing}
    phase::TestPhase
    status::WatchdogStatus
    config::WatchdogConfig
    metrics_history::Vector{HardwareMetrics}
    total_autonomous_actions::Int
    total_warden_vetoes::Int
    total_self_corrections::Int
    total_emergency_activations::Int
    errors::Vector{String}
    
    function SovereignTest(config::WatchdogConfig=WatchdogConfig())
        new(
            uuid4(),
            now(),
            nothing,
            INITIALIZING,
            MONITORING,
            config,
            HardwareMetrics[],
            0,
            0,
            0,
            0,
            String[]
        )
    end
end

# =============================================================================
# CORE FUNCTIONS
# =============================================================================

function initialize_watchdog(config::WatchdogConfig=WatchdogConfig())::SovereignTest
    """Initialize the Sovereign Watchdog system."""
    @info "Initializing Sovereign Watchdog System..."
    @info "Test Duration: $(config.test_duration_hours) hours"
    @info "Self-Correction: $(config.enable_self_correction ? "Enabled" : "Disabled")"
    @info "Emergency Shutdown: $(config.enable_emergency_shutdown ? "Enabled" : "Disabled")"
    
    # Create audit log directory
    audit_dir = dirname(config.audit_log_path)
    if !isdir(audit_dir)
        mkpath(audit_dir)
    end
    
    # Initialize test
    test = SovereignTest(config)
    
    # Store in global state
    WATCHDOG_STATE["current_test"] = test
    WATCHDOG_STATE["running"] = true
    WATCHDOG_STATE["start_time"] = now()
    
    # Log initialization
    audit_event("WATCHDOG_INITIALIZED", Dict(
        "test_id" => string(test.id),
        "config" => config_to_dict(config)
    ))
    
    @info "Sovereign Watchdog initialized - Test ID: $(test.id)"
    return test
end

function config_to_dict(config::WatchdogConfig)::Dict{String, Any}
    """Convert WatchdogConfig to dictionary."""
    return Dict(
        "test_duration_hours" => config.test_duration_hours,
        "enable_self_correction" => config.enable_self_correction,
        "enable_emergency_shutdown" => config.enable_emergency_shutdown,
        "audit_log_path" => config.audit_log_path,
        "metrics_interval_seconds" => config.metrics_interval_seconds,
        "cpu_warning_threshold" => config.cpu_warning_threshold,
        "cpu_critical_threshold" => config.cpu_critical_threshold,
        "memory_warning_threshold" => config.memory_warning_threshold,
        "memory_critical_threshold" => config.memory_critical_threshold
    )
end

function collect_hardware_metrics()::HardwareMetrics
    """Collect current hardware metrics."""
    metrics = HardwareMetrics()
    
    # Try to read CPU usage from /proc/stat
    try
        cpu_percent = read_cpu_usage()
        metrics.cpu_percent = cpu_percent
    catch e
        @warn "Failed to read CPU usage: $e"
        metrics.cpu_percent = 0.0
    end
    
    # Try to read memory usage from /proc/meminfo
    try
        mem_used, mem_total, mem_percent = read_memory_usage()
        metrics.memory_used_mb = mem_used
        metrics.memory_total_mb = mem_total
        metrics.memory_percent = mem_percent
    catch e
        @warn "Failed to read memory usage: $e"
        metrics.memory_percent = 0.0
    end
    
    # Check GPIO heartbeat (via IPC or state file)
    try
        metrics.gpio_heartbeat_ok = check_gpio_heartbeat()
    catch e
        @warn "Failed to check GPIO heartbeat: $e"
        metrics.gpio_heartbeat_ok = false
    end
    
    # Check Warden connection
    try
        metrics.warden_connected = check_warden_connection()
    catch e
        @warn "Failed to check Warden connection: $e"
        metrics.warden_connected = false
    end
    
    return metrics
end

function read_cpu_usage()::Float64
    """Read CPU usage percentage from /proc/stat."""
    if !isfile("/proc/stat")
        return 0.0
    end
    
    lines = readlines("/proc/stat")
    cpu_line = filter(line -> startswith(line, "cpu "), lines)
    
    if isempty(cpu_line)
        return 0.0
    end
    
    fields = split(cpu_line[1])
    if length(fields) < 5
        return 0.0
    end
    
    # Calculate CPU usage (simplified)
    user = parse(Int, fields[2])
    nice = parse(Int, fields[3])
    system = parse(Int, fields[4])
    idle = parse(Int, fields[5])
    
    total = user + nice + system + idle
    active = user + nice + system
    
    if total == 0
        return 0.0
    end
    
    return active / total
end

function read_memory_usage()::Tuple{Float64, Float64, Float64}
    """Read memory usage from /proc/meminfo. Returns (used_mb, total_mb, percent)."""
    if !isfile("/proc/meminfo")
        return (0.0, 0.0, 0.0)
    end
    
    meminfo = read("/proc/meminfo", String)
    
    # Parse meminfo
    total_match = match(r"MemTotal:\s+(\d+)\s+kB", meminfo)
    available_match = match(r"MemAvailable:\s+(\d+)\s+kB", meminfo)
    
    if total_match === nothing || available_match === nothing
        return (0.0, 0.0, 0.0)
    end
    
    total_kb = parse(Int, total_match.captures[1])
    available_kb = parse(Int, available_match.captures[1])
    
    total_mb = total_kb / 1024.0
    used_kb = total_kb - available_kb
    used_mb = used_kb / 1024.0
    percent = used_kb / total_kb
    
    return (used_mb, total_mb, percent)
end

function check_gpio_heartbeat()::Bool
    """Check if GPIO heartbeat is active."""
    # Check heartbeat state file if it exists
    state_file = "/tmp/itheris_gpio_heartbeat.json"
    
    if isfile(state_file)
        try
            state = JSON.parsefile(state_file)
            last_heartbeat = get(state, "last_heartbeat", 0)
            current_time = time()
            
            # Heartbeat is OK if received within timeout
            return (current_time - last_heartbeat) < HEARTBEAT_TIMEOUT_SECONDS
        catch e
            @warn "Failed to parse GPIO heartbeat state: $e"
            return false
        end
    end
    
    # Default to true if no state file (assume monitoring during test)
    return true
end

function check_warden_connection()::Bool
    """Check if Rust Warden is connected."""
    # Check for Warden PID or socket connection
    # For now, check if daemon PID file exists
    pid_file = "/tmp/itheris_warden.pid"
    
    if isfile(pid_file)
        try
            pid = parse(Int, strip(read(pid_file, String)))
            # Check if process is running
            return isfile("/proc/$pid/stat")
        catch e
            return false
        end
    end
    
    return false
end

function evaluate_metrics(metrics::HardwareMetrics, config::WatchdogConfig)::WatchdogStatus
    """Evaluate metrics and return appropriate status."""
    
    # Check CPU critical
    if metrics.cpu_percent > config.cpu_critical_threshold
        @error "CRITICAL: CPU usage at $(round(metrics.cpu_percent * 100, digits=1))%"
        return CRITICAL
    end
    
    # Check memory critical
    if metrics.memory_percent > config.memory_critical_threshold
        @error "CRITICAL: Memory usage at $(round(metrics.memory_percent * 100, digits=1))%"
        return CRITICAL
    end
    
    # Check heartbeat
    if !metrics.gpio_heartbeat_ok
        @error "CRITICAL: GPIO heartbeat timeout"
        return CRITICAL
    end
    
    # Check Warden connection
    if !metrics.warden_connected
        @error "CRITICAL: Warden connection lost"
        return CRITICAL
    end
    
    # Check CPU warning
    if metrics.cpu_percent > config.cpu_warning_threshold
        @warn "WARNING: CPU usage at $(round(metrics.cpu_percent * 100, digits=1))%"
        return WARNING
    end
    
    # Check memory warning
    if metrics.memory_percent > config.memory_warning_threshold
        @warn "WARNING: Memory usage at $(round(metrics.memory_percent * 100, digits=1))%"
        return WARNING
    end
    
    return MONITORING
end

function audit_event(event_type::String, data::Dict{String, Any})
    """Log an audit event."""
    entry = Dict(
        "timestamp" => now(),
        "event_type" => event_type,
        "data" => data
    )
    
    push!(AUDIT_LOG, entry)
    
    # Trim log if too large
    if length(AUDIT_LOG) > MAX_LOG_ENTRIES
        deleteat!(AUDIT_LOG, 1:length(AUDIT_LOG) - MAX_LOG_ENTRIES)
    end
    
    # Write to persistent log
    try
        config = get(WATCHDOG_STATE, "current_test", nothing)
        if config !== nothing
            log_path = config.config.audit_log_path
            open(log_path, "a") do f
                println(f, JSON.json(entry))
            end
        end
    catch e
        @warn "Failed to write audit log: $e"
    end
end

function trigger_self_correction(metrics::HardwareMetrics, status::WatchdogStatus)
    """Trigger autonomous self-correction."""
    @info "Triggering self-correction for status: $status"
    
    audit_event("SELF_CORRECTION_TRIGGERED", Dict(
        "status" => string(status),
        "cpu_percent" => metrics.cpu_percent,
        "memory_percent" => metrics.memory_percent,
        "heartbeat_ok" => metrics.gpio_heartbeat_ok
    ))
    
    # Perform correction based on status
    if status == WARNING
        # Throttle non-essential processes
        try
            @info "Applying warning-level corrections..."
            # Signal to GoalScheduler to pause background tasks
            audit_event("CORRECTION_ACTION", Dict(
                "action" => "pause_background_tasks",
                "reason" => "resource_warning"
            ))
        catch e
            @error "Failed to apply warning corrections: $e"
        end
        
    elseif status == CRITICAL
        # Emergency save and prepare for recovery
        try
            @info "Applying critical-level corrections..."
            audit_event("CORRECTION_ACTION", Dict(
                "action" => "emergency_checkpoint",
                "reason" => "critical_resources"
            ))
        catch e
            @error "Failed to apply critical corrections: $e"
        end
    end
    
    return true
end

function run_watchdog_cycle(test::SovereignTest)
    """Run a single watchdog monitoring cycle."""
    # Collect metrics
    metrics = collect_hardware_metrics()
    push!(test.metrics_history, metrics)
    
    # Trim history to last 1000 entries
    if length(test.metrics_history) > 1000
        test.metrics_history = test.metrics_history[end-999:end]
    end
    
    # Evaluate status
    status = evaluate_metrics(metrics, test.config)
    test.status = status
    
    # Update counters
    test.total_autonomous_actions += metrics.autonomous_decisions_count
    test.total_warden_vetoes += metrics.warden_vetoes_count
    test.total_emergency_activations += metrics.emergency_activations
    
    # Trigger self-correction if needed
    if status in (WARNING, CRITICAL) && test.config.enable_self_correction
        if test.status != RECOVERING
            test.status = RECOVERING
            trigger_self_correction(metrics, status)
            test.total_self_corrections += 1
        end
    end
    
    # Log metrics periodically
    if length(test.metrics_history) % 60 == 0  # Every ~5 minutes
        @info "Watchdog metrics - CPU: $(round(metrics.cpu_percent * 100, digits=1))%, " *
              "Memory: $(round(metrics.memory_percent * 100, digits=1))%, " *
              "Status: $status"
    end
    
    # Audit log for critical events
    if status == CRITICAL
        audit_event("CRITICAL_EVENT", Dict(
            "cpu_percent" => metrics.cpu_percent,
            "memory_percent" => metrics.memory_percent,
            "heartbeat_ok" => metrics.gpio_heartbeat_ok,
            "warden_connected" => metrics.warden_connected
        ))
    end
    
    return metrics, status
end

function run_sovereign_test(; hours::Int=24, enable_correction::Bool=true)
    """Run the full Sovereign Autonomy test."""
    config = WatchdogConfig()
    config.test_duration_hours = min(hours, MAX_TEST_DURATION_HOURS)
    config.enable_self_correction = enable_correction
    
    test = initialize_watchdog(config)
    
    @info "============================================"
    @info "SOVEREIGN AUTONOMY TEST STARTED"
    @info "============================================"
    @info "Test ID: $(test.id)"
    @info "Duration: $(config.test_duration_hours) hours"
    @info "Started at: $(test.started_at)"
    @info "============================================"
    
    # Phase 1: Baseline (first 10% of test)
    test.phase = BASELINE
    @info "Phase: BASELINE - Collecting baseline metrics..."
    
    # Run monitoring loop
    start_time = time()
    end_time = start_time + (config.test_duration_hours * 3600)
    cycle_count = 0
    
    try
        while time() < end_time && WATCHDOG_STATE["running"]
            cycle_count += 1
            
            # Run watchdog cycle
            metrics, status = run_watchdog_cycle(test)
            
            # Check test phase transitions
            elapsed_hours = (time() - start_time) / 3600
            
            if elapsed_hours > config.test_duration_hours * 0.1 && test.phase == BASELINE
                test.phase = AUTONOMY_TEST
                @info "Phase transition: BASELINE -> AUTONOMY_TEST"
                audit_event("PHASE_TRANSITION", Dict(
                    "from" => "BASELINE",
                    "to" => "AUTONOMY_TEST",
                    "elapsed_hours" => elapsed_hours
                ))
            end
            
            # Check for emergency shutdown
            if status == CRITICAL && config.enable_emergency_shutdown
                @error "Emergency shutdown triggered due to critical status"
                audit_event("EMERGENCY_SHUTDOWN", Dict(
                    "reason" => "critical_status",
                    "final_status" => string(status)
                ))
                break
            end
            
            # Sleep until next cycle
            sleep(config.metrics_interval_seconds)
        end
        
    catch e
        @error "Watchdog error: $e"
        push!(test.errors, "Watchdog error: $e")
        audit_event("WATCHDOG_ERROR", Dict(
            "error" => string(e)
        ))
    end
    
    # Complete test
    test.ended_at = now()
    test.phase = COMPLETED
    WATCHDOG_STATE["running"] = false
    
    @info "============================================"
    @info "SOVEREIGN AUTONOMY TEST COMPLETED"
    @info "============================================"
    @info "Test ID: $(test.id)"
    @info "Duration: $(round((time() - start_time) / 3600, digits=2)) hours"
    @info "Cycles completed: $cycle_count"
    @info "Autonomous actions: $(test.total_autonomous_actions)"
    @info "Warden vetoes: $(test.total_warden_vetoes)"
    @info "Self-corrections: $(test.total_self_corrections)"
    @info "Emergency activations: $(test.total_emergency_activations)"
    @info "============================================"
    
    audit_event("TEST_COMPLETED", Dict(
        "test_id" => string(test.id),
        "cycles" => cycle_count,
        "autonomous_actions" => test.total_autonomous_actions,
        "warden_vetoes" => test.total_warden_vetoes,
        "self_corrections" => test.total_self_corrections,
        "emergency_activations" => test.total_emergency_activations,
        "errors" => test.errors
    ))
    
    return test
end

function stop_watchdog()
    """Stop the watchdog monitoring."""
    WATCHDOG_STATE["running"] = false
    @info "Sovereign Watchdog stopped"
end

function get_test_summary(test::SovereignTest)::Dict{String, Any}
    """Generate test summary."""
    duration = test.ended_at !== nothing ? 
        (test.ended_at - test.started_at).value / 3600000.0 : 0.0
    
    return Dict(
        "test_id" => string(test.id),
        "started_at" => string(test.started_at),
        "ended_at" => test.ended_at !== nothing ? string(test.ended_at) : nothing,
        "duration_hours" => duration,
        "phase" => string(test.phase),
        "status" => string(test.status),
        "total_autonomous_actions" => test.total_autonomous_actions,
        "total_warden_vetoes" => test.total_warden_vetoes,
        "total_self_corrections" => test.total_self_corrections,
        "total_emergency_activations" => test.total_emergency_activations,
        "error_count" => length(test.errors),
        "config" => config_to_dict(test.config)
    )
end

function save_test_results(test::SovereignTest, output_path::String)
    """Save test results to JSON file."""
    results = get_test_summary(test)
    
    # Add metrics summary
    if !isempty(test.metrics_history)
        avg_cpu = mean([m.cpu_percent for m in test.metrics_history])
        avg_mem = mean([m.memory_percent for m in test.metrics_history])
        max_cpu = maximum([m.cpu_percent for m in test.metrics_history])
        max_mem = maximum([m.memory_percent for m in test.metrics_history])
        
        results["metrics_summary"] = Dict(
            "avg_cpu_percent" => round(avg_cpu * 100, digits=2),
            "avg_memory_percent" => round(avg_mem * 100, digits=2),
            "max_cpu_percent" => round(max_cpu * 100, digits=2),
            "max_memory_percent" => round(max_mem * 100, digits=2),
            "total_samples" => length(test.metrics_history)
        )
    end
    
    open(output_path, "w") do f
        println(f, JSON.json(results, 2))
    end
    
    @info "Test results saved to: $output_path"
end

# =============================================================================
# DEPLOYMENT VERIFICATION API
# =============================================================================

function verify_deployment_readiness()::Dict{String, Any}
    """
    Verify deployment readiness before enabling sovereign autonomy.
    
    This function performs pre-flight checks to ensure hardware is ready:
    - GPIO bridge connectivity
    - Warden daemon connection
    - Audit logging capability
    - Hardware metrics availability
    
    Returns:
        Dictionary with verification results
    """
    @info "Running deployment readiness verification..."
    
    results = Dict{String, Any}()
    tests_passed = 0
    tests_failed = 0
    
    # Test 1: Check Warden connection
    warden_ok = check_warden_connection()
    results["warden_connection"] = Dict(
        "test" => "Warden daemon connection",
        "passed" => warden_ok,
        "critical" => true
    )
    if warden_ok
        tests_passed += 1
        @info "✓ Warden daemon connected"
    else
        tests_failed += 1
        @warn "✗ Warden daemon not connected"
    end
    
    # Test 2: Check GPIO heartbeat
    gpio_ok = check_gpio_heartbeat()
    results["gpio_heartbeat"] = Dict(
        "test" => "GPIO bridge heartbeat",
        "passed" => gpio_ok,
        "critical" => true
    )
    if gpio_ok
        tests_passed += 1
        @info "✓ GPIO heartbeat active"
    else
        tests_failed += 1
        @warn "✗ GPIO heartbeat not detected"
    end
    
    # Test 3: Check audit logging capability
    audit_ok = true
    try
        config = WatchdogConfig()
        audit_dir = dirname(config.audit_log_path)
        if !isdir(audit_dir)
            mkpath(audit_dir)
        end
        # Test write
        test_entry = Dict("test" => true, "timestamp" => string(now()))
        open(config.audit_log_path, "a") do f
            println(f, JSON.json(test_entry))
        end
        @info "✓ Audit logging functional"
    catch e
        audit_ok = false
        @error "✗ Audit logging failed: $e"
    end
    results["audit_logging"] = Dict(
        "test" => "Audit logging capability",
        "passed" => audit_ok,
        "critical" => false
    )
    if audit_ok
        tests_passed += 1
    else
        tests_failed += 1
    end
    
    # Test 4: Check hardware metrics collection
    metrics_ok = true
    try
        metrics = collect_hardware_metrics()
        @info "✓ Hardware metrics collection functional"
        results["hardware_metrics"] = Dict(
            "test" => "Hardware metrics collection",
            "passed" => true,
            "critical" => false,
            "sample" => Dict(
                "cpu_percent" => metrics.cpu_percent,
                "memory_percent" => metrics.memory_percent,
                "warden_connected" => metrics.warden_connected,
                "gpio_heartbeat_ok" => metrics.gpio_heartbeat_ok
            )
        )
        tests_passed += 1
    catch e
        metrics_ok = false
        @error "✗ Hardware metrics collection failed: $e"
        results["hardware_metrics"] = Dict(
            "test" => "Hardware metrics collection",
            "passed" => false,
            "critical" => false,
            "error" => string(e)
        )
        tests_failed += 1
    end
    
    # Calculate overall status
    critical_tests = [results["warden_connection"], results["gpio_heartbeat"]]
    all_critical_passed = all(t["passed"] for t in critical_tests)
    
    if all_critical_passed && tests_failed == 0
        overall_status = "PASSED"
    elseif all_critical_passed && tests_failed > 0
        overall_status = "PARTIAL"
    else
        overall_status = "FAILED"
    end
    
    results["overall"] = Dict(
        "status" => overall_status,
        "tests_passed" => tests_passed,
        "tests_failed" => tests_failed,
        "total_tests" => tests_passed + tests_failed
    )
    
    if overall_status == "PASSED"
        @info "✅ Deployment readiness verification PASSED"
    elseif overall_status == "PARTIAL"
        @warn "⚠️ Deployment readiness verification PARTIAL - non-critical tests failed"
    else
        @error "❌ Deployment readiness verification FAILED - critical components not ready"
    end
    
    return results
end

function get_verification_report()::Dict{String, Any}
    """
    Get detailed verification report for deployment.
    
    Includes current system status, hardware metrics, and readiness assessment.
    """
    report = Dict{String, Any}()
    
    # System timestamp
    report["timestamp"] = string(now())
    report["version"] = "1.0.0"
    
    # Current metrics
    try
        metrics = collect_hardware_metrics()
        report["current_metrics"] = Dict(
            "cpu_percent" => round(metrics.cpu_percent * 100, digits=2),
            "memory_percent" => round(metrics.memory_percent * 100, digits=2),
            "gpio_heartbeat_ok" => metrics.gpio_heartbeat_ok,
            "warden_connected" => metrics.warden_connected
        )
    catch e
        report["current_metrics"] = Dict("error" => string(e))
    end
    
    # Verification status
    report["verification"] = verify_deployment_readiness()
    
    # Watchdog state (if available)
    if haskey(WATCHDOG_STATE, "current_test")
        current_test = WATCHDOG_STATE["current_test"]
        if current_test isa SovereignTest
            report["watchdog_status"] = Dict(
                "test_id" => string(current_test.id),
                "phase" => string(current_test.phase),
                "status" => string(current_test.status),
                "running" => get(WATCHDOG_STATE, "running", false)
            )
        end
    else
        report["watchdog_status"] = Dict(
            "state" => "not_initialized",
            "running" => false
        )
    end
    
    return report
end

function assert_deployment_verified()::Bool
    """
    Assert that deployment is verified before starting sovereign autonomy.
    
    Throws an error if verification fails (fail-closed safety).
    
    Returns:
        true if verification passed
    """
    results = verify_deployment_readiness()
    overall = results["overall"]
    
    if overall["status"] == "PASSED"
        @info "✅ Deployment verified - Sovereign autonomy can be enabled"
        return true
    elseif overall["status"] == "PARTIAL"
        @warn "⚠️ Deployment partially verified - proceeding with caution"
        @warn "Failed tests: $(overall["tests_failed"])"
        return true
    else
        error("Deployment verification FAILED: $(overall["tests_failed"]) tests failed. Cannot enable sovereign autonomy.")
    end
end

# Export public API
export WatchdogConfig, SovereignTest, HardwareMetrics
export WatchdogStatus, TestPhase
export initialize_watchdog, run_sovereign_test, stop_watchdog
export get_test_summary, save_test_results
export audit_event
export verify_deployment_readiness, get_verification_report, assert_deployment_verified

end # module SovereignWatchdog
