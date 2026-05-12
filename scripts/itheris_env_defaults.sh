#!/bin/bash
# Shared runtime defaults for canonical ITHERIS startup.

set -euo pipefail

export ITHERIS_HOME="${ITHERIS_HOME:-$HOME/.itheris}"
export ITHERIS_RUN_DIR="${ITHERIS_RUN_DIR:-/run/itheris}"
export ITHERIS_LOG_DIR="${ITHERIS_LOG_DIR:-${ITHERIS_HOME}/logs}"
export ITHERIS_DATA_DIR="${ITHERIS_DATA_DIR:-${ITHERIS_HOME}/data}"

if ! mkdir -p "${ITHERIS_RUN_DIR}" 2>/dev/null; then
  export ITHERIS_RUN_DIR="${ITHERIS_HOME}/run"
  mkdir -p "${ITHERIS_RUN_DIR}"
fi
mkdir -p "${ITHERIS_LOG_DIR}" "${ITHERIS_DATA_DIR}"

export ITHERIS_SOCKET_PATH="${ITHERIS_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris.sock}"
export ITHERIS_ACTIONS_SOCKET_PATH="${ITHERIS_ACTIONS_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris_actions.sock}"
export ITHERIS_BRIDGE_SOCKET_PATH="${ITHERIS_BRIDGE_SOCKET_PATH:-${ITHERIS_RUN_DIR}/itheris_bridge.sock}"
export ITHERIS_DEPLOYMENT_PROFILE="${ITHERIS_DEPLOYMENT_PROFILE:-dev}"
export ITHERIS_STRICT_CONFIRMATION="${ITHERIS_STRICT_CONFIRMATION:-1}"

if [ -d "/opt/itheris/.cargo" ]; then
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
export JULIA_NUM_THREADS="${JULIA_NUM_THREADS:-2}"
export JULIA_CPU_THREADS="${JULIA_CPU_THREADS:-2}"
# Soft memory cap; lower to 1GiB if you still see swap pressure
export JULIA_MEMORY_LIMIT="${JULIA_MEMORY_LIMIT:-2GiB}"

# Optional: reduce ITHERIS logging noise to save a bit of CPU/IO
export RUST_LOG="${RUST_LOG:-warn}"
