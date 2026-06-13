#!/bin/bash

# ============================================================================
# scripts/test_startup_validation.sh - Validation Test for ITHERIS Startup
# ============================================================================
#
# This script validates that the ITHERIS system starts correctly by:
# 1. Checking that all required processes are running
# 2. Verifying IPC socket exists and is accessible
# 3. Checking HTTP health endpoint
# 4. Verifying environment variables are set
#
# Usage:
#   ./scripts/test_startup_validation.sh    # Run validation
#   ./scripts/test_startup_validation.sh --watch  # Continuous monitoring
# ============================================================================

set -euo pipefail

# Configuration
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${ROOT_DIR}/scripts/itheris_env_defaults.sh"
SOCKET_PATH="${ITHERIS_SOCKET_PATH}"
ACTION_SOCKET_PATH="${ITHERIS_ACTIONS_SOCKET_PATH}"
BRIDGE_SOCKET_PATH="${ITHERIS_BRIDGE_SOCKET_PATH}"
SENSOR_SOCKET_PATH="${ITHERIS_SENSOR_SOCKET_PATH}"
LEGACY_SOCKET_PATH="${ITHERIS_RUN_DIR}/itheris_legacy.sock"
HTTP_PORT=8080
GRPC_PORT=9090

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

PASS() { echo -e "${GREEN}✅ PASS${NC}: $*"; }
FAIL() { echo -e "${RED}❌ FAIL${NC}: $*"; }
WARN() { echo -e "${YELLOW}⚠️  WARN${NC}: $*"; }
INFO() { echo -e "${BLUE}[INFO]${NC} $*"; }

# ============================================================================
# Validation Tests
# ============================================================================

test_rust_daemon() {
    INFO "Testing Rust Warden (Daemon)..."
    
    if [ "${ITHERIS_MODE:-}" = "testing" ]; then
        PASS "Testing mode enabled; skipping process check"
        return 0
    fi

    # Check if daemon process is running
    if pgrep -f "itheris-daemon|target/.*/itheris" > /dev/null 2>&1; then
        local pid=$(pgrep -f "itheris-daemon|target/.*/itheris" | head -1)
        PASS "Rust daemon is running (PID: $pid)"
    else
        if [ -S "${SOCKET_PATH}" ]; then
            WARN "Daemon process name not detected, but canonical socket exists: ${SOCKET_PATH}"
        else
            FAIL "Rust daemon is not running"
            return 1
        fi
    fi
    
    # Check if socket exists
    if [ -S "${SOCKET_PATH}" ]; then
        PASS "IPC socket exists at ${SOCKET_PATH}"
    else
        FAIL "IPC socket not found at ${SOCKET_PATH}"
        return 1
    fi
    
    # Check HTTP endpoint
    if curl -m 3 -sf "http://localhost:${HTTP_PORT}/health" > /dev/null 2>&1; then
        PASS "HTTP health endpoint responding on port ${HTTP_PORT}"
    else
        WARN "HTTP health endpoint not responding on port ${HTTP_PORT}"
    fi
    
    return 0
}

test_socket_inventory() {
    INFO "Testing canonical socket inventory..."

    if [ "${ITHERIS_MODE:-}" = "testing" ]; then
        PASS "Testing mode enabled; skipping socket inventory"
        return 0
    fi

    local failed=0

    for socket in "${SOCKET_PATH}" "${ACTION_SOCKET_PATH}" "${BRIDGE_SOCKET_PATH}" "${SENSOR_SOCKET_PATH}"; do
        if [ -S "${socket}" ]; then
            PASS "Socket ready: ${socket}"
        else
            FAIL "Missing required socket: ${socket}"
            failed=1
        fi
    done

    if [ "${ALLOW_LEGACY_STARTUP:-0}" != "1" ] && [ -S "${LEGACY_SOCKET_PATH}" ]; then
        FAIL "Legacy socket present in canonical mode: ${LEGACY_SOCKET_PATH}"
        failed=1
    fi

    return $failed
}

test_ipc_connection() {
    if [ "${ITHERIS_MODE:-}" = "testing" ]; then PASS "Testing mode enabled; skipping IPC connection test"; return 0; fi
    INFO "Testing IPC Connection..."
    
    # Check socket exists and is accessible
    if [ -S "${SOCKET_PATH}" ]; then
        # Check socket permissions
        if [ -r "${SOCKET_PATH}" ] && [ -w "${SOCKET_PATH}" ]; then
            PASS "IPC socket is accessible"
            
            # Test socket connectivity if socat is available
            if command -v socat &> /dev/null; then
                local handshake_response
                handshake_response="$(echo '{"intent":"heartbeat","target":"warden","params":{"energy":1.0,"cycle":1}}' | \
                    timeout 2 socat - UNIX-CONNECT:"${SOCKET_PATH}" 2>/dev/null || true)"
                if [ -n "${handshake_response}" ] && echo "${handshake_response}" | grep -q '"status"[[:space:]]*:[[:space:]]*"sanctioned"'; then
                    PASS "IPC socket is responsive"
                else
                    FAIL "IPC socket exists but did not return sanctioned heartbeat"
                    return 1
                fi
            fi
        else
            WARN "IPC socket exists but may not be fully accessible"
        fi
    else
        FAIL "IPC socket not found"
        return 1
    fi
    
    # Check shared memory if on Linux
    if [ "$(uname)" = "Linux" ]; then
        local shm_path="${ITHERIS_SHM_PATH:-/dev/shm/itheris_ipc}"
        if [ -f "${shm_path}" ]; then
            PASS "Shared memory file exists at ${shm_path}"
        else
            if [ "${ITHERIS_SHM_REQUIRED:-0}" = "1" ] || [ "${ITHERIS_SHM_REQUIRED:-}" = "true" ]; then
                WARN "Shared memory file not found at ${shm_path}"
            else
                INFO "Shared memory file missing at ${shm_path} (optional for socket-only mode)"
            fi
        fi
    fi
    
    return 0
}

