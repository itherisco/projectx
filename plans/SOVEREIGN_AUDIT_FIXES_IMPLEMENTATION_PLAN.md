# Sovereign Audit Fixes Implementation Plan

## Executive Summary

This document outlines the implementation of all audit fixes for the Itheris Sovereign Dual-Process Microkernel system. The fixes address security vulnerabilities identified in the audit report and implement the Sovereignty Consolidation requirements.

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                          RUST WARDEN (Body)                                 │
│  ┌─────────────────┐  ┌─────────────────┐  ┌─────────────────────────┐  │
│  │ 64KB Payload   │  │  serde_json      │  │  Security Watchdog      │  │
│  │ Limit          │  │  Validation      │  │  (1.5GB RAM limit)     │  │
│  └────────┬────────┘  └────────┬────────┘  └────────────┬──────────────┘  │
│           │                    │                       │                  │
│           └────────────────────┼───────────────────────┘                  │
│                                │                                           │
│                        ┌───────▼────────┐                                 │
│                        │  Unix Socket   │                                 │
│                        │  /tmp/itheris │                                 │
│                        │     .sock     │                                 │
│                        └───────┬────────┘                                 │
└────────────────────────────────┼──────────────────────────────────────────┘
                                 │
                                 │ IPC (JSON over UDS)
                                 │
┌────────────────────────────────▼──────────────────────────────────────────┐
│                          JULIA BRAIN (Mind)                               │
│  ┌─────────────────┐  ┌─────────────────┐  ┌─────────────────────────┐    │
│  │ SocketConnector │  │  Thought-to-   │  │  Fail-Shut State       │    │
│  │ (UDS Client)    │  │  Action Buffer │  │  (Sleep Loop)          │    │
│  └─────────────────┘  └─────────────────┘  └─────────────────────────┘    │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## Part 1: Rust Warden (Body) Fixes

### 1.1 Implement 64KB Payload Limit

**File:** `itheris-daemon/src/action_listener.rs`

**Current Issue:** No payload size limit - maliciously large JSON can cause memory exhaustion

**Fix:** Add constant for max payload size and check before parsing

```rust
// Add at top of file
const MAX_PAYLOAD_SIZE: usize = 64 * 1024; // 64KB

// In the read loop, before parsing:
if trimmed.len() > MAX_PAYLOAD_SIZE {
    log::error!("[PAYLOAD] Rejected oversized payload: {} bytes", trimmed.len());
    continue;
}
```

### 1.2 Strict JSON Schema Validation

**File:** `itheris-daemon/src/action_listener.rs`

**Current Issue:** Any JSON is accepted, no schema validation

**Fix:** Validate against `{"action": "string", "payload": "string"}` format

```rust
#[derive(Deserialize, Debug)]
#[serde(deny_unknown_fields)]
struct StrictActionPayload {
    action: String,
    payload: String,
    #[serde(default)]
    speak: bool,
    #[serde(default)]
    flow_token: Option<serde_json::Value>,
}
```

### 1.3 Zero-Allocation String Slicing

**File:** `itheris-daemon/src/action_listener.rs`

**Current Issue:** Multiple unnecessary clones and string allocations

**Fix:** Use string slicing instead of cloning

```rust
// Instead of: payload.message.clone()
// Use: payload.message.as_str() or &payload.message
```

### 1.4 Security Watchdog

**File:** `itheris-daemon/src/hardware/watchdog.rs` or new file

**Current Issue:** No memory monitoring for Julia process

**Fix:** Add Julia-specific watchdog that:
- Monitors Julia process memory usage
- Kills Julia if it exceeds 1.5GB RAM
- Detects unauthorized system calls via seccomp events
- Triggers kill chain on security violations

### 1.5 Fix unwrap() Panic on Socket Bind

**File:** `itheris-daemon/src/action_listener.rs`

**Current Issue:** Line 24 uses `.unwrap()` which panics on failure

**Fix:** Use proper error handling with `match`

