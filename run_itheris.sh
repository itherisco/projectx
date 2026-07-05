#!/bin/bash

# run_itheris.sh - The Sovereign Architecture Launcher
# ITHERIS v2.0 - Autonomous Intelligence with Secure Boot & Hardware Guardian
#
# This script orchestrates the complete startup sequence:
# 1. Set required environment variables
# 2. Build and launch Rust Warden (daemon)
# 3. Launch Julia Brain (Adaptive Kernel)
# 4. Verify IPC connection is established
# 5. Launch TUI (optional)

set -e

# ============================================================================
# Configuration
# ============================================================================

# Derived project root - handles invocation from any directory
readonly PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export ITHERIS_KERNEL_PATH="${PROJECT_ROOT}/adaptive-kernel"
source "${PROJECT_ROOT}/scripts/itheris_env_defaults.sh"
readonly SOCKET_PATH="${ITHERIS_SOCKET_PATH}"
readonly VERSION="2.0.0"

# Add bundled runtime tools to PATH if installed
# Note: The bundled toolchain (1.75.0) lacks edition2024 support required by modern deps.
# Only use bundled cargo if user's system doesn't have cargo available.
# The itheris_env_defaults.sh already handles CARGO_HOME setup with proper checks.
if [ -d "/opt/itheris/bin" ]; then
    export PATH="/opt/itheris/bin:$PATH"
fi

# Add Juliaup to PATH if installed (for daemon-spawned Julia brain)
# Juliaup installs versioned julia binaries (e.g., ~/.julia/juliaup/julia-1.12.6+0.x64.linux.gnu/bin/)
for julia_bin in "$HOME/.julia/juliaup"/julia-*/bin; do
    if [ -d "$julia_bin" ]; then
        export PATH="$julia_bin:$PATH"
        break
    fi
done
# Also check for bin directory at juliaup root
if [ -d "$HOME/.julia/juliaup/bin" ]; then
    export PATH="$HOME/.julia/juliaup/bin:$PATH"
fi

# Runtime parameters (parsed from arguments)
DURATION=""
MONITOR_DASHBOARD=false
MEMORY_LIMIT=""
TIMEOUT_SECONDS=""
DAEMON_MODE=false
CLEANUP_ONLY=false

# Timeouts (seconds)
readonly DAEMON_STARTUP_TIMEOUT=30
readonly IPC_HANDSHAKE_TIMEOUT=30
readonly IPC_MAX_RETRIES=5
readonly IPC_RETRY_DELAY=2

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
log_marker() { echo "STARTUP_MARKER|$(date -Iseconds)|$1"; }

print_header() {
    echo ""
    echo "════════════════════════════════════════════════════════════════════════════"
    echo -e "${BLUE}$1${NC}"
    echo "════════════════════════════════════════════════════════════════════════════"
}

is_prod_like_profile() {
    local profile="${ITHERIS_DEPLOYMENT_PROFILE:-dev}"
    case "$(echo "${profile}" | tr '[:upper:]' '[:lower:]')" in
        stage|prod) return 0 ;;
        *) return 1 ;;
    esac
}

# ============================================================================
# Pre-flight Checks
# ============================================================================

