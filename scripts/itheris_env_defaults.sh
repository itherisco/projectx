#!/bin/bash
# Shared runtime defaults for canonical ITHERIS startup.
# Canonical location: /run/itheris for synchronized Julia-Rust IPC (per SOP)

set -euo pipefail

# Read socket path from config file if available (for SuperNano mode support)
CONFIG_PATH="${HOME}/.itheris/itheris-config.json"
if [ -f "$CONFIG_PATH" ]; then
    CONFIG_SOCKET=$(python3 -c "import json; print(json.load(open('$CONFIG_PATH'))['ipc']['base_socket_path'])" 2>/dev/null || echo "")
    if [ -n "$CONFIG_SOCKET" ]; then
        # Verify the socket directory is writable, fallback if not
        CONFIG_DIR=$(dirname "$CONFIG_SOCKET")
        if [ -d "$CONFIG_DIR" ] && [ -w "$CONFIG_DIR" ]; then
            export ITHERIS_SOCKET_PATH="$CONFIG_SOCKET"
            export ITHERIS_HOME="${CONFIG_DIR}"
            export ITHERIS_RUN_DIR="${ITHERIS_HOME}"
        fi
    fi
fi

# Canonical IPC directory - fallback to user-writable /tmp/itheris for non-root users
export ITHERIS_HOME="${ITHERIS_HOME:-${HOME}/.itheris/run}"
export ITHERIS_RUN_DIR="${ITHERIS_RUN_DIR:-${ITHERIS_HOME}}"
export ITHERIS_LOG_DIR="${ITHERIS_LOG_DIR:-${HOME}/.itheris/logs}"
export ITHERIS_DATA_DIR="${ITHERIS_DATA_DIR:-${HOME}/.itheris/data}"

# Create and verify directories are writable
mkdir -p "${ITHERIS_RUN_DIR}" "${ITHERIS_LOG_DIR}" "${ITHERIS_DATA_DIR}" 2>/dev/null || true

# Socket paths - derived from ITHERIS_RUN_DIR (user-writable location)
export ITHERIS_SOCKET_PATH="${ITHERIS_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris.sock}"
export ITHERIS_ACTIONS_SOCKET_PATH="${ITHERIS_ACTIONS_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris_actions.sock}"
export ITHERIS_BRIDGE_SOCKET_PATH="${ITHERIS_BRIDGE_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris_bridge.sock}"
export ITHERIS_SENSOR_SOCKET_PATH="${ITHERIS_SENSOR_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris_sensor.sock}"
export ITHERIS_DEPLOYMENT_PROFILE="${ITHERIS_DEPLOYMENT_PROFILE:-supernano}"
export ITHERIS_EXECUTION_MODE="${ITHERIS_EXECUTION_MODE:-supernano}"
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

# Raw Julia binary path for Warden - prevents read-only filesystem sandbox crash
# This overrides the generic "julia" command with the full versioned path
export ITHERIS_JULIA_BIN="${ITHERIS_JULIA_BIN:-/home/badra/.julia/juliaup/julia-1.12.6+0.x64.linux.gnu/bin/julia}"
export JULIA_PATH="${JULIA_PATH:-${ITHERIS_JULIA_BIN}}"

# Memory monitoring thresholds
export ITHERIS_SWAP_THRESHOLD="${ITHERIS_SWAP_THRESHOLD:-80}"

# Optional: reduce ITHERIS logging noise to save a bit of CPU/IO
export RUST_LOG="${RUST_LOG:-warn}"

# Offline mode - prevents external network access and package registry calls
export ITHERIS_OFFLINE_MODE="${ITHERIS_OFFLINE_MODE:-true}"
export JULIA_OFFLINE="${JULIA_OFFLINE:-true}"

# ZMQ ports for chat and metrics
export ITHERIS_ZMQ_CHAT_PORT="${ITHERIS_ZMQ_CHAT_PORT:-5557}"
export ITHERIS_ZMQ_METRICS_PORT="${ITHERIS_ZMQ_METRICS_PORT:-5558}"
