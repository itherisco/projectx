-# ProjectX Jarvis - Neuro-Symbolic Autonomous System

> **🟢 System Status: OPERATIONAL**
> Canonical runtime has been unified to Rust daemon-managed Julia + Unix socket IPC (`ITHERIS_SOCKET_PATH`, default `/run/itheris/itheris.sock`).
>
> **⚠️ Deployment Prerequisites:** API keys must be configured before production use (`OPENAI_API_KEY`, `ELEVENLABS_API_KEY` for `prod` profile).

![Version](https://img.shields.io/badge/version-1.9-blue)
![Julia](https://img.shields.io/badge/Julia-1.8+-9558B2)
![Status](https://img.shields.io/badge/status-Operational-green)

## Overview

**ProjectX Jarvis** is a cutting-edge Neuro-Symbolic Autonomous System that merges high-level LLM reasoning with low-level deterministic safety. It implements a cognitive architecture with neural decision-making, deterministic kernel sovereignty, and comprehensive security.

## Repository Structure

```
├── docs/                      # Documentation
│   ├── architecture/           # System design docs
│   ├── development/            # Development guides
│   ├── operations/             # Deployment & operations
│   ├── security/               # Security audits & testing
│   └── history/                # Historical reports
├── assets/                     # Binary assets
│   ├── models/                 # Trained model files (.npz, .json)
│   ├── data/                   # Training data (corpus, vocab)
│   └── checkpoints/            # Training checkpoints
├── tests/                      # Organized test suite
│   ├── unit/                   # Component tests
│   ├── integration/            # End-to-end tests
│   ├── security/               # Penetration tests
│   └── performance/            # Load/stress tests
├── adaptive-kernel/            # Julia brain & kernel
│   ├── kernel/                 # Sovereignty enforcement
│   ├── brain/                  # Neural components
│   ├── cognition/              # Agents & reasoning
│   └── ...
├── itheris-daemon/             # Rust security daemon
├── julia llm/                  # SuperNano/NanoLLM
└── itheris_modules/            # Capability modules
```

For detailed documentation, see [docs/README.md](docs/README.md)

## Key Features

- **Neuro-Symbolic Architecture**: Combines ITHERIS neural brain with deterministic kernel
- **Kernel Sovereignty**: All brain outputs must pass through `Kernel.approve()` before execution
- **Hybrid Architecture**: Core LLM inference is 100% local (via SuperNano/NanoLLM); Optional cloud APIs for STT/TTS/VLM with local alternatives available
- **Multi-Agent Cognition**: Executor, Strategist, Auditor, and Evolution agents
- **Comprehensive Security**: Input sanitization, trust levels, audit logging
- **Semantic Memory**: Vector-based storage with RAG for context retrieval

## Quick Start

```bash
# Build and launch canonical runtime (daemon owns Julia)
./run_itheris.sh --no-tui

# Validate startup + IPC health
./scripts/test_startup_validation.sh
```

## Production Exit Criteria

Release sign-off requires all of the following:

- `required-checks` CI job green for 5 consecutive runs.
- Canonical startup validation passes: `./run_itheris.sh --no-tui` then `./scripts/test_startup_validation.sh`.
- IPC health pass with sanctioned heartbeat on canonical socket (`/run/itheris/itheris.sock`) and required socket inventory (`itheris.sock`, `itheris_actions.sock`, `itheris_bridge.sock`).
- Release readiness evidence artifact uploaded by CI: `release-readiness-report`.

## Deployment Checklist and Rollback Drill

- Validate provider preflight by profile (`ITHERIS_DEPLOYMENT_PROFILE=prod` requires OpenAI + ElevenLabs keys).
- Launch with canonical entrypoint only: `./run_itheris.sh`.
- Verify health endpoints (`/health`, gRPC `9090`) and socket inventory.
- Record release gate evidence (CI run links + startup validation output).
- Execute rollback drill in staging: deploy previous known-good artifact, confirm restored health within target MTTR, and document trigger conditions.
- Run consecutive-green gate before tagging:
  - `GITHUB_REPOSITORY=<owner/repo> GITHUB_TOKEN=<token> ./scripts/check_consecutive_green.sh 5 main CI`
- Run release hardening validation suite:
  - `./scripts/release_hardening_validation.sh`
- Follow rollback checklist:
  - `docs/operations/ROLLBACK_CHECKLIST.md`

## Documentation Structure

### Core Documentation

| Document | Description |
|----------|-------------|
| **[PROJECT_DOCUMENTATION.md](PROJECT_DOCUMENTATION.md)** | Complete system overview and architecture |
| **[API_REFERENCE.md](API_REFERENCE.md)** | Complete API documentation |
| **[SECURITY.md](SECURITY.md)** | Security framework and threat model |
| **[COGNITIVE_SYSTEMS.md](COGNITIVE_SYSTEMS.md)** | Cognitive architecture details |

### Component Documentation

| Document | Description |
|----------|-------------|
| **[jarvis/README.md](jarvis/README.md)** | JARVIS system overview |
| **[jarvis/DOCUMENTATION.md](jarvis/DOCUMENTATION.md)** | Comprehensive JARVIS docs |
| **[adaptive-kernel/README.md](adaptive-kernel/README.md)** | Adaptive Kernel overview |
| **[adaptive-kernel/START_HERE.md](adaptive-kernel/START_HERE.md)** | Getting started guide |
| **[adaptive-kernel/DESIGN.md](adaptive-kernel/DESIGN.md)** | Design rationale |

### Architecture & Planning

| Document | Description |
|----------|-------------|
| **[Manifest.md](Manifest.md)** | Architecture manifest with type definitions |
| **[TEST_STRATEGY.md](TEST_STRATEGY.md)** | Comprehensive testing methodology |
| **[plans/JARVIS_NEUROSYMBOLIC_ARCHITECTURE.md](plans/JARVIS_NEUROSYMBOLIC_ARCHITECTURE.md)** | Detailed architecture spec |

## Architecture

### Multiplexed IPC Socket Architecture (Option A)

The ITHERIS system uses a three-channel IPC socket architecture to separate concerns and prevent contention:

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                        THREE-CHANNEL IPC ARCHITECTURE                          │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                              │
│  ┌─────────────────────┐  ┌─────────────────────┐  ┌─────────────────────┐  │
│  │ itheris_actions.sock │  │ itheris_bridge.sock  │  │ itheris_sensor.sock  │  │
│  │   (REQ/REP Pattern)  │  │   (PAIR Pattern)    │  │   (SUB Pattern)    │  │
│  ├─────────────────────┤  ├─────────────────────┤  ├─────────────────────┤  │
│  │ Purpose: Action      │  │ Purpose: TUI &     │  │ Purpose: Real-time  │  │
│  │ proposals requiring  │  │ reasoning logs,    │  │ telemetry broadcast│  │
│  │ Warden sanction      │  │ status messages    │  │ (cognitive metrics)│  │
│  │                      │  │                    │  │                     │  │
│  │ Priority: Critical   │  │ Priority: High     │  │ Priority: Low       │  │
│  │ Blocking: Yes        │  │ Blocking: No       │  │ Blocking: No        │  │
│  └──────────┬──────────┘  └──────────┬──────────┘  └──────────┬──────────┘  │
│             │                        │                        │            │
│             ▼                        ▼                        ▼            │
│                 ┌──────────────────────────────────────────────────────┐   │
│                 │              Rust Warden Daemon                    │   │
│                 │        (Security Sovereignty Layer)                │   │
│                 └──────────────────────────────────────────────────────┘   │
│                                                                              │
└─────────────────────────────────────────────────────────────────────────────┘
```

**Socket Specifications:**

| Socket | Pattern | Purpose | Data Flow |
|--------|---------|---------|-----------|
| `itheris_actions.sock` | REQ/REP | Action proposals requiring Warden sanctioned/unsanctioned decisions | Julia → Warden (proposals), Warden → Julia (responses) |
| `itheris_bridge.sock` | PAIR | TUI display, reasoning logs, status messages | Bidirectional, low-latency |
| `itheris_sensor.sock` | SUB | Real-time telemetry broadcasting (cognitive metrics, memory stats) | Warden → Julia (broadcast only) |

**Key Benefits:**
- **Isolation**: Telemetry bursts cannot block critical action processing
- **Scalability**: Each channel can use optimal socket patterns
- **Observability**: Clear separation of concerns for debugging
- **Reliability**: Failure in one channel doesn't affect others

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                           PROJECT JARVIS ARCHITECTURE                        │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                              │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                     CEREBRAL CORTEX (LLM Layer)                     │   │
│  │                    LLMBridge (GPT-4o, Claude 3.5)                   │   │
│  └───────────────────────────┬────────────────────────────────────────────┘   │
│                              │                                                 │
│                              ▼                                                 │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                  ITHERIS REINFORCEMENT BRAIN                         │   │
│  │              12D Feature Vector → Neural Network → Actions          │   │
│  └───────────────────────────┬────────────────────────────────────────────┘   │
│                              │                                                 │
│                              ▼                                                 │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                    ADAPTIVE KERNEL (Safety Valve)                   │   │
│  │           score = priority × (reward − risk)                       │   │
│  │              TRUST_BLOCKED → TRUST_FULL                            │   │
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

## Performance Tuning

### Hardware Optimization for ITHERIS

For optimal performance on resource-constrained systems, ITHERIS implements hardware-aware memory management and recommends zram compression.

#### Recommended Configuration for i3/i5 Systems (< 8GB RAM)

```bash
# Enable zram with zstd compression (doubles effective RAM)
sudo apt install zram-tools
sudo systemctl enable zramswap
sudo systemctl start zramswap

# Configure zram for maximum compression
echo "zstd" | sudo tee /sys/block/zram0/comp_algorithm
echo "lz4" | sudo tee /sys/block/zram0/comp_algorithm  # Alternative: faster but less compression

# Verify zram is active
cat /proc/swaps | grep zram
```

#### Environment Variables

```bash
# Memory thresholds (auto-detected for zram systems)
export ITHERIS_SWAP_THRESHOLD=80    # 80% for zram, 10% for traditional swap
export ITHERIS_MEM_THRESHOLD=95     # General memory threshold
export JULIA_MEMORY_LIMIT=4GiB      # Increased for JIT/AOT compilation

# Performance optimizations
export JULIA_NUM_THREADS=$(nproc)   # Use all CPU cores
export OPENBLAS_NUM_THREADS=1       # Prevent thread contention
```

#### Memory Management Features

- **Hardware-Aware Monitoring**: Automatically detects zram vs traditional swap
- **Adaptive Thresholds**: Higher thresholds for compressed RAM systems
- **GC Cooldown Timer**: Prevents compaction storms (120s minimum between GC triggers)
- **Startup Buffer**: Ignores memory spikes during first 60 seconds of Julia compilation
- **Zram Compatibility**: Treats compressed RAM as available memory, not disk swap

#### Troubleshooting Memory Issues

If experiencing "Compaction Storm" (repeated GC messages):

1. Verify zram is active: `cat /proc/swaps | grep zram`
2. Check compression ratios: `cat /sys/block/zram0/mm_stat`
3. Monitor cooldown: Check logs for "cooldown" messages
4. Adjust thresholds if needed (see TROUBLESHOOTING.md)

For detailed memory troubleshooting, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

### Julia System Image Optimization (AOT Compilation)

To eliminate Julia JIT compilation overhead and reduce boot time from seconds to milliseconds:

```bash
# Build the system image (one-time setup)
./scripts/build_sysimage.sh

# The Rust daemon will auto-detect and use itheris_ultra.so on next startup
./run_itheris.sh --no-tui
```

**Benefits:**
- **Instant Boot**: Drops Julia startup time from seconds to milliseconds
- **RAM Reduction**: Pre-compiled code loads efficiently without JIT spikes

**Output:** `adaptive-kernel/itheris_ultra.so`

## Development Status

| Phase | Status | Description |
|-------|--------|-------------|
| Phase 1 Foundation Sprint | ✅ COMPLETE | Unix socket IPC, Warden executor, Julia connector, reasoning gate, integration test |
| Phase 1 | ✅ COMPLETE | ITHERIS Brain Integration |
| Phase 2 | ✅ COMPLETE | Kernel Sovereignty Enforcement |
| Phase 3 | ✅ COMPLETE | SystemIntegrator Integration |
| Phase 4 | ✅ COMPLETE | Testing and CI hardening (core jobs now fail on regressions) |

> <font color="green">🟢</font> **System Status:** All phases complete. Recent fixes (v1.9) resolved sensor_server.rs error handling and run_itheris.sh duplicate cleanup issues. System starts correctly with proper socket binding.

## System Maturity Assessment

| Assessment Area | Score | Status |
|-----------------|-------|--------|
| **Security** | 95/100 | Production Ready — Strong implementation, pending external audit |
| **Cognitive Completeness** | 92/100 | Production Ready |
| **Personal Assistant Readiness** | 85/100 | Production Ready |
| **Stability** | 95/100 | Production Ready |
| **Red Team Resilience** | 90/100 | Production Ready |
| **Overall System Score** | 92/100 | Production Ready |

> **Note:** For authoritative maturity scores, always refer to [STATUS.md](STATUS.md). This document is the single source of truth for component maturity levels.

### Feature Maturity Labels

The following labels are used throughout this documentation:

| Label | Meaning |
|-------|---------|
| 🟢 **Stable** | Feature is functional and reasonably tested |
| 🟡 **Experimental** | Feature works but may change; limited testing |
| 🔴 **Under Development** | Incomplete implementation; not for production use |
| ⚠️ **Security Issue** | Known vulnerability; do not use in production |

## CLI Tools

The project includes enhanced CLI clients for full system control and monitoring:

```bash
# Unified CLI entry point (recommended)
./itheris                       # Interactive mode
./itheris --help                # Show all commands

# Legacy shell probe
./cli_probe.sh                  # Zero-allocation socket probe
./cli_probe.sh --help           # Probe options

# Enhanced Python CLI with subcommands
./cli_client.py sqlite           # Query SQLite memory database
./cli_client.py status           # Show system status and metrics
./cli_client.py chat             # Enter conversational mode
./cli_client.py shell "ls -la"   # Execute shell command
./cli_client.py threat signature "CVE-2024-1234"  # Threat analysis
./cli_client.py approve Execute /bin/bash           # Request action approval
./cli_client.py recon 192.168.1.0/24              # Reconnaissance scan
./cli_client.py config list                          # List configuration
./cli_client.py --test                              # Run test suite
```

### CLI Commands

| Command | Description |
|---------|-------------|
| `sqlite` | Query SQLite memory database statistics |
| `status` | Display system health and consciousness metrics |
| `chat` | Enter conversational interface with ITHERIS |
| `shell <cmd>` | Execute shell command through Warden |
| `threat <type> <desc>` | Run cyber threat analysis |
| `approve <action> <target>` | Request kernel approval for action |
| `recon <target>` | Execute reconnaissance scan |
| `control` | Enter system control center |
| `config <action>` | Manage CLI configuration |

### Configuration

Configuration is stored in `~/.itheris/config.json`:

```bash
./itheris config get socket_path    # Get current value
./itheris config set log_level DEBUG  # Set configuration
```


### Socket Architecture

The system uses multiplexed Unix domain sockets:
- `itheris_actions.sock` - Action proposals requiring Warden sanction (REQ/REP)
- `itheris_bridge.sock` - TUI and reasoning logs (PAIR)  
- `itheris_sensor.sock` - Real-time telemetry broadcast (PUB/SUB)

## Requirements

- Julia 1.8+
- Flux.jl (Neural Engine)
- HTTP.jl (API calls)
- JSON.jl (Serialization)

## Running Tests

```bash
# Adaptive Kernel tests
cd adaptive-kernel
julia --project=. -e 'include("tests/unit_kernel_test.jl")'

# Full test suite
julia --project=. -e 'using Pkg; Pkg.test()'
```

## License

Internal Project - All Rights Reserved

---

**Questions?** Check the documentation files above or review the source code in `jarvis/` and `adaptive-kernel/`.