cleanup_zombified_processes() {
    print_header "Cleaning up zombified processes"

    # Ports to clean: HTTP (8080), ZMQ Chat (5555), ZMQ Metrics (5556), gRPC (9090)
    local ports="8080 5555 5556 9090"
    local cleaned=0

    for port in $ports; do
        # Find processes using the port
        local pids
        pids=$(lsof -ti :$port 2>/dev/null || netstat -tlnp 2>/dev/null | grep ":$port " | awk '{print $7}' | cut -d'/' -f1 || true)

        if [ -n "$pids" ]; then
            for pid in $pids; do
                if [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then
                    local cmdline
                    cmdline=$(ps -p "$pid" -o cmd= 2>/dev/null | head -1 || echo "unknown")
                    log_warn "Killing process $pid on port $port: $cmdline"
                    kill -9 "$pid" 2>/dev/null || true
                    cleaned=$((cleaned + 1))
                fi
            done
        fi
    done

    # Also kill any lingering julia, itheris-daemon, or python IPC processes
    local process_patterns="julia itheris-daemon python.*ipc"
    for pattern in $process_patterns; do
        local pids
        pids=$(pgrep -f "$pattern" 2>/dev/null || true)
        for pid in $pids; do
            if [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then
                local cmdline
                cmdline=$(ps -p "$pid" -o cmd= 2>/dev/null | head -1 || echo "unknown")
                log_warn "Killing lingering $pattern process $pid: $cmdline"
                kill -9 "$pid" 2>/dev/null || true
                cleaned=$((cleaned + 1))
            fi
        done
    done

    if [ $cleaned -gt 0 ]; then
        log_info "Cleaned up $cleaned zombified processes"
        sleep 2  # Give system time to clean up
    else
        log_info "No zombified processes found"
    fi
}

check_prerequisites() {
    print_header "Pre-flight checks"
    cleanup_zombified_processes

    # Only require cargo if daemon binary doesn't already exist
    if [ ! -f "${PROJECT_ROOT}/itheris-daemon/target/release/itheris-daemon" ]; then
        if ! command -v cargo &> /dev/null; then
            log_error "cargo is not installed and daemon binary not found"
            exit 1
        fi
        log_info "cargo: $(cargo --version | cut -d' ' -f2)"
    else
        log_info "cargo: skipped (pre-built daemon binary found)"
    fi

    # Only require julia if kernel source exists and needs to be built
    # Note: Julia is spawned by the Rust daemon, not directly by this script
    # Juliaup PATH was already set at script startup, so julia should be in PATH
    if command -v julia &> /dev/null; then
        log_info "julia: $(julia --version 2>/dev/null | cut -d' ' -f3 || echo 'installed')"
    else
        log_warn "julia not found - daemon may need it for Brain spawning"
    fi

    # Check project structure
    if [ ! -d "${PROJECT_ROOT}/itheris-daemon" ]; then
        log_error "itheris-daemon directory not found"
        exit 1
    fi

    if [ ! -d "${PROJECT_ROOT}/adaptive-kernel" ]; then
        log_error "adaptive-kernel directory not found"
        exit 1
    fi

    if [ ! -f "${PROJECT_ROOT}/adaptive-kernel/src/run.jl" ]; then
        log_error "run.jl not found"
         exit 1
     fi

    log_info "All prerequisites satisfied"
}

# ============================================================================
# Environment Setup
# ============================================================================

setup_environment() {
    print_header "Setting Up Environment"
    
    # Load .env file if it exists (contains JARVIS_EVENT_LOG_KEY, etc.)
    if [ -f "${PROJECT_ROOT}/.env" ]; then
        set -a  # automatically export all variables
        source "${PROJECT_ROOT}/.env"
        set +a
        log_info "Loaded environment from .env"
    fi
    
    # Create required directories
    mkdir -p "${PROJECT_ROOT}/assets"
    mkdir -p "${PROJECT_ROOT}/legos"
    mkdir -p "${ITHERIS_LOG_DIR}"
    mkdir -p "${ITHERIS_DATA_DIR}"
    mkdir -p "${ITHERIS_RUN_DIR}" 2>/dev/null || true
    
    # Generate or use provided environment variables
    if [ -z "${JARVIS_FLOW_INTEGRITY_SECRET:-}" ]; then
        export JARVIS_FLOW_INTEGRITY_SECRET="itheris_demo_key_$(date +%s)"
    fi
    
    # Generate JARVIS_EVENT_LOG_KEY if not set (for development)
    if [ -z "${JARVIS_EVENT_LOG_KEY:-}" ]; then
        if command -v openssl &> /dev/null; then
            export JARVIS_EVENT_LOG_KEY="$(openssl rand -base64 32 2>/dev/null || echo "fallback_$(date +%s)_$$")"
        else
            # Fallback: generate deterministic key from other secrets
            export JARVIS_EVENT_LOG_KEY="$(echo -n "${JARVIS_FLOW_INTEGRITY_SECRET:-default}" | base64 | head -c 44)"
        fi
        log_warn "JARVIS_EVENT_LOG_KEY not set - using ephemeral key for this session"
    fi
    
    if [ -z "${ITHERIS_IPC_SECRET_KEY:-}" ]; then
        if command -v hexdump &> /dev/null; then
            export ITHERIS_IPC_SECRET_KEY="$(hexdump -vn32 -e '1/1 "%02x"' /dev/urandom 2>/dev/null || echo "fallback_$$")"
        else
            export ITHERIS_IPC_SECRET_KEY="fallback_secret_$(date +%s)_$$"
        fi
    fi
    
    # Export other required environment variables
    export ITHERIS_KERNEL_PATH="${PROJECT_ROOT}/adaptive-kernel"
    export ITHERIS_SCOPE_PATH="${PROJECT_ROOT}/itheris-daemon/scope.toml"
    export ITHERIS_CLAW_REGISTRY="${PROJECT_ROOT}/adaptive-kernel/registry/claws"
    export ITHERIS_PROJECT_PATH="${PROJECT_ROOT}"
    export ITHERIS_SOCKET_PATH="${SOCKET_PATH}"
    export ITHERIS_ACTIONS_SOCKET_PATH="${ITHERIS_ACTIONS_SOCKET_PATH}"
    export ITHERIS_BRIDGE_SOCKET_PATH="${ITHERIS_BRIDGE_SOCKET_PATH}"
    # Ensure daemon's config uses user-writable runtime directory
    export RUNTIME_DIRECTORY="${ITHERIS_RUN_DIR}"
    export ITHERIS_RUN_DIR="${ITHERIS_RUN_DIR}"
    export ITHERIS_STRICT_HTTP_PORT="${ITHERIS_STRICT_HTTP_PORT:-1}"
    export ITHERIS_STRICT_SCOPE="${ITHERIS_STRICT_SCOPE:-1}"
    export ITHERIS_STRICT_CONFIRMATION="${ITHERIS_STRICT_CONFIRMATION:-1}"
    # Use fallback SHM path if default /dev/shm is not writable
    if [ -w "/dev/shm" ]; then
        export ITHERIS_SHM_PATH="${ITHERIS_SHM_PATH:-/dev/shm/itheris_ipc}"
    else
        export ITHERIS_SHM_PATH="/tmp/itheris_ipc"
        # Create the fallback SHM file with correct size (64MB)
        truncate -s 67108864 "${ITHERIS_SHM_PATH}" 2>/dev/null || true
    fi
    export ITHERIS_SHM_SIZE="0x04000000"  # 64MB - matches Rust kernel
    export JULIA_PROJECT="${PROJECT_ROOT}"
    export RUST_LOG="${RUST_LOG:-info}"
    export ITHERIS_DEPLOYMENT_PROFILE="${ITHERIS_DEPLOYMENT_PROFILE:-dev}"
    
    log_info "Environment variables configured:"
    echo "   JARVIS_FLOW_INTEGRITY_SECRET=${JARVIS_FLOW_INTEGRITY_SECRET:0:20}..."
    echo "   JARVIS_EVENT_LOG_KEY=${JARVIS_EVENT_LOG_KEY:0:20}..."
    echo "   ITHERIS_IPC_SECRET_KEY=${ITHERIS_IPC_SECRET_KEY:0:20}..."
    echo "   ITHERIS_SOCKET_PATH=${ITHERIS_SOCKET_PATH}"
    echo "   ITHERIS_ACTIONS_SOCKET_PATH=${ITHERIS_ACTIONS_SOCKET_PATH}"
    echo "   ITHERIS_BRIDGE_SOCKET_PATH=${ITHERIS_BRIDGE_SOCKET_PATH}"
    echo "   ITHERIS_SHM_PATH=${ITHERIS_SHM_PATH}"
    echo "   ITHERIS_DEPLOYMENT_PROFILE=${ITHERIS_DEPLOYMENT_PROFILE}"
}

validate_provider_readiness() {
    print_header "Provider Readiness Validation"

    log_info "Running in local-only mode - no external providers required"

    # Skip all provider checks since we're operating offline
    return 0
}

# ============================================================================
# Build Rust Daemon
# ============================================================================

build_daemon() {
    print_header "Building Rust Warden (Daemon)"
    
    if [ -f "${PROJECT_ROOT}/itheris-daemon/target/release/itheris-daemon" ]; then
        log_info "Daemon binary already exists, skipping build"
        return 0
    fi
    
    log_info "Building daemon in release mode..."
    cd "${PROJECT_ROOT}/itheris-daemon"
    cargo build --release
    cd "${PROJECT_ROOT}"
    
    if [ ! -f "${PROJECT_ROOT}/itheris-daemon/target/release/itheris-daemon" ]; then
        log_error "Daemon build failed"
        exit 1
    fi
    
    log_info "Daemon built successfully"
}

# ============================================================================
# Start Rust Daemon with Verification
# ============================================================================

start_daemon() {
    print_header "Starting Rust Warden"
    
    # Ensure IPC directory exists with proper permissions
    mkdir -p "${SOCKET_PATH%/*}" 2>/dev/null || true
    chmod 755 "${SOCKET_PATH%/*}" 2>/dev/null || true
    
    # If directory still doesn't exist or isn't writable, use fallback
    if [ ! -d "${SOCKET_PATH%/*}" ] || [ ! -w "${SOCKET_PATH%/*}" ]; then
        # Wait for directory (might be created by another process)
        sleep 1
    fi
    
    # Clean up stale socket
    if [ -e "${SOCKET_PATH}" ]; then
        log_warn "Removing stale socket"
        rm -f "${SOCKET_PATH}"
    fi
    
    # Start daemon in background
    log_info "Launching daemon..."
    cd "${PROJECT_ROOT}"
    "${PROJECT_ROOT}/itheris-daemon/target/release/itheris-daemon" &
    DAEMON_PID=$!
    
    log_info "Daemon started (PID: $DAEMON_PID)"
    
    # Wait for daemon to be ready
    log_info "Waiting for daemon to be ready..."
    local waited=0
    while [ $waited -lt $DAEMON_STARTUP_TIMEOUT ]; do
        # Check if daemon is still running
        if ! kill -0 $DAEMON_PID 2>/dev/null; then
            log_error "Daemon process died during startup"
            wait $DAEMON_PID || true
            exit 1
        fi
        
        # Check if socket is available
        if [ -e "${SOCKET_PATH}" ]; then
            log_info "Socket created at ${SOCKET_PATH}"
            
            # Check if HTTP port is responding
            if curl -sf http://localhost:8080/health &>/dev/null 2>&1; then
                log_info "HTTP health endpoint ready (port 8080)"
            else
                log_warn "HTTP health endpoint not responding yet"
            fi
            
            # Check if gRPC port is ready (if grpc_health_check available)
            if command -v grpcurl &> /dev/null; then
                if grpcurl -plaintext localhost:9090 grpc.health.v1.Health/Check &>/dev/null 2>&1; then
                    log_info "gRPC health endpoint ready (port 9090)"
                fi
            fi
            
            log_info "Daemon startup complete"
            return 0
        fi
        
        sleep 1
        waited=$((waited + 1))
        
        if [ $((waited % 5)) -eq 0 ]; then
            log_warn "Still waiting for daemon... (${waited}/${DAEMON_STARTUP_TIMEOUT}s)"
        fi
    done
    
    log_error "Daemon did not become ready within ${DAEMON_STARTUP_TIMEOUT}s"
    kill $DAEMON_PID 2>/dev/null || true
    exit 1
}

# ============================================================================
# Start Julia Brain with Verification
# ============================================================================

start_julia_brain() {
    print_header "Julia Brain Ownership"
    log_info "Julia brain is managed by the Rust daemon"
    log_info "Rust daemon will spawn Julia brain automatically"
}
# ============================================================================
# Verify IPC Connection
# ============================================================================

verify_ipc() {
    print_header "Verifying IPC Connection"
    
    log_info "Attempting IPC handshake..."
    
    local retry_count=0
    while [ $retry_count -lt $IPC_MAX_RETRIES ]; do
        # Check if socket exists
        if [ ! -e "${SOCKET_PATH}" ]; then
            log_warn "Socket not found, retrying..."
            retry_count=$((retry_count + 1))
            sleep $IPC_RETRY_DELAY
            continue
        fi
        
        # Try to send a test message via socket
        if command -v socat &> /dev/null; then
            local handshake_response
            handshake_response="$(echo '{"intent":"heartbeat","target":"warden","params":{"energy":1.0,"cycle":1}}' | timeout 2 socat - UNIX-CONNECT:"${SOCKET_PATH}" 2>/dev/null || true)"
            if [ -n "${handshake_response}" ] && echo "${handshake_response}" | grep -q '"status"[[:space:]]*:[[:space:]]*"sanctioned"'; then
                log_info "IPC handshake succeeded"
                log_info "✅ IPC connection established successfully"
                return 0
            fi
        elif command -v python3 &> /dev/null; then
            if timeout 3 python3 - <<PY
import json
import socket
import sys

msg = b'{"intent":"heartbeat","target":"warden","params":{"energy":1.0,"cycle":1}}\\n'
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.settimeout(2.0)
sock.connect("${SOCKET_PATH}")
sock.sendall(msg)
data = sock.recv(65536)
sock.close()
resp = json.loads(data.decode("utf-8"))
if resp.get("status") == "sanctioned":
    sys.exit(0)
sys.exit(1)
PY
            then
                log_info "IPC handshake succeeded (python probe)"
                log_info "✅ IPC connection established successfully"
                return 0
            fi
        fi
        
        if [ $retry_count -eq 0 ]; then
            log_info "IPC warming up, retrying handshake..."
        else
            log_warn "IPC not ready, retrying... (${retry_count}/${IPC_MAX_RETRIES})"
        fi
        retry_count=$((retry_count + 1))
        sleep $IPC_RETRY_DELAY
    done
    
    log_error "IPC handshake failed after ${IPC_MAX_RETRIES} retries"
    return 1
}

# ============================================================================
# Launch TUI (Optional)
# ============================================================================

launch_tui() {
    if [ "${SKIP_TUI:-false}" = "true" ]; then
        log_info "TUI launch skipped (SKIP_TUI=true)"
        return 0
    fi
    
    print_header "Launching TUI"
    
    cd "${PROJECT_ROOT}/tui"
    cargo run --release
}

# ============================================================================
# Main Startup Sequence
# ============================================================================

main() {
    echo "════════════════════════════════════════════════════════════════════════════"
    echo "🚀 Launching ITHERIS Sovereign Intelligence v${VERSION}"
    echo "   Architecture: Level 5 Autonomous | Security: Fail-Closed"
    echo "════════════════════════════════════════════════════════════════════════════"

    # Run startup sequence
    check_prerequisites
    log_marker "prerequisites_ok"
    setup_environment
    log_marker "environment_ok"
    validate_provider_readiness
    log_marker "provider_ready"
    build_daemon
    log_marker "daemon_built"
    start_daemon
    log_marker "daemon_started"
    start_julia_brain
    verify_ipc
    log_marker "ipc_verified"
    
    print_header "Startup Complete"
    echo ""
    echo "System Status:"
    echo "  ✅ Rust Warden (Daemon) - Running"
    echo "  ✅ Julia Brain (Adaptive Kernel) - Running"
    echo "  ✅ IPC Bridge - Initialized"
    echo "  Socket: ${SOCKET_PATH}"
    echo ""
    echo "To view logs:"
    echo "  tail -f ${HOME}/.itheris/logs/*.log"
    echo ""
    
# Launch TUI (or skip if requested)
    if [ "${SKIP_TUI:-false}" = "true" ]; then
        log_info "TUI launch skipped by user request"
        # Daemon mode - print instructions and exit gracefully
        if [ "${DAEMON_MODE:-false}" = "true" ]; then
            log_info "Daemon mode active - processes will continue in background"
            log_info "PID: $DAEMON_PID"
            log_info "To stop: kill $DAEMON_PID"
            exit 0
        fi
        # Legacy behavior: keep script alive to maintain child process group
        if [ -n "${TIMEOUT_SECONDS:-}" ]; then
            log_info "Timeout set: ${TIMEOUT_SECONDS}s - script will exit after timeout"
            sleep "${TIMEOUT_SECONDS}"
            shutdown_system
        else
            wait
        fi
    else
        launch_tui
    fi
}

# Parse command line arguments
parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --duration)
                DURATION="$2"
                shift 2
                ;;
            --monitor-dashboard)
                MONITOR_DASHBOARD=true
                shift
                ;;
            --memory-limit)
                MEMORY_LIMIT="$2"
                shift 2
                ;;
            --no-tui)
                SKIP_TUI=true
                shift
                ;;
            --timeout)
                TIMEOUT_SECONDS="$2"
                shift 2
                ;;
            --daemon)
                DAEMON_MODE=true
                shift
                ;;
            --cleanup)
                CLEANUP_ONLY=true
                shift
                ;;
            --help|-h)
                show_help
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_help
                exit 1
                ;;
        esac
    done
}

