"""
# CycleMonitor.jl - Health Monitoring and Metrics Collection
#
# Monitors cognitive cycle health including:
# - Cycle timing and latency
# - Memory usage and resource consumption
# - Error rates and failover triggers
# - Real-time metrics export

module CycleMonitor

using Dates
using Statistics

# ============================================================================
# MONITORING CONSTANTS
# ============================================================================

"""Target cycle time in milliseconds (for ~100Hz)"""
const TARGET_CYCLE_TIME_MS = 10.0

"""Warning threshold for cycle time"""
const WARN_CYCLE_TIME_MS = 25.0

"""Critical threshold for cycle time"""
const CRITICAL_CYCLE_TIME_MS = 50.0

"""Maximum acceptable error rate (errors per 100 cycles)"""
const MAX_ERROR_RATE = 5.0

"""Memory warning threshold (85% of system memory)"""
const MEMORY_WARN_THRESHOLD = 0.85

"""History window for metrics (number of cycles)"""
const METRICS_HISTORY_SIZE = 1000

# ============================================================================
# MONITOR STRUCTURE
# ============================================================================

"""
    CycleMonitor - Health and performance monitor for cognitive cycles

Tracks real-time metrics and triggers alerts when thresholds are exceeded.

# Fields
- `running::Bool`: Monitor running state
- `cycle_times::Vector{Float64}`: History of cycle execution times
- `error_count::Int`: Count of errors in current window
- `cycle_count::Int`: Total cycles monitored
- `start_time::DateTime`: When monitoring began
- `last_alert_time::Dict{Symbol, DateTime}`: Last alert timestamps
- `metrics_callback::Union{Function, Nothing}`: Optional metrics export callback
- `alert_callbacks::Vector{Function}`: Alert notification callbacks
"""
mutable struct CycleMonitor
    running::Bool
    
    # Timing metrics
    cycle_times::Vector{Float64}
    cycle_timestamps::Vector{DateTime}
    
    # Error tracking
    error_count::Int
    error_history::Vector{Tuple{DateTime, String}}  # (timestamp, message)
    
    # Cycle counting
    cycle_count::Int
    start_time::DateTime
    
    # Alert management
    last_alert_time::Dict{Symbol, DateTime}
    alert_cooldown_seconds::Dict{Symbol, Int}
    
    # Callbacks
    metrics_callback::Union{Function, Nothing}
    alert_callbacks::Vector{Function}
    
    # Resource tracking
    memory_samples::Vector{Tuple{DateTime, Float64}}  # (timestamp, usage_percent)
    
    function CycleMonitor()
        new(
            false,
            Float64[],
            DateTime[],
            0,
            Tuple{DateTime, String}[],
            0,
            now(),
            Dict{Symbol, DateTime}(),
            Dict(
                :slow_cycle => 30,    # 30 seconds between slow cycle alerts
                :high_error => 60,    # 60 seconds between error alerts
                :memory_pressure => 30,
                :failover_triggered => 0  # No cooldown for failover
            ),
            nothing,
            Function[],
            Tuple{DateTime, Float64}[]
        )
    end
end

# Global monitor instance
const _monitor = Ref{Union{CycleMonitor, Nothing}}(nothing)

# ============================================================================
# PUBLIC API
# ============================================================================

"""
    start!(monitor::CycleMonitor) -> Nothing

Start the cycle monitor.
"""
function start!(monitor::CycleMonitor)
    monitor.running = true
    monitor.start_time = now()
    _monitor[] = monitor
    println("[CycleMonitor] Started health monitoring")
end

"""
    stop!(monitor::CycleMonitor) -> Nothing

Stop the cycle monitor.
"""
function stop!(monitor::CycleMonitor)
    monitor.running = false
    println("[CycleMonitor] Stopped after $(monitor.cycle_count) cycles")
end

"""
    record_cycle!(monitor::CycleMonitor, cycle_time_ms::Real)

Record a completed cognitive cycle with its execution time.
"""
function record_cycle!(monitor::CycleMonitor, cycle_time_ms::Real)
    if !monitor.running
        return
    end
    
    monitor.cycle_count += 1
    
    # Record cycle time
    push!(monitor.cycle_times, Float64(cycle_time_ms))
    push!(monitor.cycle_timestamps, now())
    
    # Trim history
    if length(monitor.cycle_times) > METRICS_HISTORY_SIZE
        monitor.cycle_times = monitor.cycle_times[end-METRICS_HISTORY_SIZE+1:end]
        monitor.cycle_timestamps = monitor.cycle_timestamps[end-METRICS_HISTORY_SIZE+1:end]
    end
    
    # Check thresholds and trigger alerts
    check_cycle_time!(monitor, cycle_time_ms)
    
    # Sample memory periodically (every 100 cycles)
    if monitor.cycle_count % 100 == 0
        sample_memory!(monitor)
    end
    
    # Export metrics if callback configured
    if monitor.metrics_callback !== nothing && monitor.cycle_count % 10 == 0
        try
            monitor.metrics_callback(get_metrics(monitor))
        catch e
            # Don't let metrics export break the cycle
        end
    end
end

"""
    record_error!(monitor::CycleMonitor, error_msg::String)

