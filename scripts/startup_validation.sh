#!/bin/bash
# startup_validation.sh - Proper startup sequencing for ITHERIS
# Implements race-condition-free startup by waiting for all IPC sockets before proceeding

set -euo pipefail

# ============================================================================
# Configuration
# ============================================================================

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
source "${SCRIPT_DIR}/itheris_env_defaults.sh"

# Timeouts
readonly DAEMON_STARTUP_TIMEOUT=60
readonly SOCKET_WAIT_TIMEOUT=45
readonly SOCKET_CHECK_INTERVAL=1

# Socket paths (from env defaults)
readonly ACTIONS_SOCKET="${ITHERIS_ACTIONS_SOCKET_PATH}"
readonly BRIDGE_SOCKET="${ITHERIS_BRIDGE_SOCKET_PATH}"
readonly SENSOR_SOCKET="${ITHERIS_SENSOR_SOCKET_PATH}"
readonly MAIN_SOCKET="${ITHERIS_SOCKET_PATH}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# ============================================================================
# Logging Functions
# ============================================================================

log_info() { echo -e "${GREEN}[INFO]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
log_step() { echo -e "${BLUE}[STEP]${NC} $*"; }

# ============================================================================
# Step 1: Stop existing ITHERIS processes
# ============================================================================

stop_existing_processes() {
    log_step "Stopping existing ITHERIS processes"

    local pids=""
    pids=$(pgrep -f "itheris-daemon" 2>/dev/null || true)
    local julia_pids
    julia_pids=$(pgrep -f "run.jl" 2>/dev/null || true)
    local julia_ak_pids
    julia_ak_pids=$(pgrep -f "julia.*adaptive-kernel" 2>/dev/null || true)

    for pid in ${pids} ${julia_pids} ${julia_ak_pids}; do
        if [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then
            log_warn "Stopping process PID $pid"
            kill -TERM "$pid" 2>/dev/null || true
        fi
    done
    sleep 2
    # Force kill any remaining
    for pid in ${pids} ${julia_pids} ${julia_ak_pids}; do
        if [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then
            log_warn "Force killing process PID $pid"
            kill -9 "$pid" 2>/dev/null || true
        fi
    done
    log_info "Existing processes stopped"
}

# ============================================================================
# Step 2: Clean up stale socket files
# ============================================================================

cleanup_stale_sockets() {
    log_step "Cleaning up stale socket files"

    local sockets="${ACTIONS_SOCKET} ${BRIDGE_SOCKET} ${SENSOR_SOCKET} ${MAIN_SOCKET}"
    local cleaned=0

    for socket in ${sockets}; do
        if [ -e "${socket}" ]; then
            log_warn "Removing stale socket: ${socket}"
            rm -f "${socket}"
            cleaned=$((cleaned + 1))
        fi
    done

    # Also clean shared memory
    for shm in /dev/shm/itheris_ipc /tmp/itheris_ipc; do
        if [ -e "${shm}" ]; then
            rm -f "${shm}"
            log_info "Removed shared memory: ${shm}"
        fi
    done

    if [ $cleaned -gt 0 ]; then
        log_info "Cleaned $cleaned stale socket(s)"
    else
        log_info "No stale sockets to clean"
    fi
}

# ============================================================================
# Step 3: Start Rust daemon
# ============================================================================

start_rust_daemon() {
    log_step "Starting Rust daemon"

    local daemon_bin="${PROJECT_ROOT}/itheris-daemon/target/release/itheris-daemon"

    if [ ! -f "${daemon_bin}" ]; then
        log_error "Daemon binary not found at ${daemon_bin}"
        log_info "Attempting to build daemon..."
        cd "${PROJECT_ROOT}/itheris-daemon"
        cargo build --release
        cd "${PROJECT_ROOT}"
        if [ ! -f "${daemon_bin}" ]; then
            log_error "Daemon build failed"
            return 1
        fi
    fi

    # Start daemon in background
    log_info "Launching itheris-daemon..."
    cd "${PROJECT_ROOT}"
    "${daemon_bin}" &
    DAEMON_PID=$!
    echo "${DAEMON_PID}" > "${ITHERIS_RUN_DIR}/daemon.pid"

    log_info "Daemon started (PID: ${DAEMON_PID})"
}

# ============================================================================
# Step 4: Wait for all three IPC sockets to be created
# ============================================================================

wait_for_sockets() {
    log_step "Waiting for IPC sockets to be created"

    local timeout_counter=0
    local sockets_ready=true

    while [ $timeout_counter -lt $SOCKET_WAIT_TIMEOUT ]; do
        sockets_ready=true

        # Check main socket
        if [ ! -e "${MAIN_SOCKET}" ]; then
            sockets_ready=false
        fi

        # Check actions socket
        if [ ! -e "${ACTIONS_SOCKET}" ]; then
            sockets_ready=false
        fi

        # Check bridge socket
        if [ ! -e "${BRIDGE_SOCKET}" ]; then
            sockets_ready=false
        fi

        # Check sensor socket
        if [ ! -e "${SENSOR_SOCKET}" ]; then
            sockets_ready=false
        fi

        if [ "$sockets_ready" = true ]; then
            log_info "All IPC sockets created successfully"
            echo "  Main socket: ${MAIN_SOCKET}"
            echo "  Actions socket: ${ACTIONS_SOCKET}"
            echo "  Bridge socket: ${BRIDGE_SOCKET}"
            echo "  Sensor socket: ${SENSOR_SOCKET}"
            return 0
        fi

        sleep $SOCKET_CHECK_INTERVAL
        timeout_counter=$((timeout_counter + 1))

        if [ $((timeout_counter % 5)) -eq 0 ]; then
            log_warn "Still waiting for sockets... (${timeout_counter}/${SOCKET_WAIT_TIMEOUT}s)"
        fi
    done

    log_error "Timed out waiting for IPC sockets"
    log_error "Main socket exists: $( [ -e "${MAIN_SOCKET}" ] && echo 'yes' || echo 'no' )"
    log_error "Actions socket exists: $( [ -e "${ACTIONS_SOCKET}" ] && echo 'yes' || echo 'no' )"
    log_error "Bridge socket exists: $( [ -e "${BRIDGE_SOCKET}" ] && echo 'yes' || echo 'no' )"
    log_error "Sensor socket exists: $( [ -e "${SENSOR_SOCKET}" ] && echo 'yes' || echo 'no' )"
    return 1
}

# ============================================================================
# Step 5: Verify socket accessibility
# ============================================================================

verify_socket_accessibility() {
    log_step "Verifying socket accessibility"

    local all_accessible=true

    for socket in "${MAIN_SOCKET}" "${ACTIONS_SOCKET}" "${BRIDGE_SOCKET}" "${SENSOR_SOCKET}"; do
        if [ -e "${socket}" ]; then
            if [ -S "${socket}" ]; then
                log_info "Socket verified: ${socket} (type: unix domain socket)"
            else
                log_warn "File exists but is not a socket: ${socket}"
                all_accessible=false
            fi
        else
            log_error "Socket not found: ${socket}"
            all_accessible=false
        fi
    done

    if [ "$all_accessible" = true ]; then
        log_info "All sockets are accessible"
        return 0
    else
        log_error "Some sockets are not accessible"
        return 1
    fi
}

# ============================================================================
# Step 6: Optionally start Julia process
# ============================================================================

start_julia_process() {
    if [ "${START_JULIA:-false}" = "true" ]; then
        log_step "Starting Julia process"

        if ! command -v julia &> /dev/null; then
            log_warn "Julia not found, skipping Julia process start"
            return 0
        fi

        if [ ! -f "${PROJECT_ROOT}/adaptive-kernel/src/run.jl" ]; then
            log_warn "Julia run script not found, skipping"
            return 0
        fi

        cd "${PROJECT_ROOT}"
        julia --project="${PROJECT_ROOT}" "${PROJECT_ROOT}/adaptive-kernel/src/run.jl" &
        JULIA_PID=$!
        echo "${JULIA_PID}" > "${ITHERIS_RUN_DIR}/julia.pid"
        log_info "Julia process started (PID: ${JULIA_PID})"
    else
        log_info "Julia process start skipped (set START_JULIA=true to enable)"
    fi
}

# ============================================================================
# Main execution
# ============================================================================

main() {
    echo ""
    echo "════════════════════════════════════════════════════════════════════════════"
    echo "🚀 ITHERIS Startup Validation"
    echo "════════════════════════════════════════════════════════════════════════════"
    echo ""

    # Step 1: Stop existing processes
    stop_existing_processes

    # Step 2: Clean up stale sockets
    cleanup_stale_sockets

    # Step 3: Start Rust daemon
    start_rust_daemon

    # Step 4: Wait for all IPC sockets (critical - avoids race condition)
    if ! wait_for_sockets; then
        log_error "Startup failed: sockets not created"
        exit 1
    fi

    # Step 5: Verify socket accessibility
    if ! verify_socket_accessibility; then
        log_error "Startup failed: socket verification failed"
        exit 1
    fi

    # Step 6: Optionally start Julia
    start_julia_process

    echo ""
    echo "════════════════════════════════════════════════════════════════════════════"
    echo "✅ Startup Validation Complete"
    echo "════════════════════════════════════════════════════════════════════════════"
    echo ""
    echo "  Daemon PID: ${DAEMON_PID:-unknown}"
    echo "  Julia PID: ${JULIA_PID:-not started (set START_JULIA=true)}"
    echo ""
    echo "To stop: kill ${DAEMON_PID:-daemon_pid}"
    echo ""
}

# Handle command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --start-julia)
            START_JULIA=true
            shift
            ;;
        --help|-h)
            echo "Usage: $0 [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  --start-julia    Also start Julia process after daemon"
            echo "  --help, -h       Show this help message"
            echo ""
            echo "Environment variables:"
            echo "  START_JULIA      Set to 'true' to start Julia process"
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            exit 1
            ;;
    esac
done

main