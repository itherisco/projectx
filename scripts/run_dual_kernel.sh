#!/bin/bash
# Dual Kernel Startup Script
# Starts Rust Itheris Kernel (Ring 0) first, then Julia Adaptive Kernel (Ring 3)

# DEPRECATED: kept for historical compatibility only.
# Canonical entrypoint is ./run_itheris.sh
if [ "${ALLOW_LEGACY_STARTUP:-0}" != "1" ]; then
  echo "[DEPRECATED] scripts/run_dual_kernel.sh is disabled by default."
  echo "Use ./run_itheris.sh (canonical runtime)."
  echo "Set ALLOW_LEGACY_STARTUP=1 only for intentional legacy compatibility testing."
  exit 1
fi

set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec "${PROJECT_DIR}/run_itheris.sh" "$@"