Record an error occurrence.
"""
function record_error!(monitor::CycleMonitor, error_msg::String)
    if !monitor.running
        return
    end
    
    monitor.error_count += 1
    push!(monitor.error_history, (now(), error_msg))
    
    # Trim error history
    if length(monitor.error_history) > 100
        monitor.error_history = monitor.error_history[end-99:end]
    end
    
    # Check error rate
    check_error_rate!(monitor)
end

"""
    health_score(monitor::CycleMonitor) -> Float64

Calculate overall health score (0.0-1.0) based on metrics.
"""
function health_score(monitor::CycleMonitor)::Float64
    if !monitor.running || monitor.cycle_count == 0
        return 0.0
    end
    
    scores = Float64[]
    
    # Cycle time score (lower is better)
    if !isempty(monitor.cycle_times)
        avg_time = mean(monitor.cycle_times)
        time_score = max(0.0, 1.0 - (avg_time / CRITICAL_CYCLE_TIME_MS))
        push!(scores, time_score)
    end
    
    # Error rate score
    if monitor.cycle_count > 0
        error_rate = (monitor.error_count / monitor.cycle_count) * 100
        error_score = max(0.0, 1.0 - (error_rate / MAX_ERROR_RATE))
        push!(scores, error_score)
    end
    
    # Memory score
    if !isempty(monitor.memory_samples)
        latest_memory = monitor.memory_samples[end][2]
        memory_score = max(0.0, 1.0 - (latest_memory / MEMORY_WARN_THRESHOLD))
        push!(scores, memory_score)
    end
    
    # Return average of all scores
    return isempty(scores) ? 1.0 : mean(scores)
end

"""
    get_metrics(monitor::CycleMonitor) -> Dict{String, Any}

Get current metrics snapshot.
"""
function get_metrics(monitor::CycleMonitor)::Dict{String, Any}
    cycle_time_stats = if !isempty(monitor.cycle_times)
        Dict(
            "avg_ms" => mean(monitor.cycle_times),
            "min_ms" => minimum(monitor.cycle_times),
            "max_ms" => maximum(monitor.cycle_times),
            "p95_ms" => percentile(monitor.cycle_times, 95),
            "p99_ms" => percentile(monitor.cycle_times, 99)
        )
    else
        Dict("avg_ms" => 0.0, "min_ms" => 0.0, "max_ms" => 0.0)
    end
    
    error_rate = if monitor.cycle_count > 0
        (monitor.error_count / monitor.cycle_count) * 100
    else
        0.0
    end
    
    latest_memory = if !isempty(monitor.memory_samples)
        monitor.memory_samples[end][2]
    else
        0.0
    end
    
    return Dict{String, Any}(
        "timestamp" => now(),
        "cycle_count" => monitor.cycle_count,
        "uptime_seconds" => (now() - monitor.start_time).value / 1000,
        "health_score" => health_score(monitor),
        "cycle_time" => cycle_time_stats,
        "error_rate_percent" => error_rate,
        "recent_errors" => length(monitor.error_history),
        "memory_usage_percent" => latest_memory,
        "running" => monitor.running
    )
end

"""
    register_metrics_callback(monitor::CycleMonitor, callback::Function)

Register a callback function to receive metrics updates.
"""
function register_metrics_callback(monitor::CycleMonitor, callback::Function)
    monitor.metrics_callback = callback
end

"""
    register_alert_callback(monitor::CycleMonitor, callback::Function)

Register a callback for alert notifications.
"""
function register_alert_callback(monitor::CycleMonitor, callback::Function)
    push!(monitor.alert_callbacks, callback)
end

"""
    should_trigger_failover(monitor::CycleMonitor) -> Tuple{Bool, String}

