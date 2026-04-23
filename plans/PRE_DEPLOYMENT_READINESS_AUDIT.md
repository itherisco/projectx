# Pre-Deployment Readiness Audit - Itheris OS Build

**Audit Date:** 2026-03-21  
**Auditor:** Kilo Code (Architect Mode)  
**Version:** 1.0.0

---

## Executive Summary

| Pillar | Status |
|--------|--------|
| 1. Binary & Runtime Integrity | ✅ **READY** |
| 2. IPC Spinal Cord (Socket & Permissions) | ❌ **NOT READY** |
| 3. ISO Remastering Config | ✅ **READY** |

**Overall Status:** ❌ **NOT READY FOR DEPLOYMENT**

---

## Pillar 1: Binary & Runtime Integrity

### Requirement 1.1: Rust Warden --release mode with LTO = true

**Status:** ✅ **READY**

**Verification:**
- File: [`itheris-daemon/Cargo.toml`](itheris-daemon/Cargo.toml:106)
- Configuration found:
  ```toml
  [profile.release]
  opt-level = 3
  lto = true
  codegen-units = 1
  panic = "abort"
  ```
- **Result:** Correctly optimized for i3 CPU with LTO enabled.

---

### Requirement 1.2: Julia Brain Pre-compilation Script

**Status:** ✅ **READY**

**Verification:**
- File: [`setup_environment.sh`](setup_environment.sh:137)
- Function: `precompile_julia_deps()` (lines 137-189)
- Includes:
  - `Pkg.resolve()` and `Pkg.precompile()` for dependency precompilation
  - PackageCompiler integration for system image generation (`/opt/itheris/sysimg.so`)
  - Executed during installation: `precompile_julia_deps` called at line 310

**Result:** Pre-compilation script exists to prevent First-Run Lag on Live ISO.

---

## Pillar 2: IPC Spinal Cord (Socket & Permissions)

### Requirement 2.1: systemd RuntimeDirectory=itheris

**Status:** ✅ **READY**

**Verification:**
- File: [`itheris.service`](itheris.service:14)
- Configuration found: `RuntimeDirectory=itheris` (line 14)
- This ensures `/run/itheris/` exists for the Unix Socket.

---

### Requirement 2.2: Socket Path Standardization

**Status:** ❌ **CRITICAL BLOCKER**

**Verification:**

| Component | Socket Path | File Location |
|-----------|-------------|--------------|
| systemd service | `/run/itheris/itheris.sock` | [`itheris.service:23`](itheris.service:23) |
| Rust main.rs | `/run/itheris/itheris.sock` | [`itheris-daemon/src/main.rs:14`](itheris-daemon/src/main.rs:14) |
| Rust bridge_protocol.rs | `/run/itheris/itheris.sock` | [`itheris-daemon/src/bridge_protocol.rs:3`](itheris-daemon/src/bridge_protocol.rs:3) |
| Julia SocketConnector.jl | `/run/itheris/itheris.sock` | [`adaptive-kernel/kernel/ipc/SocketConnector.jl:23`](adaptive-kernel/kernel/ipc/SocketConnector.jl:23) |
| Julia ConsciousnessTelemetry.jl | `/run/itheris/itheris.sock` | [`adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl:23`](adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl:23) |

**Critical Blocker:** The Rust and Julia code hardcodes `/run/itheris/itheris.sock`, but the systemd service expects `/run/itheris/itheris.sock`. This mismatch will cause the IPC to fail completely.

---

### Requirement 2.3: Group Permissions for IPC

**Status:** ✅ **READY**

**Verification:**
- File: [`setup_environment.sh:203-226`](setup_environment.sh:203)
- Configuration found:
  - `chown root:itheris "$SOCKET_PATH"` - ownership set to itheris group
  - `chmod 660` - owner and group can read/write
  - systemd service uses `User=itheris` and `Group=itheris`

**Result:** Both Rust and Julia processes run as `itheris` user/group with correct permissions.

---

## Pillar 3: ISO Remastering Config

### Requirement 3.1: eggs produce --clone with Exclusions

**Status:** ✅ **READY**

**Verification:**
- File: [`build_iso.sh:244-245`](build_iso.sh:244)
- Command found: `$EGGS_CMD produce --clone --compression "xz" --exclude-file "$WORK_DIR/excludes.txt"`
- Exclusions in [`build_iso.sh:111-157`](build_iso.sh:111):
  - `home/*/.ssh` (line 124) - excludes SSH keys
  - `home/*/.*-history` (line 127) - excludes browser history

**Result:** ISO build includes proper clone and exclusion flags.

---

### Requirement 3.2: Calamares Installer Configuration

**Status:** ✅ **READY**

**Verification:**
- Main config: [`calamares/calamares.conf`](calamares/calamares.conf)
- Module configs present:
  - [`calamares/modules/partition.conf`](calamares/modules/partition.conf) - disk partitioning
  - [`calamares/modules/users.conf`](calamares/modules/users.conf) - user creation
  - [`calamares/modules/bootloader.conf`](calamares/modules/bootloader.conf) - GRUB configuration
  - [`calamares/modules/packages.conf`](calamares/modules/packages.conf) - package installation

**Result:** Calamares installer fully configured for "Empty Hardware" installation.

---

## Critical Blockers Summary

### 🔴 Blocker 1: Socket Path Mismatch

**Severity:** CRITICAL

**Issue:** The Unix socket path is inconsistent across the codebase:

| File | Current Value | Expected Value |
|------|---------------|----------------|
| `itheris-daemon/src/main.rs:14` | `/run/itheris/itheris.sock` | `/run/itheris/itheris.sock` |
| `itheris-daemon/src/bridge_protocol.rs:3` | `/run/itheris/itheris.sock` | `/run/itheris/itheris.sock` |
| `adaptive-kernel/kernel/ipc/SocketConnector.jl:23` | `/run/itheris/itheris.sock` | `/run/itheris/itheris.sock` |
| `adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl:23` | `/run/itheris/itheris.sock` | `/run/itheris/itheris.sock` |
| `adaptive-kernel/cognition/ActionEmitter.jl:6` | `/tmp/itheris_actions.sock` | `/run/itheris/itheris_actions.sock` |
| `adaptive-kernel/iot/IoTBridge.jl:103` | `/run/itheris/itheris.sock` | `/run/itheris/itheris.sock` |
| `itheris-daemon/src/sensor_ingestion.rs:39` | `/tmp/itheris_sensor.sock` | `/run/itheris/itheris_sensor.sock` |

**Fix Required:** Update all socket path constants to use `/run/itheris/` directory instead of `/tmp/`.

---

## Recommendations

1. **Immediate Action Required:** Fix socket path mismatch before deployment
2. After fixing socket paths, verify:
   - RuntimeDirectory is created correctly by systemd
   - Socket permissions are applied to `/run/itheris/` directory
   - Both Rust and Julia can communicate via the standardized socket path

---

## Sign-off

**Audit Completed:** 2026-03-21 12:54 UTC  
**Next Steps:** Address Critical Blocker 1 before proceeding with deployment
