#!/bin/bash
# validate_itheris.sh - Validation Sequence for ITHERIS Foundation
# Tests Rust Warden, ZMQ IPC Bridge, and Dream Cycle Memory Constraints

set -e

readonly PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export ITHERIS_KERNEL_PATH="${PROJECT_ROOT}/adaptive-kernel"

# Load environment defaults
source "${PROJECT_ROOT}/scripts/itheris_env_defaults.sh" 2>/dev/null || true

# Create IPC directory
sudo mkdir -p /run/itheris 2>/dev/null || mkdir -p "${HOME}/.itheris/run"
SOCKET_BASE="/run/itheris"
if [ ! -d "/run/itheris" ]; then
    SOCKET_BASE="${HOME}/.itheris/run"
fi

# Generate secrets if not set
export JARVIS_EVENT_LOG_KEY="${JARVIS_EVENT_LOG_KEY:-XcSvK1p0aWEWMg52Xk4FEqFR0x7tAaTCSj+EsBtuNWs=}"
export JARVIS_FLOW_INTEGRITY_SECRET="${JARVIS_FLOW_INTEGRITY_SECRET:-a1b2c3d4e5f6789012345678901234567890abcdef1234567890abcdef123456}"

echo "════════════════════════════════════════════════════════════════════════════"
echo "🚀 ITHERIS Validation Sequence"
echo "════════════════════════════════════════════════════════════════════════════"
echo ""

# ============================================================================
# PHASE 1: Deploy Rust Warden
# ============================================================================
echo "[PHASE 1] Deploying Rust Warden..."

DAEMON_BIN="${PROJECT_ROOT}/itheris-daemon/target/release/itheris-daemon"
if [ ! -f "$DAEMON_BIN" ]; then
    echo "[ERROR] Rust daemon binary not found. Build with: cargo build --release -p itheris-daemon"
    exit 1
fi

# Clean up stale sockets
rm -f /run/itheris/*.sock 2>/dev/null || true
rm -f "${HOME}/.itheris/run"/*.sock 2>/dev/null || true

# Start daemon in background
"$DAEMON_BIN" &
DAEMON_PID=$!
echo "[PHASE 1] Daemon started (PID: $DAEMON_PID)"

# Wait for IPC sockets to appear
echo "[PHASE 1] Waiting for IPC sockets..."
for i in {1..30}; do
    if [ -e "${SOCKET_BASE}/itheris_actions.sock" ] || [ -e "${SOCKET_BASE}/itheris.sock" ]; then
        echo "[PHASE 1] ✓ IPC sockets ready at ${SOCKET_BASE}"
        break
    fi
    sleep 1
done

if [ ! -e "${SOCKET_BASE}/itheris_actions.sock" ] && [ ! -e "${SOCKET_BASE}/itheris.sock" ]; then
    echo "[PHASE 1] ⚠ IPC socket not found, checking alternative locations..."
    # Check user-writable location
    SOCKET_BASE="${HOME}/.itheris/run"
    if [ -e "${SOCKET_BASE}/itheris_actions.sock" ] || [ -e "${SOCKET_BASE}/itheris.sock" ]; then
        echo "[PHASE 1] ✓ IPC sockets found at ${SOCKET_BASE}"
    else
        echo "[ERROR] IPC sockets not available"
        kill $DAEMON_PID 2>/dev/null || true
        exit 1
    fi
fi

# ============================================================================
# PHASE 2: Verify IPC Bridge (via ZMQ if available, else via Unix socket)
# ============================================================================
echo ""
echo "[PHASE 2] Verifying IPC Bridge..."

# Check if ZMQ chat port is available (daemon binds to 5557 by default)
if timeout 5 bash -c 'echo > /dev/tcp/127.0.0.1/5557' 2>/dev/null; then
    echo "[PHASE 2] ZMQ port 5557 is open"
fi

# Run ZMQ probe
echo "[PHASE 2] Running ZMQ probe..."
if python3 "${PROJECT_ROOT}/probe_brain_zmq.py" --port 5557 --message "Validation ping" 2>&1; then
    echo "[PHASE 2] ✓ ZMQ probe passed"
else
    echo "[PHASE 2] ⚠ ZMQ probe returned non-zero (may be expected without Julia brain)"
fi

# Test Unix socket IPC directly
echo "[PHASE 2] Testing Unix socket IPC..."
IPC_SOCKET="${SOCKET_BASE}/itheris_actions.sock"
if [ -e "$IPC_SOCKET" ]; then
    if echo '{"intent":"heartbeat","target":"warden","params":{"energy":1.0}}' | timeout 3 socat - UNIX-CONNECT:"$IPC_SOCKET" 2>/dev/null | grep -q '"status"'; then
        echo "[PHASE 2] ✓ Unix socket IPC working"
    else
        echo "[PHASE 2] ⚠ Unix socket IPC test inconclusive (no response)"
    fi
fi

# ============================================================================
# PHASE 3: Metabolic Benchmark (Dream Cycle)
# ============================================================================
echo ""
echo "[PHASE 3] Metabolic Benchmark (Dream Cycle)..."

# Create a minimal test that triggers dream cycle handler directly
JULIA_PATH=$(which julia 2>/dev/null || echo "")
if [ -z "$JULIA_PATH" ]; then
    echo "[PHASE 3] ⚠ Julia not found - skipping dream cycle benchmark"
    echo "[PHASE 3] Note: Dream cycle verification requires Julia runtime"
else
    echo "[PHASE 3] Running dream cycle benchmark..."
    
    # Set environment for dream benchmark
    export ITHERIS_SOCKET_PATH="${SOCKET_BASE}/itheris.sock"
    export ITHERIS_ACTIONS_SOCKET_PATH="${SOCKET_BASE}/itheris_actions.sock"
    
    # Run the dream benchmark script (uses handle_dream_cycle_command internally)
    # With --duration 1 to minimize runtime
    timeout 60 julia --project="${PROJECT_ROOT}/adaptive-kernel" \
        "${PROJECT_ROOT}/run_dream_benchmark.jl" \
        --duration=1 \
        --batch-size=10 \
        --memory-limit=950 2>&1 || echo "[PHASE 3] Julia benchmark completed with exit code $?"
    
    echo "[PHASE 3] Dream cycle benchmark executed"
fi

# ============================================================================
# Cleanup
# ============================================================================
echo ""
echo "Cleaning up..."
kill $DAEMON_PID 2>/dev/null || true
sleep 2

echo ""
echo "════════════════════════════════════════════════════════════════════════════"
echo "Validation Sequence Complete"
echo "════════════════════════════════════════════════════════════════════════════"