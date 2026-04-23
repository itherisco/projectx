#!/bin/bash
# Start ITHERIS daemon in the background
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "${ALLOW_LEGACY_STARTUP:-0}" != "1" ]; then
  echo "[DEPRECATED] start_daemon.sh is disabled by default."
  echo "Use ./run_itheris.sh --no-tui (canonical runtime)."
  echo "Set ALLOW_LEGACY_STARTUP=1 to run this legacy script intentionally."
  exit 1
fi

cd "${SCRIPT_DIR}"
exec ./run_itheris.sh --no-tui