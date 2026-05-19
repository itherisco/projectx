#!/usr/bin/env bash
set -euo pipefail

echo "[*] Initializing ITHERIS local directory architecture..."

# 1. Runtime socket directory (volatile RAM-backed or system run)
sudo mkdir -p /run/itheris
sudo chown -R badra:badra /run/itheris
sudo chmod 755 /run/itheris

# 2. Local fallback runtime directory
mkdir -p /home/badra/.itheris/run
chmod 700 /home/badra/.itheris
chmod 755 /home/badra/.itheris/run

# 3. System logging directory
sudo mkdir -p /var/log/itheris
sudo chown -R badra:badra /var/log/itheris
sudo chmod 755 /var/log/itheris

echo "[+] Filesystem alignment complete. Required runtime targets provisioned."