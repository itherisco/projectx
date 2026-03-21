# Itheris Memory Bank

> Project Rules & Architecture Constraints
> Source: `.kilocode/skills/.kilocode/sovereign_architecture.md`

---

## 1. The "Split-Brain" Protocol (MANDATORY)

| Component | Role | Prohibition |
|-----------|------|-------------|
| **Rust Warden (Body)** | ONLY process allowed to touch OS, Network, or Hardware | ✓ Full system access |
| **Julia Brain (Mind)** | Logic and reasoning ONLY | ✗ NO direct OS/Network/Hardware |

### CRITICAL VIOLATIONS (System Compromise)
- **NO `HTTP.jl`** - Must use Rust FFI
- **NO `Sockets.jl`** - Only local IPC via Unix socket allowed
- **NO `Base.run()`** - Must use Rust FFI for shell commands

### The Bridge
- All communication via JSON packets over Unix Domain Socket
- Socket path: `/tmp/itheris.sock`

---

## 2. Hardware Resource Discipline (Intel i3 / 4GB RAM)

### Rust (Warden)
- Prioritize zero-copy operations
- Use `Cow<str>` or references where possible
- Avoid `clone()` unless necessary for thread safety

### Julia (Brain)
- Avoid large object allocations in main loops
- Pre-allocate arrays
- Use `StaticArrays.jl` for small, fixed-size data

### GC Management
- Minimize heavy external packages
- If task can be done with small Rust Lego → do NOT import 500MB Julia library

---

## 3. The "Lego" Scripting Standard

- Every external tool = standalone "Lego" (JSON config + script)
- Rust Warden must validate existence and hash before execution
- NEVER hardcode file paths; use `/legos/` directory structure

---

## 4. Security & Error Handling

| Rule | Implementation |
|------|----------------|
| **Kill-Switch** | Rust Warden kills Julia process if >1.5GB RAM |
| **Fail-Shut** | Socket disconnect → both processes enter Safe State |
| **Logging** | All logs structured as JSON for Brain parsing |

---

## Network Access Restrictions (CONFIRMED)

Julia CANNOT directly access the network. All network operations MUST go through Rust:

```
Julia ──FFI call──> Rust Warden ──> Network
     │                    │
     │                    ├── URL whitelist
     │                    ├── Rate limiting
     │                    └── TLS enforcement
     │
     └── JSON /tmp/itheris.sock
```

### Files Involved
| File | Purpose |
|------|---------|
| `adaptive-kernel/capabilities/safe_http_request.jl` | Julia HTTP FFI wrapper |
| `adaptive-kernel/capabilities/safe_shell.jl` | Julia shell FFI wrapper |
| `itheris-daemon/src/safe_http.rs` | Rust HTTP implementation |
| `itheris-daemon/src/safe_shell.rs` | Rust shell implementation |

---

## Summary: Julia Network Restrictions

**CONFIRMED:**

1. Julia must NOT use `HTTP.jl` for any HTTP requests
2. Julia must NOT use `Sockets.jl` except for local IPC
3. Julia must NOT use `Base.run()` for shell commands
4. All network/shell operations MUST be delegated to Rust via FFI
5. Communication MUST use JSON over Unix socket at `/tmp/itheris.sock`
6. If socket disconnects → immediately enter Safe State
