# Sovereign Dual-Process Microkernel Comprehensive Architectural Audit

**Audit Date:** 2026-03-21  
**System:** ITHERIS Sovereign Dual-Process Microkernel  
**Auditor:** Architectural Analysis Team

---

## Executive Summary

This report presents a comprehensive line-by-line and architectural audit of the Sovereign Dual-Process Microkernel system. The system implements a strict separation between the Rust-based "Body" (execution/security) and Julia-based "Mind" (reasoning/orchestration), communicating exclusively through a Unix Domain Socket at `/run/itheris/itheris.sock`.

**Overall Assessment:** The architecture demonstrates strong security principles with fail-closed design, but contains several critical vulnerabilities and inefficiencies that must be addressed for production deployment on resource-constrained hardware.

---

## Phase 1: Architectural Autopsy

### 1.1 Data Flow Mapping

The payload path follows this sequence:

```mermaid
sequenceDiagram
    participant J as Julia Brain
    participant S as Unix Socket
    participant R as Rust Warden
    participant K as Kernel
    participant H as Hardware
    
    J->>S: JSON Payload via socket
    S->>R: Stream accepted
    R->>R: Parse ActionPayload
    R->>K: Approve action
    K->>K: Validate capability
    K->>K: Check isolation (GAP A5)
    K->>K: LEP Veto Equation
    K-->>R: ApprovalResult
    R-->>S: Decision broadcast
    S-->>J: gRPC event
```

**Critical Findings:**

1. **Blocking Operations Identified:**
   - [`action_listener.rs:34`](itheris-daemon/src/action_listener.rs:34) - `reader.read_line()` is blocking within async context
   - [`kernel.rs:551-614`](itheris-daemon/src/kernel.rs:551-614) - Capability checks use blocking `.read().await` locks
   - [`kernel.rs:739-751`](itheris-daemon/src/kernel.rs:739-751) - File I/O for event logging is synchronous

2. **IPC Latency Concerns:**
   - The socket uses line-based JSON parsing (read_line), introducing serialization overhead
   - No zero-copy pathway exists for high-frequency telemetry

### 1.2 The "Split-Brain" Check

**FINDING: CRITICAL VULNERABILITY**

The Julia codebase contains multiple pathways that can bypass the Rust Warden:

1. **Fallback Mode Permissiveness** - [`RustIPC.jl:172-202`](adaptive-kernel/kernel/ipc/RustIPC.jl:172-202):
   ```julia
   if get(ENV, "ITHERIS_MODE", "production") == "production"
       error("FATAL SECURITY FAILURE...")
   else
       @warn "ITHERIS starting in FALLBACK MODE"
       _fallback_mode[] = true  # BYPASSES WARDEN
   ```
   **Risk:** Environment variable manipulation allows complete security bypass.

2. **Direct FFI Bypass Potential** - [`Core.jl:468-482`](adaptive-kernel/brain/itheris_core/Core.jl:468-482):
   ```julia
   function register_brick(brick_id::String, device_type::String)::Bool
       try
           result = @ccall "/home/user/projectx/target/release/libitheris.so"...
       catch
           # Falls back to local tracking WITHOUT warden approval
           _local_bricks[brick_id] = LegoBrick(...)
           return true  # UNAPPROVED OPERATION
   ```
   **Risk:** FFI failures silently fall back to unapproved local operations.

3. **Capability Validation Gap** - [`safe_shell.jl:365-386`](adaptive-kernel/capabilities/safe_shell.jl:365-386):
   - Shell execution calls `require_rust_brain()` which only checks library availability
   - Does NOT verify the specific action was approved via Flow Token
   - Token verification is advisory only (line 112-115 in action_listener.rs)

### 1.3 IPC Reliability Analysis

| Failure Mode | Current Handling | Risk Level |
|-------------|------------------|-------------|
| Socket orphaned | [`action_listener.rs:23`](itheris-daemon/src/action_listener.rs:23) - removes file before bind | **MEDIUM** - Race condition possible |
| Julia crash mid-read | No recovery mechanism | **HIGH** - Socket hangs indefinitely |
| Token expiration | [`flow_integrity.rs:347-352`](itheris-daemon/src/flow_integrity.rs:347-352) - checked but no refresh | **MEDIUM** - Actions stall |
| Memory pressure | No backpressure on socket | **HIGH** - OOM on 4GB system |

---

## Phase 2: Security & Attack Surface Audit

### 2.1 Warden Validation Review

**CRITICAL: Malicious JSON Payload Handling**

[`action_listener.rs:38`](itheris-daemon/src/action_listener.rs:38):
```rust
if let Ok(payload) = serde_json::from_str::<ActionPayload>(trimmed) {
```

