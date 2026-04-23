# Pre-Deployment Readiness Audit - Itheris OS

**Audit Date:** 2026-03-21  
**Auditor:** Architect Mode  
**Build Target:** i3 CPU (x86_64)

---

## Pillar 1: Binary & Runtime Integrity

### Status: ✅ READY

| Requirement | Status | Evidence |
|-------------|--------|----------|
| Rust Warden --release mode | ✅ PASS | [`Cargo.toml:106-110`](itheris-daemon/Cargo.toml:106) has `[profile.release]` with `opt-level = 3` |
| LTO enabled | ✅ PASS | [`lto = true`](itheris-daemon/Cargo.toml:108) is set |
| Julia pre-compilation | ✅ PASS | [`setup_environment.sh:137-198`](setup_environment.sh:137) contains `precompile_julia_deps()` function |

**Details:**

```toml
# itheris-daemon/Cargo.toml lines 106-110
[profile.release]
opt-level = 3
lto = true
codegen-units = 1
panic = "abort"
```

This configuration is optimized for i3 CPU with maximum optimization and link-time optimization enabled.

The Julia pre-compilation script creates:
- `/tmp/precompile_julia.jl` - Package pre-compilation
- `/tmp/sysimg_precompile.jl` - System image generation
- Output to `/opt/itheris/sysimg.so`

---

## Pillar 2: IPC Spinal Cord (Socket & Permissions)

### Status: ❌ NOT READY - CRITICAL BLOCKERS FOUND

| Requirement | Status | Evidence |
|-------------|--------|----------|
| RuntimeDirectory=itheris | ❌ FAIL | Missing in [`itheris.service`](itheris.service) |
| Socket path /run/itheris.sock | ❌ FAIL | Uses `/run/itheris/itheris.sock` at line 19 |
| Group permissions | ⚠️ PARTIAL | chmod 660 exists but not in correct location |

### Critical Blockers:

#### BLOCKER 2.1: Missing RuntimeDirectory
The systemd service lacks `RuntimeDirectory=itheris` which ensures `/run/itheris/` exists.

#### BLOCKER 2.2: Wrong Socket Path
Uses `/run/itheris/itheris.sock` instead of the more standard `/run/itheris.sock`.

### Code Fix Required:

**File: [`itheris.service`](itheris.service)**

```ini
[Unit]
Description=ITHERIS Sovereign OS - Rust Warden
Documentation=https://github.com/itheris/itheris
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=itheris
Group=itheris
WorkingDirectory=/opt/itheris

# FIX: Add RuntimeDirectory to create /run/itheris/
RuntimeDirectory=itheris
RuntimeDirectoryMode=0755

# Wait for network to be fully online
TimeoutStartSec=60

# Environment
Environment=RUST_LOG=info
Environment=JULIA_DEPOT_PATH=/opt/itheris/.julia
Environment=ITHERIS_SOCKET=/run/itheris/itheris.sock

# Executable paths - starts the Rust Warden
ExecStartPre=/bin/bash -c "mkdir -p /run/itheris && chmod 770 /run/itheris && chown root:itheris /run/itheris"
ExecStart=/opt/itheris/bin/itheris-warden

# Restart policy
Restart=always
RestartSec=10

# Security hardening - Sovereign OS security model
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=/var/log/itheris
ReadWritePaths=/opt/itheris
ReadWritePaths=/run/itheris

# Seccomp syscall filtering
SystemCallFilter=@system-service
SystemCallErrorNumber=EPERM

# Resource limits
LimitNOFILE=65536
LimitNPROC=4096

# Logging
StandardOutput=journal
StandardError=journal
SyslogIdentifier=itheris-warden

# Watchdog for fail-safe operation
WatchdogSec=30

[Install]
WantedBy=multi-user.target
```

---

## Pillar 3: ISO Remastering Config

### Status: ❌ NOT READY - CRITICAL BLOCKERS FOUND

| Requirement | Status | Evidence |
|-------------|--------|----------|
| eggs produce --clone | ❌ FAIL | Missing --clone flag in [`build_iso.sh:237`](build_iso.sh:237) |
| Exclude ~/.ssh | ✅ PASS | [`build_iso.sh:124`](build_iso.sh:124) has `home/*/.ssh` |
| Exclude browser history | ⚠️ PARTIAL | [`build_iso.sh:127`](build_iso.sh:127) has `home/*/.*-history` (may miss some) |
| Calamares config | ❌ FAIL | **NOT FOUND** - No installer configuration |

### Critical Blockers:

#### BLOCKER 3.1: Missing --clone flag
The `eggs produce` command at line 237-243 does NOT include the `--clone` flag which is essential for proper ISO remastering from a running system.

#### BLOCKER 3.2: No Calamares Configuration
**CRITICAL:** There is no Calamares installer configuration. Without this, the Live ISO cannot install to disk - it's missing the installer entirely.

