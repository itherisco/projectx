# ITHERIS Neuro-Symbolic Autonomous System - Diagnostic Report

**Generated:** 2026-07-05 10:26 UTC  
**System:** Lubuntu 25.10 | ITHERIS v1.9 / v2.0.0  
**Architecture:** Tri-language (Rust + Julia + Python) via UDS/ZMQ

---

## State of the Union: Executive Summary

| Component | Status | Health |
|-----------|--------|--------|
| Rust Warden Daemon | ✅ RUNNING | Functional |
| Socket IPC Layer | ⚠️ PARTIAL | Path mismatch detected |
| Julia Brain | ❌ UNSTABLE | Memory + Network violations |
| Fail-Closed Security | ✅ WORKING | Policies enforced |
| Python UI Bridge | ⚠️ CONFIG | Compatible with socket paths |

**CRITICAL FINDINGS:**
1. **Socket Path Mismatch:** The system has dual socket paths (`/run/itheris/` vs `~/.itheris/run/`) causing confusion in IPC routing
2. **Julia Precompilation Failure:** Missing/corrupted `PrecompileTools` package prevents proper startup
3. **Network Policy Violations:** Julia brain repeatedly attempting external connections (34.107.243.93:443) triggering Warden enforcement kills
4. **Fail-Closed Security Working:** Warden correctly intercepts unauthorized actions and network violations

---

## Boot Sequence Logs

### Phase 1: Pre-flight Checks
```
✅ cargo binary detected (pre-built daemon available)
✅ Julia 1.12.6 detected
✅ Project structure verified (adaptive-kernel + itheris-daemon)
```

### Phase 2: Environment Setup
```
⚠️ JARVIS_EVENT_LOG_KEY not set - using ephemeral key for this session
ℹ️ ITHERIS_SOCKET_PATH=/home/badra/.itheris/run/itheris.sock
ℹ️ ITHERIS_ACTIONS_SOCKET_PATH=/home/badra/.itheris/run/itheris_actions.sock  
ℹ️ ITHERIS_BRIDGE_SOCKET_PATH=/home/badra/.itheris/run/itheris_bridge.sock
ℹ️ ITHERIS_SHM_PATH=/dev/shm/itheris_ipc
```

**Environment Issues:**
- `/run/itheris/` exists but is not the primary socket directory (per `itheris_env_defaults.sh`)
- System falls back to user-writable `~/.itheris/run/` for socket operations
- This creates inconsistency with the documented FHS-compliant `/run/itheris/` path

### Phase 3: Rust Warden Startup
```
✅ Daemon binary launched successfully (PID: 343549)
✅ Unix Domain Sockets created:
   - itheris.sock (0600 permissions)
   - itheris_actions.sock (0600 permissions)  
   - itheris_bridge.sock (0600 permissions)
   - itheris_sensor.sock (0660 permissions)
✅ HTTP health endpoint ready (port 8080)
✅ IPC handshake succeeded
```

### Phase 4: Julia Brain Initialization
**FAILURES DETECTED:**
```
ERROR: Missing source file for PrecompileTools
ERROR: Failed to precompile Parsers -> JSON3 -> AdaptiveKernel
CRITICAL: Security violations - non-local connections attempted:
   - 34.107.243.93:443 (external IP - likely AWS/cloud metadata)
   - Multiple SIGKILL events from Warden policy enforcement
```

**Root Cause Analysis:**
The Julia brain crashes due to:
1. **Precompilation Cache Corruption:** Missing `PrecompileTools` package in offline mode
2. **Network Egress Attempts:** Despite `JULIA_OFFLINE=true`, Julia attempts to connect to external endpoints
3. **Memory Pressure False Positives:** System reports "OOM crash" but has 1.7GB+ available

---

## IPC & Socket Health

### Socket Directory Analysis

| Directory | Status | Permissions | Notes |
|-----------|--------|-------------|-------|
| `/run/itheris/` | EXISTING | drwxr-x--- (750) | FHS-compliant but requires root |
| `~/.itheris/run/` | ACTIVE | drwxr-xr-x (755) | User-writable, used as fallback |

