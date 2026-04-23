#!/bin/bash
# ITHERIS Kernel Startup Script
# This script starts the ZMQ Bridge for GUI connectivity

# DEPRECATED: kept for historical compatibility only.
# Canonical entrypoint is ./run_itheris.sh
if [ "${ALLOW_LEGACY_STARTUP:-0}" != "1" ]; then
  echo "[DEPRECATED] adaptive-kernel/run_daemon.sh is disabled by default."
  echo "Use ./run_itheris.sh (canonical runtime)."
  echo "Set ALLOW_LEGACY_STARTUP=1 only for intentional legacy compatibility testing."
  exit 1
fi

set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec "${PROJECT_ROOT}/run_itheris.sh" "$@"