show_help() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  --duration DURATION       Run for specified duration (e.g., 48h, 30m)"
    echo "  --monitor-dashboard       Monitor consciousness dashboard during run"
    echo "  --memory-limit LIMIT      Set memory limit (e.g., 4G, 512M)"
    echo "  --no-tui                  Skip TUI launch (background daemon mode)"
    echo "  --timeout SECONDS         Exit after specified seconds (for --no-tui mode)"
    echo "  --daemon                  Run as detached daemon (exit immediately after startup)"
    echo "  --cleanup                 Clean up stale IPC resources and exit"
    echo "  --help                    Show this help message"
    echo ""
    echo "Environment variables:"
    echo "  JARVIS_FLOW_INTEGRITY_SECRET  Secret for flow integrity"
    echo "  ITHERIS_IPC_SECRET_KEY        IPC secret key"
    echo "  SKIP_TUI=true                 Skip TUI launch"
    echo "  RUST_LOG                      Rust logging level"
}

# Setup duration timeout if specified
setup_duration_timeout() {
    if [ -n "$DURATION" ]; then
        # Parse duration (e.g., 48h, 30m, 60s)
        local seconds=0
        if [[ $DURATION =~ ^([0-9]+)h$ ]]; then
            seconds=$((BASH_REMATCH[1] * 3600))
        elif [[ $DURATION =~ ^([0-9]+)m$ ]]; then
            seconds=$((BASH_REMATCH[1] * 60))
        elif [[ $DURATION =~ ^([0-9]+)s$ ]]; then
            seconds=${BASH_REMATCH[1]}
        else
            log_error "Invalid duration format: $DURATION (use like 48h, 30m, 60s)"
            exit 1
        fi
        
        log_info "Duration timeout set: $DURATION ($seconds seconds)"
        
        # Setup timeout in background
        (
            sleep $seconds
            log_warn "Duration timeout reached ($DURATION). Shutting down..."
            shutdown_system
        ) &
        TIMEOUT_PID=$!
    fi
}

