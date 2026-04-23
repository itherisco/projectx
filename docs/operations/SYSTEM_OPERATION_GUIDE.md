# ProjectX Jarvis / ITHERIS - System Operation Guide

> **System Status:** 🟢 PRODUCTION-READY (95/100) - Phase 1 Foundation Sprint COMPLETED
> **Version:** 1.2.0
> **Last Updated:** 2026-04-02

---

## Table of Contents

1. [System Overview](#1-system-overview)
2. [Prerequisites](#2-prerequisites)
3. [Configuration](#3-configuration)
4. [Build Instructions](#4-build-instructions)
5. [Runtime Procedures](#5-runtime-procedures)
6. [Troubleshooting](#6-troubleshooting)

---

## 1. System Overview

**ProjectX Jarvis** is a Neuro-Symbolic Autonomous System that combines high-level LLM reasoning with low-level deterministic safety through a cognitive architecture with neural decision-making, deterministic kernel sovereignty, and comprehensive security.

### Recent Updates (Phase 1 Foundation Sprint - April 2026)

✅ **COMPLETED:** 5-Step Foundation Sprint establishing core functionality:
- **Unix Socket IPC:** Fast JSON-RPC communication between Julia Cortex and Rust Warden
- **Warden Executor:** Secure command execution with safety vetos and timeout handling
- **Julia Connector:** `ItherisBridge.jl` with `call_warden()` function for IPC
- **Reasoning Gate:** Pre-execution security checks with configurable blacklist
- **Integration Test:** End-to-end verification of complete cognitive cycle

**System Readiness:** Core IPC infrastructure operational. Ready for Phase 2 Security Hardening.

### Architecture Summary

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                     PROJECT JARVIS ARCHITECTURE                              │
├─────────────────────────────────────────────────────────────────────────────┤
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │               CEREBRAL CORTEX (LLM Layer)                            │
│  │              LLMBridge (GPT-4o, Claude 3.5)                         │
│  └───────────────────────────┬────────────────────────────────────────────┘   │
│                              │                                              │
│                              ▼                                              │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                   ITHERIS REINFORCEMENT BRAIN                       │
│  │               12D Feature Vector → Neural Network → Actions        │
│  └───────────────────────────┬────────────────────────────────────────────┘   │
│                              │                                              │
│                              ▼                                              │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                    ADAPTIVE KERNEL (Safety Valve)                   │
│  │           score = priority × (reward − risk)                         │
│  │              TRUST_BLOCKED → TRUST_FULL                              │
│  └───────────────────────────┬────────────────────────────────────────────┘   │
│                              │                                              │
│                              ▼                                              │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                      SEMANTIC MEMORY                                 │
│  │                 Vector Store + RAG Engine                            │
│  └──────────────────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Key Components

| Component | Technology | Purpose |
|-----------|------------|---------|
| **ITHERIS Brain** | Julia/Flux | Neural decision making, action proposals |
| **Adaptive Kernel** | Julia | Deterministic safety validation, sovereignty |
| **Cerebral Cortex** | Julia | Natural language understanding |
| **Warden** | Rust | gRPC server, security layer |
| **TUI** | Rust | Terminal user interface |

---

## 2. Prerequisites

### 2.1 Required Software

#### Rust Toolchain
```bash
# Verify Rust installation
rustc --version
cargo --version

# Expected output: rustc 1.75.0+ and cargo 1.75.0+
```

If not installed, install via:
```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source "$HOME/.cargo/env"
```

#### Julia Runtime
```bash
# Verify Julia installation
julia --version

# Expected: Julia 1.8+ (recommended: 1.10.5)
```

If not installed:
```bash
# Download Julia 1.10.5
JULIA_VERSION="1.10.5"
ARCH=$(uname -m)
[ "$ARCH" = "x86_64" ] && JULIA_ARCH="x64" || JULIA_ARCH="aarch64"
JULIA_TAR="julia-$JULIA_VERSION-linux-$JULIA_ARCH.tar.gz"
JULIA_URL="https://julialang-s3.julialang.org/bin/linux/$JULIA_ARCH/$JULIA_VERSION/$JULIA_TAR"
curl -L -o "$JULIA_TAR" "$JULIA_URL"
tar -xzf "$JULIA_TAR" -C /opt
rm -f "$JULIA_TAR"

# Add to PATH
export PATH="/opt/julia-$JULIA_VERSION/bin:$PATH"
```

#### C Compiler (Required for proc-macro crates)
```bash
# Verify C compiler
cc --version  # or gcc --version
```

If not installed:
```bash
# Ubuntu/Debian
sudo apt-get install build-essential

# Fedora/RHEL
sudo dnf install gcc
```

#### System Dependencies
```bash
# Create required directories
sudo mkdir -p /run/itheris
sudo mkdir -p /dev/shm

# Create shared memory region for IPC (64MB)
sudo truncate -s 67108864 /dev/shm/itheris_ipc
sudo chmod 666 /dev/shm/itheris_ipc
```

### 2.2 Python Dependencies (for GUI)
```bash
# For gui/itheris_gui.py
pip install tkinter  # Usually included with Python
```

---

## 3. Configuration

### 3.1 Main Configuration File: `config.toml`

The primary configuration file is located at `./config.toml` in the project root. **Critical:** You must configure API keys before production use.

#### Required API Keys

```toml
# ============================================================================
# COMMUNICATION CONFIG (Ears/Mouth)
# ============================================================================

[communication]
stt_api_key = ""  # Your OpenAI API key for Whisper
tts_api_key = ""  # Your ElevenLabs API key
vlm_api_key = ""  # Your API key for Vision Language Model

# ============================================================================
# LLM CONFIG (Brain)
# ============================================================================

[llm]
provider = "openai"  # Options: :openai, :anthropic, :local
api_key = ""  # Your OpenAI API key
model = "gpt-4"  # Options: gpt-4, gpt-3.5-turbo, etc.
temperature = 0.7
max_tokens = 2000
```

#### Security Configuration (Critical)

```toml
[security]
# Fail-closed security model - block by default
fail_closed = true

# Require kernel approval for all actions
require_kernel_approval = true

# Minimum score threshold (0-100)
score_threshold = 70

# Kernel approval bypass is DISABLED - cannot be overridden
kernel_approval_bypass = false
kernel_approval_bypass_override = false

# Input sanitization
input_sanitizer_strict = true
prompt_injection_block = true
```

#### IPC Configuration

```toml
[ipc]
mode = "shared_memory"
shm_path = "/dev/shm/itheris_ipc"
shm_size = 67108864  # 64MB in bytes
native_ipc_enabled = true
fail_closed = true
```

### 3.2 Julia Environment

The adaptive-kernel uses its own Julia project. Dependencies are defined in `adaptive-kernel/Project.toml`:

```toml
[deps]
Dates = "ade2ca70-3891-5945-98fb-dc099432e06a"
Distributions = "31c24e10-a181-5473-b8eb-7969acd0382f"
Flux = "587475ba-b771-5e3-ad9e-33799f191a9c"
HTTP = "cd3eb016-35fb-5094-929b-558a96fad6f3"
JSON = "682c06a0-de6a-54ab-a142-c8b1cf79cde6"
JSON3 = "0f8b85d8-7281-11e9-16c2-39a750bddbf1"
Parameters = "d96e819e-fc66-5662-9728-84c9c7592b0a"
SHA = "ea8e919c-243c-51af-8825-aaa63cd721ce"
YAML = "ddb6d928-2868-570f-bddf-ab3f9cf99eb6"
```

### 3.3 Environment Variables

For custom IPC configuration:
```bash
export ITHERIS_SHM_PATH=/path/to/shm
export ITHERIS_SHM_SIZE=0x00100000
export ITHERIS_GRPC_HOST=127.0.0.1
export ITHERIS_GRPC_PORT=50051
export ITHERIS_LOG_LEVEL=info
export JULIA_PROJECT=./adaptive-kernel
export RUST_LOG=info
```

---

## 4. Build Instructions

### 4.1 Full System Build (Recommended)

The easiest way to build and start the full system:

```bash
# Navigate to project root
cd /home/badra/projectx-main

# Make scripts executable
chmod +x run_itheris.sh run_itheris_system.sh

# Run the system (builds and launches everything)
./run_itheris.sh
```

This script will:
1. Verify dependencies (Rust, Julia)
2. Build the itheris-daemon (Rust gRPC server)
3. Launch the daemon with proper environment

### 4.2 Manual Build Steps

#### Step 1: Build the Rust Daemon (Warden)

```bash
cd /home/badra/projectx-main/itheris-daemon
cargo build --release
```

The binary will be created at:
```
itheris-daemon/target/release/itheris-daemon
```

#### Step 2: Build the TUI (Optional)

```bash
cd /home/badra/projectx-main/tui
cargo build --release
```

The binary will be created at:
```
tui/target/release/itheris-tui
```

#### Step 3: Install Julia Dependencies

```bash
cd /home/badra/projectx-main/adaptive-kernel
julia --project=. -e 'using Pkg; Pkg.instantiate()'
```

This will download and precompile all Julia dependencies.

### 4.3 Building with Nix (Optional)

If using Nix for development environment:

```bash
cd /home/badra/projectx-main
nix-shell shell.nix --run "cargo build --release"
```

---

## 5. Runtime Procedures

### 5.1 Starting the Full System

#### Option A: Using the launcher script

```bash
cd /home/badra/projectx-main

# Start full system (gRPC server + TUI)
./run_itheris_system.sh start

# Or start in background
./run_itheris_system.sh server &
```

#### Option B: Manual start

```bash
# Terminal 1: Start the gRPC daemon
cd /home/badra/projectx-main/itheris-daemon
export RUST_LOG=info
export ITHERIS_GRPC_HOST=127.0.0.1
export ITHERIS_GRPC_PORT=50051
cargo run --release

# Terminal 2: Start the TUI (requires server running)
cd /home/badra/projectx-main/tui
cargo run --release
```

### 5.2 Running the Adaptive Kernel Only

The Julia-based cognitive kernel can run independently:

```bash
cd /home/badra/projectx-main/adaptive-kernel

# Basic run (20 cycles)
julia --project=. harness/run.jl --cycles 20

# With unsafe mode (allows high-risk actions - for testing only)
julia --project=. harness/run.jl --cycles 20 --unsafe

# Run kernel with native IPC validation
julia --project=. run_kernel.jl

# Minimal daemon mode
julia --project=. run.jl
```

### 5.3 Running Tests

#### Julia Tests

```bash
cd /home/badra/projectx-main/adaptive-kernel

# Unit tests - kernel core
julia --project=. -e 'include("tests/unit_kernel_test.jl")'

# Unit tests - capabilities
julia --project=. -e 'include("tests/unit_capability_test.jl")'

# Integration test (20-cycle simulation)
julia --project=. -e 'include("tests/integration_simulation_test.jl")'

# Full test suite
julia --project=. -e 'using Pkg; Pkg.test()'
```

#### Inspect Event Log

```bash
cd /home/badra/projectx-main/adaptive-kernel

# Default log file
julia --project=. tools/inspect_log.jl

# Custom log file
julia --project=. tools/inspect_log.jl my_events.log
```

### 5.4 Testing Foundation Sprint Functionality

After completing the Phase 1 Foundation Sprint, you can test the core IPC functionality:

#### Test IPC Communication
```bash
# Start the Rust daemon
cd /home/badra/projectx-main/itheris-daemon
cargo run --release &
sleep 2

# Test from Julia (should return directory listing)
cd /home/badra/projectx-main
julia -e '
include("adaptive-kernel/ipc/ItherisBridge.jl")
using .ItherisBridge
result = call_warden("ls -la /home/badra/projectx-main | head -5")
println("IPC Test Result: ", result)
'

# Test security veto (should be blocked)
julia -e '
include("adaptive-kernel/ipc/ItherisBridge.jl")
using .ItherisBridge
result = call_warden("rm -rf /")
println("Security Test Result: ", result)
'
```

#### Run Integration Test Script
```bash
cd /home/badra/projectx-main
julia integration_test.jl
```

### 5.5 Running as a System Service (Production)

#### Install systemd service

```bash
# Copy service file
sudo cp /home/badra/projectx-main/itheris.service /etc/systemd/system/
sudo cp /home/badra/projectx-main/itheris-daemon.service /etc/systemd/system/

# Reload systemd
sudo systemctl daemon-reload

# Enable on boot
sudo systemctl enable itheris
sudo systemctl enable itheris-daemon

# Start the service
sudo systemctl start itheris
```

#### Check service status

```bash
sudo systemctl status itheris
sudo journalctl -u itheris -f
```

### 5.5 System Shutdown

```bash
# If using the launcher script
./run_itheris_system.sh stop

# Manual shutdown - kill processes
pkill -f "itheris-daemon"  # Kill the daemon
pkill -f "itheris-tui"    # Kill the TUI
pkill -f "julia"          # Kill Julia processes (if needed)
```

---

## 6. Troubleshooting

### 6.1 Common Issues and Solutions

#### Rust Build Issues

| Error | Solution |
|-------|----------|
| `error: no matching package named proc-macro2` | Update Rust: `rustup update` |
| `error: linker 'cc' not found` | Install build tools: `sudo apt install build-essential` |
| `error: could not compile proc-macro-crates` | Ensure C compiler is available: `cc --version` |

#### Julia Issues

| Error | Solution |
|-------|----------|
| `ERROR: expected package` | Check Project.toml for typos; remove stdlib packages |
| `ArgumentError: Package not found` | Run `Pkg.instantiate()` first |
| `LoadError: could not load library "libjl"` | Ensure Julia 1.8+ is installed |

#### IPC/Shared Memory Issues

| Error | Solution |
|-------|----------|
| `[FAIL] Shared memory path does not exist!` | Create the shared memory region: `sudo truncate -s 67108864 /dev/shm/itheris_ipc && sudo chmod 666 /dev/shm/itheris_ipc` |
| `KERNEL STARTUP ABORTED - Native Mode IPC Required` | Run as root or fix permissions on `/dev/shm/itheris_ipc` |
| `WARNING: running in Fallback Mode` | IPC validation failed; performance reduced but system still functional |

#### Socket Permission Issues

| Error | Solution |
|-------|----------|
| `Permission denied` for socket | Check socket permissions: `ls -la /run/itheris/` |
| | Fix: `sudo chown -R $(whoami):$(whoami) /run/itheris` |

#### API Key Issues

| Error | Solution |
|-------|----------|
| System prompts for API keys | Edit `config.toml` and fill in required API keys |
| Authentication failures | Verify API keys are correct in `config.toml` |

### 6.2 Debug Logging

#### Enable Rust debug logging

```bash
export RUST_LOG=debug
cargo run --release
```

#### Enable Julia debug output

```bash
JULIA_DEBUG=all julia --project=. harness/run.jl
```

### 6.3 Performance Tuning

#### IPC Performance

For sub-microsecond IPC latency:
1. Ensure shared memory is properly configured (see Section 2.1)
2. Use native mode (`native_ipc_enabled = true` in config.toml)
3. Ensure `/dev/shm` is mounted as tmpfs

#### Julia Pre-compilation

For faster startup:
```bash
# Run once to pre-compile
julia --project=. -e 'using Pkg; Pkg.precompile()'

# Or generate system image (requires PackageCompiler)
julia --project=. -e 'using PackageCompiler; create_sysimage(:Distributed; sysimage_path="/path/to/sysimg.so")'
```

### 6.4 Health Checks

#### Check if daemon is running

```bash
ps aux | grep itheris-daemon
netstat -tlnp | grep 50051  # or ss -tlnp
```

#### Check kernel initialization

```bash
# Look for success message in logs
journalctl -u itheris | grep -i "kernel"
```

#### Check IPC connectivity

```bash
# Test shared memory region
ls -la /dev/shm/itheris_ipc
```

---

## Appendix A: System Architecture Details

### Cognitive Cycle

The system follows a 10-stage cognitive process:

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

### Trust Levels

| Level | Value | Allowed Actions |
|-------|-------|----------------|
| `TRUST_BLOCKED` | 0 | None |
| `TRUST_RESTRICTED` | 1 | Read-only |
| `TRUST_LIMITED` | 2 | Non-destructive |
| `TRUST_STANDARD` | 3 | Most actions |
| `TRUST_FULL` | 4 | All (with audit) |

---

## Appendix B: Quick Reference Commands

```bash
# Quick start
cd /home/badra/projectx-main && ./run_itheris.sh

# Run kernel only
cd /home/badra/projectx-main/adaptive-kernel && julia --project=. harness/run.jl --cycles 20

# Run tests
cd /home/badra/projectx-main/adaptive-kernel && julia --project=. -e 'using Pkg; Pkg.test()'

# Check system status
ps aux | grep -E "(itheris|julia)" | grep -v grep

# View logs
tail -f /home/badra/projectx-main/adaptive-kernel/events.log

# Stop system
./run_itheris_system.sh stop
```

---

## Appendix C: File Locations

| Component | Path |
|-----------|------|
| Configuration | `./config.toml` |
| Julia Kernel | `./adaptive-kernel/` |
| Rust Daemon | `./itheris-daemon/` |
| Rust TUI | `./tui/` |
| Event Log | `./adaptive-kernel/events.log` |
| Capability Registry | `./adaptive-kernel/registry/capability_registry.json` |
| Systemd Services | `./itheris.service`, `./itheris-daemon.service` |

---

*For the most current feature maturity status, always refer to [STATUS.md](STATUS.md).*