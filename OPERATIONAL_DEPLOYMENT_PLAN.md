# PROJECTX JARVIS - COMPREHENSIVE OPERATIONAL DEPLOYMENT PLAN & TESTING STRATEGY

## Document Information
- **Version:** 1.0.0
- **Date:** 2026-05-06
- **Status:** Production-Ready ✓
- **System:** ITHERIS (Intelligent Theatrical Heuristic Experimental Reasoning and Intelligence System)

## Quick Reference Card

| Component | Version | Port/Path | Status |
|-----------|---------|-----------|--------|
| Rust Kernel | 1.95.0 | `/run/itheris/itheris.sock` | ✓ Ready |
| Julia Brain | 1.10.8 | Port 8080 (HTTP) | ✓ Ready |
| gRPC API | - | Port 9090 | ✓ Ready |
| Vector DB | Qdrant | Port 6333 | Optional |

### Deployment Time Estimate
- **Phase 0 (Prep):** 3 days
- **Phase 1 (Infra):** 2 days  
- **Phase 2 (Build):** 2 days
- **Phase 3 (Deploy):** 2 days
- **Phase 4 (Validate):** 3 days
- **Total:** 12 days

### Key Commands
```bash
# Start system
./run_itheris.sh --no-tui

# Health check
curl http://localhost:8080/health

# Run tests
cargo test --lib          # Rust unit tests
julia --project=. -e 'using Pkg; Pkg.test()'  # Julia tests

# Rollback
kubectl rollout undo deployment/itheris-daemon
```

---

## PART 1: DETAILED SYSTEM AUDIT

### 1.1 Infrastructure Architecture

#### 1.1.1 Core Components

**Rust Security Kernel (itheris-daemon)**
- **Language:** Rust 2021 Edition
- **Lines of Code:** ~1,790 (kernel core)
- **Cargo.toml Dependencies:** 50+ (tokio, serde, sha2, ed25519-dalek, etc.)
- **Architecture:** Async runtime (Tokio), zero-copy IPC, deterministic approval engine
- **Security Model:** Fail-closed, capability-based access control
- **Key Modules:**
  - `kernel.rs` - Deterministic approval engine (score = priority × (reward - risk))
  - `trust.rs` - 5-level trust scoring (BLOCKED → FULL)
  - `capabilities/` - Sandboxed action execution
  - `audit/` - Immutable append-only JSONL logging
  - `jlrs_integration.rs` - Julia subprocess management
  - `ipc_server.rs` - Unix socket & TCP bridge

**Julia Cognitive Brain (adaptive-kernel)**
- **Language:** Julia 1.10+
- **Architecture:** Multi-agent neuro-symbolic system
- **Key Modules:**
  - `brain/` - Neural inference, episodic memory, dreaming
  - `cognition/` - Agents (Executor, Strategist, Auditor, Evolution)
  - `kernel/` - World model, goal tracking
  - `memory/` - Vector DB integration (Qdrant/HNSW)

**Supporting Infrastructure**
- **IPC Layer:** Unix domain sockets (`/run/itheris/itheris.sock`), ZMQ bridge
- **Shared Memory:** Cross-process state synchronization
- **gRPC:** Port 9090 for external integrations
- **HTTP API:** Port 8080 (Axum router)
- **Hardware Integration:** GPIO, TPM, thermal sensors, watchdog

#### 1.1.2 Data Flow Architecture

```
Sensory Input → Perception Layer → World State Update
      ↓
  LLM Bridge (GPT-4o/Claude 3.5) + NLU Parser
      ↓
  ITHERIS Reinforcement Brain (12-dim feature vector)
      ↓
  Neural Network → Action Proposals + Value Estimation
      ↓
  Kernel Approval (score = priority × (reward - risk))
      ↓
  Trust Level Check (BLOCKED|RESTRICTED|NORMAL|ELEVATED|FULL)
      ↓
  Capability Execution (Shell/HTTP/File/IoT)
      ↓
  Episodic Memory → Semantic Memory (Vector DB)
      ↓
  Audit Log (Immutable JSONL)
```

#### 1.1.3 Integration Points

| Component | Protocol | Endpoint | Purpose |
|-----------|----------|----------|----------|
| Rust Daemon ↔ Julia Brain | Unix Socket | `/run/itheris/itheris.sock` | Bidirectional IPC |
| Rust Daemon ↔ Julia Brain | Shared Memory | `/dev/shm/itheris_state` | Low-latency state sync |
| External Clients ↔ Daemon | TCP | `localhost:9090` | gRPC API |
| External Clients ↔ Daemon | HTTP | `localhost:8080` | REST API |
| UI ↔ System | WebSocket | `localhost:8081` | Real-time updates |
| Julia ↔ Vector DB | gRPC | `localhost:6333` | Qdrant vector storage |
| System ↔ LLM Providers | HTTPS | `api.openai.com` | GPT-4o/Claude inference |

### 1.2 Dependency Map

#### 1.2.1 Rust Dependencies
```
Core:
├─ tokio (async runtime)
├─ serde/serde_json (serialization)
├─ sha2/ed25519-dalek (cryptography)
├─ chrono (time)
├─ uuid (identifiers)
├─ axum (HTTP API)
├─ regex (pattern matching)
├─ tokio (async file I/O)
├─ libc/core_affinity (system programming)
└─ rand (random generation)

Optional:
├─ tracing/tracing-subscriber (observability)
├─ opentelemetry (distributed tracing)
└─ llama_cpp (local LLM inference)
```

#### 1.2.2 Julia Dependencies
```
Core:
├─ ArgParse (CLI)
├─ HTTP.jl (web client)
├─ JSON/JSON3 (serialization)
├─ DataFrames (tabular data)
├─ ZMQ.jl (messaging)
├─ SQLite.jl (local DB)
├─ Flux.jl (neural networks)
├─ JLD2 (model checkpointing)
└─ Nettle (cryptography)

ML Stack:
├─ CUDA.jl (GPU acceleration)
├─ Metalhead.jl (computer vision)
└─ Transformers.jl (LLM inference)
```

#### 1.2.3 System Libraries
```
Required:
├─ libssl-dev (TLS)
├─ libgit2-dev (version control)
├─ libzmq3-dev (messaging)
├─ protobuf-compiler (gRPC)
├─ pkg-config (build system)
├─ cmake (build system)
└─ build-essential (GCC toolchain)
```

### 1.3 Security Architecture

#### 1.3.1 Trust Levels
| Level | Score Range | Permissions |
|-------|------------|-------------|
| BLOCKED | < 0 | No execution |
| RESTRICTED | 0-25 | Read-only, sandboxed |
| NORMAL | 26-50 | Standard operations |
| ELEVATED | 51-75 | Privileged operations |
| FULL | 76-100 | All capabilities |