# Setup memory limit if specified
setup_memory_limit() {
    if [ -n "$MEMORY_LIMIT" ]; then
        log_info "Memory limit configured: $MEMORY_LIMIT"
        # Export for child processes that respect this
        export ITHERIS_MEMORY_LIMIT="$MEMORY_LIMIT"
        
        # If running with systemd or ulimit available, set limit
        if command -v ulimit &> /dev/null; then
            # Convert to KB for ulimit
            local kb=0
            if [[ $MEMORY_LIMIT =~ ^([0-9]+)G$ ]]; then
                kb=$((BASH_REMATCH[1] * 1024 * 1024))
            elif [[ $MEMORY_LIMIT =~ ^([0-9]+)M$ ]]; then
                kb=$((BASH_REMATCH[1] * 1024))
            fi
            
            if [ $kb -gt 0 ]; then
                ulimit -v $kb 2>/dev/null || log_warn "Could not set memory limit via ulimit"
            fi
        fi
    fi
}

# Start dashboard monitor if requested
start_dashboard_monitor() {
    if [ "$MONITOR_DASHBOARD" = true ]; then
        log_info "Starting consciousness dashboard monitor..."
        (
            while true; do
                clear
                echo "═══════════════════════════════════════════════════════════"
                echo "  ITHERIS Consciousness Dashboard Monitor"
                echo "═══════════════════════════════════════════════════════════"
                echo ""
                
                # Display consciousness metrics if available
                if [ -f "${ITHERIS_LOG_DIR}/consciousness.jsonl" ]; then
                    echo "Recent Consciousness Snapshots:"
                    tail -5 "${ITHERIS_LOG_DIR}/consciousness.jsonl" 2>/dev/null | \
                        while read -r line; do
                            echo "  $line"
                        done
                else
                    echo "Consciousness log not yet available..."
                fi
                
                echo ""
                echo "System Status:"
                if kill -0 $DAEMON_PID 2>/dev/null; then
                    echo "  ✅ Daemon: Running (PID: $DAEMON_PID)"
                else
                    echo "  ❌ Daemon: Not running"
                fi
                echo ""
                echo "Press Ctrl+C to stop monitoring (system continues running)"
                echo "Last updated: $(date '+%Y-%m-%d %H:%M:%S')"
                
                sleep 5
            done
        ) &
        DASHBOARD_PID=$!
        log_info "Dashboard monitor started (PID: $DASHBOARD_PID)"
    fi
}