```rust
let listener = match UnixListener::bind(socket_path) {
    Ok(l) => l,
    Err(e) => {
        log::error!("[KERNEL] Failed to bind socket: {}", e);
        return;
    }
};
```

---

## Part 2: Julia Brain (Mind) Fixes

### 2.1 Remove Sockets.jl Imports

**Files to Modify:**
1. `adaptive-kernel/iot/IoTBridge.jl` (line 39)
2. `adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl` (line 10)
3. `adaptive-kernel/cognition/ActionEmitter.jl` (line 4)
4. `adaptive-kernel/capabilities/IoTController.jl` (line 26)

**Fix:** Remove `using Sockets` and use SocketConnector instead

### 2.2 Remove HTTP.jl Imports

**Current Status:** HTTP.jl is already routed through SafeHTTPRequest which uses Rust FFI. No changes needed.

### 2.3 Remove Base.run Usage

**Files to Modify:**
1. `adaptive-kernel/sandbox/ExecutionSandbox.jl` (lines 329, 381, 401, 513)
2. `adaptive-kernel/kernel/ServiceManager.jl` (line 328 - this is a function definition, not a call)

**Fix:** Replace with SafeShell capability calls

**Progress (2026-04-10):**
- Updated `adaptive-kernel/sandbox/ExecutionSandbox.jl` process management paths to avoid shelling out for `kill -0` / `kill -9`, using direct OS `kill(2)` syscalls instead.
- Replaced shell-based spawn (`sh -c ...`) with direct command invocation (`Cmd`) to remove interpolation-based execution path.
- Simplified timeout enforcement to a single `wait_process` path and fixed process/pid handling bugs causing false watchdog timeouts.
- Routed `bash`/`shell` language execution through `SafeShell` capability path with fail-closed behavior when capability is unavailable.
- Added regression coverage in `adaptive-kernel/tests/test_execution_sandbox_shell_routing.jl` to enforce shell routing fail-closed behavior.
- Hardened `SafeShell` module bootstrap to fail-closed cleanly when `RustIPC` context is unavailable (avoids runtime method errors in sandbox callers).
- Switched `SafeShell` to deterministic Rust library resolution (`RustIPC.LIBITHERIS` with env override fallback), enabling compliant shell commands through sovereign Rust path in this runtime.
- Applied the same deterministic `LIBITHERIS` resolution pattern and fail-closed `RustIPC` bootstrap to `safe_http_request.jl`, `write_file.jl`, and AES-GCM helpers in `kernel/security/Crypto.jl`.
- Remaining follow-up: fully stabilize SafeShell module loading path in all runtime entrypoints so shell routing is consistently available.

### 2.4 Create SocketConnector Module

**New File:** `adaptive-kernel/kernel/ipc/SocketConnector.jl`

```julia
module SocketConnector
using JSON
using Sockets

const SOCKET_PATH = "/run/itheris/itheris.sock"

"""
    Connect to the Rust Warden socket
"""
function connect()::Union{Sockets.RawSocket, Nothing}
    # Implementation using UnixDomainSocketClient
end

"""
    Send action to Warden and receive response
"""
function send_action(action::String, payload::String)::Dict
    # Send JSON message, receive response
end
end
```

### 2.5 Implement Thought-to-Action Buffer

**Location:** `adaptive-kernel/kernel/ipc/RustIPC.jl`

The buffer should:
1. Queue thoughts/actions from Julia
2. Serialize to standardized JSON format
3. Send through SocketConnector
4. Handle responses and translate back to Julia objects

---

## Part 3: Bridge Consolidation

### 3.1 Single Unix Domain Socket

**Standardize on:** `/run/itheris/itheris.sock`

All IPC must use this single socket:
- Action requests from Julia to Rust
- Capability responses from Rust to Julia
- Sensor data (if any)
- gRPC events

### 3.2 Fail-Shut State

**Rust Side:**
- If socket breaks, Rust kills the Julia process
- Log the failure
- Enter safe mode