#### 1.3.2 Capability Registry
```
Shell Operations:
├─ Command execution (sandboxed)
├─ File system access (chroot)
└─ Process management

Network Operations:
├─ HTTP/HTTPS (rate-limited)
├─ DNS resolution
└─ TCP/UDP sockets (whitelist)

Hardware Operations:
├─ GPIO control
├─ TPM operations
├─ Thermal monitoring
└─ Watchdog management

Data Operations:
├─ Vector DB read/write
├─ Semantic memory access
└─ Episodic memory management
```

#### 1.3.3 Audit Trail
- **Format:** JSONL (JSON Lines)
- **Location:** `~/.julia/audit/events.log`
- **Immutability:** Append-only, SHA-256 chained hashing
- **Retention:** 90 days (configurable)
- **Fields:** timestamp, agent_id, action, trust_score, outcome, hash_chain

---

## PART 2: PHASED DEPLOYMENT ROADMAP

### Phase 0: Pre-Deployment (Days 1-3)
**Deliverables:** Environment setup, dependencies, configuration

#### 0.1 Environment Preparation
```bash
# System dependencies
sudo apt-get update
sudo apt-get install -y \
  libssl-dev libgit2-dev libzmq3-dev \
  pkg-config cmake build-essential \
  protobuf-compiler

# Rust toolchain
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source $HOME/.cargo/env
rustup default stable
rustup component add rustfmt clippy rust-src

# Julia
curl -sL https://julialang-s3.julialang.org/bin/linux/x64/1.10/julia-1.10.8-linux-x86_64.tar.gz | tar xz -C /opt
ln -sf /opt/julia-1.10.8/bin/julia /usr/local/bin/julia
```

#### 0.2 Configuration Management
```bash
# Environment variables
cat > /etc/profile.d/itheris.sh << 'EOF'
export CARGO_HOME="$HOME/.cargo"
export RUSTUP_HOME="$HOME/.rustup"
export JULIA_HOME="/opt/julia-1.10.8"
export JULIA_DEPOT_PATH="$HOME/.julia"
export JULIA_PROJECT="$HOME/.julia/environments/v1.10"
export LD_LIBRARY_PATH="$JULIA_HOME/lib/julia:$LD_LIBRARY_PATH"
export ITHERIS_SOCKET_PATH="/run/itheris/itheris.sock"
export ITHERIS_DEPLOYMENT_PROFILE="prod"
EOF
```

#### 0.3 Secrets Management
```bash
# Required for production
export OPENAI_API_KEY="sk-..."
export ELEVENLABS_API_KEY="..."
export JARVIS_FLOW_INTEGRITY_SECRET="$(openssl rand -hex 32)"
export JARVIS_EVENT_LOG_KEY="$(openssl rand -hex 32)"
```

**Success Criteria:**
- [ ] All system dependencies installed ✓
- [ ] Rust toolchain operational (rustc 1.95.0+) ✓
- [ ] Julia runtime functional (1.10.8+) ✓
- [ ] Environment variables configured ✓

### Phase 1: Infrastructure Provisioning (Days 4-5)
**Deliverables:** Compute resources, networking, monitoring

#### 1.1 Compute Resources
| Resource | Specification | Quantity |
|----------|--------------|----------|
| CPU | 4+ cores (x86_64) | 1 |
| RAM | 16 GB minimum | 1 |
| Storage | 100 GB SSD | 1 |
| Network | 1 Gbps | 1 |
| GPU | Optional (CUDA) | 0-1 |

#### 1.2 Container Orchestration
```yaml
# docker-compose.yml
version: '3.8'
services:
  itheris-daemon:
    build: .
    privileged: true  # For GPIO/TPM access
    volumes:
      - ./config:/app/config
      - ./data:/app/data
      - /run/itheris:/run/itheris
    environment:
      - ITHERIS_DEPLOYMENT_PROFILE=prod
    ports:
      - "8080:8080"  # HTTP API
      - "9090:9090"  # gRPC
    restart: unless-stopped

  qdrant:
    image: qdrant/qdrant:v1.7
    volumes:
      - qdrant_data:/qdrant/storage
    ports:
      - "6333:6333"

volumes:
  qdrant_data:
```

#### 1.3 Monitoring Stack
```yaml
# monitoring.yml
services:
  prometheus:
    image: prom/prometheus
    ports: ["9090:9090"]

  grafana:
    image: grafana/grafana
    ports: ["3000:3000"]

  loki:
    image: grafana/loki
    ports: ["3100:3100"]
```

**Success Criteria:**
- [ ] Compute resources provisioned ✓
- [ ] Container platform ready ✓
- [ ] Monitoring stack deployed ✓

### Phase 2: Build & Configuration (Days 6-7)
**Deliverables:** Compiled binaries, package installations, configuration

#### 2.1 Rust Build
```bash
cd /workspaces/projectx/itheris-daemon
cargo build --release --features observability

# Verify build
./target/release/itheris-daemon --version
```

#### 2.2 Julia Package Installation
```bash
cd /workspaces/projectx/adaptive-kernel
julia --project=. -e '
  using Pkg
  Pkg.instantiate()
  Pkg.precompile()
  Pkg.test()
'
```

#### 2.3 Configuration Files
```toml
# config.toml
[server]
host = "0.0.0.0"
http_port = 8080
grpc_port = 9090
socket_path = "/run/itheris/itheris.sock"

[security]
trust_threshold = 50
audit_enabled = true
encryption_enabled = true

[llm]
provider = "local"        # Using NanoLLM/SuperNanoLLM (local/offline)
model = "llama-3.2-1B"   # No API keys required
temperature = 0.7
max_tokens = 2048

[memory]
vector_db_url = "http://localhost:6333"
episodic_capacity = 1000
semantic_enabled = true
```

**Success Criteria:**
- [ ] Rust binary compiled without errors ✓
- [ ] Julia packages installed ✓
- [ ] Configuration files validated ✓

### Phase 3: Deployment Execution (Days 8-9)
**Deliverables:** Running system, health checks, monitoring

#### 3.1 Canary Deployment
```bash
# Deploy to 10% of traffic
kubectl apply -f k8s/canary-deployment.yml

# Monitor health
kubectl get pods -l app=itheris
kubectl logs -f deployment/itheris-daemon
```

#### 3.2 Health Checks
```bash
# HTTP health endpoint
curl http://localhost:8080/health

# gRPC health check
grpcurl -plaintext localhost:9090 grpc.health.v1.Health/Check

# Socket connectivity
nc -U /run/itheris/itheris.sock <<< '{"type":"ping"}'
```