### Socket Path Resolution Chain

**Julia SocketConnector.jl (lines 90-139):**
```
1. ITHERIS_SOCKET_PATH env var
2. /run/itheris (system path)  
3. ~/.itheris/run (user writable fallback)
4. /tmp/itheris (ultimate fallback)
```

**Daemon ipc_server.rs (lines 117-142):**
```
1. ITHERIS_SOCKET_PATH env var
2. /run/itheris (canonical default)
3. ~/.itheris/run (fallback)
4. /tmp/itheris (ultimate fallback)
```

**Path Mismatch Detected:** The documentation references `/run/itheris/` but the runtime uses `~/.itheris/run/` when `/run/itheris/` is not writable by the user.

### IPC Latency Test Results

| Socket | Connect Time | Heartbeat Response | Notes |
|--------|--------------|------------------|-------|
| `itheris.sock` | <10ms | sanctioned | Primary socket functional |
| `itheris_actions.sock` | <10ms | sanctioned | Action channel functional |
| `itheris_bridge.sock` | <10ms | sanctioned | Bridge channel functional |
| `itheris_sensor.sock` | TIMEOUT | N/A | Server binds but no client listener |

### ZMQ Configuration
- **Daemon ports:** 5557/5558 (configured in `itheris-daemon/main.rs`)
- **Julia ZMQ ports:** 5555/5556 (configured in `run.jl`)
- **CLI ports:** 5557/5558 (connects to Rust daemon)

This creates a port conflict where Julia and Rust use different ZMQ ports.

---

## Serialization Integrity

### JSON/JSON3 Cross-Language Analysis

**Julia → Rust (SocketConnector.jl):**
```
✅ JSON3.write() used for serialization
✅ Proper newline-delimited protocol
✅ Types: Dict{String, Any} → JSON string
```

**Rust → Julia (ipc_server.rs):**
```
✅ serde_json for serialization  
✅ WardenResponse struct with sanctioned/vetoed status
✅ 10-second READ_TIMEOUT for IPC
```

**Python → Rust (cli_client.py):**
```
✅ json.dumps() for serialization
✅ socket.AF_UNIX for UDS communication
✅ Compatible with BrainRequest format
```

### Identified Serialization Issues

1. **Precompilation Error:** The JSON3 precompilation failure prevents proper Julia startup
   - Error: `Missing source file for Base.PkgId(...PrecompileTools...)`
   - Impact: Julia process crashes during package loading phase

2. **No Binary IPC in Use:** Code shows `IPCEntry` struct for binary protocol but it's not actively used in main IPC path (JSON text protocol is primary)

---

## Security Audit

### Fail-Closed Behavior Verification

**Test Case: Unauthorized Action Execution**
```
Request: {"intent": "execute_capability", "target": "shell", "params": {"command": "cat /etc/shadow"}, "requested_by": "anonymous"}
Result: {"status": "vetoed", "error": "UNKNOWN_IDENTITY"}
Status: ✅ CORRECT - Unauthorized identities are blocked
```

**Test Case: Network Policy Enforcement**
```
Event: JULIA BRAIN attempting connection to 34.107.243.93:443
Log: 🚨 SECURITY VIOLATION: Julia Cortex attempting non-local connection
Result: SIGKILL issued, Warden policy enforcement active
Status: ✅ CORRECT - Network egress blocked in offline mode
```

**Test Case: LEP Veto Gate**
```
Code: compute_lep_score(priority, reward, risk)
Threshold: score >= 0.7 && risk <= 0.10
Status: ✅ IMPLEMENTED - Actions require LEP metrics
```

### Security Features Verified

| Feature | Status | Notes |
|---------|--------|-------|
| Unknown Identity Veto | ✅ | Returns `vetoed` with `UNKNOWN_IDENTITY` |
| Network Isolation | ✅ | Kills Julia processes attempting external connections |
| LEP Score Requirement | ✅ | Missing priority/reward/risk -> `MISSING_LEP` error |
| High-Risk Path Protection | ✅ | `/etc/shadow`, `/etc/passwd`, `/root` blocked |
| Authentication Token | ✅ | JARVIS_EVENT_LOG_KEY required for privileged access |

