# Sovereign Micro-Kernel Implementation Plan

## Executive Summary

This document synthesizes three comprehensive security analyses into a unified gap analysis and implementation roadmap for the Sovereign Micro-Kernel architecture. The architecture aims to establish Rust as the authoritative sovereign layer enforcing security policies, with Julia operating as an untrusted payload requiring mandatory mediation for all system interactions.

**Current State Assessment:**
- **Rust Warden (Sovereign Layer):** Partially implemented with critical bypass vulnerabilities
- **Julia Brain (Cognitive Payload):** Operating with direct system access violations
- **Lego Connector (IoT Integration):** Not integrated into the security framework

**Target State:** A fail-closed architecture where all system interactions must route through Rust, with cryptographic verification and mandatory process isolation.

---

## Part I: Consolidated Gap Analysis

### Category A: Rust Warden Security Gaps

| ID | Severity | Gap Description | Attack Vector |
|----|----------|-----------------|---------------|
| A1 | CRITICAL | FlowToken not mandatory in socket handler | Bypass of trust verification on all inbound connections |
| A2 | CRITICAL | Hardcoded Medium risk classification | All socket actions bypass High/Critical security checks |
| A3 | CRITICAL | Seccomp profile written but NOT APPLIED to Julia process | System call enforcement ineffective; Julia can make unrestricted syscalls |
| A4 | HIGH | Julia controls capability requests - can request any capability | Privilege escalation; Julia can elevate its own permissions |
| A5 | HIGH | No process isolation enforcement - cgroup created but Julia not added | Container isolation not enforced; escape to host namespace possible |
| A6 | MEDIUM | No cryptographic binding between socket message and FlowToken | Message tampering undetected; FlowToken can be replayed |

### Category B: Julia Brain Sovereignty Violations

| ID | Severity | Gap Description | Expected Behavior |
|----|----------|-----------------|-------------------|
| B1 | CRITICAL | Direct system metrics access - reads /proc directly | Must receive metrics via IPC socket from Rust |
| B2 | CRITICAL | Direct shell execution - executes via backticks | Must route through Rust's safe_shell capability |
| B3 | CRITICAL | Direct HTTP requests - uses HTTP.jl | Must use Rust's safe_http capability |
| B4 | CRITICAL | Direct file writes - opens files directly | Must use Rust's write_file capability |
| B5 | MEDIUM | No "brick_id" recognition system | Brain cannot identify physical Lego devices |

### Category C: Lego Connector Integration Gaps

| ID | Severity | Gap Description | Required Implementation |
|----|----------|-----------------|------------------------|
| C1 | CRITICAL | Legos directory not loaded by system | System must discover and load Lego device definitions |
| C2 | CRITICAL | No sensor ingestion socket | Must create /tmp/itheris_sensor.sock for sensor data |
| C3 | CRITICAL | No brick_id recognition | Brain must identify physical devices by brick_id |
| C4 | MEDIUM | Static capability registry | Dynamic Lego discovery and capability registration |
| C5 | MEDIUM | Simulated MQTT (not real) | IoTBridge requires real MQTT broker integration |

---

## Part II: Implementation Phases

### Phase 1: Critical Security Hardening (Immediate - Week 1-2)

**Objective:** Close all CRITICAL severity gaps that enable complete sovereignty bypass.

#### Phase 1A: FlowToken Enforcement (A1, A6)

**Actions:**
1. Modify [`itheris-daemon/src/warden.rs`](itheris-daemon/src/warden.rs:1) to make FlowToken mandatory for ALL socket operations
2. Implement cryptographic binding between socket messages and FlowToken using HMAC-SHA256
3. Add FlowToken replay detection with timestamp validation

**Implementation Details:**
```rust
// Required: Every socket handler must verify FlowToken before processing
fn handle_socket_message(&self, msg: &SocketMessage, token: &FlowToken) -> Result<Response> {
    // 1. Verify token is present (NOT optional)
    if token.is_none() {
        return Err(SecurityError::FlowTokenRequired);
    }
    
    // 2. Validate token cryptographic binding
    let validated = self.verify_message_binding(msg, token.as_ref().unwrap())?;
    if !validated {
        return Err(SecurityError::InvalidTokenBinding);
    }
    
    // 3. Check replay attack (timestamp within window)
    if !self.is_token_valid(msg.timestamp, token.as_ref().unwrap()) {
        return Err(SecurityError::TokenExpiredOrReplayed);
    }
    
    // Proceed with processing...
}
```