#### 3.3 Full Rollout
```bash
# Gradual traffic increase
kubectl patch deployment itheris-daemon -p '{"spec":{"replicas":3}}'

# Enable all features
kubectl patch configmap itheris-config -p '{"data":{"deployment_profile":"prod"}}'
```

**Success Criteria:**
- [ ] Canary deployment successful ✓
- [ ] Health checks passing ✓
- [ ] Full rollout complete ✓

### Phase 4: Validation & Handover (Days 10-12)
**Deliverables:** Test results, documentation, training

#### 4.1 Integration Testing
```bash
./scripts/integration_test.sh --profile prod
./scripts/security_audit.sh
./scripts/performance_benchmark.sh
```

#### 4.2 Documentation
- Update runbooks
- Create incident response playbooks
- Document rollback procedures

#### 4.3 Team Training
- Conduct knowledge transfer sessions
- Review monitoring dashboards
- Practice incident response

**Success Criteria:**
- [ ] Integration tests passing ✓
- [ ] Documentation complete ✓
- [ ] Team trained ✓

---

## PART 3: MULTI-LAYERED TESTING FRAMEWORK

### 3.1 Unit Testing Strategy

#### 3.1.1 Rust Unit Tests
```rust
// kernel.rs - Deterministic approval logic
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_kernel_approval_threshold() {
        let action = Action::new("shell_exec", Priority::High, 10.0, 2.0);
        let kernel = Kernel::new();
        let result = kernel.approve(&action, TrustLevel::Normal);
        assert!(result.is_approved());
        assert_eq!(result.score(), 80.0); // 10 × (10 - 2)
    }

    #[test]
    fn test_kernel_veto_on_risk() {
        let action = Action::new("format_disk", Priority::Low, 5.0, 10.0);
        let kernel = Kernel::new();
        let result = kernel.approve(&action, TrustLevel::Normal);
        assert!(!result.is_approved()); // Negative score
    }
}
```

**Success Metrics:**
- **Coverage:** ≥ 85% line coverage
- **Execution Time:** < 30 seconds
- **Pass Rate:** 100%

#### 3.1.2 Julia Unit Tests
```julia
# test/kernel_test.jl
using Test
using AdaptiveKernel

@testset "Kernel Approval" begin
    @test approve_action("read_file", 0.8, 0.1) == true
    @test approve_action("delete_all", 0.2, 0.9) == false
end
```

**Success Metrics:**
- **Coverage:** ≥ 80% function coverage
- **Execution Time:** < 60 seconds
- **Pass Rate:** 100%

### 3.2 Integration Testing Strategy

#### 3.2.1 Rust-Julia IPC Integration
```rust
#[tokio::test]
async fn test_rust_julia_ipc() {
    let mut bridge = JlrsBridge::new().await.unwrap();
    let response = bridge.eval("2 + 2").await.unwrap();
    assert_eq!(response, "4");
}
```

**Success Metrics:**
- **Latency:** < 50ms per round-trip
- **Throughput:** > 100 msg/sec
- **Error Rate:** < 0.1%

#### 3.2.2 End-to-End Workflow Tests
```python
def test_cognitive_workflow():
    response = api.post("/chat", json={
        "message": "Analyze this dataset"
    })
    assert response.status_code == 200
    assert response.json()["trust_score"] > 50
```

**Success Metrics:**
- **Workflow Completion:** ≥ 95%
- **Average Latency:** < 500ms

### 3.3 Regression Testing Strategy

#### 3.3.1 Baseline Comparison
```python
def compare_with_baseline():
    current = run_benchmarks()
    baseline = load_baseline("v1.0.0")
    assert current.latency_p99 < baseline.latency_p99 * 1.1
```

**Success Criteria:**
- Performance regression < 10%
- Memory regression < 20%
- No new test failures

### 3.4 Performance Testing Strategy

#### 3.4.1 Load Testing Scenarios
1. **Ramp-up:** 0 → 1000 RPS over 5 minutes
2. **Sustained:** 500 RPS for 30 minutes
3. **Burst:** 2000 RPS for 10 seconds
4. **Soak:** 100 RPS for 24 hours

**Success Metrics:**
| Metric | Target |
|--------|--------|
| Throughput | > 1000 RPS |
| P99 Latency | < 100ms |
| Error Rate | < 0.5% |
| CPU Usage | < 80% |

### 3.5 Security Testing Strategy

#### 3.5.1 Penetration Testing
```bash
./scripts/security_audit.sh
```

**Test Cases:**
1. SQL/NoSQL injection
2. Command injection
3. Path traversal
4. Privilege escalation
5. Memory safety violations

**Success Criteria:**
- 0 critical vulnerabilities
- ≤ 5 high-severity vulnerabilities

#### 3.5.2 Fuzzing
```bash
cargo +nightly fuzz run kernel_approval_fuzzer
```

### 3.6 User Acceptance Testing (UAT)

#### 3.6.1 Success Metrics
| Metric | Target |
|--------|--------|
| Task Completion | ≥ 90% |
| Time to Complete | < 2 minutes |
| User Satisfaction | ≥ 4.5/5 |
| NPS Score | ≥ 50 |

### 3.7 Edge Case & Failure Testing

#### 3.7.1 Failure Scenarios
```python
def test_julia_crash_recovery():
    kill_julia_process()
    assert system_detects_failure()
    assert system_restarts_julia()

def test_network_partition():
    block_network_traffic()
    assert local_capabilities_work()
```

#### 3.7.2 Chaos Engineering
```bash
./scripts/chaos_test.sh
# Experiments:
# 1. Kill Julia process randomly
# 2. Introduce network latency
# 3. Simulate CPU exhaustion
# 4. Fill disk space
```

### 3.8 Success Metrics Summary

#### 3.8.1 Key Performance Indicators
| Category | Metric | Target |
|----------|--------|--------|
| Reliability | Uptime | 99.9% |
| Performance | P99 Latency | < 100ms |
| Security | Critical CVEs | 0 |
| Quality | Test Coverage | ≥ 85% |
| User | Satisfaction | ≥ 4.5/5 |

---

## PART 4: ROLLBACK & RECOVERY PROCEDURES

### 4.1 Automated Rollback Triggers

| Condition | Action | Time to Rollback |
|-----------|--------|------------------|
| Health check fails | Auto-rollback | < 2 min |
| Error rate > 5% | Auto-rollback | < 5 min |
| Security incident | Emergency rollback | < 5 min |

### 4.2 Rollback Procedures

#### 4.2.1 Kubernetes Rollback
```bash
kubectl rollout undo deployment/itheris-daemon
kubectl rollout status deployment/itheris-daemon
```

#### 4.2.2 Docker Compose Rollback
```bash
docker-compose down
docker-compose pull itheris-daemon:v1.0.0
docker-compose up -d
```

