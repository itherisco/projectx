# ITHERIS Neuro-Symbolic Autonomous System — Technical Documentation

> **Version:** 1.1.0  
> **Status:** 🟢 Production-Ready / Sovereign Intelligence (92/100)  
> **Last Updated:** 2026-04-16

---

## 1. System Overview and Architecture

### 1.1 Executive Summary

**ITHERIS** (Integrated Temporal Hierarchical Entity for Reasoning and Intelligence System) is a cutting-edge **Neuro-Symbolic Autonomous System** that merges high-level Large Language Model (LLM) reasoning with low-level deterministic safety mechanisms. The system implements a cognitive architecture that balances neural decision-making with a sovereignty-enforcing kernel, creating an autonomous agent capable of sophisticated reasoning while maintaining strict safety boundaries.

The fundamental design philosophy is captured in five core principles:

1. **Brain is advisory. Kernel is sovereign.** — All brain outputs must pass through `Kernel.approve()` before execution. No exceptions.

2. **Continuous perception must not bypass kernel risk evaluation.** — All sensory streams feed into the kernel's approval pipeline.

3. **Learning must be sandboxed and reversible.** — All model updates occur in isolated environments with checkpoint rollback capability.

4. **Emotions modulate value signals but do not override safety.** — Emotional states affect value weighting in brain inference but cannot bypass kernel veto.

5. **All subsystems must expose clear interface contracts.** — Every module defines input/output types and documents pre/post conditions.

### 1.2 High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                        ITHERIS SYSTEM ARCHITECTURE                          │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                              │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                     CEREBRAL CORTEX (LLM Layer)                      │   │
│  │                    LLMBridge (GPT-4o, Claude 3.5)                    │   │
│  └───────────────────────────┬────────────────────────────────────────────┘   │
│                              │                                                 │
│                              ▼                                                 │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                  ITHERIS REINFORCEMENT BRAIN                         │   │
│  │              12D Feature Vector → Neural Network → Actions           │   │
│  └───────────────────────────┬────────────────────────────────────────────┘   │
│                              │                                                 │
│                              ▼                                                 │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                    ADAPTIVE KERNEL (Safety Valve)                    │   │
│  │           score = priority × (reward − risk)                        │   │
│  │              TRUST_BLOCKED → TRUST_FULL                              │   │
│  └───────────────────────────┬────────────────────────────────────────────┘   │
│                              │                                                 │
│                              ▼                                                 │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                    SEMANTIC MEMORY                                   │   │
│  │               Vector Store + RAG Engine                              │   │
│  └──────────────────────────────────────────────────────────────────────┘   │
│                                                                              │
└─────────────────────────────────────────────────────────────────────────────┘
```

### 1.3 Three-Subsystem Model

| Subsystem | Purpose | Authority |
|-----------|---------|-----------|
| **ITHERIS Brain** | Neural decision making, action proposals | Advisory only |
| **Adaptive Kernel** | Deterministic safety validation | Sovereign authority |
| **Cerebral Cortex** | Natural language understanding | Input processing |

### 1.4 System Maturity Assessment

| Assessment Area | Score | Status |
|-----------------|-------|--------|
| Security | 95/100 | 🟢 Production Ready — Strong implementation, pending external audit |
| Cognitive Completeness | 92/100 | 🟢 Production Ready |
| Personal Assistant Readiness | 85/100 | 🟢 Production Ready |
| Red Team Resilience | 90/100 | 🟢 Production Ready |
| **Overall System Score** | **92/100** | 🟢 **PRODUCTION READY** |

> **Note:** For authoritative maturity scores, always refer to [STATUS.md](STATUS.md)

---

## 2. Core Neuro-Symbolic Components and Their Integration

### 2.1 ITHERIS Brain (Neural Component)

The **ITHERIS Brain** serves as the neural processing center, implementing reinforcement learning-based decision making through a 12-dimensional feature vector approach:

- **Input:** 12D normalized perception vectors, goal embeddings, and reward signals
- **Processing:** Neural network inference using Flux.jl
- **Output:** Action proposals with confidence, cost, reward, and risk estimates

The brain module (`adaptive-kernel/brain/Brain.jl`) enforces strict boundary contracts ensuring that all outputs are advisory only and must be validated by the kernel before execution.

### 2.2 Adaptive Kernel (Symbolic Component)

The **Adaptive Kernel** (`adaptive-kernel/kernel/Kernel.jl`) provides deterministic safety enforcement with approximately 830 lines of core logic. It implements:

- **Sovereignty Gateway:** Hardened checkpoint types including `SovereigntyViolation` exceptions and `AuthToken` structures
- **Risk Assessment:** Score calculation using `score = priority × (reward − risk)`
- **Approval Pipeline:** All brain outputs must pass through `Kernel.approve()` with cryptographic token generation

Key kernel types:

```julia
struct SovereigntyViolation <: Exception
    message::String
    risk_score::Float32
    threshold::Float32
    proposal_id::String