**Julia Side:**
- If socket breaks, Julia enters sleep loop
- Attempt reconnection with exponential backoff
- After max retries, enter permanent sleep state

---

## Part 4: Security Vulnerability Fixes

### 4.1 Remove Fallback Mode Bypass

**File:** `adaptive-kernel/kernel/ipc/RustIPC.jl` (lines 172-202)

**Current Issue:** Environment variable allows complete security bypass

**Fix:** Remove fallback mode completely - fail-closed only

```julia
# REMOVE: The entire fallback mode section
# Change to:
if !success
    error("FATAL SECURITY FAILURE: Rust kernel unavailable...")
end
```

### 4.2 Fix FFI Silent Fallback

**File:** `adaptive-kernel/brain/itheris_core/Core.jl` (lines 468-482)

**Current Issue:** FFI failures silently fall back to unapproved local operations

**Fix:** Remove the catch block that allows local tracking

```julia
function register_brick(brick_id::String, device_type::String)::Bool
    # Try Rust FFI first
    result = @ccall ...
    if result == 0
        return true
    end
    # Do NOT fall back to local tracking
    error("Rust FFI failed - cannot register brick without Warden approval")
end
```

---

## Implementation Checklist

### Rust Warden (Body)
- [ ] 1.1 Add 64KB payload limit constant
- [ ] 1.2 Add payload size check before JSON parsing
- [ ] 1.3 Add strict JSON schema validation
- [ ] 1.4 Implement zero-allocation string slicing
- [ ] 1.5 Add Security Watchdog for Julia process monitoring
- [ ] 1.6 Fix unwrap() panic on socket bind failure

### Julia Brain (Mind)
- [ ] 2.1 Remove Sockets.jl from IoTBridge.jl
- [ ] 2.2 Remove Sockets.jl from ConsciousnessTelemetry.jl
- [ ] 2.3 Remove Sockets.jl from ActionEmitter.jl
- [ ] 2.4 Remove Sockets.jl from IoTController.jl
- [~] 2.5 Replace Base.run in ExecutionSandbox.jl (process signaling hardened; spawn path follow-up pending)
- [ ] 2.6 Create SocketConnector.jl module
- [ ] 2.7 Implement Thought-to-Action buffer

### Bridge Consolidation
- [ ] 3.1 Verify all IPC uses /run/itheris/itheris.sock
- [ ] 3.2 Implement Fail-Shut state in Rust
- [ ] 3.3 Implement Fail-Shut state in Julia

### Security Vulnerabilities
- [ ] 4.1 Remove fallback mode bypass in RustIPC.jl
- [ ] 4.2 Fix FFI silent fallback in Core.jl

---

## Files Summary

### New Files to Create
1. `adaptive-kernel/kernel/ipc/SocketConnector.jl` - Julia socket client

### Files to Modify
1. `itheris-daemon/src/action_listener.rs` - Rust payload handling
2. `adaptive-kernel/kernel/ipc/RustIPC.jl` - Julia IPC layer
3. `adaptive-kernel/iot/IoTBridge.jl` - IoT bridge
4. `adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl` - Telemetry
5. `adaptive-kernel/cognition/ActionEmitter.jl` - Action emitter
6. `adaptive-kernel/capabilities/IoTController.jl` - IoT controller
7. `adaptive-kernel/sandbox/ExecutionSandbox.jl` - Sandbox execution
8. `adaptive-kernel/brain/itheris_core/Core.jl` - Core brain

---

## Testing Strategy

1. **Unit Tests:**
   - Test 64KB payload rejection
   - Test JSON schema validation
   - Test SocketConnector functionality

2. **Integration Tests:**
   - Test Julia ↔ Rust communication over socket
   - Test fail-shut behavior on socket break
   - Test Security Watchdog triggers

3. **Security Tests:**
   - Test fallback mode is removed
   - Test FFI failures are not silent
   - Test payload size limits prevent memory exhaustion