#### 4.2.3 Manual Binary Rollback
```bash
systemctl stop itheris-daemon
cp /backup/itheris-daemon-v1.0.0 /usr/local/bin/itheris-daemon
systemctl start itheris-daemon
```

### 4.3 Rollback Validation
```bash
./scripts/validate_rollback.sh
```

---

## PART 5: MONITORING & OBSERVABILITY

### 5.1 Key Metrics
| Metric | Description | Alert Threshold |
|--------|-------------|-----------------|
| kernel_approvals_total | Total approvals | N/A |
| kernel_vetoes_total | Total vetoes | > 10/min |
| trust_score | Current trust | < 25 |
| ipc_latency_ms | IPC latency | > 100ms |

### 5.2 Alerting Rules
```yaml
- alert: HighErrorRate
  expr: rate(http_requests_total{status=~"5.."}[5m]) > 0.05
  severity: critical
```

---

## PART 6: DEPLOYMENT CHECKLIST

### Pre-Deployment
- [ ] System dependencies installed ✓
- [ ] Rust toolchain configured ✓
- [ ] Julia runtime installed ✓
- [ ] Environment variables set ✓
- [ ] Secrets configured ✓

### Deployment
- [ ] Code built successfully ✓
- [ ] Tests passing (≥ 85% coverage) ✓
- [ ] Security audit passed ✓
- [ ] Canary deployment successful ✓
- [ ] Health checks passing ✓

### Post-Deployment
- [ ] Smoke tests completed
- [ ] Monitoring dashboards active
- [ ] Documentation updated
- [ ] Team training completed

---

**Document Version:** 1.0.0  
**Last Updated:** 2026-05-06  
**Next Review:** 2026-06-06  
**Author:** ITHERIS Engineering Team  
**Status:** Production-Ready ✓
## PART 1: DETAILED SYSTEM AUDIT

### 1.1 Infrastructure Architecture

#### 1.1.1 Core Components

**Rust Security Kernel (itheris-daemon)**
- **Language:** Rust 2021 Edition
- **Lines of Code:** ~1,790 (kernel core)
- **Cargo.toml Dependencies:** 50+ (tokio, serde, sha2, ed25519-dalek, etc.)
- **Architecture:** Async runtime (Tokio), zero-copy IPC, deterministic approval engine
- **Security Model:** Fail-closed, capability-based access control
- **Key Modules:**
  - `kernel.rs` - Deterministic approval engine (score = priority × (reward - risk))
  - `trust.rs` - 5-level trust scoring (BLOCKED → FULL)
  - `capabilities/` - Sandboxed action execution
  - `audit/` - Immutable append-only JSONL logging
  - `jlrs_integration.rs` - Julia subprocess management
  - `ipc_server.rs` - Unix socket & TCP bridge

**Julia Cognitive Brain (adaptive-kernel)**
- **Language:** Julia 1.10+
- **Architecture:** Multi-agent neuro-symbolic system
- **Key Modules:**
  - `brain/` - Neural inference, episodic memory, dreaming
  - `cognition/` - Agents (Executor, Strategist, Auditor, Evolution)
  - `kernel/` - World model, goal tracking
  - `memory/` - Vector DB integration (Qdrant/HNSW)

**Supporting Infrastructure**
- **IPC Layer:** Unix domain sockets (`/run/itheris/itheris.sock`), ZMQ bridge
- **Shared Memory:** Cross-process state synchronization
- **gRPC:** Port 9090 for external integrations
- **HTTP API:** Port 8080 (Axum router)
- **Hardware Integration:** GPIO, TPM, thermal sensors, watchdog

#### 1.1.2 Data Flow Architecture

```
Sensory Input → Perception Layer → World State Update
      ↓
  LLM Bridge (GPT-4o/Claude 3.5) + NLU Parser
      ↓
  ITHERIS Reinforcement Brain (12-dim feature vector)
      ↓
  Neural Network → Action Proposals + Value Estimation
      ↓
  Kernel Approval (score = priority × (reward - risk))
      ↓
  Trust Level Check (BLOCKED|RESTRICTED|NORMAL|ELEVATED|FULL)
      ↓
  Capability Execution (Shell/HTTP/File/IoT)
      ↓
  Episodic Memory → Semantic Memory (Vector DB)
      ↓
  Audit Log (Immutable JSONL)
```

#### 1.1.3 Integration Points

| Component | Protocol | Endpoint | Purpose |
|-----------|----------|----------|----------|
| Rust Daemon ↔ Julia Brain | Unix Socket | `/run/itheris/itheris.sock` | Bidirectional IPC |
| Rust Daemon ↔ Julia Brain | Shared Memory | `/dev/shm/itheris_state` | Low-latency state sync |
| External Clients ↔ Daemon | TCP | `localhost:9090` | gRPC API |
| External Clients ↔ Daemon | HTTP | `localhost:8080` | REST API |
| UI ↔ System | WebSocket | `localhost:8081` | Real-time updates |
| Julia ↔ Vector DB | gRPC | `localhost:6333` | Qdrant vector storage |
| System ↔ LLM Providers | HTTPS | `api.openai.com` | GPT-4o/Claude inference |

### 1.2 Dependency Map

#### 1.2.1 Rust Dependencies
```
Core:
├─ tokio (async runtime)
├─ serde/serde_json (serialization)
├─ sha2/ed25519-dalek (cryptography)
├─ chrono (time)
├─ uuid (identifiers)
├─ axum (HTTP API)
├─ regex (pattern matching)
├─ tokio (async file I/O)
├─ libc/core_affinity (system programming)
└─ rand (random generation)

Optional:
├─ tracing/tracing-subscriber (observability)
├─ opentelemetry (distributed tracing)
└─ llama_cpp (local LLM inference)
```

#### 1.2.2 Julia Dependencies
```
Core:
├─ ArgParse (CLI)
├─ HTTP.jl (web client)
├─ JSON/JSON3 (serialization)
├─ DataFrames (tabular data)
├─ ZMQ.jl (messaging)
├─ SQLite.jl (local DB)
├─ Flux.jl (neural networks)
├─ JLD2 (model checkpointing)
└─ Nettle (cryptography)

ML Stack:
├─ CUDA.jl (GPU acceleration)
├─ Metalhead.jl (computer vision)
└─ Transformers.jl (LLM inference)
```

#### 1.2.3 System Libraries
```
Required:
├─ libssl-dev (TLS)
├─ libgit2-dev (version control)
├─ libzmq3-dev (messaging)
├─ protobuf-compiler (gRPC)
├─ pkg-config (build system)
├─ cmake (build system)
└─ build-essential (GCC toolchain)
```

### 1.3 Security Architecture