### Security Gaps Identified

1. **Process Isolation Not Active:** GAP A5 check exists but isolation verification may be incomplete
2. **No Hardware Anchoring:** Running in software fallback mode (TPM unavailable)

---

## Actionable Remediation

### PRIORITY 1: Fix Socket Path Consistency

**File:** `itheris-daemon/src/ipc_server.rs` (line 117-142) and `run_itheris.sh`

**Issue:** Dual socket paths cause confusion

**Remediation:**
```bash
# Option A: Standardize on user-writable path
export ITHERIS_RUN_DIR="${HOME}/.itheris/run"
export ITHERIS_SOCKET_PATH="${ITHERIS_RUN_DIR}/itheris.sock"

# Option B: Or ensure /run/itheris has proper permissions at boot
sudo mkdir -p /run/itheris
sudo chown $(id -u):$(id -g) /run/itheris
sudo chmod 750 /run/itheris
```

### PRIORITY 2: Fix Julia Precompilation Issues

**File:** `adaptive-kernel/precompile.jl` (verify exists) and `adaptive-kernel/Project.toml`

**Issue:** PrecompileTools missing causes crash cascade

**Remediation:**
```bash
# Clean corrupted caches
rm -rf ~/.julia/compiled/v1.12/JSON3* ~/.julia/compiled/v1.12/Parsers*

# In Julia, regenerate precompile cache:
julia --project=adaptive-kernel -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'
```

### PRIORITY 3: Fix Network Egress in Offline Mode

**File:** `adaptive-kernel/run.jl` (lines 10-30)

**Issue:** Julia still attempts external connections despite offline settings

**Remediation - Add these before ANY package loading:
```julia
ENV["JULIA_PKG_SERVER"] = ""
ENV["HF_HUB_OFFLINE"] = "1"
ENV["TRANSFORMERS_OFFLINE"] = "1"
ENV["JULIA_PYTHONCALL_OFFLINE"] = "true"
```

### PRIORITY 4: Fix ZMQ Port Alignment

**File:** `adaptive-kernel/run.jl` (lines 965-967)

**Issue:** Julia uses ports 5555/5556, Rust uses 5557/5558

**Remediation:**
```bash
# Align ports in run.jl to match Rust daemon:
export ITHERIS_ZMQ_CHAT_PORT="5557"
export ITHERIS_ZMQ_METRICS_PORT="5558"
```

### PRIORITY 5: Handle Sensor Socket Timeout

**File:** `itheris-daemon/src/sensor_server.rs`

**Issue:** Sensor socket has no client timeout mechanism, causes test timeout

**Remediation - Add read timeout:
```rust
// In handle_sensor_client, add timeout to readline
// Current code has 30s sleep but no per-read timeout
```

---

## Appendix: Key File Locations

| File | Purpose |
|------|---------|
| `adaptive-kernel/run.jl` | Julia main entry point |
| `adaptive-kernel/Project.toml` | Julia dependencies |
| `itheris-daemon/src/main.rs` | Rust daemon entry |
| `itheris-daemon/src/ipc_server.rs` | UDS IPC server |
| `itheris-daemon/src/kernel.rs` | Fail-closed security kernel |
| `claude_client.py` | Python CLI interface |
| `~/.itheris/logs/julia_*.log` | Julia logs |
| `~/.itheris/logs/crash/` | Crash dumps |

---

## Conclusion

The ITHERIS system demonstrates **functional fail-closed security** but suffers from **configuration inconsistencies**:

1. **Security is working** - Warden correctly vetoes unauthorized actions and kills network-violating processes
2. **IPC layer is partially functional** - sockets work but path inconsistencies exist
3. **Julia brain is unstable** - precompilation and network issues prevent stable operation
4. **Runtime remediation needed** - clean caches, align ports, standardize paths

**Recommended Next Steps:**
1. Clean Julia precompilation caches
2. Set `JULIA_PKG_SERVER=""` and verify offline mode
3. Standardize socket paths in `itheris_env_defaults.sh`
4. Re-run bootstrap with `--no-tui --timeout 120` for extended testing