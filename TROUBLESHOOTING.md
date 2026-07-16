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

---

## Socket Binding Failures

### Problem
The system fails to start properly or socket binding errors occur during startup.

### Root Cause
Socket binding failures typically occur when:
- Another process is already bound to the socket path
- The socket directory does not exist or has permission issues
- Previous daemon instance did not clean up sockets properly

### Solution
1. **Check for existing processes using the socket:**
   ```bash
   lsof /run/itheris/itheris.sock 2>/dev/null || echo "No process found"
   ```

2. **Verify socket directory exists:**
   ```bash
   ls -la /run/itheris/
   ```

3. **Clean up stale sockets before restart:**
   ```bash
   rm -f /run/itheris/*.sock
   ```

4. **Ensure proper permissions:**
   ```bash
   sudo chown -R $(whoami) /run/itheris
   ```

5. **Check sensor_server.rs error handling** - Directory creation errors are now properly propagated instead of being silently ignored.

---

## Cleaned Process Errors

### Problem
The cleanup_zombified_processes function unexpectedly terminates valid processes (e.g., VS Code Julia server) during system startup.

### Root Cause
A duplicate call to `cleanup_zombified_processes` in `run_itheris.sh` was killing non-zombie processes. The function was being called twice - once correctly and once in a redundant cleanup step.

### Solution
- The duplicate call has been removed from `run_itheris.sh`
- Verify cleanup is only called once during the startup sequence
- Check for orphaned processes with:
  ```bash
  ps aux | grep -E "(julia|itheris)" | grep -v grep
  ```

### Prevention
Monitor the startup script for duplicate cleanup calls. The cleanup function should only execute once after the main daemon process has started.

---

## AutonomyTypes Duplication - MethodError in Autonomy Tests

### Problem
Autonomy integration tests fail with `MethodError` when passing `Goal`, `Plan`, or other autonomy types between modules, even though the types appear to be the same.

### Root Cause
Each autonomy module (`goal_generator.jl`, `goal_scheduler.jl`, `planner.jl`, etc.) was independently including `AutonomyTypes.jl`, which created separate instances of enum types (`Priority`, `RiskLevel`, `GoalStatus`). When a `Goal` struct created in `GoalGenerator` was passed to `GoalScheduler`, the scheduler's `Priority.CRITICAL` was a different type than `GoalGenerator.Priority.CRITICAL`, causing type mismatch errors.

### Solution
Restructured autonomy modules to share a single `AutonomyTypes` instance:

1. **Remove module wrappers** - Modules were rewritten without `module` blocks to have their functions and types defined directly in Main scope
2. **Single include point** - `AutonomyTypes.jl` is loaded once at the beginning of test files and scripts
3. **Explicit type annotations** - All `Dict` literals use `Dict{String, Any}` to match method signatures
4. **Function naming conflicts** - Renamed `KernelInterface.init()` to `kernel_init()` to avoid conflict with `StateObserver.init()`

### Files Modified
- `adaptive-kernel/autonomy/goal_generator.jl`
- `adaptive-kernel/autonomy/state_observer.jl`
- `adaptive-kernel/autonomy/goal_scheduler.jl`
- `adaptive-kernel/autonomy/planner.jl`
- `adaptive-kernel/autonomy/goal_executor.jl`
- `adaptive-kernel/autonomy/goal_evaluator.jl`
- `adaptive-kernel/autonomy/goal_memory.jl`
- `adaptive-kernel/autonomy/goal_engine.jl`
- `adaptive-kernel/kernel/kernel_interface.jl`
- `adaptive-kernel/autonomy/AutonomyCore.jl` (deleted - no longer needed)

### Verification
```bash
cd projectx && julia --project=adaptive-kernel -e 'include("tests/integration/test_autonomy.jl")'
# Expected: All 9 tests pass
```

### Related Files
- `adaptive-kernel/autonomy/AutonomyTypes.jl` - Shared type definitions (single source of truth)
- `tests/integration/test_autonomy.jl` - Updated include order and test execution