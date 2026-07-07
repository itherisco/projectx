#!/bin/bash
# ITHERIS Offline Environment Setup
# Source this before starting the Warden to ensure sovereign offline operation

# Load security secrets first (suppress IPC crypto warnings)
if [ -f "${HOME}/.itheris/secrets.env" ]; then
    source "${HOME}/.itheris/secrets.env" 2>/dev/null || true
fi

export JULIA_OFFLINE="true"
export JULIA_PKG_OFFLINE="true"
export JULIA_PKG_USE_LIBGIT2="false"
export JULIA_PKG_SERVER=""

# Memory optimization for low-spec hardware (4GB RAM)
export JULIA_GC_MAX_MEMORY="3G"
export JULIA_NUM_THREADS="1"

# Itheris-specific
export ITHERIS_RUNTIME_MODE="integrated"
export ITHERIS_INITIAL_TRUST_LEVEL="TRUST_LIMITED"
export ITHERIS_MEMORY_PRESSURE_MODE="aggressive"

echo "[Offline Env] Configured for sovereign offline operation"
echo "[Offline Env] Memory limit: 3GB heap"
echo "[Offline Env] Network: DISABLED"
