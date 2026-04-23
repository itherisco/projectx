# ============================================================================
# metrics_service.jl - System Metrics via Rust Sovereign Layer (GAP B1 FIX)
# ============================================================================
#
# This module provides Julia with system metrics by querying the Rust kernel
# via IPC/FFI, instead of directly reading /proc.
#
# CRITICAL SECURITY: Julia MUST NOT read /proc directly - this is blocked
# by seccomp (Phase 1C). All system metrics must be requested from Rust.
#
# Usage:
#   using MetricsService
#   cpu = get_cpu_metrics()
#   mem = get_memory_metrics()
#   disk = get_disk_metrics()
#   net = get_network_metrics()
#
# Architecture:
# - Julia calls get_system_metrics() FFI function in Rust
# - Rust reads /proc files (allowed - Rust is the sovereign layer)
# - Rust returns JSON-encoded metrics to Julia
# - Julia cannot bypass this - seccomp blocks /proc access

module MetricsService

using JSON
using Dates

# Import from RustIPC for FFI support
include("ipc/RustIPC.jl")
using .RustIPC

# ============================================================================
# Metric Type Constants (must match Rust kernel)
# ============================================================================

const METRIC_TYPE_CPU = 0x00
const METRIC_TYPE_MEMORY = 0x01
const METRIC_TYPE_DISK = 0x02
const METRIC_TYPE_NETWORK = 0x03

# ============================================================================
# Julia-side Metric Structures
# ============================================================================

"""
    CpuMetrics

CPU usage statistics from /proc/stat via Rust IPC.
"""
struct CpuMetrics
    user::UInt64
    nice::UInt64
    system::UInt64
    idle::UInt64
    iowait::UInt64
    irq::UInt64
    softirq::UInt64
    steal::UInt64
    
    function CpuMetrics(d::Dict)
        new(
            get(d, "user", 0)::UInt64,
            get(d, "nice", 0)::UInt64,
            get(d, "system", 0)::UInt64,
            get(d, "idle", 0)::UInt64,
            get(d, "iowait", 0)::UInt64,
            get(d, "irq", 0)::UInt64,
            get(d, "softirq", 0)::UInt64,
            get(d, "steal", 0)::UInt64
        )
    end
end

"""
    MemMetrics

Memory usage statistics from /proc/meminfo via Rust IPC.
"""
struct MemMetrics
    total::UInt64      # Total physical memory in bytes
    free::UInt64       # Free memory in bytes
    available::UInt64  # Available memory in bytes
    buffers::UInt64    # Buffers in bytes
    cached::UInt64     # Cached memory in bytes
    swap_total::UInt64    # Total swap in bytes
    swap_free::UInt64     # Free swap in bytes
    
    function MemMetrics(d::Dict)
        new(
            get(d, "total", 0)::UInt64,
            get(d, "free", 0)::UInt64,
            get(d, "available", 0)::UInt64,
            get(d, "buffers", 0)::UInt64,
            get(d, "cached", 0)::UInt64,
            get(d, "swap_total", 0)::UInt64,
            get(d, "swap_free", 0)::UInt64
        )
    end
end

"""
    DiskMetrics

Disk I/O statistics via Rust IPC.
"""
struct DiskMetrics
    read_bytes::UInt64     # Total bytes read
    write_bytes::UInt64    # Total bytes written
    read_count::UInt64     # Number of read operations
    write_count::UInt64    # Number of write operations
    
    function DiskMetrics(d::Dict)
        new(
            get(d, "read_bytes", 0)::UInt64,
            get(d, "write_bytes", 0)::UInt64,
            get(d, "read_count", 0)::UInt64,
            get(d, "write_count", 0)::UInt64
        )
    end
end

"""
    NetMetrics

Network I/O statistics via Rust IPC.
"""
struct NetMetrics
    rx_bytes::UInt64       # Total bytes received
    tx_bytes::UInt64      # Total bytes transmitted
    rx_packets::UInt64    # Total packets received
    tx_packets::UInt64    # Total packets transmitted
    rx_errors::UInt64     # Receive errors
    tx_errors::UInt64     # Transmit errors
    
    function NetMetrics(d::Dict)
        new(
            get(d, "rx_bytes", 0)::UInt64,
            get(d, "tx_bytes", 0)::UInt64,
            get(d, "rx_packets", 0)::UInt64,
            get(d, "tx_packets", 0)::UInt64,
            get(d, "rx_errors", 0)::UInt64,
            get(d, "tx_errors", 0)::UInt64
        )
    end
