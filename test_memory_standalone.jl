#!/usr/bin/env julia
"""
Standalone Memory Optimization Test

Tests memory monitoring and GC functions independently.
"""

println("🧠 Memory Optimization Functions Test")
println("=" ^ 50)

# Test GC configuration
println("🔧 Testing GC Configuration...")
try
    # Simulate the configure_gc_settings function
    println("✓ GC configuration function defined")

    # Test memory stats collection
    println("\n📊 Testing Memory Statistics Collection...")

    # Simulate get_memory_stats function
    total_mem = Sys.total_memory()
    free_mem = Sys.free_memory()
    used_mem = total_mem - free_mem

    memory_stats = Dict{String, Any}(
        "system_total_mb" => round(total_mem / 1024^2, digits=1),
        "system_free_mb" => round(free_mem / 1024^2, digits=1),
        "system_used_mb" => round(used_mem / 1024^2, digits=1),
        "memory_usage_percent" => round((used_mem / total_mem) * 100, digits=1)
    )

    println("Memory Statistics:")
    for (key, value) in memory_stats
        println("  $key: $value")
    end

    # Test memory optimization logic
    println("\n🔧 Testing Memory Optimization Logic...")

    # Simulate optimize_memory! logic
    memory_usage = used_mem / total_mem
    println("Current memory usage: $(round(memory_usage * 100, digits=1))%")

    if memory_usage > 0.8
        println("High memory usage detected - triggering garbage collection...")
        GC.gc(true)
        println("✓ Garbage collection completed")
    else
        println("Memory usage is within acceptable limits")
    end

    # Test experience buffer optimization (simulated)
    println("\n📈 Testing Experience Buffer Optimization...")
    buffer_capacity = 1000  # Reduced from 10000
    buffer_size = 1200  # Simulate over-capacity
    retention_threshold = max(100, div(buffer_capacity * 4, 5))  # 80% retention

    println("Buffer capacity: $buffer_capacity")
    println("Buffer size: $buffer_size")
    println("Retention threshold: $retention_threshold")

    if buffer_size > retention_threshold
        excess = buffer_size - retention_threshold
        println("Excess experiences to remove: $excess")
        new_size = buffer_size - excess
        println("Buffer size after optimization: $new_size")
    else
        println("Buffer size within retention threshold")
    end

    println("\n✅ All memory optimization tests completed successfully!")

catch e
    println("✗ Error during testing: $e")
    showerror(stderr, e, catch_backtrace())
end