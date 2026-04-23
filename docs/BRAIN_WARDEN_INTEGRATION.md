# Brain-Warden Integration Guide

## Overview

This document describes the integration between the Julia Brain (Adaptive Kernel) and the Rust Warden (security enforcement layer).

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                        Julia Brain                              │
│                   (Adaptive Kernel)                             │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────────┐ │
│  │ BrainBoot   │  │ RustIPC     │  │ Cognition/Memory/etc   │ │
│  │ strap.jl    │──│ Bridge.jl   │──│ (Domain Modules)       │ │
│  └─────────────┘  └─────────────┘  └─────────────────────────┘ │
│         │                 │                    │                │
└─────────┼─────────────────┼────────────────────┼────────────────┘
          │                 │                    │
          ▼                 ▼                    ▼
┌─────────────────────────────────────────────────────────────────┐
│                    IPC (Socket/SHM)                             │
│          Unix Domain Socket or Shared Memory                    │
└─────────────────────────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────────────┐
│                         Rust Warden                             │
│              (itheris-daemon)                                  │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────────┐ │
│  │ Socket      │  │ Security     │  │ LEP (Law Enforcement)   │ │
│  │ Listener    │──│ Layer        │──│ Validation              │ │
│  └─────────────┘  └─────────────┘  └─────────────────────────┘ │
└─────────────────────────────────────────────────────────────────┘
```

## Package Dependencies

### Julia Dependencies (in Project.toml)

```toml
[deps]
JSON3 = "0f8b85d8-7281-11e9-16c2-39a750bddbf1"
HTTP = "cd3eb016-35fb-5094-929b-558a96fad6f3"
UUIDs = "cf7118a7-6976-5b1a-9a39-7adc72f591a4"
JSON = "682c06a0-de6a-54ab-a142-c8b1cf79cde6"
ZMQ = "c2297ded-f4af-51ae-bb23-16f91089e4e1"
Dates = "ade2ca70-3891-5945-98fb-dc099432e06a"
```

### Resolving Dependencies

```bash
cd adaptive-kernel
julia --project=. -e 'using Pkg; Pkg.resolve(); Pkg.precompile()'
```

Or use the provided script:
```bash
./scripts/start_brain.sh
```

## Startup Workflow

### 1. Dependency Resolution

The BrainBootstrap module resolves:
- JSON3 (JSON parsing)
- HTTP (network requests)
- UUIDs (unique identifiers)
- ZMQ (messaging - optional)
- JSON (legacy support)
- Dates (timestamps)

```julia
using BrainBootstrap
resolve_dependencies()  # Validates all packages
```

### 2. Environment Preparation

Platform-specific setup:
- Linux: `/dev/shm` for shared memory, `/home/badra/.itheris` for sockets
- macOS: `/tmp` fallback for both
- Windows: Named pipes

```julia
prepare_julia_environment()
```

### 3. Warden Connection

Retry logic with configurable timeout:
- Default: 30s timeout, 5 retries, 2s delay
- First tries Unix socket, then shared memory

```julia
connect_to_warden(; timeout=30.0, max_retries=5)
```

### 4. Handshake Protocol

```
Julia Brain                    Rust Warden
    |                              |
    |-- HELLO (identity,ver) ---->|
    |                              |
    |<-- CHALLENGE (random) ------|
    |                              |
    |-- RESPONSE (HMAC) --------->|
    |                              |
    |<-- READY (warden ver) -------|
    |                              |
    |-- READY (brain status) ----->|
    |                              |
