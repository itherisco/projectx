#!/bin/bash
# Deprecated wrapper: canonical runtime is project-root run_itheris.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [ "${ALLOW_LEGACY_STARTUP:-0}" != "1" ]; then
  echo "[DEPRECATED] scripts/start_itheris.sh is disabled by default."
  echo "Use ./run_itheris.sh (canonical runtime)."
  echo "Set ALLOW_LEGACY_STARTUP=1 only for intentional legacy compatibility testing."
  exit 1
fi

exec "${PROJECT_ROOT}/run_itheris.sh" "$@"