**Files to Modify:**
- [`itheris-daemon/src/warden.rs`](itheris-daemon/src/warden.rs:1)
- [`itheris-daemon/src/flow_integrity.rs`](itheris-daemon/src/flow_integrity.rs:1)

#### Phase 1B: Risk Classification Fix (A2)

**Actions:**
1. Remove hardcoded Medium risk in socket handler
2. Implement dynamic risk assessment based on action type, parameters, and caller identity
3. Add mandatory High/Critical check gates

**Implementation Details:**
```rust
// Replace hardcoded risk with dynamic assessment
fn assess_action_risk(action: &SocketAction, caller: &CallerIdentity) -> RiskLevel {
    match action.action_type {
        ActionType::ExecuteProcess => RiskLevel::Critical,
        ActionType::WriteFile => RiskLevel::High,
        ActionType::ReadFile => RiskLevel::Medium,
        ActionType::NetworkRequest => RiskLevel::High,
        _ => RiskLevel::Medium
    }
}
```

**Files to Modify:**
- [`itheris-daemon/src/risk_classifier.rs`](itheris-daemon/src/risk_classifier.rs:1)

#### Phase 1C: Seccomp Enforcement (A3)

**Actions:**
1. Apply seccomp profile to Julia process at spawn time
2. Configure Julia-specific syscall whitelist (write, read, mmap, etc.)
3. Add audit logging for seccomp violations

**Implementation Details:**
- Modify [`itheris-daemon/src/julia_runtime.rs`](itheris-daemon/src/julia_runtime.rs:1) to apply seccomp after fork/before exec
- Create Julia-specific seccomp profile in [`itheris-daemon/src/isolation.rs`](itheris-daemon/src/isolation.rs:1)

```rust
fn spawn_julia_with_seccomp(&self) -> Result<ProcessHandle> {
    // 1. Create cgroup for Julia process
    self.create_cgroup()?;
    
    // 2. Apply seccomp profile BEFORE exec
    self.apply_julia_seccomp_profile()?;
    
    // 3. Execute Julia binary
    self.exec_julia()?;
    
    // 4. Add process to cgroup (CRITICAL: this was missing)
    self.add_to_cgroup(self.julia_pid)?;
    
    Ok(handle)
}
```

#### Phase 1D: Process Isolation Enforcement (A5)

**Actions:**
1. Implement cgroup membership enforcement for Julia process
2. Add namespace isolation (mount, pid, network)
3. Verify isolation is active before allowing any Julia operations

**Files to Modify:**
- [`itheris-daemon/src/isolation.rs`](itheris-daemon/src/isolation.rs:1)
- [`itheris-daemon/src/kernel.rs`](itheris-daemon/src/kernel.rs:1)

---

### Phase 2: Julia Sovereignty Enforcement (Week 2-4)

**Objective:** Eliminate all direct system access from Julia, forcing all operations through Rust.

#### Phase 2A: System Metrics Isolation (B1)

**Actions:**
1. Block Julia's direct /proc access via seccomp
2. Create Rust service to collect system metrics
3. Establish metrics IPC socket for Julia queries

**Implementation:**
```rust
// In Rust: metrics_service.rs
fn handle_metrics_request(&self, request: &MetricsRequest) -> MetricsResponse {
    match request.metric_type {
        MetricType::Cpu => self.read_cpu_stats(),
        MetricType::Memory => self.read_mem_stats(),
        MetricType::Disk => self.read_disk_stats(),
        MetricType::Network => self.read_net_stats(),
    }
}
```

**Files to Create:**
- [`adaptive-kernel/kernel/metrics_service.jl`](adaptive-kernel/kernel/metrics_service.jl:1) (Julia client)

