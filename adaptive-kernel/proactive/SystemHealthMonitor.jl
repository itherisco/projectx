#!/usr/bin/env julia
# SystemHealthMonitor.jl - System Health Monitoring for Itheris
#
# Monitors system health metrics including:
#   - RAM usage (threshold: 85% on 4GB = 3.4GB)
#   - CPU usage
#   - Disk usage
#   - Process health
#   - Heartbeat status

module SystemHealthMonitor

using Dates
using JSON3

export check_system_health, get_health_status, HealthStatus, SystemMetrics

# Threshold constants
const RAM_THRESHOLD_PERCENT = 85.0
const DISK_THRESHOLD_PERCENT = 90.0
const CPU_THRESHOLD_PERCENT = 80.0

struct SystemMetrics
    ram_used_percent::Float64
    ram_used_gb::Float64
    ram_total_gb::Float64
    cpu_percent::Float64
    disk_used_percent::Float64
    disk_free_gb::Float64
    load_avg::Vector{Float64}
    timestamp::DateTime
end

struct HealthStatus
    healthy::Bool
    ram_ok::Bool
    cpu_ok::Bool
    disk_ok::Bool
    alerts::Vector{String}
    metrics::SystemMetrics
    timestamp::DateTime
end

"""
    get_system_metrics() -> SystemMetrics

Collect current system metrics.
"""
function get_system_metrics()::SystemMetrics
    # Read RAM info from /proc/meminfo
    ram_total_gb = 0.0
    ram_available_gb = 0.0
    
    try
        meminfo = read("/proc/meminfo", String)
        for line in split(meminfo, '\n')
            if occursin("MemTotal:", line)
                kb = parse(Int, match(r"(\d+)", line).captures[1])
                ram_total_gb = kb / (1024 * 1024)
            elseif occursin("MemAvailable:", line)
                kb = parse(Int, match(r"(\d+)", line).captures[1])
                ram_available_gb = kb / (1024 * 1024)
            end
        end
    catch e
        @warn "Failed to read memory info: $e"
    end
    
    ram_used_gb = ram_total_gb - ram_available_gb
    ram_used_percent = ram_total_gb > 0 ? (ram_used_gb / ram_total_gb) * 100 : 0.0
    
    # Get CPU usage (average over 1 second)
    cpu_percent = get_cpu_usage()
    
    # Get disk usage
    disk_used_percent, disk_free_gb = get_disk_usage()
    
    # Get load average
    load_avg = Float64[]
    try
        load_str = read("/proc/loadavg", String)
        load_parts = split(load_str)
        if length(load_parts) >= 3
            push!(load_avg, parse(Float64, load_parts[1]))
            push!(load_avg, parse(Float64, load_parts[2]))
            push!(load_avg, parse(Float64, load_parts[3]))
        end
    catch e
        @warn "Failed to read load average: $e"
    end
    
    return SystemMetrics(
        ram_used_percent,
        ram_used_gb,
        ram_total_gb,
        cpu_percent,
        disk_used_percent,
        disk_free_gb,
        load_avg,
        now()
    )
end

"""
    get_cpu_usage() -> Float64

Get current CPU usage percentage.
"""
function get_cpu_usage()::Float64
    try
        # Read CPU stats
        stat1 = read_cpu_stat()
        sleep(0.5)
        stat2 = read_cpu_stat()
        
        # Calculate usage
        diff_idle = stat2.idle - stat1.idle
        diff_total = stat2.total - stat1.total
        
        if diff_total > 0
            usage = 100.0 * (1.0 - diff_idle / diff_total)
            return min(usage, 100.0)
        end
    catch e
        @warn "Failed to calculate CPU usage: $e"
    end
    
    return 0.0
end

struct CpuStat
    idle::Int
    total::Int
end

function read_cpu_stat()::CpuStat
    line = readline("/proc/stat")
    fields = split(line)
    
    if length(fields) >= 5 && fields[1] == "cpu"
        user = parse(Int, fields[2])
        nice = parse(Int, fields[3])
        system = parse(Int, fields[4])
        idle = parse(Int, fields[5])
        
        total = user + nice + system + idle
        
        # Add iowait, irq, softirq if available
        if length(fields) >= 8
            iowait = parse(Int, fields[6])
            irq = parse(Int, fields[7])
            softirq = parse(Int, fields[8])
            total += iowait + irq + softirq
        end
        
        return CpuStat(idle, total)
    end
    
    return CpuStat(0, 1)
end

"""
    get_disk_usage() -> Tuple{Float64, Float64}

Get disk usage percentage and free GB.
"""
function get_disk_usage()::Tuple{Float64, Float64}
    try
        # Use df command to get disk usage
        output = read(`df -h /`, String)
        lines = split(output, '\n')
        
        if length(lines) >= 2
            # Parse the second line (first data line)
            parts = split(lines[2])
            if length(parts) >= 4
                # Parse used percentage
                used_str = parts[3]  # Used column
                if endswith(used_str, '%')
                    used_percent = parse(Float64, chop(used_str, tail=1))
                else
                    used_percent = 0.0
                end
                
                # Parse available space
                available_str = parts[4]  # Available column
                free_gb = parse_size_to_gb(available_str)
                
                return (used_percent, free_gb)
            end
        end
    catch e
        @warn "Failed to get disk usage: $e"
    end
    
    return (0.0, 0.0)
