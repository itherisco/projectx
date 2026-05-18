# SYSTEM_STATES.md - ITHERIS System State Reference

## Compaction Cooldown State

### Overview
The system enters **Compaction Cooldown** state after triggering Julia garbage collection due to memory pressure. This state prevents the "Compaction Storm" where aggressive GC cycles interfere with native code generation.

### State Characteristics

#### Entry Conditions
- Available RAM drops below 500MB threshold
- OR swap usage exceeds hardware-appropriate threshold (80% for zram, 10% for traditional)
- AND cooldown timer allows (120+ seconds since last GC trigger)
- AND not within 60-second startup buffer

#### State Duration
- Minimum: 120 seconds (cooldown timer)
- Maximum: Until next memory pressure event

#### Behaviors During Cooldown
- **Memory monitoring continues** but GC triggers are suppressed
- **Normal operations proceed** without interference
- **Resource logging** remains active for observability
- **Hardware-aware thresholds** still apply

### State Transitions

```
Memory Pressure Detected → Compaction Triggered → Cooldown Active (120s minimum)
                                                          ↓
                                               Cooldown Expired + Memory Pressure → Compaction Triggered
                                                          ↓
                                               Cooldown Expired + Normal Memory → Normal Operation
```

### Observability

#### Log Messages
```
[INFO] Memory pressure detected - triggering GC compaction
[WARN] Entering compaction cooldown (120s minimum)
[DEBUG] Cooldown timer: 85s remaining
[INFO] Cooldown expired - GC triggers re-enabled
```

#### Metrics
- `memory_pressure_events_total`: Total memory pressure detections
- `gc_compaction_triggers_total`: Total GC compactions triggered
- `compaction_cooldown_seconds`: Current cooldown timer value
- `startup_buffer_active`: Whether startup buffer is suppressing triggers

### Troubleshooting

#### Cooldown Too Long
- **Symptom**: Memory issues not addressed quickly enough
- **Check**: Verify cooldown timer is exactly 120 seconds
- **Adjustment**: Modify `COOLDOWN_SECONDS` constant in memory.rs

#### Cooldown Too Short
- **Symptom**: Compaction storm returns
- **Check**: Monitor GC trigger frequency
- **Adjustment**: Increase cooldown timer if needed

#### Startup Buffer Issues
- **Symptom**: Early GC during compilation
- **Check**: Verify 60-second startup buffer
- **Adjustment**: Modify `STARTUP_BUFFER_SECONDS` if compilation takes longer

### Hardware-Specific Behavior

#### Zram Systems
- Swap threshold: 80% (high usage is normal)
- RAM threshold: 500MB (primary trigger)
- Cooldown: 120s (standard)

#### Traditional Swap Systems
- Swap threshold: 10% (conservative)
- RAM threshold: 500MB (primary trigger)
- Cooldown: 120s (standard)

#### High-Memory Systems (>16GB)
- All thresholds increased by 50%
- Cooldown may be reduced to 60s
- Startup buffer extended to 90s

### Implementation Details

#### Code Location
```rust
// itheris-daemon/src/hardware/memory.rs
impl MemoryState {
    fn can_trigger_gc(&self) -> bool {
        // Implements cooldown and startup buffer logic
    }
}
```

#### Configuration
```rust
// Configurable constants
const COOLDOWN_SECONDS: u64 = 120;
const STARTUP_BUFFER_SECONDS: u64 = 60;
const CRITICAL_RAM_MB: u64 = 500;
```

### Related States

#### Memory Pressure
- Precedes Compaction Cooldown
- Triggered by hardware monitoring
- Transitions to Cooldown on GC trigger

#### Startup Phase
- Initial 60-second buffer period
- Memory monitoring active but triggers suppressed
- Transitions to normal operation after buffer expires

#### Critical Memory
- System RAM < 100MB
- Immediate emergency actions
- May override cooldown in extreme cases