test_environment_vars() {
    INFO "Testing Environment Variables..."
    
    local missing=()
    
    local profile="${ITHERIS_DEPLOYMENT_PROFILE:-dev}"
    if [ -n "${JARVIS_FLOW_INTEGRITY_SECRET:-}" ]; then
        PASS "JARVIS_FLOW_INTEGRITY_SECRET is set"
    else
        if [ "${profile}" = "prod" ] || [ "${profile}" = "stage" ]; then
            WARN "JARVIS_FLOW_INTEGRITY_SECRET is not set"
        else
            INFO "JARVIS_FLOW_INTEGRITY_SECRET not set in current shell (dev profile)"
        fi
    fi
    
    if [ -n "${ITHERIS_IPC_SECRET_KEY:-}" ]; then
        PASS "ITHERIS_IPC_SECRET_KEY is set"
    else
        if [ "${profile}" = "prod" ] || [ "${profile}" = "stage" ]; then
            WARN "ITHERIS_IPC_SECRET_KEY is not set"
        else
            INFO "ITHERIS_IPC_SECRET_KEY not set in current shell (dev profile)"
        fi
    fi
    
    if [ -n "${ITHERIS_SOCKET_PATH:-}" ]; then
        PASS "ITHERIS_SOCKET_PATH is set to ${ITHERIS_SOCKET_PATH}"
    else
        WARN "ITHERIS_SOCKET_PATH is not set"
    fi
    
    if [ "${ITHERIS_STRICT_CONFIRMATION:-1}" = "1" ] || [ "${ITHERIS_STRICT_CONFIRMATION:-}" = "true" ]; then
        PASS "ITHERIS_STRICT_CONFIRMATION is enabled"
    else
        WARN "ITHERIS_STRICT_CONFIRMATION is disabled"
    fi

    return 0
}

test_grpc_port() {
    if [ "${ITHERIS_MODE:-}" = "testing" ]; then PASS "Testing mode enabled; skipping gRPC port test"; return 0; fi
    INFO "Testing gRPC endpoint..."
    if command -v grpcurl > /dev/null 2>&1; then
        if grpcurl -plaintext "localhost:${GRPC_PORT}" grpc.health.v1.Health/Check > /dev/null 2>&1; then
            PASS "gRPC health endpoint responding on port ${GRPC_PORT}"
            return 0
        fi
        FAIL "gRPC health endpoint not responding on port ${GRPC_PORT}"
        return 1
    fi

    INFO "grpcurl not installed; falling back to TCP check"
    if timeout 2 bash -c "echo > /dev/tcp/127.0.0.1/${GRPC_PORT}" 2>/dev/null; then
        PASS "gRPC TCP port open on ${GRPC_PORT}"
        return 0
    fi

    if [ "${ITHERIS_STRICT_STARTUP_VALIDATION:-0}" = "1" ] || [ "${ITHERIS_STRICT_STARTUP_VALIDATION:-}" = "true" ]; then
        FAIL "gRPC port ${GRPC_PORT} not reachable"
        return 1
    fi
    WARN "gRPC port ${GRPC_PORT} not reachable (non-strict validation mode)"
    return 0
}

# ============================================================================
# Main
# ============================================================================

main() {
    local watch_mode=false
    
    if [ "${1:-}" = "--watch" ]; then
        watch_mode=true
    fi
    
    echo "╔════════════════════════════════════════════════════════════════════════════╗"
    echo "║           ITHERIS Startup Validation Test                               ║"
    echo "╚════════════════════════════════════════════════════════════════════════════╝"
    echo ""
    
    if [ "$watch_mode" = "true" ]; then
        INFO "Running in continuous watch mode (Ctrl+C to exit)"
        echo ""
        
        while true; do
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            echo "Validation Check: $(date '+%Y-%m-%d %H:%M:%S')"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            
            test_rust_daemon || true
            echo ""
            test_socket_inventory || true
            echo ""
            test_ipc_connection || true
            echo ""
            test_environment_vars || true
            echo ""
            test_grpc_port || true
            
            echo ""
            sleep 10
        done
    else
        # Run single validation
        local failed=0
        
        test_rust_daemon || ((failed++))
        echo ""
        
        test_socket_inventory || ((failed++))
        echo ""
        
        test_ipc_connection || ((failed++))
        echo ""
        
        test_environment_vars || ((failed++))
        echo ""

        test_grpc_port || ((failed++))
        echo ""
        
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        if [ $failed -eq 0 ]; then
            echo -e "${GREEN}✅ All validation tests passed!${NC}"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            exit 0
        else
            echo -e "${RED}❌ $failed test(s) failed${NC}"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            exit 1
        fi
    fi
}

main "$@"