end

function parse_size_to_gb(size_str::String)::Float64
    try
        # Remove any suffix and convert to GB
        if endswith(size_str, 'G')
            return parse(Float64, chop(size_str, tail=1))
        elseif endswith(size_str, 'T')
            return parse(Float64, chop(size_str, tail=1)) * 1024
        elseif endswith(size_str, 'M')
            return parse(Float64, chop(size_str, tail=1)) / 1024
        elseif endswith(size_str, 'K')
            return parse(Float64, chop(size_str, tail=1)) / (1024 * 1024)
        else
            # Assume bytes
            return parse(Float64, size_str) / (1024 * 1024 * 1024)
        end
    catch
        return 0.0
    end
end

"""
    check_system_health() -> HealthStatus

Check overall system health and return status.
"""
function check_system_health()::HealthStatus
    metrics = get_system_metrics()
    
    alerts = String[]
    
    # Check RAM threshold (85%)
    ram_ok = metrics.ram_used_percent < RAM_THRESHOLD_PERCENT
    if !ram_ok
        push!(alerts, "RAM usage critical: $(round(metrics.ram_used_percent, digits=1))% ($(round(metrics.ram_used_gb, digits=2))GB / $(round(metrics.ram_total_gb, digits=2))GB)")
    end
    
    # Check CPU threshold (80%)
    cpu_ok = metrics.cpu_percent < CPU_THRESHOLD_PERCENT
    if !cpu_ok
        push!(alerts, "CPU usage high: $(round(metrics.cpu_percent, digits=1))%")
    end
    
    # Check disk threshold (90%)
    disk_ok = metrics.disk_used_percent < DISK_THRESHOLD_PERCENT
    if !disk_ok
        push!(alerts, "Disk usage critical: $(round(metrics.disk_used_percent, digits=1))% ($(round(metrics.disk_free_gb, digits=2))GB free)")
    end
    
    # Overall health
    healthy = ram_ok && cpu_ok && disk_ok
    
    return HealthStatus(
        healthy,
        ram_ok,
        cpu_ok,
        disk_ok,
        alerts,
        metrics,
        now()
    )
end

"""
    get_health_status() -> Dict

Get health status as a dictionary for JSON serialization.
"""
function get_health_status()::Dict{String, Any}
    status = check_system_health()
    
    return Dict(
        "healthy" => status.healthy,
        "ram_ok" => status.ram_ok,
        "cpu_ok" => status.cpu_ok,
        "disk_ok" => status.disk_ok,
        "alerts" => status.alerts,
        "metrics" => Dict(
            "ram_used_percent" => status.metrics.ram_used_percent,
            "ram_used_gb" => status.metrics.ram_used_gb,
            "ram_total_gb" => status.metrics.ram_total_gb,
            "cpu_percent" => status.metrics.cpu_percent,
            "disk_used_percent" => status.metrics.disk_used_percent,
            "disk_free_gb" => status.metrics.disk_free_gb,
            "load_avg" => status.metrics.load_avg,
            "timestamp" => string(status.metrics.timestamp)
        ),
        "timestamp" => string(status.timestamp)
    )
end

"""
    log_health_status(status::HealthStatus)

Log health status to file.
"""
function log_health_status(status::HealthStatus)
    log_dir = joinpath(homedir(), ".itheris", "logs")
    mkpath(log_dir)
    
    log_file = joinpath(log_dir, "health_monitor.log")
    
    entry = Dict(
        "timestamp" => string(status.timestamp),
        "healthy" => status.healthy,
        "ram_percent" => status.metrics.ram_used_percent,
        "cpu_percent" => status.metrics.cpu_percent,
        "disk_percent" => status.metrics.disk_used_percent,
        "alerts" => status.alerts
    )
    
    open(log_file, "a") do io
        println(io, JSON3.write(entry))
    end
end

"""
    monitor_loop(interval_seconds::Int=60)

Run continuous health monitoring loop.
"""
function monitor_loop(interval_seconds::Int=60)
    println("🔍 System Health Monitor started")
    println("   RAM threshold: $(RAM_THRESHOLD_PERCENT)%")
    println("   CPU threshold: $(CPU_THRESHOLD_PERCENT)%")
    println("   Disk threshold: $(DISK_THRESHOLD_PERCENT)%")
    println("   Check interval: $(interval_seconds)s")
    
    while true
        status = check_system_health()
        log_health_status(status)
        
        if !status.healthy
            println("⚠️  Health Alert at $(now())")
            for alert in status.alerts
                println("   - $alert")
            end
        else
            println("✅ System healthy at $(now())")
        end
        
        sleep(interval_seconds)
    end
end

end # module