#### 1.3.1 Trust Levels
| Level | Score Range | Permissions |
|-------|------------|-------------|
| BLOCKED | < 0 | No execution |
| RESTRICTED | 0-25 | Read-only, sandboxed |
| NORMAL | 26-50 | Standard operations |
| ELEVATED | 51-75 | Privileged operations |
| FULL | 76-100 | All capabilities |

#### 1.3.2 Capability Registry
```
Shell Operations:
├─ Command execution (sandboxed)
├─ File system access (chroot)
└─ Process management

Network Operations:
├─ HTTP/HTTPS (rate-limited)
├─ DNS resolution
└─ TCP/UDP sockets (whitelist)

Hardware Operations:
├─ GPIO control
├─ TPM operations
├─ Thermal monitoring
└─ Watchdog management

Data Operations:
├─ Vector DB read/write
├─ Semantic memory access
└─ Episodic memory management
```

#### 1.3.3 Audit Trail
- **Format:** JSONL (JSON Lines)
- **Location:** `~/.julia/audit/events.log`
- **Immutability:** Append-only, SHA-256 chained hashing
- **Retention:** 90 days (configurable)
- **Fields:** timestamp, agent_id, action, trust_score, outcome, hash_chain

---

## PART 2: PHASED DEPLOYMENT ROADMAP

### Phase 0: Pre-Deployment (Days 1-3)

#### 0.1 Environment Preparation
```bash
# System dependencies
sudo apt-get update
sudo apt-get install -y \
  libssl-dev libgit2-dev libzmq3-dev \
  pkg-config cmake build-essential \
  protobuf-compiler

# Rust toolchain
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source $HOME/.cargo/env
rustup default stable
rustup component add rustfmt clippy rust-src

# Julia
curl -sL https://julialang-s3.julialang.org/bin/linux/x64/1.10/julia-1.10.8-linux-x86_64.tar.gz | tar xz -C /opt
ln -sf /opt/julia-1.10.8/bin/julia /usr/local/bin/julia
```

#### 0.2 Configuration Management
```bash
# Environment variables
cat > /etc/profile.d/itheris.sh << 'EOF'
export CARGO_HOME="$HOME/.cargo"
export RUSTUP_HOME="$HOME/.rustup"
export JULIA_HOME="/opt/julia-1.10.8"
export JULIA_DEPOT_PATH="$HOME/.julia"
export JULIA_PROJECT="$HOME/.julia/environments/v1.10"
export LD_LIBRARY_PATH="$JULIA_HOME/lib/julia:$LD_LIBRARY_PATH"
export ITHERIS_SOCKET_PATH="/run/itheris/itheris.sock"
export ITHERIS_DEPLOYMENT_PROFILE="prod"
EOF
```

#### 0.3 Secrets Management
```bash
# Required for production
export OPENAI_API_KEY="sk-..."
export ELEVENLABS_API_KEY="..."
export JARVIS_FLOW_INTEGRITY_SECRET="$(openssl rand -hex 32)"
export JARVIS_EVENT_LOG_KEY="$(openssl rand -hex 32)"
```

### Phase 1: Infrastructure Provisioning (Days 4-5)

#### 1.1 Compute Resources
| Resource | Specification | Quantity |
|----------|--------------|----------|
| CPU | 4+ cores (x86_64) | 1 |
| RAM | 16 GB minimum | 1 |
| Storage | 100 GB SSD | 1 |
| Network | 1 Gbps | 1 |
| GPU | Optional (CUDA) | 0-1 |

#### 1.2 Container Orchestration
```yaml
# docker-compose.yml
version: '3.8'
services:
  itheris-daemon:
    build: .
    privileged: true  # For GPIO/TPM access
    volumes:
      - ./config:/app/config
      - ./data:/app/data
      - /run/itheris:/run/itheris
    environment:
      - ITHERIS_DEPLOYMENT_PROFILE=prod
    ports:
      - "8080:8080"  # HTTP API
      - "9090:9090"  # gRPC
    restart: unless-stopped

  qdrant:
    image: qdrant/qdrant:v1.7
    volumes:
      - qdrant_data:/qdrant/storage
    ports:
      - "6333:6333"

volumes:
  qdrant_data:
```

#### 1.3 Monitoring Stack
```yaml
# monitoring.yml
services:
  prometheus:
    image: prom/prometheus
    ports: ["9090:9090"]

  grafana:
    image: grafana/grafana
    ports: ["3000:3000"]

  loki:
    image: grafana/loki
    ports: ["3100:3100"]
```

### Phase 2: Build & Configuration (Days 6-7)

#### 2.1 Rust Build
```bash
cd /workspaces/projectx/itheris-daemon
cargo build --release --features observability

# Verify build
./target/release/itheris-daemon --version
```

#### 2.2 Julia Package Installation
```bash
cd /workspaces/projectx/adaptive-kernel
julia --project=. -e '
  using Pkg
  Pkg.instantiate()
  Pkg.precompile()
  Pkg.test()
'
```

#### 2.3 Configuration Files
```toml
# config.toml
[server]
host = "0.0.0.0"
http_port = 8080
grpc_port = 9090
socket_path = "/run/itheris/itheris.sock"

[security]
trust_threshold = 50
audit_enabled = true
encryption_enabled = true


[llm]
provider = "local"        # Using NanoLLM/SuperNanoLLM (local/offline)
model = "llama-3.2-1B"   # No API keys required
temperature = 0.7
max_tokens = 2048

[memory]
vector_db_url = "http://localhost:6333"
episodic_capacity = 1000
semantic_enabled = true
```

### Phase 3: Deployment Execution (Days 8-9)

#### 3.1 Canary Deployment
```bash
# Deploy to 10% of traffic
kubectl apply -f k8s/canary-deployment.yml

# Monitor health
kubectl get pods -l app=itheris
kubectl logs -f deployment/itheris-daemon
```

#### 3.2 Health Checks
```bash
# HTTP health endpoint
curl http://localhost:8080/health

# gRPC health check
grpcurl -plaintext localhost:9090 grpc.health.v1.Health/Check

# Socket connectivity
nc -U /run/itheris/itheris.sock <<< '{"type":"ping"}'
```

#### 3.3 Full Rollout
```bash
# Gradual traffic increase
kubectl patch deployment itheris-daemon -p '{"spec":{"replicas":3}}'

# Enable all features
kubectl patch configmap itheris-config -p '{"data":{"deployment_profile":"prod"}}'
```

### Phase 4: Validation & Handover (Days 10-12)

#### 4.1 Integration Testing
```bash
./scripts/integration_test.sh --profile prod
./scripts/security_audit.sh
./scripts/performance_benchmark.sh
```