**Files to Modify:**
- [`itheris-daemon/src/kernel.rs`](itheris-daemon/src/kernel.rs:1) (add metrics endpoint)

#### Phase 2B: Shell Execution Isolation (B2)

**Actions:**
1. Remove all backtick usage in Julia Brain
2. Route all shell commands through Rust's safe_shell capability
3. Add command whitelist in Rust

**Implementation:**
```julia
# Replace: readstring(`ls -la`)
# With: safe_shell("ls", ["-la"])
function safe_shell(cmd::String, args::Vector{String})::String
    response = @rpc call_safe_shell(cmd, args)
    return response.output
end
```

**Files to Modify:**
- All Julia files with backtick execution: search with `\`\`` pattern
- [`adaptive-kernel/capabilities/safe_shell.jl`](adaptive-kernel/capabilities/safe_shell.jl:1)

#### Phase 2C: HTTP Request Isolation (B3)

**Actions:**
1. Block HTTP.jl from making direct requests
2. Implement Rust's safe_http as the only HTTP gateway
3. Add URL whitelist validation in Rust

**Files to Modify:**
- [`adaptive-kernel/capabilities/safe_http_request.jl`](adaptive-kernel/capabilities/safe_http_request.jl:1)
- Search and replace HTTP.jl usage across codebase

#### Phase 2D: File Write Isolation (B4)

**Actions:**
1. Block direct file open/write in Julia
2. Implement Rust's write_file as mandatory file gateway
3. Add file path allowlist in Rust

**Files to Modify:**
- [`adaptive-kernel/capabilities/write_file.jl`](adaptive-kernel/capabilities/write_file.jl:1)
- Search for `open(` and `write(` calls in Julia code

#### Phase 2E: Capability Request Governance (A4)

**Actions:**
1. Remove Julia's ability to request arbitrary capabilities
2. Implement capability allowlist based on task requirements
3. Add human-in-the-loop for High/Critical capability requests

**Implementation:**
```rust
fn evaluate_capability_request(&self, request: &CapabilityRequest) -> CapabilityResponse {
    // Check against allowlist for this Julia instance
    let allowed = self.capability_allowlist.check(request.capability);
    
    if !allowed {
        return CapabilityResponse {
            granted: false,
            reason: "Capability not in allowlist".to_string(),
            requires_approval: true
        };
    }
    
    // For High/Critical capabilities, require approval
    if request.capability.risk_level >= RiskLevel::High {
        return CapabilityResponse {
            granted: false,
            reason: "Requires approval".to_string(),
            requires_approval: true
        };
    }
    
    // Grant if allowed and Low/Medium risk
    CapabilityResponse { granted: true, .. }
}
```

**Files to Modify:**
- [`itheris-daemon/src/warden.rs`](itheris-daemon/src/warden.rs:1)

---

### Phase 3: Lego Integration Framework (Week 4-6)

**Objective:** Integrate Lego devices into the security framework with proper device recognition and sensor data ingestion.

#### Phase 3A: Lego Device Discovery (C1, C4)

