#!/bin/bash
# Shared runtime defaults for canonical ITHERIS startup.
# Canonical location: /tmp/itheris for synchronized Julia-Rust IPC

set -euo pipefail

# Ensure runtime directory is writable by current user
export ITHERIS_HOME="${ITHERIS_HOME:-/tmp/itheris}"
export ITHERIS_RUN_DIR="${ITHERIS_RUN_DIR:-${ITHERIS_HOME}}"
export ITHERIS_LOG_DIR="${ITHERIS_LOG_DIR:-${ITHERIS_HOME}/logs}"
export ITHERIS_DATA_DIR="${ITHERIS_DATA_DIR:-${ITHERIS_HOME}/data}"

# Create and verify directories are writable
mkdir -p "${ITHERIS_RUN_DIR}" "${ITHERIS_LOG_DIR}" "${ITHERIS_DATA_DIR}" 2>/dev/null || true

export ITHERIS_SOCKET_PATH="${ITHERIS_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris.sock}"
export ITHERIS_ACTIONS_SOCKET_PATH="${ITHERIS_ACTIONS_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris_actions.sock}"
export ITHERIS_BRIDGE_SOCKET_PATH="${ITHERIS_BRIDGE_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris_bridge.sock}"
export ITHERIS_DEPLOYMENT_PROFILE="${ITHERIS_DEPLOYMENT_PROFILE:-dev}"
export ITHERIS_STRICT_CONFIRMATION="${ITHERIS_STRICT_CONFIRMATION:-1}"

if [ -d "/opt/itheris/.cargo" ] && [ -w "/opt/itheris/.cargo" ] && [ -w "/opt/itheris/.cargo/registry" ]; then
    export CARGO_HOME="/opt/itheris/.cargo"
    export RUSTUP_HOME="/opt/itheris/.rustup"
fi
if [ -d "/opt/itheris/bin" ]; then
    export PATH="/opt/itheris/bin:$PATH"
fi
if [ -d "/opt/itheris/.cargo/bin" ]; then
    export PATH="/opt/itheris/.cargo/bin:$PATH"
fi

# Low‑resource defaults for Julia on constrained systems
export JULIA_NUM_THREADS="${JULIA_NUM_THREADS:-1}"
export JULIA_CPU_THREADS="${JULIA_CPU_THREADS:-1}"
# Soft memory cap; reduced to prevent high memory usage
export JULIA_MEMORY_LIMIT="${JULIA_MEMORY_LIMIT:-4GiB}"

# Memory monitoring thresholds
export ITHERIS_SWAP_THRESHOLD="${ITHERIS_SWAP_THRESHOLD:-80}"

# Optional: reduce ITHERIS logging noise to save a bit of CPU/IO
export RUST_LOG="${RUST_LOG:-warn}"