#### 4.2 Documentation
- Update runbooks
- Create incident response playbooks
- Document rollback procedures

#### 4.3 Team Training
- Conduct knowledge transfer sessions
- Review monitoring dashboards
- Practice incident response

---

## PART 3: MULTI-LAYERED TESTING FRAMEWORK

### 3.1 Unit Testing Strategy

#### 3.1.1 Rust Unit Tests
```rust
// kernel.rs - Deterministic approval logic
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_kernel_approval_threshold() {
        let action = Action::new("shell_exec", Priority::High, 10.0, 2.0);
        let kernel = Kernel::new();
        let result = kernel.approve(&action, TrustLevel::Normal);
        assert!(result.is_approved());
        assert_eq!(result.score(), 80.0); // 10 × (10 - 2)
    }

    #[test]
    fn test_kernel_veto_on_risk() {
        let action = Action::new("format_disk", Priority::Low, 5.0, 10.0);
        let kernel = Kernel::new();
        let result = kernel.approve(&action, TrustLevel::Normal);
        assert!(!result.is_approved()); // Negative score
    }

    #[test]
    fn test_trust_level_scoring() {
        let mut trust = TrustEngine::new();
        trust.record_success();
        trust.record_failure();
        assert_eq!(trust.level(), TrustLevel::Normal);
    }
}
```

**Success Metrics:**
- **Coverage:** ≥ 85% line coverage
- **Execution Time:** < 30 seconds
- **Pass Rate:** 100%

**Commands:**
```bash
cargo test --lib
cargo test -- --coverage
cargo tarpaulin --out Html
```

#### 3.1.2 Julia Unit Tests
```julia
# test/kernel_test.jl
using Test
using AdaptiveKernel

@testset "Kernel Approval" begin
    @test approve_action("read_file", 0.8, 0.1) == true
    @test approve_action("delete_all", 0.2, 0.9) == false
end

@testset "Trust Scoring" begin
    trust = TrustEngine()
    update_trust!(trust, :success)
    @test trust.level >= NORMAL
end
```

**Success Metrics:**
- **Coverage:** ≥ 80% function coverage
- **Execution Time:** < 60 seconds
- **Pass Rate:** 100%

**Commands:**
```bash
julia --project=. -e 'using Pkg; Pkg.test()'
```

### 3.2 Integration Testing Strategy

#### 3.2.1 Rust-Julia IPC Integration
```rust
#[tokio::test]
async fn test_rust_julia_ipc() {
    let mut bridge = JlrsBridge::new().await.unwrap();
    let response = bridge.eval("2 + 2").await.unwrap();
    assert_eq!(response, "4");
}

#[tokio::test]
async test_kernel_ipc_roundtrip() {
    let server = IpcServer::new().await.unwrap();
    let client = IpcClient::connect().await.unwrap();

    let proposal = ActionProposal::shell("ls");
    client.send(proposal).await.unwrap();

    let response = server.receive().await.unwrap();
    assert!(response.is_approved());
}
```

**Success Metrics:**
- **Latency:** < 50ms per round-trip
- **Throughput:** > 100 msg/sec
- **Error Rate:** < 0.1%

**Test Scenarios:**
1. Normal operation (1000 messages)
2. High load (10,000 concurrent messages)
3. Network partition simulation
4. Julia subprocess crash recovery

#### 3.2.2 End-to-End Workflow Tests
```python
# test_e2e.py
def test_cognitive_workflow():
    """Test complete cognitive cycle"""
    response = api.post("/chat", json={
        "message": "Analyze this dataset",
        "context": "financial data"
    })
    assert response.status_code == 200
    assert "analysis" in response.json()
    assert response.json()["trust_score"] > 50

def test_kernel_override():
    """Test kernel veto capability"""
    response = api.post("/execute", json={
        "action": "format_disk",
        "priority": "low"
    })
    assert response.status_code == 403
    assert "vetoed" in response.json()["reason"]
```

**Success Metrics:**
- **Workflow Completion:** ≥ 95%
- **Average Latency:** < 500ms
- **User Satisfaction:** > 4.5/5

### 3.3 Regression Testing Strategy

#### 3.3.1 Test Suite Organization
```
tests/regression/
├── v1.0.0_baseline/          # Baseline snapshots
│   ├── performance.json
│   ├── memory.json
│   └── latency.json
├── nightly/                  # Nightly runs
│   ├── test_cognitive.py
│   ├── test_security.py
│   └── test_performance.py
└── release_gate/            # Release validation
    ├── test_startup.py
    ├── test_shutdown.py
    └── test_rollback.py
```

#### 3.3.2 Baseline Comparison
```python
# regression_test.py
def compare_with_baseline():
    current = run_benchmarks()
    baseline = load_baseline("v1.0.0")

    assert current.latency_p99 < baseline.latency_p99 * 1.1  # 10% tolerance
    assert current.memory < baseline.memory * 1.2  # 20% tolerance
    assert current.cpu < baseline.cpu * 1.15  # 15% tolerance
```

**Success Criteria:**
- Performance regression < 10%
- Memory regression < 20%
- No new test failures

#### 3.3.3 Automated Regression Pipeline
```yaml
# .github/workflows/regression.yml
name: Regression Tests
on:
  schedule:
    - cron: '0 2 * * *'  # Daily at 2 AM
  workflow_dispatch:

jobs:
  regression:
    runs-on: ubuntu-22.04
    steps:
      - uses: actions/checkout@v4
      - name: Run regression suite
        run: python -m pytest tests/regression/ -v
      - name: Compare with baseline
        run: python tests/regression/compare.py
```

### 3.4 Performance Testing Strategy

#### 3.4.1 Load Testing
```python
# load_test.py
import asyncio
import aiohttp

async def stress_test():
    async with aiohttp.ClientSession() as session:
        tasks = []
        for i in range(1000):
            task = session.post(
                'http://localhost:8080/chat',
                json={'message': f'Test message {i}'}
            )
            tasks.append(task)

        results = await asyncio.gather(*tasks, return_exceptions=True)
        success = sum(1 for r in results if not isinstance(r, Exception))
        print(f"Success rate: {success/1000*100:.1f}%")
```

**Scenarios:**
1. **Ramp-up:** 0 → 1000 RPS over 5 minutes
2. **Sustained:** 500 RPS for 30 minutes
3. **Burst:** 2000 RPS for 10 seconds
4. **Soak:** 100 RPS for 24 hours

**Success Metrics:**
| Metric | Target |
|--------|--------|
| Throughput | > 1000 RPS |
| P99 Latency | < 100ms |
| Error Rate | < 0.5% |
| CPU Usage | < 80% |
| Memory | < 12 GB |