**Vulnerabilities:**
1. **No Payload Size Limit** - Maliciously large JSON can cause memory exhaustion
2. **Deserialization Attacks** - `serde_json` can trigger complex object creation
3. **Action Type Injection** - No whitelist validation on `action_type` field before processing

**Shell Injection Vectors:**

[`kernel.rs:620-634`](itheris-daemon/src/kernel.rs:620-634):
```rust
let breakout_attempt = suspicious_paths.iter().any(|p| target_lower.contains(p));
if breakout_attempt && action.risk_level >= RiskLevel::High {
    unsafe {
        crate::hardware::kill_chain::execute_kill_chain();  # TRIGGERS HARDWARE SHUTDOWN
    }
}
```

**Vulnerability:** The string matching uses `contains()` which can produce false positives on legitimate paths containing "/etc" as substring. More critically, the hardware kill-chain is triggered based on string matching alone without confirmation.

### 2.2 State Management & Race Conditions

**FINDING: CONFIRMED RACE CONDITIONS**

1. **Time-of-Check to Time-of-Use (TOCTOU)** - [`kernel.rs:475-734`](itheris-daemon/src/kernel.rs:475-734):
   ```rust
   // STEP 1: Check Warden status (line 479-498)
   let warden_healthy = self.is_warden_healthy().await;
   
   // ... many async operations ...
   
   // STEP 5: Approve (line 711-733)
   // Warden could become UNHEALTHY between check and approval
   ```

2. **Capability State Races** - [`kernel.rs:551-614`](itheris-daemon/src/kernel.rs:551-614):
   ```rust
   let caps = self.capabilities.read().await;
   // Drop lock here
   // Other task can modify capabilities
   // Continue with stale data
   ```

3. **Token Replay Window** - [`flow_integrity.rs:387-389`](itheris-daemon/src/flow_integrity.rs:387-389):
   ```rust
   // 6. Mark as used (single-use enforcement)
   self.used_tokens.insert(token.token_id.clone());
   self.active_tokens.remove(&token.token_id);
   // Between these two operations, token could be reused
   ```

---

## Phase 3: Hardware Constraint Profiling

### 3.1 Memory Leaks & GC Concerns

**JULIA GC PAUSE HOTSPOTS:**

1. **String Allocation in Loop** - [`RustIPC.jl:208`](adaptive-kernel/kernel/ipc/RustIPC.jl:208):
   ```julia
   result_json = unsafe_string(result_ptr)  # Creates new String each call
   ```
   **Impact:** On 4GB RAM with 512MB Julia limit, repeated calls cause GC thrashing.

2. **JSON Parsing in Hot Path** - [`safe_shell.jl:214`](adaptive-kernel/capabilities/safe_shell.jl:214):
   ```julia
   result = JSON.parse(result_json)  # Allocates Dict for each parse
   ```

3. **Vector Allocation Without Preallocation** - [`kernel.rs:385`](adaptive-kernel/kernel/Kernel.jl:385):
   ```julia
   # Adjust risk based on kernel confidence
   confidence_multiplier = if confidence >= 0.7f0
       1.0f0  # Creates new Float32 each iteration
   ```

4. **Decision Log Growth** - [`kernel.rs:737-751`](itheris-daemon/src/kernel.rs:737-751):
   ```rust
   let mut log = self.decision_log.write().await;
   log.push(result.clone());  # Unbounded memory growth
   ```

### 3.2 Zero-Copy Opportunities in Rust

**IDENTIFIED INEFFICIENCIES:**

1. **Unnecessary Clone** - [`action_listener.rs:100`](itheris-daemon/src/action_listener.rs:100):
   ```rust
   target: payload.message.clone(),  // CLONE when borrow would suffice
   ```

2. **String to String Conversion** - [`action_listener.rs:46-48`](itheris-daemon/src/action_listener.rs:46-48):
   ```rust
   token_value.to_string()  // Creates owned String from &str
   ```

3. **JSON Re-serialization** - [`kernel.rs:743`](itheris-daemon/src/kernel.rs:743):
   ```rust
   if let Ok(json) = serde_json::to_string(&result) {  // Already have result
   ```

4. **Vec Allocation in FFI** - [`ffi.rs:241`](itheris-daemon/src/ffi.rs:241):
   ```rust
   let payload_vec = payload_slice.to_vec();  // Unnecessary copy
   ```

---

## Phase 4: Line-by-Line Execution Critique

### 4.1 Technically Flawed Lines