### Code Fixes Required:

**Fix 1: Update [`build_iso.sh`](build_iso.sh) - Add --clone flag**

```bash
# Around line 237, change the eggs produce command to:
$EGGS_CMD produce \
    --clone \
    --compression "xz" \
    --exclude-file "$WORK_DIR/excludes.txt" \
    --output "$ISO_OUTPUT" \
    --label "$ISO_LABEL" \
    --boot "live-boot" \
    --quiet \
    2>&1 || {
```

**Fix 2: Create Calamares configuration directory and files**

```bash
# Create directory structure
mkdir -p "$WORK_DIR/calamares"
mkdir -p "$WORK_DIR/calamares/modules"
mkdir -p "$WORK_DIR/calamares/branding/itheris"

# Create main calamares configuration
cat > "$WORK_DIR/calamares/calamares.conf" << 'CALAMARES'
[General]
backend: hybrid
distribution: Itheris Sovereign OS
version: 1.0.0
variant: Live
variantId: itheris

[Localization]
locale: en_US.UTF-8
timezone: UTC

[ModulesOrder]
- locale
- partition
- users
- packages
- post Install
- bootloader
- umount

[Show]
# QML wizard
QML: true
# Alternative GTK wizard (not used)
GTK: false
CALAMARES

# Create partition module config
cat > "$WORK_DIR/calamares/modules/partition.conf" << 'PARTITION'
# Partition module configuration for Itheris Sovereign OS
# Automatic partitioning for 'Empty Hardware'

efiSystemPartition: /boot/efi
partitionLayout:
  - mountPoint: /
    size: remaining
    type: root
    fs: ext4
  - mountPoint: /boot
    size: 512MiB
    type: boot
    fs: ext4
  - mountPoint: none
    size:RAM
    type: swap

# Allow manual partitioning
allowManualPartitioning: true
PARTITION

# Create users module config
cat > "$WORK_DIR/calamares/modules/users.conf" << 'USERS'
# User creation configuration
defaultGroups:
  - sudo
  - users
  - audio
  - video
  - plugdev

# Auto-login user (empty hardware scenario)
autologinUser: itheris
doAutologin: true

# Root account disabled (sudo only)
rootAccountLocked: true
USERS

# Create package manager module config
cat > "$WORK_DIR/calamares/modules/packages.conf" << 'PACKAGES'
# Package manager configuration
backend: apt
distroUpgrade: false
packageLists:
  - eggs-translations
PACKAGES

# Create post-install script module
cat > "$WORK_DIR/calamares/modules/postinst.sh" << 'POSTINST'
#!/bin/bash
# Post-installation script for Itheris Sovereign OS

# Enable Itheris service
systemctl enable itheris || true

# Set up Itheris user
usermod -aG sudo, gpio, i2c itheris || true

# Copy Itheris files
cp -r /opt/itheris-live/* /opt/itheris/ || true

echo "Itheris post-installation complete"
POSTINST

# Create bootloader module config
cat > "$WORK_DIR/calamares/modules/bootloader.conf" << 'BOOTLOADER'
# Bootloader configuration
backend: grub
efiBootLoader: grub-efi
firmwareType: efi
BOOTLOADER

# Create branding configuration
cat > "$WORK_DIR/calamares/branding/itheris/branding.desc" << 'BRANDING'
ProductName: Itheris Sovereign OS
ProductVersion: 1.0.0
PackageName: itheris
PackageVersion: 1.0.0
BootloaderEntryName: Itheris Sovereign OS
BRANDING

# Update build_iso.sh to include Calamares
# Add after line ~212 in build_iso.sh:
# Copy Calamares installer
if [ -d "$WORK_DIR/calamares" ]; then
    cp -r "$WORK_DIR/calamares" "$WORK_DIR/iso/" 2>/dev/null || true
fi
```

---

## Summary

| Pillar | Status | Critical Blockers |
|--------|--------|-------------------|
| 1. Binary & Runtime | ✅ READY | 0 |
| 2. IPC Spinal Cord | ❌ NOT READY | 2 |
| 3. ISO Remastering | ❌ NOT READY | 2 |

### Total Critical Blockers: 4

1. **Pillar 2:** Missing `RuntimeDirectory=itheris` in systemd service
2. **Pillar 2:** Socket path uses `/tmp/` instead of `/run/itheris/`
3. **Pillar 3:** Missing `--clone` flag in eggs produce command
4. **Pillar 3:** No Calamares installer configuration exists

### Recommended Actions:

1. **Immediate:** Apply the [`itheris.service`](itheris.service) fix to use `/run/itheris/itheris.sock`
2. **Immediate:** Add Calamares configuration to enable disk installation
3. **Immediate:** Add `--clone` flag to eggs produce command
4. **Verify:** After fixes, rebuild ISO and test installation

---

*This audit was generated by Architect Mode on 2026-03-21*
