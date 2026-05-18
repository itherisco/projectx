# Technical Note: Rust Daemon Dependency for Integration and Security Tests

**Date:** 2026-05-17  
**Audience:** Test Engineers, CI/CD Maintainers

---

## Overview

Integration and security tests within the ITHERIS test suite require a running Rust daemon for execution. This document details the dependency requirements and alternatives.

---

## Dependency Requirements

### Rust Daemon Components

| Component | Binary | Version |
|-----------|--------|---------|
| Warden Daemon | `itheris-warden` | 1.0+ |
| IPC Service | `ipc-daemon` | bundled |
| Socket Listener | `unix://run/itheris/ipc.sock` | - |

### Runtime Dependencies

1. **Rust Toolchain** (stable 1.80+)
   ```toml
   # rust-toolchain.toml
   [toolchain]
   channel = "1.80"
   components = ["rustfmt", "clippy"]
   ```

2. **IPC Socket Path**
   - Default: `/run/itheris/ipc.sock`
   - Environment: `ITHERIS_IPC_SOCKET_PATH`

3. **Unix Socket Permissions**
   - User group: `itheris`
   - Mode: `0660`

---

## Integration Test Execution

### With Real Daemon
```bash
# Start daemon (requires root privileges for /run)
sudo mkdir -p /run/itheris
sudo cargo run --release --bin ipc-daemon &

# Run tests
julia --project=. tests/integration/run_integration_tests.jl
```

### With Mock Alternative (Recommended for CI)
```bash
# Set mock mode
export MOCK_DAEMON=1
export MOCK_IPC=1

# Run tests without daemon
julia --project=. tests/integration/run_integration_tests.jl
```

---

## Blocked Tests Requiring Daemon

| Test File | Test Count | Category |
|-----------|------------|----------|
| `tests/integration/test_ipc_security.jl` | 12 | Security Boundary |
| `tests/integration/test_isolation_layer.jl` | 8 | Integration |
| `tests/security/test_hipaa_compliance.jl` | 5 | Security |
| `tests/security/test_input_sanitization.jl` | 7 | Security |
| `tests/integration/test_daemon_communication.jl` | 10 | Integration |

**Total Blocked:** 42 tests

---

## Implementation Options

### Option A: Mock Infrastructure (Recommended)
- **Effort:** Low (2-3 days)
- **Benefit:** Enables CI execution, faster test cycles
- **Status:** Not yet implemented

### Option B: Containerized Daemon
```dockerfile
# File: Dockerfile.test
FROM rust:1.80 as builder
COPY . /app
RUN cargo build --release
FROM gcr.io/distroless/cc-debian12
COPY --from=builder /app/target/release/itheris-warden /usr/local/bin/
CMD ["itheris-warden"]
```

### Option C: Test-Local Daemon
```bash
# Start daemon per test session
cargo test --no-run && ./target/debug/deps/test_binary --nocapture
```

---

## Action Required

1. **Immediate:** Create `tests/mocks/MockDaemon.jl` to unblock integration tests
2. **Short-term:** Update CI workflow to use mock mode by default
3. **Long-term:** Implement end-to-end test stage with real daemon in staging environment

---

## References

- IPC Architecture: `docs/architecture/IPC_SPEC.md`
- Security Tests: `docs/security/SECURITY_TESTING.md`
- Test Strategy: `docs/history/TEST_STRATEGY.md`