| File | Line | Code | Issue | Fix |
|------|------|------|-------|-----|
| [`action_listener.rs`](itheris-daemon/src/action_listener.rs) | 24 | `.unwrap()` | Panics on bind failure | Use `match` with graceful error |
| [`kernel.rs`](itheris-daemon/src/kernel.rs) | 631 | `unsafe { ... kill_chain() }` | Undefined behavior trigger | Remove unsafe, use error handler |
| [`ffi.rs`](itheris-daemon/src/ffi.rs) | 241 | `.to_vec()` | Unnecessary heap allocation | Use `std::slice::from_raw_parts` |
| [`RustIPC.jl`](adaptive-kernel/kernel/ipc/RustIPC.jl) | 96-107 | `dlopen` without error handling | Resource leak on failure | Add `dlclose` on error path |
| [`Kernel.jl`](adaptive-kernel/kernel/Kernel.jl) | 142 | `reinterpret()` | Type punning undefined behavior | Use ` transmute` properly |

### 4.2 Dangerous to System Stability

| File | Line | Code | Danger | Remediation |
|------|------|------|--------|-------------|
| [`main.rs`](itheris-daemon/src/main.rs) | 463 | `unsafe { kill_chain() }` | Hardware shutdown on string match | Add confirmation delay |
| [`isolation.rs`](itheris-daemon/src/isolation.rs) | 493-498 | BPF with `SECCOMP_RET_KILL` | Process death on any unknown syscall | Use `SECCOMP_RET_TRACE` for debugging |
| [`flow_integrity.rs`](itheris-daemon/src/flow_integrity.rs) | 415 | `.take()` on HashSet iteration | Non-deterministic cleanup | Use proper retention pattern |
| [`julia_runtime.rs`](itheris-daemon/src/julia_runtime.rs) | 163 | Seccomp before Julia init | If seccomp fails, Julia never starts | Add fallback without seccomp |
| [`run_kernel.jl`](adaptive-kernel/run_kernel.jl) | 107-113 | Silent fallback on validation failure | Security bypass allowed | Fail-closed: abort on validation failure |

### 4.3 Inefficient for Low-RAM Hardware

| File | Line | Code | Inefficiency | Optimized Alternative |
|------|------|------|--------------|----------------------|
| [`kernel.rs`](itheris-daemon/src/kernel.rs) | 739-751 | `decision_log.push(result.clone())` | Clones entire ApprovalResult | Store only ID reference |
| [`RustIPC.jl`](adaptive-kernel/kernel/ipc/RustIPC.jl) | 380 | `Vector{UInt8}(undef, 64)` | Allocates then overwrites | Stack allocation |
| [`safe_shell.jl`](adaptive-kernel/capabilities/safe_shell.jl) | 44-68 | Multiple regex matches | O(n) per pattern | Single combined regex |
| [`action_listener.rs`](itheris-daemon/src/action_listener.rs) | 33 | `String::new()` per iteration | Stack growth | Clear and reuse |
| [`Kernel.jl`](adaptive-kernel/kernel/Kernel.jl) | 329 | `Dict("confidence" => 0.8f0, ...)` | Creates Dict every init | Use typed struct |

---

## Critical Findings Summary

### P0 - Immediate Action Required

1. **Fallback Mode Bypass** - Environment variable allows complete security bypass
2. **TOCTOU Race Condition** - Warden status can change between check and approval
3. **Unbounded Memory Growth** - Decision log and token stores grow without limit

### P1 - High Priority

1. **JSON Payload Size Limits** - No protection against memory exhaustion
2. **FFI Error Handling** - Silent fallbacks bypass security
3. **Hardware Kill Chain Trigger** - String matching alone triggers shutdown

### P2 - Performance Optimization

1. **Zero-Copy IPC Path** - Current implementation copies data unnecessarily
2. **GC Pressure** - Repeated allocations in hot paths
3. **Synchronous File I/O** - Blocks async event loop

---

## Recommendations

### Immediate (P0)

```rust
// 1. Remove fallback mode completely - fail-closed only
// In RustIPC.jl, delete lines 172-202

// 2. Add TOCTOU protection - re-check warden status before execution
// In kernel.rs, add verification step at line 730

// 3. Add payload size limits
// In action_listener.rs, add:
const MAX_PAYLOAD_SIZE: usize = 4096;
if trimmed.len() > MAX_PAYLOAD_SIZE {
    return; // Reject oversized payloads
}
```

### Short-term (P1)

1. Implement token refresh mechanism for long-running operations
2. Add comprehensive FFI error handling with no silent fallbacks
3. Replace string-matching kill chain with staged response

### Long-term (P2)

1. Implement zero-copy ring buffer for IPC
2. Add typed Rust structs for Julia communication
3. Profile and optimize GC hotspots in Julia

---

**End of Audit Report**