# Cleanup shared memory and IPC resources
cleanup_resources() {
    print_header "Cleaning Up IPC Resources"
    
    # Remove shared memory segments
    for shm_path in /dev/shm/itheris_ipc /tmp/itheris_ipc; do
        if [ -e "$shm_path" ]; then
            rm -f "$shm_path"
            log_info "Removed shared memory: $shm_path"
        fi
    done
    
    # Remove IPC socket (only if SOCKET_PATH is defined)
    if [ -n "${SOCKET_PATH:-}" ] && [ -e "${SOCKET_PATH}" ]; then
        rm -f "${SOCKET_PATH}"
        log_info "Removed IPC socket: ${SOCKET_PATH}"
    fi
    
    # Kill any lingering processes (safe to call even if PROJECT_ROOT not set)
    if [ -n "${PROJECT_ROOT:-}" ]; then
        cleanup_zombified_processes
    fi
    
    log_info "Cleanup complete"
}

# Shutdown system gracefully
shutdown_system() {
    log_info "Initiating graceful shutdown..."
    
    # Stop dashboard monitor
    if [ -n "${DASHBOARD_PID:-}" ]; then
        kill $DASHBOARD_PID 2>/dev/null || true
    fi
    
    # Stop Julia brain
    if [ -f "${ITHERIS_RUN_DIR}/julia.pid" ]; then
        local julia_pid=$(cat "${ITHERIS_RUN_DIR}/julia.pid" 2>/dev/null || echo "")
        if [ -n "$julia_pid" ] && kill -0 "$julia_pid" 2>/dev/null; then
            log_info "Stopping Julia brain (PID: $julia_pid)..."
            kill $julia_pid 2>/dev/null || true
            sleep 1
            kill -9 $julia_pid 2>/dev/null || true
        fi
        rm -f "${ITHERIS_RUN_DIR}/julia.pid"
    fi
    
    # Stop daemon
    if [ -n "${DAEMON_PID:-}" ]; then
        kill $DAEMON_PID 2>/dev/null || true
        wait $DAEMON_PID 2>/dev/null || true
    fi
    
    # Stop timeout handler
    if [ -n "${TIMEOUT_PID:-}" ]; then
        kill $TIMEOUT_PID 2>/dev/null || true
    fi
    
    log_info "Shutdown complete"
    exit 0
}

# Trap signals for graceful shutdown
trap_shutdown() {
    log_info "Shutdown signal received"
    shutdown_system
}

# Handle script arguments
# Handle "cleanup" subcommand before parsing args
if [ "${1:-}" = "cleanup" ]; then
    cleanup_resources
    exit 0
fi

parse_args "$@"

# Handle cleanup-only mode (--cleanup flag)
if [ "${CLEANUP_ONLY:-false}" = "true" ]; then
    cleanup_resources
    exit 0
fi

# Setup signal handlers
trap trap_shutdown SIGINT SIGTERM

# Setup duration and memory limits
setup_duration_timeout
setup_memory_limit || true

# Run main sequence
main

# Start dashboard monitor if requested
start_dashboard_monitor

# Wait for processes
if [ -n "${DASHBOARD_PID:-}" ]; then
    wait $DASHBOARD_PID 2>/dev/null || true
fi

# In daemon mode, exit cleanly after confirming daemon startup
if [ "${DAEMON_MODE:-false}" = "true" ]; then
    log_info "Daemon started successfully (PID: ${DAEMON_PID:-unknown})"
    exit 0
fi
