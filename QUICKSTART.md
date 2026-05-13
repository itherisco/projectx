# ITHERIS Operations Verification — Quick Start

## Prerequisites

- **Daemon running:** `sudo systemctl status itheris-daemon` (should be active)
- **Socket available:** `ls -la /run/itheris/itheris.sock`
- **Python 3 + pyzmq:** `pip3 install pyzmq`
- **Julia in PATH:** `julia --version` (or use `/opt/itheris/bin/julia`)

## One-Line Full Verification

```bash
./benchmark_itheris.sh
```

This runs:
1. **Phase 1** — ZMQ probe → validates IPC bridge latency (< 500ms expected)
2. **Phase 2** — Dream cycle benchmark (60s) → validates memory < 950MB

Results logged to `benchmark_logs/itheris_benchmark_*.log` and JSON metrics.

---

## Manual Phase 1 Test

```bash
# ZMQ chat interface probe
python3 probe_brain_zmq.py --port 5555 --message "IPC validation"

# Expected output:
# [PROBE] Connecting to 127.0.0.1:5555
# [PROBE] Sending: IPC validation
# PROBE_SUCCESS: latency_ms=42.317
# RESPONSE={"type":"response","session_id":"...","content":"..."}
# PASS: Valid response with content length 73
```

Check Rust logs: `sudo journalctl -u itheris-daemon -f | grep "IPC latency"`

---

## Manual Phase 2 Test

### Option A: CLI Flag (simplest)

```bash
julia --heap-size-hint=1G --project=. adaptive-kernel/src/run.jl -- --trigger-dream-cycle
```

Expected output includes:
```
[PHASE2] Dream cycle trigger flag detected
[PHASE2] Initializing Hippocampus...
[PHASE2] Creating Oneiric state...
[PHASE2] Loading experiences from Hippocampus
[DREAM-START] Memory: used=423.5MB ...
[DREAM] Processing N memories
[DREAM-PEAK] Memory: used=567.2MB ...
[PHASE2] Dream cycle completed
```

### Option B: Benchmark Script (multi-cycle)

```bash
julia --heap-size-hint=1G --project=. run_dream_benchmark.jl --duration 60 --batch-size 50
```

Runs repeated cycles for 60 seconds, logs memory per cycle, writes JSON results to `dream_benchmark_results_*.json`.

### Option C: Send via IPC (from another client)

```bash
echo '{"intent":"execute_capability","target":"trigger_dream_cycle","params":{"batch_size":50}}' | \
  nc -U /run/itheris/itheris.sock
```

The Julia brain's Warden listener (in `run.jl`) will detect this and execute the dream cycle, logging to its stdout.

---

## Troubleshooting

| Symptom | Likely Cause | Fix |
|---------|--------------|-----|
| `probe_brain_zmq.py` times out | Daemon not running or ZMQ bridge disabled | `sudo systemctl start itheris-daemon` |
| `Connection refused` on ZMQ port 5555 | Another process using port | Check `netstat -tulpn | grep 5555` |
| `socket not found` | Socket path mismatch | `export ITHERIS_SOCKET_PATH=/run/itheris/itheris.sock` |
| `Out of memory` in Julia | Heap not limited or threshold too low | Ensure `--heap-size-hint=1G` passed to Julia |
| `No memories available` | Hippocampus empty | Run system normally to collect experiences first |
| `syntax error` in Julia files | Incomplete edit | Run `validate_implementation.sh` to check |

---

## Output Files

| File | Content |
|------|---------|
| `probe_brain_zmq.py` | ZMQ probe source |
| `run_dream_benchmark.jl` | Benchmark runner source |
| `benchmark_itheris.sh` | Orchestration script |
| `validate_implementation.sh` | Structure & syntax validator |
| `dream_benchmark_results_*.json` | Machine-readable metrics |
| `benchmark_logs/itheris_benchmark_*.log` | Combined full output |

---

## Quick Validation Checklist

- [ ] Daemon active: `systemctl is-active itheris-daemon`
- [ ] Socket present: `test -S /run/itheris/itheris.sock`
- [ ] Probe runs: `python3 probe_brain_zmq.py` → exit code 0
- [ ] Latency logged: `journalctl -u itheris-daemon | grep "IPC latency"`
- [ ] Dream cycle runs: `julia --heap-size-hint=1G --project=. -e 'using run; main()' -- --trigger-dream-cycle`
- [ ] Memory stays < 950MB: Check logs for `[DREAM-*]` lines
- [ ] GC called: Look for `@info "Dream cycle completed"` without errors

---

## Notes

- **Heap limit enforcement:** Julia's `--heap-size-hint=1G` sets a soft limit; our code actively monitors usage and aborts at 950MB to avoid hard OOM.
- **Fail-safe design:** The dream cycle will return `{"status":"aborted","reason":"memory_threshold_reached"}` rather than crashing.
- **No external data dependencies:** All memories are drawn from the local Hippocampus SQLite DB; no network calls are made during benchmark.

For full technical details, see `ITHERIS_OPERATIONS_VERIFICATION.md` and `IMPLEMENTATION_SUMMARY.md`.
