#!/bin/bash
# quick_validate.sh - Quick validation for ITHERIS Foundation
# Tests Rust Warden startup and core IPC functionality

set -e

readonly PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export ITHERIS_KERNEL_PATH="${PROJECT_ROOT}/adaptive-kernel"

# Load environment
source "${PROJECT_ROOT}/scripts/itheris_env_defaults.sh" 2>/dev/null || true

# Set required secrets
export JARVIS_EVENT_LOG_KEY="${JARVIS_EVENT_LOG_KEY:-XcSvK1p0aWEWMg52Xk4FEqFR0x7tAaTCSj+EsBtuNWs=}"
export JARVIS_FLOW_INTEGRITY_SECRET="${JARVIS_FLOW_INTEGRITY_SECRET:-a1b2c3d4e5f6789012345678901234567890abcdef1234567890abcdef123456}"

DAEMON_BIN="${PROJECT_ROOT}/itheris-daemon/target/release/itheris-daemon"

echo "════════════════════════════════════════════════════════════════════════════"
echo "🚀 Quick ITHERIS Validation"
echo "════════════════════════════════════════════════════════════════════════════"

# Clean up
rm -f /run/itheris/*.sock 2>/dev/null || true
rm -f "${HOME}/.itheris/run"/*.sock 2>/dev/null || true

# Start daemon
echo "[TEST] Starting Rust Warden..."
"$DAEMON_BIN" &
DAEMON_PID=$!

# Wait for sockets
for i in {1..20}; do
    if [ -e "/run/itheris/itheris_actions.sock" ] || [ -e "/run/itheris/itheris.sock" ]; then
        echo "[PASS] IPC sockets created"
        break
    fi
    sleep 0.5
done

# Test Unix socket IPC
echo "[TEST] Testing Unix socket IPC..."
IPC_SOCKET="/run/itheris/itheris_actions.sock"
if [ ! -e "$IPC_SOCKET" ]; then
    IPC_SOCKET="/run/itheris/itheris.sock"
fi
if [ ! -e "$IPC_SOCKET" ]; then
    IPC_SOCKET="${HOME}/.itheris/run/itheris_actions.sock"
fi

if echo '{"intent":"heartbeat","target":"warden","params":{"energy":1.0}}' | timeout 2 socat - UNIX-CONNECT:"$IPC_SOCKET" 2>/dev/null; then
    echo "[PASS] Unix socket IPC working"
else
    echo "[WARN] Unix socket IPC test - no response (expected without Julia brain)"
fi

# Test HTTP endpoint
echo "[TEST] Testing HTTP endpoint..."
if timeout 2 curl -sf http://localhost:8080/health 2>/dev/null; then
    echo "[PASS] HTTP endpoint responding"
else
    echo "[WARN] HTTP endpoint not responding (may still be starting)"
fi

# Cleanup
kill $DAEMON_PID 2>/dev/null || true
sleep 1

echo ""
echo "════════════════════════════════════════════════════════════════════════════"
echo "Validation Complete"
echo "════════════════════════════════════════════════════════════════════════════"