end

# ============================================================================
# FFI Functions (Rust calls)
# ============================================================================

"""
    _get_system_metrics(metric_type::UInt8)::String

Call Rust FFI to get system metrics. Returns JSON string.
"""
function _get_system_metrics(metric_type::UInt8)::String
    if !is_rust_library_available()
        # Fallback: Return error response in JSON format
        return JSON.json(Dict("Error" => "Rust kernel not available"))
    end
    
    try
        # Call Rust FFI function
        ptr = ccall(
            (:get_system_metrics, LIBITHERIS),
            Ptr{Cchar},
            (UInt8,),
            metric_type
        )
        
        if ptr == C_NULL
            return JSON.json(Dict("Error" => "NULL pointer returned"))
        end
        
        # Convert C string to Julia string
        result = unsafe_string(ptr)
        
        # Free the Rust-allocated memory
        ccall(
            (:free_metrics_string, LIBITHERIS),
            Cvoid,
            (Ptr{Cchar},),
            ptr
        )
        
        return result
    catch e
        return JSON.json(Dict("Error" => string(e)))
    end
end

# ============================================================================
# Public API
# ============================================================================

"""
    get_cpu_metrics()::Union{CpuMetrics, Nothing}

Get CPU metrics from Rust kernel via IPC.

# Returns
- `CpuMetrics` struct with CPU statistics
- `nothing` if Rust kernel unavailable or on error

# Example
```julia
julia> using MetricsService
julia> cpu = get_cpu_metrics()
julia> println("User: \$(cpu.user), System: \$(cpu.system), Idle: \$(cpu.idle)")
```
"""
function get_cpu_metrics()::Union{CpuMetrics, Nothing}
    try
        json_str = _get_system_metrics(METRIC_TYPE_CPU)
        data = JSON.parse(json_str)
        
        if haskey(data, "Error")
            println("[METRICS] CPU Error: $(data["Error"])")
            return nothing
        end
        
        return CpuMetrics(data)
    catch e
        println("[METRICS] Failed to get CPU metrics: $e")
        return nothing
    end
end

"""
    get_memory_metrics()::Union{MemMetrics, Nothing}

Get memory metrics from Rust kernel via IPC.

# Returns
- `MemMetrics` struct with memory statistics
- `nothing` if Rust kernel unavailable or on error

# Example
```julia
julia> using MetricsService
julia> mem = get_memory_metrics()
julia> println("Total: \$(mem.total), Free: \$(mem.free), Available: \$(mem.available)")
```
"""
function get_memory_metrics()::Union{MemMetrics, Nothing}
    try
        json_str = _get_system_metrics(METRIC_TYPE_MEMORY)
        data = JSON.parse(json_str)
        
        if haskey(data, "Error")
            println("[METRICS] Memory Error: $(data["Error"])")
            return nothing
        end
        
        return MemMetrics(data)
    catch e
        println("[METRICS] Failed to get memory metrics: $e")
        return nothing
    end
end

"""
    get_disk_metrics()::Union{DiskMetrics, Nothing}

Get disk I/O metrics from Rust kernel via IPC.

# Returns
- `DiskMetrics` struct with disk statistics
- `nothing` if Rust kernel unavailable or on error

# Example
```julia
julia> using MetricsService
julia> disk = get_disk_metrics()
julia> println("Read: \$(disk.read_bytes), Written: \$(disk.write_bytes)")
```
"""
function get_disk_metrics()::Union{DiskMetrics, Nothing}
    try
        json_str = _get_system_metrics(METRIC_TYPE_DISK)
        data = JSON.parse(json_str)
        
        if haskey(data, "Error")
            println("[METRICS] Disk Error: $(data["Error"])")
            return nothing
        end
        
        return DiskMetrics(data)
    catch e
        println("[METRICS] Failed to get disk metrics: $e")
        return nothing
    end
end

"""
    get_network_metrics()::Union{NetMetrics, Nothing}

Get network I/O metrics from Rust kernel via IPC.

# Returns
- `NetMetrics` struct with network statistics
- `nothing` if Rust kernel unavailable or on error

# Example
```julia
julia> using MetricsService
julia> net = get_network_metrics()
julia> println("RX: \$(net.rx_bytes), TX: \$(net.tx_bytes)")
```
"""
function get_network_metrics()::Union{NetMetrics, Nothing}
    try
        json_str = _get_system_metrics(METRIC_TYPE_NETWORK)
        data = JSON.parse(json_str)
        
        if haskey(data, "Error")
            println("[METRICS] Network Error: $(data["Error"])")
            return nothing
        end
        
        return NetMetrics(data)
    catch e
        println("[METRICS] Failed to get network metrics: $e")
        return nothing
    end
