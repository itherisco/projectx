#!/usr/bin/env bash
# Generate security secrets and configure ITHERIS environment
# Run this script to suppress security warnings for development/testing

set -euo pipefail

SECRETS_FILE="${HOME}/.itheris/secrets.env"

# Load existing secrets if present
if [ -f "${SECRETS_FILE}" ]; then
    source "${SECRETS_FILE}" 2>/dev/null || true
fi

# Directory setup
mkdir -p "${HOME}/.itheris/run" "${HOME}/.itheris/logs" "${HOME}/.itheris/data"
chmod 700 "${HOME}/.itheris"
chmod 755 "${HOME}/.itheris/run" "${HOME}/.itheris/logs" "${HOME}/.itheris/data"

# Generate 32-byte (64 hex char) flow integrity secret
# This is required for IPC crypto parity between Rust and Julia
if [ -z "${JARVIS_FLOW_INTEGRITY_SECRET:-}" ]; then
    echo "🔐 Generating JARVIS_FLOW_INTEGRITY_SECRET (32 bytes for HMAC-SHA256)..."
    export JARVIS_FLOW_INTEGRITY_SECRET=$(openssl rand -hex 32)
    echo "export JARVIS_FLOW_INTEGRITY_SECRET='${JARVIS_FLOW_INTEGRITY_SECRET}'" >> "${HOME}/.itheris/secrets.env"
    echo "[+] Generated secure flow integrity secret"
fi

# Generate secure key for kernel approval verification
if [ -z "${ITHERIS_SECURE_KEY:-}" ]; then
    echo "🔐 Generating ITHERIS_SECURE_KEY (32 bytes)..."
    export ITHERIS_SECURE_KEY=$(openssl rand -hex 32)
    echo "export ITHERIS_SECURE_KEY='${ITHERIS_SECURE_KEY}'" >> "${HOME}/.itheris/secrets.env"
    echo "[+] Generated secure kernel key"
fi

# Generate event log encryption key
if [ -z "${JARVIS_EVENT_LOG_KEY:-}" ]; then
    echo "🔐 Generating JARVIS_EVENT_LOG_KEY (32 bytes)..."
    export JARVIS_EVENT_LOG_KEY=$(openssl rand -hex 32)
    echo "export JARVIS_EVENT_LOG_KEY='${JARVIS_EVENT_LOG_KEY}'" >> "${HOME}/.itheris/secrets.env"
    echo "[+] Generated event log encryption key"
fi

# Create hardware simulation marker (for systems without TPM/GPIO)
# When this file exists, the hardware modules will use simulation mode gracefully
mkdir -p "${HOME}/.itheris/run"
touch "${HOME}/.itheris/run/software_simulation_mode"

echo ""
echo "[+] Security secrets generated. Add to your shell profile:"
echo "    source ${HOME}/.itheris/secrets.env"
echo ""
echo "[i] Note: For hardware-anchored security (TPM, GPIO watchdog), run as root with hardware-security feature."