```

```julia
perform_warden_handshake()
```

### 5. Capability Negotiation

Brain requests capabilities:
- action_proposal
- goal_management
- memory_operations
- planning
- learning
- telemetry

Warden approves a subset based on security policy.

```julia
capabilities = negotiate_capabilities()
```

### 6. Readiness Confirmation

Final confirmation before operation:
```julia
confirm_readiness()
```

## Cross-Platform Considerations

### Linux

- Primary: `/dev/shm/itheris_ipc` (64MB tmpfs)
- Socket: `/run/itheris/itheris.sock`
- Permissions: 0600 on socket directory

### macOS

- Fallback: `/tmp/itheris_ipc_$PID`
- Socket: `/tmp/itheris_warden.sock`
- Note: No native /dev/shm, uses file-based fallback

### Windows

- Shared Memory: `Global\ItherisIPC`
- Socket: `\\.\pipe\itheris_warden`
- Uses Named Pipes API

## Error Handling

### Dependency Errors

```julia
try
    resolve_dependencies()
catch e
    # Package not found → run Pkg.add()
    # Version conflict → update Project.toml
end
```

### Connection Errors

```julia
try
    connect_to_warden()
catch ConnectionError
    # Check Warden is running
    # Verify socket permissions
    # Check firewall rules
end
```

### Handshake Errors

```julia
try
    perform_warden_handshake()
catch HandshakeError
    # Warden may be initializing
    # Check HMAC keys match
    # Verify protocol versions compatible
end
```

## Retry Strategy

| Attempt | Delay | Action |
|---------|-------|--------|
| 1 | 0s | Initial connect |
| 2 | 2s | Retry socket |
| 3 | 4s | Try SHM fallback |
| 4 | 6s | Last socket attempt |
| 5 | 8s | Final attempt |

After 5 failures: Raise ConnectionError with diagnostic info

## Configuration

### Environment Variables

```bash
# Connection
export ITHERIS_SOCKET_PATH=/run/itheris/itheris.sock
export ITHERIS_SHM_PATH=/dev/shm/itheris_ipc
export ITHERIS_CONNECT_TIMEOUT=30
export ITHERIS_MAX_RETRIES=5
export ITHERIS_RETRY_DELAY=2

# Julia
export JULIA_NUM_THREADS=auto

# Rust
export RUST_LOG=info
```

### config.toml

```toml
[sockets]
action_socket = "/home/badra/.itheris/run/itheris_actions.sock"
feedback_socket = "/run/itheris/itheris.sock"

[ipc]
mode = "shared_memory"
shm_path = "/dev/shm/itheris_ipc"
shm_size = 67108864  # 64MB
```

## Testing

### Quick Test
```bash
./scripts/test_brain_integration.sh --quick
```

### Full Test
```bash
./scripts/test_brain_integration.sh
```

### Manual Integration Test
```bash
# Terminal 1: Start Warden
cd itheris-daemon
cargo run --release

# Terminal 2: Start Brain
cd adaptive-kernel
julia --project=. run_kernel.jl
```

## Troubleshooting

### "Warden not found"

1. Check Warden is running: `ps aux | grep itheris`
2. Verify socket exists: `ls -la /home/badra/.itheris/run/`
3. Check logs: `tail -f /home/badra/.itheris/logs/*.log`

### "Package not found"

1. Run: `julia --project=. -e 'using Pkg; Pkg.resolve()'`
2. Check Project.toml has required packages
3. Try: `julia --project=. -e 'Pkg.instantiate()'`

### "Shared memory error"

1. Linux: Check `/dev/shm` exists and has space
2. Check permissions: `ls -la /dev/shm/itheris_ipc`
3. Create manually: `sudo truncate -s 67108864 /dev/shm/itheris_ipc`

### "Handshake failed"

1. Check both sides use same protocol version
2. Verify HMAC keys match (if configured)
3. Check Warden logs for rejection reason

## Files Reference

| File | Purpose |
|------|---------|
| `adaptive-kernel/BrainBootstrap.jl` | Julia bootstrap module |
| `adaptive-kernel/kernel/ipc/RustIPC.jl` | Shared memory FFI |
| `scripts/start_brain.sh` | Full startup script |
| `scripts/test_brain_integration.sh` | Test suite |
| `config.toml` | System configuration |
| `itheris-daemon/src/main.rs` | Rust Warden entry |