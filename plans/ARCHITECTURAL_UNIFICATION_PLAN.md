# Architectural Unification Plan: Simple + Sovereign Paths

**Date:** 2026-03-21  
**Objective:** Unify "Simple" (legacy scripts) and "Sovereign" (Rust + Julia) paths into single Sovereign architecture

---

## 1. Current Architecture Analysis

### 1.1 Simple Path (Legacy)
**Location:** `/src/`

| Component | File | Purpose |
|-----------|------|---------|
| Main Process | [`src/main.rs`](src/main.rs) | Spawns Julia, handles UDP + actions |
| Network Handler | [`src/handlers/network.rs`](src/handlers/network.rs) | HTTP requests via `reqwest` |
| Entry Point | [`run_itheris.sh`](run_itheris.sh) | Launcher script |

**Architecture:**
- Rust parent spawns Julia as child process
- Communication: UDP socket on port 9000
- Actions handled: SHELL, VISION, NETWORK (direct in Rust)
- No security hardening, FFI, or kernel approval

### 1.2 Sovereign Path (Current)
**Location:** `/itheris-daemon/` + `/adaptive-kernel/`

| Component | Location | Purpose |
|-----------|----------|---------|
| Rust Warden | `itheris-daemon/src/main.rs` | Full daemon with FFI, gRPC, hardware |
| Julia Brain | `adaptive-kernel/` | Cognitive processing |
| Safe Shell | `itheris-daemon/src/safe_shell.rs` | Whitelist shell execution |
| Safe HTTP | `itheris-daemon/src/safe_http.rs` | URL-whitelisted HTTP |
| FFI Bridge | `itheris-daemon/src/ffi.rs` | C ABI for Julia interop |
| Shared Memory IPC | `adaptive-kernel/kernel/ipc/RustIPC.jl` | Julia-Rust communication |

**Architecture:**
- Rust daemon embeds jlrs runtime OR spawns Julia
- Communication: Shared memory + Unix sockets + gRPC
- Security: Flow tokens, circuit breakers, seccomp sandbox

---

## 2. Target Architecture

```mermaid
graph TB
    subgraph "Unified Sovereign Architecture"
        subgraph "Rust Warden /src/rust/"
            A[Main Process] --> B[Kernel]
            B --> C[FFI Bridge]
            B --> D[Safe Shell]
            B --> E[Safe HTTP]
            B --> F[File Operations]
            B --> G[Hardware/GPIO]
            B --> H[gRPC Server]
            
            subgraph "Legos /legos/"
                L1[MQTT Lego]
                L2[Network Lego]
                L3[Shell Lego]
                L4[File Lego]
            end
            
            D -.-> L3
            E -.-> L2
            F -.-> L4
        end
        
        subgraph "Julia Brain /src/julia/"
            J[Core Brain]
            J --> K[Cognition]
            J --> L[Capabilities]
            L --> M[Safe Shell Wrapper]
            L --> N[Safe HTTP Wrapper]
            L --> O[Write File Wrapper]
        end
        
        A -->|spawns| J
        M -.->|FFI| D
        N -.->|FFI| E
        O -.->|FFI| F
    end
```

---

## 3. Julia Brain: Network/Shell Code Requiring Rust Lego Migration

### 3.1 CRITICAL - Direct Socket Usage (Must Migrate)

| File | Line | Issue | Proposed Rust Lego |
|------|------|-------|-------------------|
| [`adaptive-kernel/iot/IoTBridge.jl`](adaptive-kernel/iot/IoTBridge.jl:283) | 283 | `Sockets.connect(host, port)` - Raw TCP for MQTT | `mqtt_publish`, `mqtt_subscribe` |
| [`adaptive-kernel/iot/IoTBridge.jl`](adaptive-kernel/iot/IoTBridge.jl:75) | 75 | `TCPSocket` struct - MQTT client state | Integrate with Rust MQTT lego |
| [`adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl`](adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl:117) | 117 | `listen(IPAddr, port)` - TCP server | `telemetry_server` |