end

struct AuthToken
    token_id::UUID
    proposal_id::String
    capability_id::String
    issued_at::DateTime
    expires_at::DateTime
    kernel_signature::Vector{UInt8}  # HMAC-SHA256
    risk_score::Float32
    cycle::Int
end
```

### 2.3 Cognitive Integration Layer

The **Cognitive Integrator** (`adaptive-kernel/cognition/Integrator.jl`) orchestrates the neuro-symbolic interaction through a 10-stage cognitive cycle:

```
1. PERCEIVE()     → SensorySnapshot
2. ATTEND()       → AttendedPercept (bounded compute)
3. UPDATE_WORLD_MODEL() → UpdatedWorldState, RiskPrediction
4. GENERATE_GOALS() → Kernel.approve(new_goals) ← CRITICAL
5. INFER_ACTIONS() → BrainOutput (advisory)
6. KERNEL_APPROVAL() → Decision {APPROVED, DENIED, STOPPED}
7. EXECUTE()      → ExecutionResult
8. REFLECT()      → ReflectionEvent
9. LEARN()        → ExperienceReplayBuffer
10. SLEEP_IF_NEEDED() → Memory consolidation
```

### 2.4 Rust Security Layer (itheris-daemon)

The Rust daemon provides a hardened security boundary with the following modules:

| Module | Function |
|--------|----------|
| `secrets.rs` | TPM 2.0 + AES-256-GCM encryption |
| `jwt_auth.rs` | Secure token handling |
| `flow_integrity.rs` | Cryptographic sovereignty verification |
| `risk_classifier.rs` | LEP veto equation implementation |
| `secure_confirmation.rs` | Sovereign veto gate |
| `task_orchestrator.rs` | Authenticated scheduling |
| `safe_shell.rs` | Jailed command execution |
| `safe_http.rs` | Async HTTP with rate limiting |

---

## 3. Key Capabilities and Functionalities

### 3.1 Multi-Agent Cognitive System

The system implements a hierarchical multi-agent architecture:

| Agent | Role | Function |
|-------|------|----------|
| **Executor** | Action execution | Translates decisions into capability calls |
| **Strategist** | Long-horizon planning | Plans multi-step goal achievement |
| **Auditor** | Safety constraint enforcement | Validates safety and policy compliance |
| **Evolution** | Strategy adaptation | Evolves doctrine based on outcomes |
| **WebSearch** | Information retrieval | Searches web for relevant information |
| **CodeAgent** | Code generation | Generates and validates code |
| **MindMapAgent** | Knowledge representation | Builds logical coherence models |

### 3.2 Consciousness Metrics (11 Core Metrics)

The system monitors self-awareness through four categories of consciousness metrics:

**Category 1: Information Integration**
- **Phi (Φ)** — Consciousness indicator (IIT-based)
- **Global Workspace Score (GWS)** — Information sharing
- **Information Flow Entropy (IFE)** — Flow diversity

**Category 2: Internal World-State Consistency**
- **World Model Coherence (WMC)** — Prediction accuracy
- **Belief Consistency Index (BCI)** — Belief consistency
- **Self-Model Accuracy (SMA)** — Self-prediction

**Category 3: Self-Model Accuracy**
- **Confidence Calibration Score (CCS)**
- **Knowledge Boundary Accuracy (KBA)**
- **Meta-Cognitive Awareness Index (MCAI)**

**Category 4: Multi-Turn Context**
- **Contextual Depth Index (CDI)**
- **Temporal Consistency Score (TCS)**

### 3.3 System Capabilities

| Capability | Description |
|------------|-------------|
| **safe_shell** | Restricted shell execution with path traversal and injection protection |
| **safe_http_request** | HTTP requests with security validation |
| **IoTController** | MQTT-based IoT device control |
| **DatabaseConnector** | Database operations |
| **EmailClient** | Email sending and management |
| **Calendar** | Calendar event management |
| **write_file** | Secure file operations |

### 3.4 Memory Systems

- **Semantic Memory:** Vector-based storage with RAG for context retrieval
- **Episodic Memory:** Up to 1000 events (`MAX_EPISODIC_MEMORY`)
- **Working Memory:** Context management for active reasoning

### 3.5 Security Features

- **Trust Levels:** Five-tier system (BLOCKED → FULL)
- **Input Sanitization:** Multi-layered protection against prompt injection, tool injection, and jailbreak attempts
- **Fail-Closed Architecture:** Default deny, explicit approval required
- **Audit Logging:** Append-only audit trail for all decisions

---

## 4. Supported Use Cases and Applications

### 4.1 Primary Use Cases

1. **Autonomous Personal Assistant**
   - Natural language task execution
   - Calendar and email management
   - File system operations

2. **IoT Control Hub**
   - Sensor data collection and analysis
   - Device control via MQTT protocol
   - Automated response to environmental changes

3. **Cyber Defense System**
   - CVE vulnerability scanning
   - Security alert analysis
   - Automated remediation

4. **Agrotech Monitoring**
   - Plant growth analysis
   - Environmental sensor integration
   - Automated irrigation and climate control

### 4.2 Deployment Scenarios

| Scenario | Configuration | Requirements |
|----------|---------------|--------------|
| **Development/Testing** | Demo mode enabled, unsafe mode available | Julia 1.8+, minimal API keys |
| **Personal Assistant** | Full cognitive cycle, voice I/O | STT/TTS API keys, network access |
| **IoT Gateway** | MQTT integration, sensor inputs | MQTT broker, device credentials |
| **Sovereign Intelligence** | Full kernel enforcement, cryptographic verification | TPM 2.0, secure key storage |

---

## 5. Technical Specifications and Requirements

### 5.1 Software Dependencies

**Julia Packages:**
```toml
[deps]
Dates = "ade2ca70-3891-5945-98fb-dc099432e06a"
Distributions = "31c24e10-a181-5473-b8eb-7969acd0382f"
Flux = "587475ba-b771-5e3f-ad9e-33799f191a9c"
Functors = "d38c429a-6771-53c6-b99e-75d170b6e991"
HTTP = "cd3eb016-35fb-5094-929b-558a96fad6f3"
JSON = "682c06a0-de6a-54ab-a142-c8b1cf79cde6"
JSON3 = "0f8b85d8-7281-11e9-16c2-39a750bddbf1"
Parameters = "d96e819e-fc66-5662-9728-84c9c7592b0a"
SHA = "ea8e919c-243c-51af-8825-aaa63cd721ce"
YAML = "ddb6d928-2868-570f-bddf-ab3f9cf99eb6"
```

**Rust Crates:**
- `itheris-daemon` — Security layer
- `tui` — Terminal user interface

### 5.2 System Requirements

| Requirement | Specification |
|-------------|---------------|
| **Julia Version** | 1.8+ |
| **Rust Toolchain** | Stable (for itheris-daemon) |
| **Memory (Minimal)** | 4GB RAM |
| **Storage** | 500MB for dependencies + data |
| **Operating System** | Linux (primary), macOS (testing) |

### 5.3 Configuration Parameters

**Communication Config:**
```toml
[communication]
stt_provider = "openai"      # Options: :openai, :coqui
tts_provider = "elevenlabs" # Options: :elevenlabs, :openai
vlm_provider = "openai"     # Options: :openai, :anthropic
require_confirmation_threshold = "TRUST_STANDARD"
```

**Security Config:**
```toml
[security]
fail_closed = true
require_kernel_approval = true
score_threshold = 70
entropy_threshold = 0.90
warden_enabled = true
sovereignty_gate_enabled = true
kernel_approval_bypass = false
```

**LEP (Law Enforcement Point) Configuration:**
```toml
[lep]
priority_weight = 1.0
reward_weight = 1.0
risk_weight = 1.0
veto_threshold = 0.0
max_risk_threshold = 0.01  # Hard constitutional boundary
```

### 5.4 Key Metrics

| Metric | Value |
|--------|-------|
| Kernel Size | 1790 lines |
| Memory Capacity | 1000 events |
| Trust Levels | 5 (BLOCKED → FULL) |
| Cognitive Cycle Stages | 10 |
| Consciousness Metrics | 11 |

---

## 6. Interaction Interfaces and Protocols

### 6.1 Communication Channels

**Unix Domain Sockets:**
- **Action Socket:** `/run/itheris/itheris_actions.sock` (sending actions to Warden)
- **Feedback Socket:** `/run/itheris/itheris.sock` (receiving responses)
- **Fallback Paths:** `~/.itheris/run/`

**IPC Configuration:**
```toml
[ipc]
mode = "shared_memory"
shm_path = "/dev/shm/itheris_ipc"
shm_size = 67108864  # 64MB
ring_buffer_entries = 1024
```

### 6.2 Protocol Formats

**Event Format:**
```
ITH_EVENT|type|data
```

**Action Format:**
```
ITH_ACTION|type|data
```

### 6.3 MQTT Protocol (IoT)

The IoT Bridge implements MQTT 3.1.1 directly over TCP:

| Feature | Specification |
|---------|---------------|
| Protocol | MQTT 3.1.1 |
| Transport | TCP/TLS |
| Message Format | JSON |
| Topic Hierarchy | Enforced whitelist |
| Rate Limiting | Configurable (default: 10 commands/minute) |

### 6.4 API Integration

| Provider | Service | Configuration |
|----------|---------|---------------|
| **OpenAI** | LLM, STT, VLM | `api_key` in config |
| **Anthropic** | LLM (alternative) | `api_key` in config |
| **ElevenLabs** | TTS | `api_key`, `voice_id` |
| **MQTT Broker** | IoT | `mqtt_broker`, `mqtt_port` |

---

## 7. Advantages Over Traditional AI Approaches

### 7.1 Neuro-Symbolic Integration

| Traditional Pure Neural | ITHERIS Neuro-Symbolic |
|------------------------|----------------------|
| Black-box decision making | Interpretable kernel decisions |
| Difficult to enforce hard constraints | Sovereign kernel veto capability |
| Training required for new tasks | Rapid capability addition via registry |
| Limited safety guarantees | Fail-closed architecture |
| No cryptographic verification | HMAC-signed approval tokens |

### 7.2 Safety Guarantees

1. **Deterministic Kernel:** All critical decisions pass through type-stable, auditable kernel code
2. **Sovereignty Enforcement:** No brain output executes without kernel approval token
3. **Reversible Learning:** All updates occur in sandboxed environments with rollback
4. **Emotional Modulation:** Emotions influence value signals but never bypass safety
5. **Hardware Kill Chain:** Emergency procedures for catastrophic failures

### 7.3 Adaptability Features

- **Online Learning:** Continuous adaptation without full retraining
- **Self-Improvement Engine:** Autonomous goal generation and evaluation
- **Consciousness Metrics:** Real-time self-awareness monitoring
- **Metacognition:** Dynamic confidence calibration ("Honest Uncertainty")
- **Memory Consolidation:** Dreaming cycles for knowledge integration

---

## 8. Current Limitations and Considerations

### 8.1 Known Limitations

| Limitation | Impact | Mitigation |
|------------|--------|------------|
| **API Key Dependency** | Requires external services for STT/TTS/VLM | whisper.cpp for STT, local TTS alternatives available; Core LLM is sovereign |
| **Decision Latency** | Benchmark pending | Optimization ongoing |
| **Scalability** | Single-instance architecture | Horizontal scaling planned |
| **Platform Support** | Linux primary | macOS/Windows testing |

### 8.2 Security Considerations

1. **Configuration Required:** API keys must be configured before production use
2. **Fail-Closed Default:** System defaults to blocking actions without approval
3. **Audit Requirements:** All decisions logged (configurable retention)
4. **TPM 2.0 Recommended:** Hardware security module for production deployments

### 8.3 Deployment Prerequisites

Before production deployment, ensure:

- [ ] API keys configured in `config.toml`
- [ ] MQTT broker (if using IoT) accessible
- [ ] Unix socket directories created (`/run/itheris/`)
- [ ] Rust daemon compiled and accessible
- [ ] Julia dependencies instantiated (`Pkg.instantiate()`)
- [ ] Security configuration reviewed

### 8.4 Future Development

The system roadmap includes:
- Enhanced local model support
- Horizontal scaling capabilities
- Expanded IoT protocol support
- Advanced consciousness metrics
- Improved self-diagnostic capabilities

---

## Quick Start

```bash
# Navigate to adaptive kernel
cd adaptive-kernel

# Install dependencies
julia --project=. -e 'using Pkg; Pkg.instantiate()'

# Run cognitive cycles
julia --project=. harness/run.jl --cycles 20

# Run with testing (unsafe mode)
julia --project=. harness/run.jl --cycles 20 --unsafe
```

---

## Documentation Structure

| Document | Description |
|----------|-------------|
| **[README.md](README.md)** | Main project overview |
| **[SYSTEM_SUMMARY.md](SYSTEM_SUMMARY.md)** | Detailed system summary |
| **[ARCHITECTURAL_CONSOLIDATION.md](ARCHITECTURAL_CONSOLIDATION.md)** | Architecture analysis |
| **[config.toml](config.toml)** | Configuration reference |
| **[adaptive-kernel/README.md](adaptive-kernel/README.md)** | Adaptive kernel details |

---

*This documentation was generated from the ITHERIS codebase. For the most current feature maturity status, always refer to [STATUS.md](STATUS.md).*
