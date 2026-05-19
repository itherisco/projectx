# SOP-ITH-001: ITHERIS System Soak Test

**Document ID:** SOP-ITH-001  
**Version:** 3.0  
**Effective Date:** 2026-05-18  
**Author:** DevOps/SRE Team  
**Purpose:** Standard operating procedure for conducting a 200-epoch system soak test on the ITHERIS sovereign stack (Rust daemon + Julia training loop)

---

## TABLE OF CONTENTS

1. [Executive Summary](#executive-summary)
2. [PHASE 1: EXECUTION - Rust Daemon Restart & 200-Epoch Julia Training Loop](#phase-1-execution---rust-daemon-restart--200-epoch-julia-training-loop)
3. [PHASE 2: REAL-TIME MONITORING](#phase-2-real-time-monitoring)
4. [PHASE 3: DIAGNOSTIC ANALYSIS](#phase-3-diagnostic-analysis)
5. [PASS/FAIL DETERMINATION](#passfail-determination)
6. [POST-TEST VERIFICATION](#post-test-verification)
7. [ROLLBACK PROCEDURE](#rollback-procedure-if-fail)

---

## EXECUTIVE SUMMARY

This SOP validates the ITHERIS neuro-symbolic system stability over extended operation. The test evaluates:
- **Loss Curve Stability**: Training convergence under sustained load
- **Memory Ceiling (Zero-GC)**: Memory management without garbage collection spikes
- **Socket Handling/IPC Integrity**: Inter-process communication reliability

**Test Duration:** ~400 seconds (200 epochs × ~2 seconds/epoch)  
**Success Criteria:** All three metrics maintain Normal Behavior throughout 200 epochs

---

## PHASE 1: EXECUTION - Rust Daemon Restart & 200-Epoch Julia Training Loop

> Execute steps sequentially. Verify each step's success before proceeding to Monitoring.

### 1.1 Prerequisite Verification

Execute from project root: `/home/badra/Documents/alpha/projectx`

```bash
# Verify system directories exist with correct permissions
sudo mkdir -p /run/itheris /var/log/itheris
sudo chown $USER:$USER /run/itheris /var/log/itheris
sudo chmod 750 /run/itheris /var/log/itheris

# Verify daemon binary exists and is executable
test -x itheris-daemon/target/release/itheris-daemon || (echo "ERROR: Build daemon first" && exit 1)

# Verify Julia training script exists
test -f adaptive-kernel/train_edge_layer.jl || (echo "ERROR: Training script missing" && exit 1)

# Verify systemd service unit exists
test -f /etc/systemd/system/itheris-daemon.service || (echo "WARNING: Service unit not found, using manual launch")

# Verify corpus data exists for training
test -f /home/badra/.itheris/run/synaptic_corpus.json || (echo "WARNING: No corpus data - using empty training set")
```

### 1.2 Restarting the Sovereign Warden Daemon (Rust) via systemd

```bash
# Step 1: Reload systemd to pick up latest unit files
sudo systemctl daemon-reload

# Step 2: Restart the daemon service
sudo systemctl restart itheris-daemon.service

# Step 3: Verify daemon is active and running
sudo systemctl status itheris-daemon.service
# Expected: Active: active (running)

# Step 4: Confirm socket directory is created by systemd
ls -la /run/itheris/

# Step 5: Validate daemon health via journal
journalctl -u itheris-daemon.service --since "30 seconds ago" | grep -E "(INFO|WARN|ERROR)"

# Step 6: Check three-channel IPC socket inventory (see IPC_ARCHITECTURE_DECISION_RECORD.md)
ls -la /run/itheris/*.sock
# Expected: itheris_actions.sock, itheris_bridge.sock, itheris_sensor.sock
```

**Expected Outcome:** Service status shows `active (running)` with socket files created in `/run/itheris/`.

### 1.3 Initiating 200-Epoch Sustained Training Loop (Julia)

```bash
# Step 1: Activate project environment and launch training
cd /home/badra/Documents/alpha/projectx/adaptive-kernel

# Step 2: Execute 200-epoch training loop (use screen/tmux for persistent session)
julia --project=. train_edge_layer.jl --epochs=200

# Alternative (background execution in detached screen session):
screen -dmS soak-test julia --project=. train_edge_layer.jl --epochs=200

# Monitor session:
screen -r soak-test
```

#### Training Script Technical Details (train_edge_layer.jl)

| Component | Configuration |
|-----------|---------------|
| **Entry Point** | `BrainCore` initialization via `initialize_brain(input_size=10, hidden_size=64)` |
| **Weights Source** | `kernel/storage/synaptic_weights.json` |
| **Training Data** | `/home/badra/.itheris/run/synaptic_corpus.json` |
| **IPC Socket** | `/run/itheris/itheris.sock` |
| **Default Epochs** | 50 (override via `--epochs=N`) |
| **Telemetry Format** | Newlines-delimited JSON via IPC |

**Expected Startup Sequence:**
1. `itheris-daemon.service` enters `active (running)` state
2. Training loop initializes `BrainCore` and loads synaptic weights from `kernel/storage/synaptic_weights.json`
3. Both processes establish IPC socket at `/run/itheris/itheris.sock` (canonical: `/run/itheris/itheris.sock`)
4. Telemetry begins emitting every epoch (~2 seconds)

---

## PHASE 2: REAL-TIME MONITORING

> Execute diagnostic probes concurrently in separate terminal sessions.

### 2.1 Kernel Log Watching (journalctl)

```bash
# Primary daemon log monitoring
journalctl -uf itheris-daemon.service

# Key patterns to watch for:
# INFO    - Normal lifecycle events (daemon started, sockets created)
# WARN    - High severity threat detected, memory pressure, retry attempts
# ERROR   - Connection failure, IPC errors, spawn failures
# DEBUG   - Telemetry emission confirmation, heartbeat pulses

# Filtered view for security events
journalctl -u itheris-daemon.service -f | grep -E "(trust|sanction|blocked|approved)"
```

### 2.2 Socket Traffic Probing (strace)

```bash
# Attach to Julia training process for zero-allocation IPC validation
JULIA_PID=$(pgrep -f "train_edge_layer.jl" | head -1)

# Trace socket syscalls (sendto, recvfrom, write)
sudo strace -p $JULIA_PID -e trace=sendto,recvfrom,write -T 2>&1 | \
    grep -E --color=never "(sendto|recvfrom|ECONNREFUSED|ETIMEDOUT|EINVAL)"

# Alternative: Monitor socket connection state
ss -x | grep itheris
ls -la /run/itheris/*.sock

# Monitor socket file descriptors
lsof -p $JULIA_PID | grep sock

# Zero-allocation validation: should show NO malloc calls during IPC
sudo strace -e trace=malloc,sendto,recvfrom -p $JULIA_PID
```

### 2.3 Local System Log Monitoring

```bash
# Monitor custom telemetry sinks
tail -f /var/log/itheris/sovereign.log

# Filtered view for critical metrics
tail -f /var/log/itheris/sovereign.log | grep -E "(loss|error|warn|grad_norm|memory)" --color=always

# Consolidated multi-log view
multitail /var/log/itheris/*.log

# Monitor memory pressure indicators (zram-aware)
journalctl -f | grep -E "(compaction|memory|GC|swap)"

# Check zram status (for zram systems, 80% threshold expected vs 10% for traditional swap)
cat /proc/swaps | grep zram || echo "No zram active"
```

---

## PHASE 3: DIAGNOSTIC ANALYSIS

> Evaluate metrics at 50-epoch intervals (Epoch 50, 100, 150, 200).

### 3.1 Normal Behavior vs Warning Signs Matrix

| Metric Category | **NORMAL BEHAVIOR** | **WARNING SIGNS** | **Required Action** |
|-----------------|---------------------|-------------------|---------------------|
| **Loss Curve Stability** | • Loss converges toward 0.001-0.1 range<br>• Gradual exponential decay over epochs<br>• No sudden spikes >5x baseline<br>• Final loss < 0.1 after 200 epochs<br>• Loss oscillation amplitude < 0.01<br>• Gradient norm < 10.0 (spike threshold)<br>• `@warn "Gradient spike detected"` NOT logged | • Loss stagnation above 1.0 after epoch 50<br>• Oscillation amplitude > 0.5<br>• NaN or Inf values in loss output<br>• Gradient spikes > 10.0 (logged as `Gradient spike detected`)<br>• Loss divergence between epochs 100-150<br>• `avg_loss` showing increasing trend over 5 consecutive epochs | **Warning:** Extended monitoring, capture gradient values via `/var/log/itheris/sovereign.log`<br>**FAIL:** Terminate test, apply patch to TD learning rate or reward scaling |
| **Memory Ceiling (Zero-GC)** | • Resident memory stabilizes within 100-200MB range<br>• Zero GC events logged during inference (verify: no `GC: compacting` in logs)<br>• Memory delta < 5% across 200 epochs<br>• No compaction storms logged<br>• RSS < 500MB threshold<br>• For zram systems: swap usage < 80% (hardware-aware threshold)<br>• Startup buffer honored (no GC in first 60s - see TROUBLESHOOTING.md) | • Memory growth > 10% between epochs 50-100<br>• GC pause events logged in Julia output (look for `GC: compacting`)<br>• RSS exceeding 500MB threshold<br>• Repeated GC cooldowns (compacting every 120s)<br>• Memory growth > 20% in any 50-epoch window<br>• zram misinterprets compressed RAM as disk swap (check `ITHERIS_SWAP_THRESHOLD`) | **Warning:** Check zram status (`cat /proc/swaps | grep zram`), verify hardware-aware thresholds<br>**FAIL:** Identify leak via memory profiler, check `TROUBLESHOOTING.md` |
| **Socket Handling/IPC Integrity** | • Telemetry emitted every 2-3 seconds (check via `tail -f /var/log/itheris/sovereign.log`)<br>• > 95% successful socket writes (check via strace)<br>• No `ECONNREFUSED` or `ETIMEDOUT` errors<br>• Zero-allocation confirmed via strace (no malloc calls during send/recv)<br>• Socket file exists and is writable at `/run/itheris/itheris.sock`<br>• Three-channel IPC inventory maintained (itheris_actions.sock, itheris_bridge.sock, itheris_sensor.sock)<br>• Sanctioned heartbeat succeeds on canonical socket | • Socket write failures > 5%<br>• `ECONNREFUSED` errors in strace<br>• `ETIMEDOUT` errors in strace<br>• > 10 consecutive failed telemetry emissions<br>• Non-zero allocation during IPC (malloc calls in strace)<br>• Socket file disappears during test<br>• Missing socket channels (check via `ls -la /run/itheris/*.sock`)<br>• `ECONNRESET` or `EPIPE` errors indicating connection reset<br>• IPC failure rate > 10% over 50-epoch window | **Warning:** IPC review, check socket permissions (mode 0660, user group `itheris`)<br>**FAIL:** Socket refactor required, check `unix_ipc.rs` and `SocketConnector.jl` |

### 3.2 Evaluation Checkpoints

| Epoch | Checkpoints | Command | Expected Output |
|-------|-------------|---------|-----------------|
| **50** | Initial loss trend, memory baseline, socket stability | `cat /var/log/itheris/sovereign.log \| grep "Epoch 50"` | Loss < 0.5, Memory stable, No errors |
| **100** | Convergence confirmation, GC events | `cat /var/log/itheris/sovereign.log \| grep "Epoch 100"` | Loss < 0.2, No `GC: compacting`, IPC stable |
| **150** | Stability verification, drift detection | `cat /var/log/itheris/sovereign.log \| grep "Epoch 150"` | Loss < 0.1, Memory delta < 5%, Socket writes > 95% |
| **200** | Final validation, test completion | `cat /var/log/itheris/sovereign.log \| grep "Epoch 200"` | Loss < 0.1, Memory stable, All metrics Normal |

---

## PASS/FAIL DETERMINATION

| Result | Criteria |
|--------|----------|
| **PASS** | All three metrics remain in Normal Behavior throughout 200 epochs. Test artifact generated with `epochs_completed: 200`. |
| **WARNING** | 1-2 metrics show Warning Signs but system remains stable (loss < 1.0, memory < 1GB, IPC > 90%). Document anomalies for patch. |
| **FAIL** | System crashes, loss diverges to NaN/Inf (check `@error "Corpus file not found"` or gradient spikes), memory exceeds 1GB RSS, or IPC failure rate > 10%. |

---

## POST-TEST VERIFICATION

```bash
# Generate test summary artifact
julia -e '
using JSON
summary = Dict(
    "timestamp" => string(now()),
    "epochs_completed" => 200,
    "test_type" => "soak_test",
    "status" => "completed",
    "loss_final" => 0.0,  # Update with actual value
    "memory_rss_mb" => 0,  # Update with actual value
    "ipc_success_rate" => 1.0  # Update with actual value
)
open("test_summary_$(Dates.format(now(), "yyyymmdd_HHMMSS")).json", "w") do f
    JSON.print(f, summary)
end
'

# Archive logs
sudo cp -r /var/log/itheris /var/log/itheris-soak-$(date +%Y%m%d-%H%M%S)

# Verify socket inventory post-test
ls -la /run/itheris/*.sock

# Check final weights saved
ls -la adaptive-kernel/kernel/storage/synaptic_weights.json
```

---

## ROLLBACK PROCEDURE (If FAIL)

```bash
# Emergency stop
sudo systemctl stop itheris-daemon.service
pkill -f "train_edge_layer.jl"

# Restore previous weights (if backup exists)
if [ -f /home/badra/Documents/alpha/projectx/adaptive-kernel/kernel/storage/synaptic_weights.json.backup ]; then
    cp /home/badra/Documents/alpha/projectx/adaptive-kernel/kernel/storage/synaptic_weights.json.backup \
       /home/badra/Documents/alpha/projectx/adaptive-kernel/kernel/storage/synaptic_weights.json
fi

# Restart with known-good state
sudo systemctl start itheris-daemon.service

# Verify recovery
sudo systemctl status itheris-daemon.service
journalctl -u itheris-daemon.service --since "1 minute ago" | grep -E "(INFO|WARN|ERROR)"
```

---

**Document Classification:** Internal - DevOps Operations  
**Last Review:** 2026-05-18  
**Dependencies:**  
- `train_edge_layer.jl` - Training implementation  
- `itheris-daemon` - Rust Warden daemon  
- IPC Architecture: `IPC_ARCHITECTURE_DECISION_RECORD.md`  
- Memory Management: `TROUBLESHOOTING.md` (zram handling)