end

"""
    get_all_metrics()::Dict{Symbol, Any}

Get all system metrics in a single call.

# Returns
- Dict with keys: `:cpu`, `:memory`, `:disk`, `:network`
"""
function get_all_metrics()::Dict{Symbol, Any}
    Dict(
        :cpu => get_cpu_metrics(),
        :memory => get_memory_metrics(),
        :disk => get_disk_metrics(),
        :network => get_network_metrics(),
        :timestamp => now()
    )
end

# ============================================================================
# Utility Functions
# ============================================================================

"""
    bytes_to_human(bytes::UInt64)::String

Convert bytes to human-readable format.
"""
function bytes_to_human(bytes::UInt64)::String
    if bytes >= 1_099_511_627_776
        return "$(round(bytes / 1_099_511_627_776, digits=2)) TB"
    elseif bytes >= 1_073_741_824
        return "$(round(bytes / 1_073_741_824, digits=2)) GB"
    elseif bytes >= 1_048_576
        return "$(round(bytes / 1_048_576, digits=2)) MB"
    elseif bytes >= 1024
        return "$(round(bytes / 1024, digits=2)) KB"
    else
        return "$bytes B"
    end
end

"""
    cpu_usage_percent(cpu::CpuMetrics)::Float64

Calculate total CPU usage percentage.
"""
function cpu_usage_percent(cpu::CpuMetrics)::Float64
    total = cpu.user + cpu.nice + cpu.system + cpu.idle + cpu.iowait + cpu.irq + cpu.softirq + cpu.steal
    if total == 0
        return 0.0
    end
    used = total - cpu.idle - cpu.iowait
    return (used / total) * 100.0
end

"""
    memory_usage_percent(mem::MemMetrics)::Float64

Calculate memory usage percentage.
"""
function memory_usage_percent(mem::MemMetrics)::Float64
    if mem.total == 0
        return 0.0
    end
    used = mem.total - mem.available
    return (used / mem.total) * 100.0
end

"""
    print_system_status()

Print a formatted summary of all system metrics.
"""
function print_system_status()
    println("=" ^ 60)
    println("System Status via Rust Sovereign Layer (GAP B1)")
    println("=" ^ 60)
    
    # CPU
    cpu = get_cpu_metrics()
    if cpu !== nothing
        usage = cpu_usage_percent(cpu)
        println("\n📊 CPU:")
        println("   Usage: $(round(usage, digits=1))%")
        println("   User: $(bytes_to_human(cpu.user))")
        println("   System: $(bytes_to_human(cpu.system))")
        println("   Idle: $(bytes_to_human(cpu.idle))")
    else
        println("\n📊 CPU: Unavailable")
    end
    
    # Memory
    mem = get_memory_metrics()
    if mem !== nothing
        usage = memory_usage_percent(mem)
        println("\n💾 Memory:")
        println("   Usage: $(round(usage, digits=1))%")
        println("   Total: $(bytes_to_human(mem.total))")
        println("   Free: $(bytes_to_human(mem.free))")
        println("   Available: $(bytes_to_human(mem.available))")
    else
        println("\n💾 Memory: Unavailable")
    end
    
    # Disk
    disk = get_disk_metrics()
    if disk !== nothing
        println("\n💿 Disk I/O:")
        println("   Read: $(bytes_to_human(disk.read_bytes))")
        println("   Written: $(bytes_to_human(disk.write_bytes))")
    else
        println("\n💿 Disk: Unavailable")
    end
    
    # Network
    net = get_network_metrics()
    if net !== nothing
        println("\n🌐 Network:")
        println("   RX: $(bytes_to_human(net.rx_bytes))")
        println("   TX: $(bytes_to_human(net.tx_bytes))")
        if net.rx_errors > 0 || net.tx_errors > 0
            println("   Errors: RX=$(net.rx_errors), TX=$(net.tx_errors)")
        end
    else
        println("\n🌐 Network: Unavailable")
    end
    
    println("\n" * "=" ^ 60)
end

end # module