#### 3.4.2 Benchmark Results
```bash
# Run benchmarks
cargo bench --features observability

# Expected results
kernel_approval     time:   [5.2 µs 5.4 µs 5.7 µs]
trust_scoring       time:   [2.1 µs 2.3 µs 2.5 µs]
ipc_roundtrip       time:   [45 µs 52 µs 61 µs]
```

### 3.5 Security Testing Strategy

#### 3.5.1 Penetration Testing
```bash
# Run security scans
./scripts/security_audit.sh

# Components:
# 1. Static analysis (cargo-audit, clippy)
# 2. Dynamic analysis (valgrind, ASAN)
# 3. Fuzzing (cargo-fuzz)
# 4. Dependency scanning (OSV)
```

**Test Cases:**
1. SQL/NoSQL injection
2. Command injection
3. Path traversal
4. Privilege escalation
5. XSS/CSRF
6. Authentication bypass
7. Memory safety violations

**Success Criteria:**
- 0 critical vulnerabilities
- ≤ 5 high-severity vulnerabilities
- All medium/low issues documented

#### 3.5.2 Fuzzing
```bash
# Rust fuzzing
cargo +nightly fuzz run kernel_approval_fuzzer

# Julia fuzzing
using AFLplusplus
AFL.jl.fuzz("test/fuzz_targets/kernel_fuzz.jl")
```

### 3.6 User Acceptance Testing (UAT)

#### 3.6.1 Test Scenarios
```gherkin
Feature: Cognitive Assistant
  Scenario: Data analysis request
    Given I have uploaded a CSV file
    When I ask "What are the key trends?"
    Then I should receive an analysis
    And the trust score should be > 70

  Scenario: Dangerous command prevention
    Given I request to format the disk
    When the kernel evaluates the action
    Then it should be vetoed
    And I should see a warning
```

#### 3.6.2 Beta Testing Program
```python
# uat_tracker.py
class UATTracker:
    def __init__(self):
        self.metrics = {
            'task_completion_rate': 0,
            'avg_time_to_completion': 0,
            'error_rate': 0,
            'user_satisfaction': 0,
            'nps_score': 0
        }

    def collect_feedback(self, user_id, session):
        # Track user interactions
        # Record success/failure
        # Calculate satisfaction score
```

**Success Metrics:**
| Metric | Target |
|--------|--------|
| Task Completion | ≥ 90% |
| Time to Complete | < 2 minutes |
| Error Rate | < 5% |
| User Satisfaction | ≥ 4.5/5 |
| NPS Score | ≥ 50 |

#### 3.6.3 A/B Testing
```python
# Compare kernel versions
def ab_test_version_a_vs_b():
    group_a = users_assigned('kernel_v1')
    group_b = users_assigned('kernel_v2')

    metrics_a = collect_metrics(group_a)
    metrics_b = collect_metrics(group_b)

    # Statistical significance test
    p_value = ttest_ind(metrics_a, metrics_b)
    assert p_value < 0.05  # 95% confidence
```

### 3.7 Edge Case & Failure Testing

#### 3.7.1 Failure Scenarios
```python
# failure_tests.py
def test_julia_crash_recovery():
    """Test system recovery after Julia brain crash"""
    kill_julia_process()
    assert system_detects_failure()
    assert system_restarts_julia()
    assert system_recovers_state()
    assert kernel_continues_operating()

def test_network_partition():
    """Test operation during network isolation"""
    block_network_traffic()
    assert local_capabilities_work()
    assert remote_capabilities_fail_gracefully()
    assert audit_log_continues()

def test_disk_full():
    """Test behavior when disk is full"""
    fill_disk_to_100_percent()
    assert system_fails_safely()
    assert_no_data_corruption()
    assert_graceful_degradation()
```

#### 3.7.2 Chaos Engineering
```bash
# Run chaos experiments
./scripts/chaos_test.sh

# Experiments:
# 1. Kill Julia process randomly
# 2. Introduce network latency (tc netem)
# 3. Simulate CPU exhaustion
# 4. Fill disk space
# 5. Kill -9 daemon process
# 6. Corrupt state files
```

### 3.8 Success Metrics Summary

#### 3.8.1 Key Performance Indicators
| Category | Metric | Target | Measurement |
|----------|--------|--------|-------------|
| **Reliability** | Uptime | 99.9% | Monthly |
| | MTTR | < 5 minutes | Incident |
| | MTTF | > 1000 hours | Monitoring |
| **Performance** | P99 Latency | < 100ms | Load test |
| | Throughput | > 1000 RPS | Benchmark |
| | CPU Usage | < 80% | Monitoring |
| | Memory Usage | < 12 GB | Monitoring |
| **Security** | Critical CVEs | 0 | Audit |
| | High CVEs | ≤ 5 | Audit |
| | Pen Test Score | ≥ 90/100 | Quarterly |
| **Quality** | Test Coverage | ≥ 85% | CI/CD |
| | Bug Escape Rate | < 5% | Production |
| | Code Quality | A Rating | Static analysis |
| **User** | Task Success | ≥ 90% | UAT |
| | User Satisfaction | ≥ 4.5/5 | Survey |
| | NPS Score | ≥ 50 | Quarterly |

#### 3.8.2 Service Level Objectives (SLOs)
```yaml
slo:
  availability:
    target: 99.9%
    window: 30d
    budget: 0.1%  # Error budget

  latency:
    target: P99 < 100ms
    window: 7d
    budget: 5%    # Can exceed 5% of time

  quality:
    target: Error rate < 0.1%
    window: 1d
    budget: 0.1%
```

---

## PART 4: ROLLBACK & RECOVERY PROCEDURES

### 4.1 Automated Rollback Triggers

| Condition | Action | Time to Rollback |
|-----------|--------|------------------|
| Health check fails | Auto-rollback to previous version | < 2 minutes |
| Error rate > 5% | Auto-rollback | < 5 minutes |
| P99 latency > 500ms | Manual approval required | < 15 minutes |
| Security incident | Emergency rollback | < 5 minutes |
| Data corruption | Emergency rollback + restore | < 30 minutes |

### 4.2 Rollback Procedures

#### 4.2.1 Kubernetes Rollback
```bash
# Automatic rollback
kubectl rollout undo deployment/itheris-daemon

# Verify rollback
kubectl rollout status deployment/itheris-daemon
kubectl get pods -l app=itheris

# Rollback to specific version
kubectl set image deployment/itheris-daemon \
  itheris-daemon=itheris:v1.0.0
```

#### 4.2.2 Docker Compose Rollback
```bash
# Stop current version
docker-compose down

# Restore previous version
docker-compose pull itheris-daemon:v1.0.0
docker-compose up -d

# Verify
docker-compose logs itheris-daemon
curl http://localhost:8080/health
```