Determine if failover should be triggered based on health metrics.
"""
function should_trigger_failover(monitor::CycleMonitor)::Tuple{Bool, String}
    # Check consecutive slow cycles
    if length(monitor.cycle_times) >= 10
        recent_times = monitor.cycle_times[end-9:end]
        slow_count = count(t -> t > CRITICAL_CYCLE_TIME_MS, recent_times)
        if slow_count >= 7
            return true, "Too many slow cycles: $slow_count/10 > 7s"
        end
    end
    
    # Check error rate
    if monitor.cycle_count > 100
        recent_window = min(100, monitor.cycle_count)
        # Count errors in recent history
        recent_errors = count(e -> e[1] > now() - Second(60), monitor.error_history)
        error_rate = (recent_errors / recent_window) * 100
        if error_rate > MAX_ERROR_RATE * 2  # Double threshold for failover
            return true, "Critical error rate: $(round(error_rate, digits=1))%"
        end
    end
    
    # Check memory pressure
    if !isempty(monitor.memory_samples)
        latest = monitor.memory_samples[end][2]
        if latest > 0.95  # 95% memory usage
            return true, "Critical memory pressure: $(round(latest * 100))%"
        end
    end
    
    return false, ""
end

# ============================================================================
# INTERNAL FUNCTIONS
# ============================================================================

"""
    check_cycle_time!(monitor::CycleMonitor, cycle_time_ms::Real)

Check cycle time against thresholds and trigger alerts.
"""
function check_cycle_time!(monitor::CycleMonitor, cycle_time_ms::Real)
    if cycle_time_ms > CRITICAL_CYCLE_TIME_MS
        trigger_alert(monitor, :slow_cycle, "Critical: Cycle time $(round(cycle_time_ms, digits=1))ms exceeds critical threshold $(CRITICAL_CYCLE_TIME_MS)ms")
    elseif cycle_time_ms > WARN_CYCLE_TIME_MS
        trigger_alert(monitor, :slow_cycle, "Warning: Cycle time $(round(cycle_time_ms, digits=1))ms exceeds warning threshold $(WARN_CYCLE_TIME_MS)ms")
    end
end

"""
    check_error_rate!(monitor::CycleMonitor)

Check error rate and trigger alerts if too high.
"""
function check_error_rate!(monitor::CycleMonitor)
    if monitor.cycle_count < 100
        return  # Not enough data yet
    end
    
    # Calculate error rate in recent window
    window_size = min(100, monitor.cycle_count)
    recent_errors = count(e -> e[1] > now() - Second(60), monitor.error_history)
    error_rate = (recent_errors / window_size) * 100
    
    if error_rate > MAX_ERROR_RATE
        trigger_alert(monitor, :high_error, "High error rate: $(round(error_rate, digits=1))% errors in last $window_size cycles")
    end
end

"""
    sample_memory!(monitor::CycleMonitor)

Sample current memory usage.
"""
function sample_memory!(monitor::CycleMonitor)
    try
        total = Sys.total_memory()
        free = Sys.free_memory()
        usage = (total - free) / total
        
        push!(monitor.memory_samples, (now(), usage))
        
        # Trim history
        if length(monitor.memory_samples) > 100
            monitor.memory_samples = monitor.memory_samples[end-99:end]
        end
        
        # Check threshold
        if usage > MEMORY_WARN_THRESHOLD
            trigger_alert(monitor, :memory_pressure, "Memory usage $(round(usage * 100))% exceeds threshold $(round(MEMORY_WARN_THRESHOLD * 100))%")
        end
    catch e
        # Memory sampling failed - not critical
    end
end

"""
    trigger_alert(monitor::CycleMonitor, alert_type::Symbol, message::String)

Trigger an alert with cooldown management.
"""
function trigger_alert(monitor::CycleMonitor, alert_type::Symbol, message::String)
    now_time = now()
    
    # Check cooldown
    cooldown = get(monitor.alert_cooldown_seconds, alert_type, 60)
    last_time = get(monitor.last_alert_time, alert_type, now_time - Second(cooldown + 1))
    
    if (now_time - last_time).value < cooldown * 1000
        return  # Still in cooldown
    end
    
    # Update last alert time
    monitor.last_alert_time[alert_type] = now_time
    
    # Log alert
    println("[CycleMonitor] ⚠️ ALERT [$alert_type]: $message")
    
    # Notify callbacks
    for callback in monitor.alert_callbacks
        try
            callback(alert_type, message)
        catch e
            # Don't let callback errors break monitoring
        end
    end
end

"""
    percentile(data::Vector{Float64}, p::Real) -> Float64

Calculate percentile of data.
"""
function percentile(data::Vector{Float64}, p::Real)::Float64
    if isempty(data)
        return 0.0
    end
    
    sorted = sort(data)
    k = (length(sorted) - 1) * p / 100 + 1
    f = floor(Int, k)
    c = ceil(Int, k)
    
    if f == c
        return sorted[f]
    else
        return sorted[f] * (c - k) + sorted[c] * (k - f)
    end
end

end # module CycleMonitor
