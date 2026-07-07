#!/usr/bin/env bash
set -euo pipefail

echo "[*] Initializing ITHERIS local directory architecture..."

# 1. Runtime socket directory (volatile RAM-backed or system run)
sudo mkdir -p /run/itheris 2>/dev/null || mkdir -p /run/itheris
sudo chown -R badra:badra /run/itheris 2>/dev/null || true
sudo chmod 755 /run/itheris 2>/dev/null || true

# 2. Local fallback runtime directory
mkdir -p ${HOME}/.itheris/run
chmod 700 ${HOME}/.itheris 2>/dev/null || true
chmod 755 ${HOME}/.itheris/run

# 3. System logging directory
sudo mkdir -p /var/log/itheris 2>/dev/null || mkdir -p ${HOME}/.itheris/logs
sudo chown -R badra:badra /var/log/itheris 2>/dev/null || true
sudo chmod 755 /var/log/itheris 2>/dev/null || true

# Generate security secrets for IPC crypto parity (suppress warnings)
if [ -f "scripts/generate_secrets.sh" ]; then
    bash scripts/generate_secrets.sh 2>/dev/null || true
fi

echo "[+] Filesystem alignment complete. Required runtime targets provisioned."