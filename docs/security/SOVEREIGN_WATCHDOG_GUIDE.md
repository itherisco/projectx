# Sovereign Watchdog System - Quick Reference

**Status:** ✅ All components implemented  
**Purpose:** Hardware deployment verification for full Sovereign Autonomy

---

## Components Created

### 1. `adaptive-kernel/autonomy/SovereignWatchdog.jl`
- 24-48 hour continuous monitoring
- Hardware metrics collection (CPU, memory, GPIO)
- Heartbeat validation
- Audit logging with JSONL format
- Automatic test result generation

### 2. `gpio-bridge/black_box_logger.py`
- Immutable append-only audit log
- SHA-256 cryptographic integrity chain
- Warden veto event recording
- Emergency protocol logging
- Log rotation and timeline export

### 3. `adaptive-kernel/autonomy/HardwareSelfCorrection.jl`
- Automated fault detection (CPU, memory, GPIO, Warden)
- Graceful degradation (throttling, service suspension)
- Emergency checkpoint/recovery
- Fail-closed state management
- Recovery statistics tracking

### 4. `scripts/generate_sovereign_report.jl`
- Post-test analysis
- Sovereignty certification verdict
- JSON and Markdown report generation
- Exit code based on certification status

### 5. `tests/test_sovereign_watchdog.jl`
- Comprehensive integration test suite
- Validates all components end-to-end
- Tests fault detection and correction
- Verifies safety chain integrity

### 6. `itheris-watchdog.service`
- Systemd service for automatic startup
- Resource limits for 4GB system safety
- Security hardening (namespaces, capabilities, seccomp)
- Automatic 48-hour test initiation

---

## Usage

### Quick Test (5 minutes)
```bash
cd /home/badra/projectx/adaptive-kernel
julia --project=. -e '
    using SovereignWatchdog
    test = run_sovereign_test(hours=0.08)  # ~5 minutes
'
```

### Full Sovereignty Test (24-48 hours)
```bash
# Enable and start the service
sudo systemctl enable itheris-watchdog
sudo systemctl start itheris-watchdog

# Monitor progress
sudo journalctl -u itheris-watchdog -f
tail -f /home/badra/.itheris/audit/sovereign_audit.jsonl
```

### Generate Report
```bash
cd /home/badra/projectx
julia scripts/generate_sovereign_report.jl [test_id] --format markdown
```

### Run Integration Tests
```bash
cd /home/badra/projectx
julia tests/test_sovereign_watchdog.jl
```

---

## Certification Criteria

| Criterion | Required | Purpose |
|-----------|----------|---------|
| Test Duration | ≥24 hours | Validate sustained autonomy |
| Confidence Score | ≥70% | Overall system reliability |
| Warden Vetoes | ≥5% of decisions | Active governance verification |
| Emergency Activations | ≤3 | Stability under stress |
| Integrity Violations | 0 | Audit log tamper-proof |
| CPU/Memory Peaks | <95% | Resource management |

---

## Safety Features

- **Fail-Closed**: Emergency shutdown on critical faults
- **Warden Validation**: All actions require approval
- **Self-Correction**: Automatic throttling and recovery
- **Immutable Audit**: Cryptographic log chain
- **Resource Limits**: 80% CPU, 1GB RAM max
- **Human Override**: Emergency GPIO pin for immediate stop

---

## File Locations

```
/home/badra/projectx/
├── adaptive-kernel/autonomy/
│   ├── SovereignWatchdog.jl       # Core monitoring
│   └── HardwareSelfCorrection.jl    # Recovery engine
├── gpio-bridge/
│   └── black_box_logger.py          # Audit system
├── scripts/
│   └── generate_sovereign_report.jl # Report generator
├── tests/
│   └── test_sovereign_watchdog.jl   # Test suite
└── itheris-watchdog.service         # Systemd service
```

---

## Next Steps

1. **Run integration tests**: `julia tests/test_sovereign_watchdog.jl`
2. **Install systemd service**: `sudo cp itheris-watchdog.service /etc/systemd/system/`
3. **Run short test**: 5-minute validation test
4. **Deploy full test**: 24-48 hour sovereignty verification
5. **Review report**: Analyze certification results

**The Itheris system is now ready for full Sovereign Autonomy deployment verification.**
