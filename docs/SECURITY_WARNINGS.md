# Security Warnings Resolution

This document explains the security warnings shown during ITHERIS startup and how to address them.

## Warnings Explained

### 1. `[SECURITY WARNING] Entering software fallback mode - keys NOT hardware-anchored`

**Source**: `src/secure_boot.rs:352`

**Cause**: The `hardware-security` feature flag is not enabled. TPM-based secure boot requires:
- TPM hardware present (`/dev/tpmrm0`)
- The `tss-esapi` and `bincode` dependencies (optional features)
- Root privileges for `/dev/tpmrm0` access

**Resolution**:
- Run as root with hardware-security feature: `cargo build --features hardware-security`
- Or accept software fallback for development (keys still encrypted, just not TPM-wrapped)

### 2. `Watchdog permission denied - running in software simulation mode`

**Source**: `src/hardware/watchdog.rs:82-84`

**Cause**: Requires root access to `/dev/watchdog` which doesn't exist in non-privileged or containerized environments.

**Resolution**:
- Run as root, or
- Accept software simulation (watchdog will be emulated, not hardware-anchored)

### 3. `GPIO permission denied - running in software simulation mode`

**Source**: `src/hardware/heartbeat.rs:135`

**Cause**: Requires write access to `/sys/class/gpio/export` which requires root privileges on most systems.

**Resolution**:
- Run as root, or
- Accept software simulation (heartbeat timing still accurate)

### 4. `[SECURITY] JARVIS_FLOW_INTEGRITY_SECRET too short (27 bytes), using random key`

**Source**: `src/flow_integrity.rs:287`

**Cause**: Environment variable `JARVIS_FLOW_INTEGRITY_SECRET` is set but shorter than 32 bytes (64 hex characters).

**Resolution**: Run `scripts/generate_secrets.sh` to generate a proper 32-byte secret, or remove the variable to let the system auto-generate one.

### 5. `Voice service created but API key not configured`

**Source**: `src/voice_service.rs:364`

**Cause**: `ITHERIS_GROQ_API_KEY` or equivalent voice API key is not set in environment.

**Resolution**: Set `ITHERIS_GROQ_API_KEY` for cloud voice features, or leave unset for local-only mode (cloud features will be gracefully disabled).

## Quick Fix for Development

```bash
# Source this before starting ITHERIS for development
source scripts/generate_secrets.sh
source scripts/itheris_env_defaults.sh
source scripts/offline_env.sh
```

Or add to your shell profile:
```bash
echo 'source ~/.itheris/secrets.env' >> ~/.bashrc
```

## Production Deployment

For hardware-anchored security in production:

1. Enable hardware-security feature:
   ```bash
   cargo build --release --features hardware-security
   ```

2. Run with root privileges for TPM/GPIO access

3. Ensure `/dev/tpmrm0` and `/dev/watchdog` are accessible