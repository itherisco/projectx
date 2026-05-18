# TROUBLESHOOTING.md - ITHERIS Issue Resolution Guide

## The Zram Exception

### Problem
The Warden daemon misinterprets zram (compressed RAM swap) usage as critical system failure, triggering aggressive Julia GC cycles that interfere with native code generation (`jl_dump_native_impl`).

### Root Cause
The original resource monitor checked swap usage with a fixed 10% threshold, but zram acts like compressed RAM rather than traditional disk swap. High zram usage is normal and beneficial for memory-constrained systems.

### Solution
The Warden now implements hardware-aware monitoring:

1. **Zram Detection**: Automatically detects zram devices in `/proc/swaps`
2. **Adaptive Thresholds**:
   - Zram systems: 80% swap usage threshold
   - Traditional swap: 10% swap usage threshold
3. **Primary RAM Check**: Always monitors available RAM (< 500MB triggers GC)
4. **Cooldown Timer**: Prevents GC triggers more than once per 120 seconds
5. **Startup Buffer**: Ignores memory spikes during first 60 seconds of Julia startup

### Verification
```bash
# Check zram status
cat /proc/swaps | grep zram

# Monitor Warden logs for appropriate thresholds
tail -f ~/.itheris/logs/*.log | grep "compaction"
```

### Environment Variables
```bash
# For zram systems, these are now automatically detected
export ITHERIS_SWAP_THRESHOLD=80  # Auto-detected for zram
export ITHERIS_MEM_THRESHOLD=95   # General memory threshold
export JULIA_MEMORY_LIMIT=4GiB    # Increased for compilation
```

## Common Issues

### Compaction Storm
**Symptoms**: Repeated GC compaction messages every few seconds
**Cause**: Double-triggering of memory pressure detection
**Solution**: Cooldown timer now prevents triggers < 120 seconds apart

### Early GC During Startup
**Symptoms**: GC triggered immediately when Julia starts compiling
**Cause**: Memory monitoring active during JIT/AOT compilation
**Solution**: 60-second startup buffer ignores memory spikes

### High Swap Usage Warnings
**Symptoms**: "High swap usage (>10%) detected" on zram systems
**Cause**: Incorrect threshold for compressed RAM
**Solution**: Hardware-aware thresholds (80% for zram)

## Debugging Commands

```bash
# Check current memory state
free -h
cat /proc/meminfo | grep -E "(MemAvailable|Swap)"

/proc/swaps

# Monitor Warden activity
tail -f ~/.itheris/logs/warden.log

# Check zram compression ratios
cat /sys/block/zram0/mm_stat 2>/dev/null || echo "zram stats not available"
```