### 3.2 HIGH - Shell Command Execution (Must Migrate)

| File | Line | Issue | Proposed Rust Lego |
|------|------|-------|-------------------|
| [`adaptive-kernel/capabilities/observe_network.jl`](adaptive-kernel/capabilities/observe_network.jl:24) | 24 | `` `ping -c 1 -W 1 $host` `` - Direct ping | `network_diagnostic` |
| [`adaptive-kernel/capabilities/observe_processes.jl`](adaptive-kernel/capabilities/observe_processes.jl:28) | 28 | `` `ps -eo pid,pcpu,comm` `` - Process listing | `process_list` |
| [`adaptive-kernel/sandbox/ExecutionSandbox.jl`](adaptive-kernel/sandbox/ExecutionSandbox.jl:329) | 329 | `` `sh -c $cmd` `` - Shell execution | `sandbox_execute` |
| [`adaptive-kernel/sandbox/ExecutionSandbox.jl`](adaptive-kernel/sandbox/ExecutionSandbox.jl:381) | 381 | `` `kill -9 $pid` `` - Process kill | `process_kill` |

### 3.3 Already Correctly Routed to Rust (No Action Needed)

| File | Mechanism | Status |
|------|-----------|--------|
| [`adaptive-kernel/capabilities/safe_shell.jl`](adaptive-kernel/capabilities/safe_shell.jl) | `ccall(:shell_execute, ...)` → [`ffi.rs`](itheris-daemon/src/ffi.rs) | ✅ Sovereign |
| [`adaptive-kernel/capabilities/safe_http_request.jl`](adaptive-kernel/capabilities/safe_http_request.jl) | `ccall(:http_get, ...)` → [`ffi.rs`](itheris-daemon/src/ffi.rs) | ✅ Sovereign |
| [`adaptive-kernel/capabilities/write_file.jl`](adaptive-kernel/capabilities/write_file.jl) | `ccall(:append_file, ...)` → [`ffi.rs`](itheris-daemon/src/ffi.rs) | ✅ Sovereign |
| [`adaptive-kernel/kernel/ipc/RustIPC.jl`](adaptive-kernel/kernel/ipc/RustIPC.jl) | Shared memory IPC | ✅ Sovereign |
| [`adaptive-kernel/kernel/ipc/SocketConnector.jl`](adaptive-kernel/kernel/ipc/SocketConnector.jl) | Unix domain socket (to Rust) | ✅ Sovereign |

---

## 4. Migration Plan

### Phase 1: Create New Folder Structure

```bash
# Create directories
mkdir -p /src/rust
mkdir -p /src/julia  
mkdir -p /legos

# Proposed structure:
# /src/rust/           <- itheris-daemon contents
# /src/julia/          <- adaptive-kernel contents  
# /legos/               <- All Lego definitions (existing + new)
# /src/julia/ItherisCore.jl  <- Entry point
```

### Phase 2: Migrate Rust Warden

| Step | Action | File Changes |
|------|--------|--------------|
| 2.1 | Copy `itheris-daemon/src/*` → `src/rust/src/` | Move all .rs files |
| 2.2 | Copy `itheris-daemon/Cargo.toml` → `src/rust/` | Update paths |
| 2.3 | Copy `itheris-daemon/build.rs` → `src/rust/` | FFI build |
| 2.4 | Update entry point in `src/rust/src/main.rs` | Ensure child spawn |
| 2.5 | Create `src/rust/legos/` for Lego implementations | See Section 5 |

### Phase 3: Migrate Julia Brain