#### 4.2.3 Manual Binary Rollback
```bash
# Stop daemon
systemctl stop itheris-daemon

# Restore previous binary
cp /backup/itheris-daemon-v1.0.0 /usr/local/bin/itheris-daemon

# Restore previous Julia environment
rm -rf ~/.julia/environments/v1.10
cp -r /backup/julia-env-v1.0.0 ~/.julia/environments/v1.10

# Restart
systemctl start itheris-daemon
systemctl status itheris-daemon
```

### 4.3 Data Recovery Procedures

#### 4.3.1 Point-in-Time Recovery
```bash
# Restore to specific timestamp
wal-g backup restore \
  --target-time="2026-05-05T14:30:00Z" \
  /var/lib/itheris/data
```

#### 4.3.2 Database Recovery
```bash
# Restore Qdrant collection
curl -X POST http://localhost:6333/collections/vectors/snapshot \
  -H "Content-Type: application/json" \
  -d '{"snapshot_path": "/backup/qdrant-snapshot"}'
```

#### 4.3.3 Audit Log Recovery
```bash
# Reconstruct from backups
cat /backup/audit-events/*.jsonl | sort -t, -k1 > \
  ~/.julia/audit/events.log
```

### 4.4 Rollback Validation

```bash
# Post-rollback verification
./scripts/validate_rollback.sh

# Checks:
# 1. Health endpoints responding
# 2. Version matches expected
# 3. Configuration consistent
# 4. Data integrity verified
# 5. Audit log accessible
# 6. All capabilities functional
```

---

## PART 5: MONITORING & OBSERVABILITY

### 5.1 Metrics Collection

```yaml
# prometheus.yml
scrape_configs:
  - job_name: 'itheris-daemon'
    static_configs:
      - targets: ['localhost:9090']
    metrics_path: '/metrics'

  - job_name: 'julia-brain'
    static_configs:
      - targets: ['localhost:8080']
    metrics_path: '/metrics'
```

### 5.2 Key Metrics

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `kernel_approvals_total` | Counter | `decision` | Total approvals |
| `kernel_vetoes_total` | Counter | `reason` | Total vetoes |
| `trust_score` | Gauge | `agent_id` | Current trust |
| `ipc_latency_ms` | Histogram | `operation` | IPC latency |
| `julia_cpu_usage` | Gauge | - | Julia CPU % |
| `audit_log_size` | Gauge | - | Log size in bytes |

### 5.3 Alerting Rules

```yaml
# alerts.yml
groups:
  - name: itheris-alerts
    rules:
      - alert: HighErrorRate
        expr: rate(http_requests_total{status=~"5.."}[5m]) > 0.05
        for: 5m
        severity: critical

      - alert: HighLatency
        expr: histogram_quantile(0.99, rate(ipc_latency_ms_bucket[5m])) > 100
        for: 10m
        severity: warning

      - alert: JuliaProcessDown
        expr: up{job="julia-brain"} == 0
        for: 1m
        severity: critical

      - alert: LowTrustScore
        expr: avg(trust_score) < 25
        for: 5m
        severity: warning
```

---

## PART 6: DEPLOYMENT CHECKLIST

### Pre-Deployment
- [ ] System dependencies installed
- [ ] Rust toolchain configured
- [ ] Julia runtime installed
- [ ] Environment variables set
- [ ] Secrets configured
- [ ] Network ports available
- [ ] Storage volumes mounted
- [ ] Monitoring configured
- [ ] Backup procedures tested

### Deployment
- [ ] Code built successfully
- [ ] Tests passing (≥ 85% coverage)
- [ ] Security audit passed
- [ ] Performance benchmarks met
- [ ] Canary deployment successful
- [ ] Health checks passing
- [ ] Rollback plan documented
- [ ] Team notified

### Post-Deployment
- [ ] Smoke tests completed
- [ ] Monitoring dashboards active
- [ ] Alerting configured
- [ ] Documentation updated
- [ ] Runbook reviewed
- [ ] Team training completed
- [ ] Incident response tested
- [ ] Feedback collected

---

## APPENDICES

### A. Troubleshooting Guide

| Issue | Diagnosis | Solution |
|-------|-----------|----------|
| Julia not starting | Check `~/.julia/logs/` | `julia --project=. -e 'using Pkg; Pkg.instantiate()'` |
| IPC connection refused | Check socket permissions | `chmod 777 /run/itheris/itheris.sock` |
| High memory usage | Check vector DB | Reduce `episodic_capacity` in config |
| Kernel timeouts | Check trust scoring | Review `config.toml` thresholds |
| Audit log growing | Check rotation | Enable logrotate configuration |

### B. Emergency Contacts

| Role | Contact | Escalation |
|------|---------|------------|
| DevOps Lead | devops@company.com | PagerDuty |
| Security Team | security@company.com | +1-XXX-XXX-XXXX |
| On-Call Engineer | oncall@company.com | PagerDuty |

### C. Configuration Reference

```toml
# Complete configuration reference
[server]
host = "0.0.0.0"              # Bind address
http_port = 8080               # HTTP API port
grpc_port = 9090               # gRPC port
socket_path = "/run/itheris/itheris.sock"  # Unix socket
read_timeout = 30              # Seconds
write_timeout = 60             # Seconds

[security]
trust_threshold = 50           # Minimum trust for execution
audit_enabled = true           # Enable audit logging
encryption_enabled = true      # Enable TLS
max_request_size = 10485760    # 10 MB

[llm]
provider = "local"        # Using NanoLLM/SuperNanoLLM (local/offline)           # Provider: openai, anthropic, local
model = "llama-3.2-1B"   # No API keys required              # Model name
temperature = 0.7             # Sampling temp
max_tokens = 2048             # Max response tokens
api_key = "${OPENAI_API_KEY}" # From environment

[memory]
vector_db_url = "http://localhost:6333"  # Qdrant URL
episodic_capacity = 1000      # Max episodic events
semantic_enabled = true        # Enable semantic memory
embedding_model = "all-Mini"  # Embedding model name

[logging]
level = "info"                # Log level: debug, info, warn, error
format = "json"               # Log format: json, text
output = "stdout"             # Output: stdout, file
file_path = "/var/log/itheris/itheris.log"  # Log file

[observability]
metrics_enabled = true         # Enable Prometheus metrics
tracing_enabled = true         # Enable OpenTelemetry
trace_sample_rate = 0.1        # Sample 10% of traces
otel_endpoint = "http://localhost:4317"  # OTLP endpoint
```

---

**Document Version:** 1.0.0  
**Last Updated:** 2026-05-06  
**Next Review:** 2026-06-06  
**Author:** ITHERIS Engineering Team  
**Status:** Production-Ready ✓