**Actions:**
1. Create Lego device loader in Rust
2. Parse /legos/*.json definitions
3. Implement dynamic capability registration

**Files to Create:**
- [`itheris-daemon/src/lego_discovery.rs`](itheris-daemon/src/lego_discovery.rs:1)

```rust
struct LegoDevice {
    brick_id: String,
    device_type: String,
    capabilities: Vec<Capability>,
    sensor_ports: Vec<u16>,
    actuator_ports: Vec<u16>,
}

fn discover_legos(&self) -> Vec<LegoDevice> {
    let legos_dir = Path::new("/home/user/projectx/legos");
    let mut devices = Vec::new();
    
    for entry in walk_dir(legos_dir) {
        if let Some(device) = self.parse_lego_definition(entry) {
            devices.push(device);
        }
    }
    
    devices
}
```

#### Phase 3B: Sensor Ingestion Socket (C2)

**Actions:**
1. Create Unix socket at /tmp/itheris_sensor.sock
2. Implement sensor data protocol
3. Add sensor data validation and routing

**Files to Create:**
- [`itheris-daemon/src/sensor_ingestion.rs`](itheris-daemon/src/sensor_ingestion.rs:1)

```rust
fn create_sensor_socket(&self) -> Result<UnixListener> {
    let socket_path = "/tmp/itheris_sensor.sock";
    
    // Remove existing socket
    if Path::new(socket_path).exists() {
        std::fs::remove_file(socket_path)?;
    }
    
    let listener = UnixListener::bind(socket_path)?;
    listener.set_nonblocking(true)?;
    
    Ok(listener)
}
```

#### Phase 3C: Brick ID Recognition (B5, C3)

**Actions:**
1. Implement brick_id in sensor data protocol
2. Create device registry in Rust
3. Add brick_id lookup for Julia queries

**Files to Modify:**
- [`adaptive-kernel/brain/itheris_core/Core.jl`](adaptive-kernel/brain/itheris_core/Core.jl:1)

```julia
struct LegoBrick
    brick_id::String
    device_type::String
    capabilities::Vector{String}
    last_seen::DateTime
end

function register_brick(brick_id::String, device_type::String)
    # Route through Rust to validate and register
    response = @rpc register_lego_brick(brick_id, device_type)
    return response.success
end
```

#### Phase 3D: Real MQTT Integration (C5)

**Actions:**
1. Replace simulated MQTT with real implementation
2. Connect to actual MQTT broker
3. Implement IoT device command/response protocol

**Files to Modify:**
- [`adaptive-kernel/iot/IoTBridge.jl`](adaptive-kernel/iot/IoTBridge.jl:1)

---

### Phase 4: Cryptographic Verification & Testing (Week 6-8)

**Objective:** Add cryptographic guarantees and comprehensive testing.

#### Phase 4A: Message Token Binding (A6 - Complete Implementation)

**Actions:**
1. Implement full HMAC-SHA256 binding
2. Add nonce generation for each request
3. Implement request/response signing

#### Phase 4B: Comprehensive Security Testing

**Actions:**
1. Create integration tests for each fixed gap
2. Perform red team assessment
3. Verify fail-closed behavior

**Test Coverage Required:**
| Test ID | Gap Covered | Test Description |
|---------|-------------|------------------|
| T1 | A1 | Verify FlowToken rejection when missing |
| T2 | A2 | Verify High/Critical actions blocked without approval |
| T3 | A3 | Verify seccomp blocks forbidden syscalls |
| T4 | A5 | Verify Julia cannot escape cgroup |
| T5 | B1 | Verify /proc access returns error |
| T6 | B2 | Verify backtick execution blocked |
| T7 | B3 | Verify HTTP.jl requests blocked |
| T8 | B4 | Verify direct file writes blocked |
| T9 | C1 | Verify Lego devices discovered |
| T10 | C2 | Verify sensor socket receives data |

---

## Part III: Implementation Timeline

```
Week 1-2: Phase 1 - Critical Security Hardening
├── A1: FlowToken mandatory enforcement
├── A2: Dynamic risk classification  
├── A3: Seccomp profile application
└── A5: Process isolation enforcement

Week 2-4: Phase 2 - Julia Sovereignty
├── B1: System metrics isolation
├── B2: Shell execution isolation
├── B3: HTTP request isolation
├── B4: File write isolation
└── A4: Capability governance

Week 4-6: Phase 3 - Lego Integration
├── C1: Lego device discovery
├── C2: Sensor ingestion socket
├── C3: Brick ID recognition
├── C4: Dynamic capability registry
└── C5: Real MQTT integration

Week 6-8: Phase 4 - Verification
├── A6: Cryptographic binding completion
└── Comprehensive security testing
```

---

## Part IV: Success Criteria

### Phase 1 Success Criteria
- [ ] FlowToken required for all socket operations (verified by test)
- [ ] Risk classification dynamically assigned per action
- [ ] Seccomp profile applied and blocking forbidden syscalls
- [ ] Julia process added to cgroup on spawn

### Phase 2 Success Criteria
- [ ] Julia cannot read /proc directly (returns error)
- [ ] Julia cannot execute shell commands via backticks
- [ ] Julia cannot make direct HTTP requests
- [ ] Julia cannot write files directly
- [ ] Capability requests validated against allowlist

### Phase 3 Success Criteria
- [ ] Lego devices loaded from /legos/*.json
- [ ] Sensor socket accepting connections at /tmp/itheris_sensor.sock
- [ ] Brick ID recognized and logged
- [ ] Real MQTT connection established

### Phase 4 Success Criteria
- [ ] All socket messages cryptographically bound to FlowToken
- [ ] 100% of identified gaps have passing tests
- [ ] Red team assessment passes

---

## Part V: Risk Assessment

| Risk | Likelihood | Impact | Mitigation |
|------|------------|--------|------------|
| Phase 1 breaks Julia startup | Medium | High | Test in isolation before deployment |
| Phase 2 causes feature regression | Medium | Medium | Comprehensive test suite |
| Phase 3 sensor latency | Low | Low | Async socket with buffering |
| Phase 4 test failures | Medium | Medium | Iterative fix approach |

---

## Part VI: Dependencies and Prerequisites

### Prerequisites
1. Rust 1.75+ with nightly features
2. Julia 1.10+
3. Linux kernel 5.15+ with cgroup v2
4. seccomp support enabled

### Dependencies to Create
- [`itheris-daemon/src/lego_discovery.rs`](itheris-daemon/src/lego_discovery.rs:1) - Lego device loader
- [`itheris-daemon/src/sensor_ingestion.rs`](itheris-daemon/src/sensor_ingestion.rs:1) - Sensor socket handler

### Dependencies to Modify
- [`itheris-daemon/src/warden.rs`](itheris-daemon/src/warden.rs:1) - FlowToken, risk classification, capabilities
- [`itheris-daemon/src/flow_integrity.rs`](itheris-daemon/src/flow_integrity.rs:1) - Cryptographic binding
- [`itheris-daemon/src/isolation.rs`](itheris-daemon/src/isolation.rs:1) - Seccomp, cgroup
- [`itheris-daemon/src/julia_runtime.rs`](itheris-daemon/src/julia_runtime.rs:1) - Process spawning with isolation
- [`adaptive-kernel/capabilities/`](adaptive-kernel/capabilities/) - All capability modules
- [`adaptive-kernel/iot/IoTBridge.jl`](adaptive-kernel/iot/IoTBridge.jl:1) - Real MQTT

---

## Appendix: File Reference

### Critical Files in Scope

| File Path | Purpose | Phase |
|-----------|---------|-------|
| [`itheris-daemon/src/warden.rs`](itheris-daemon/src/warden.rs:1) | Main security enforcement | 1, 2 |
| [`itheris-daemon/src/flow_integrity.rs`](itheris-daemon/src/flow_integrity.rs:1) | FlowToken validation | 1, 4 |
| [`itheris-daemon/src/risk_classifier.rs`](itheris-daemon/src/risk_classifier.rs:1) | Risk assessment | 1 |
| [`itheris-daemon/src/isolation.rs`](itheris-daemon/src/isolation.rs:1) | Seccomp, cgroup | 1 |
| [`itheris-daemon/src/julia_runtime.rs`](itheris-daemon/src/julia_runtime.rs:1) | Julia process management | 1 |
| [`adaptive-kernel/capabilities/safe_shell.jl`](adaptive-kernel/capabilities/safe_shell.jl:1) | Shell execution gateway | 2 |
| [`adaptive-kernel/capabilities/safe_http_request.jl`](adaptive-kernel/capabilities/safe_http_request.jl:1) | HTTP gateway | 2 |
| [`adaptive-kernel/capabilities/write_file.jl`](adaptive-kernel/capabilities/write_file.jl:1) | File write gateway | 2 |
| [`adaptive-kernel/iot/IoTBridge.jl`](adaptive-kernel/iot/IoTBridge.jl:1) | IoT integration | 3 |
| [`legs/nmap.json`](legs/nmap.json:1) | Lego device definition | 3 |
| [`legs/thermometer.json`](legs/thermometer.json:1) | Lego device definition | 3 |

---

*Document Version: 1.0*  
*Last Updated: 2026-03-20*  
*Classification: Internal - Security Sensitive*