| Step | Action | File Changes |
|------|--------|--------------|
| 3.1 | Copy `adaptive-kernel/*` → `src/julia/` | Move all Julia files |
| 3.2 | Copy root `ItherisCore.jl` → `src/julia/` | Entry point |
| 3.3 | Copy `adaptive-kernel/Project.toml` → `src/julia/` | Julia dependencies |
| 3.4 | Update imports in `src/julia/adaptive-kernel/kernel/Kernel.jl` | Fix paths |
| 3.5 | Update `src/julia/ItherisCore.jl` paths | Point to `adaptive-kernel/` |

### Phase 4: Implement Required Rust Legos

| Lego | File | FFI Function | Purpose |
|------|------|--------------|---------|
| MQTT Client | `src/rust/legos/mqtt.rs` | `mqtt_connect`, `mqtt_publish`, `mqtt_subscribe` | Replace IoTBridge.jl |
| Telemetry Server | `src/rust/legos/telemetry.rs` | `start_telemetry_server` | Replace ConsciousnessTelemetry |
| Network Diag | `src/rust/legos/network_diag.rs` | `ping_host`, `trace_route` | Replace observe_network |
| Process List | `src/rust/legos/process.rs` | `list_processes`, `kill_process` | Replace observe_processes |
| Sandbox Exec | `src/rust/legos/sandbox.rs` | `sandbox_execute` | Replace ExecutionSandbox |

### Phase 5: Update Julia to Use New Legos

| Step | Action | Files Modified |
|------|--------|----------------|
| 5.1 | Replace IoTBridge.jl imports with FFI | `src/julia/adaptive-kernel/iot/IoTBridge.jl` |
| 5.2 | Replace observe_network with FFI wrapper | `src/julia/adaptive-kernel/capabilities/observe_network.jl` |
| 5.3 | Replace observe_processes with FFI wrapper | `src/julia/adaptive-kernel/capabilities/observe_processes.jl` |
| 5.4 | Replace ExecutionSandbox with FFI wrapper | `src/julia/adaptive-kernel/sandbox/ExecutionSandbox.jl` |

---

## 5. New Lego Definitions

### 5.1 /legos/mqtt.json
```json
{
  "name": "mqtt_client",
  "category": "iot",
  "ffi_functions": ["mqtt_connect", "mqtt_publish", "mqtt_subscribe"],
  "description": "MQTT client for IoT device communication"
}
```

### 5.2 /legos/network_diagnostic.json
```json
{
  "name": "network_diagnostic",
  "category": "observability",
  "ffi_functions": ["ping_host", "trace_route", "check_connectivity"],
  "description": "Network diagnostic tools (ping, traceroute)"
}
```

### 5.3 /legos/telemetry_server.json
```json
{
  "name": "telemetry_server",
  "category": "monitoring",
  "ffi_functions": ["start_telemetry_server", "broadcast_telemetry"],
  "description": "Real-time consciousness telemetry broadcast"
}
```

---

## 6. Summary Checklist

- [ ] Phase 1: Create `/src/rust/`, `/src/julia/`, `/legos/` structure
- [ ] Phase 2: Migrate `itheris-daemon/` → `src/rust/`
- [ ] Phase 3: Migrate `adaptive-kernel/` → `src/julia/`
- [ ] Phase 4: Implement 5 new Rust Legos
- [ ] Phase 5: Update Julia to use Rust FFI instead of direct socket/shell
- [ ] Phase 6: Deprecate old `/src/`, `/legos/` (root level)
- [ ] Phase 7: Update `run_itheris.sh` to point to new locations
- [ ] Phase 8: Test end-to-end sovereignty enforcement

---

## 7. Security Guarantees

After unification, the following sovereignty properties will be enforced:

1. **Network Isolation:** All HTTP/socket traffic MUST go through Rust Legos
2. **Shell Isolation:** All command execution MUST go through `safe_shell.rs`
3. **File Isolation:** All file operations MUST go through Rust FFI
4. **Kernel Approval:** All actions require Flow Token approval before execution
5. **IPC Sovereignty:** Julia cannot bypass Rust kernel - fail-closed if disconnected
