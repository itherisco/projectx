#!/bin/bash

# ============================================================================
# scripts/start_brain.sh - Julia Brain Launcher
# ============================================================================
#
# This script launches the Julia Brain (Adaptive Kernel) as a standalone 
# component or as part of the full ITHERIS system startup.
#
# It can be used in two modes:
# 1. Standalone mode - starts only the Julia Brain (requires Warden to be running)
# 2. Integrated mode - called by start_itheris.sh as part of full system startup
#
# Usage:
#   ./scripts/start_brain.sh                    # Standalone mode
#   ./scripts/start_brain.sh --daemon           # Run as background daemon
#   ./scripts/start_brain.sh --wait-for-warden  # Wait for Warden socket first
#   ./scripts/start_brain.sh --help             # Show help
#
# Environment Variables:
#   ITHERIS_SOCKET_PATH      - Path to Warden socket (default: auto-generated)
#   JULIA_NUM_THREADS       - Number of Julia threads
#   JARVIS_FLOW_INTEGRITY_SECRET - Flow integrity secret
# ============================================================================

set -euo pipefail

# ============================================================================
# Configuration
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Socket paths
SOCKET_DIR="/run/itheris"
SOCKET_PATH="${ITHERIS_SOCKET_PATH:-${SOCKET_DIR}/itheris.sock}"
SHM_PATH="${ITHERIS_SHM_PATH:-/dev/shm/itheris_ipc}"

# Julia configuration
JULIA_PROJECT="${PROJECT_ROOT}/adaptive-kernel"
JULIA_ENTRY="${PROJECT_ROOT}/adaptive-kernel/run_kernel.jl"
JULIA_THREADS="${JULIA_NUM_THREADS:-auto}"

# Timeouts
WARDEN_WAIT_TIMEOUT="${WARDEN_WAIT_TIMEOUT:-60}"
JULIA_STARTUP_TIMEOUT="${JULIA_STARTUP_TIMEOUT:-30}"

# Feature flags
DAEMON_MODE=false
WAIT_FOR_WARDEN=false
VERBOSE=false

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
log_debug() { [[ "$VERBOSE" == "true" ]] && echo -e "${CYAN}[DEBUG]${NC} $*"; }

print_header() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "${BLUE}$1${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
}

# ============================================================================
# Pre-flight Checks
# ============================================================================

check_dependencies() {
    print_header "Checking Dependencies"
    
    # Check Julia
    if ! command -v julia &> /dev/null; then
        log_error "julia not found - please install Julia"
        exit 1
    fi
    log_info "julia: $(julia --version | cut -d' ' -f3)"
    
    # Check project structure
    if [ ! -d "${JULIA_PROJECT}" ]; then
        log_error "Julia project not found: ${JULIA_PROJECT}"
        exit 1
    fi
    
    if [ ! -f "${JULIA_ENTRY}" ]; then
        log_error "Julia entry point not found: ${JULIA_ENTRY}"
        exit 1
    fi
    
    log_info "Julia project structure OK"
}

# ============================================================================
# Environment Setup
# ============================================================================

setup_environment() {
    print_header "Setting Up Environment"
    
    # Create required directories with canonical /run/itheris path
    mkdir -p "${SOCKET_DIR}"
    chmod 750 "${SOCKET_DIR}" 2>/dev/null || true
    mkdir -p "${HOME}/.itheris/logs"
    mkdir -p "${HOME}/.itheris/data"
    
    # Set environment variables
    export ITHERIS_SOCKET_PATH="${SOCKET_PATH}"
    export ITHERIS_SHM_PATH="${SHM_PATH}"
    export ITHERIS_KERNEL_PATH="${PROJECT_ROOT}/adaptive-kernel"
    export JULIA_PROJECT="${JULIA_PROJECT}"
    
    # Load .env if it exists
    if [ -f "${PROJECT_ROOT}/.env" ]; then
        set -a
        source "${PROJECT_ROOT}/.env"
        set +a
        log_info "✓ Loaded environment from .env"
    fi
    
    # Generate secure secrets if not set (for development/testing only)
    # In production, these should be pre-configured via .env
    if [ -z "${JARVIS_FLOW_INTEGRITY_SECRET:-}" ]; then
        export JARVIS_FLOW_INTEGRITY_SECRET=$(openssl rand -hex 32 2>/dev/null || echo "fallback-secret-$$")
        log_warn "⚠ Generated ephemeral JARVIS_FLOW_INTEGRITY_SECRET"
    fi
    
    if [ -z "${JARVIS_KERNEL_SECRET:-}" ]; then
        export JARVIS_KERNEL_SECRET=$(openssl rand -hex 32 2>/dev/null || echo "fallback-secret-$$")
        log_warn "⚠ Generated ephemeral JARVIS_KERNEL_SECRET"
    fi
    
    if [ -z "${JARVIS_EVENT_LOG_KEY:-}" ]; then
        export JARVIS_EVENT_LOG_KEY=$(openssl rand -base64 32 2>/dev/null || echo "fallback-key-$$")
        log_warn "⚠ Generated ephemeral JARVIS_EVENT_LOG_KEY"
    fi
    
    log_info "Environment configured:"
    log_debug "  ITHERIS_SOCKET_PATH=${ITHERIS_SOCKET_PATH}"
    log_debug "  ITHERIS_SHM_PATH=${ITHERIS_SHM_PATH}"
    log_debug "  ITHERIS_KERNEL_PATH=${ITHERIS_KERNEL_PATH}"
    log_debug "  JULIA_PROJECT=${JULIA_PROJECT}"
}

# ============================================================================
# Wait for Warden (Optional)
# ============================================================================

wait_for_warden() {
    if [ "$WAIT_FOR_WARDEN" = "false" ]; then
        return 0
    fi
    
    print_header "Waiting for Warden"
    
    local waited=0
    while [ $waited -lt $WARDEN_WAIT_TIMEOUT ]; do
        if [ -S "${SOCKET_PATH}" ]; then
            log_info "Warden socket detected: ${SOCKET_PATH}"
            return 0
        fi
        
        sleep 2
        ((waited+=2))
        
        if [ $((waited % 10)) -eq 0 ]; then
            log_warn "Still waiting for Warden... (${waited}/${WARDEN_WAIT_TIMEOUT}s)"
        fi
    done
    
    log_warn "Warden not detected within ${WARDEN_WAIT_TIMEOUT}s"
    log_warn "Starting Julia anyway - it will wait for Warden to connect"
    return 0
}

# ============================================================================
# Start Julia Brain
# ============================================================================

start_julia() {
    print_header "Starting Julia Brain"
    
    log_info "Configuration:"
    echo "  Entry Point: ${JULIA_ENTRY}"
    echo "  Project:     ${JULIA_PROJECT}"
    echo "  Threads:     ${JULIA_THREADS}"
    echo "  Socket:      ${SOCKET_PATH}"
    echo ""
    
    # Start Julia in background
    cd "${PROJECT_ROOT}"
    
    if [ "$DAEMON_MODE" = "true" ]; then
        # Redirect output to log file
        local log_file="${HOME}/.itheris/logs/julia_brain_$(date +%Y%m%d_%H%M%S).log"
        log_info "Logging to: ${log_file}"
        
        julia --project="${JULIA_PROJECT}" "${JULIA_ENTRY}" > "$log_file" 2>&1 &
        JULIA_PID=$!
    else
        julia --project="${JULIA_PROJECT}" "${JULIA_ENTRY}" &
        JULIA_PID=$!
    fi
    
    log_info "Julia Brain started (PID: ${JULIA_PID})"
    
    # Wait for Julia to initialize
    log_info "Waiting for Julia to initialize..."
    sleep 5
    
    # Verify Julia is running
    if kill -0 $JULIA_PID 2>/dev/null; then
        log_info "Julia Brain is running"
        
        # Additional check - wait a bit more for full initialization
        sleep 3
        
        if kill -0 $JULIA_PID 2>/dev/null; then
            log_info "✅ Julia Brain initialization complete"
            return 0
        else
            log_error "Julia process died after initial start"
            return 1
        fi
    else
        log_error "Julia process failed to start"
        wait $JULIA_PID 2>/dev/null || true
        return 1
    fi
}

# ============================================================================
# Verify Connection
# ============================================================================

verify_connection() {
    print_header "Verifying Connection"
    
    # Check if socket exists
    if [ -S "${SOCKET_PATH}" ]; then
        log_info "Warden socket exists: ${SOCKET_PATH}"
        log_info "✅ Julia Brain can connect to Warden"
    else
        log_warn "Warden socket not found: ${SOCKET_PATH}"
        log_warn "Julia Brain will wait for Warden to become available"
    fi
    
    log_info "Connection verification complete"
}

# ============================================================================
# Help
# ============================================================================

show_help() {
    cat << EOF
Usage: $(basename "$0") [OPTIONS]

Launch the Julia Brain (Adaptive Kernel) as a standalone component.

Options:
  --daemon              Run in background daemon mode
  --wait-for-warden     Wait for Warden socket before starting Julia
  --verbose, -v        Enable verbose output
  --help, -h           Show this help message

Environment Variables:
  ITHERIS_SOCKET_PATH      Path to Warden socket
  ITHERIS_SHM_PATH         Path to shared memory
  JULIA_NUM_THREADS        Number of Julia threads
  JARVIS_FLOW_INTEGRITY_SECRET  Flow integrity secret
  JARVIS_EVENT_LOG_KEY      Event log encryption key (32-byte base64)

Examples:
  $(basename "$0")                      # Start Julia Brain
  $(basename "$0") --daemon             # Run as background process
  $(basename "$0") --wait-for-warden    # Wait for Warden first

Notes:
  - In standalone mode, the Warden must already be running
  - Julia will attempt to connect to the Warden socket automatically
  - Use --daemon mode for production deployments

EOF
}

# ============================================================================
# Main
# ============================================================================

main() {
    # Parse arguments
    while [ $# -gt 0 ]; do
        case "$1" in
            --daemon) DAEMON_MODE=true; shift ;;
            --wait-for-warden) WAIT_FOR_WARDEN=true; shift ;;
            --verbose|-v) VERBOSE=true; shift ;;
            --help|-h) show_help; exit 0 ;;
            *) log_error "Unknown option: $1"; show_help; exit 1 ;;
        esac
    done
    
    echo "╔════════════════════════════════════════════════════════════════════════════╗"
    echo "║           Julia Brain (Adaptive Kernel) Launcher v2.0                   ║"
    echo "╚════════════════════════════════════════════════════════════════════════════╝"
    echo ""
    echo "Project Root: ${PROJECT_ROOT}"
    echo "Entry Point:  ${JULIA_ENTRY}"
    
    # Run startup
    check_dependencies
    setup_environment
    wait_for_warden
    start_julia
    verify_connection
    
    print_header "Julia Brain Started"
    echo ""
    echo "  ✅ Julia Brain: Running (PID: ${JULIA_PID})"
    echo "  Project: ${JULIA_PROJECT}"
    echo "  Socket: ${SOCKET_PATH}"
    echo ""
    
    if [ "$DAEMON_MODE" = "true" ]; then
        log_info "Running in daemon mode"
        log_info "Logs: ${HOME}/.itheris/logs/julia_brain_*.log"
        exit 0
    else
        # Keep running in foreground
        log_info "Keeping Julia Brain running..."
        wait $JULIA_PID
    fi
}

# Cleanup handler
cleanup() {
    log_info "Stopping Julia Brain..."
    if [ -n "${JULIA_PID:-}" ]; then
        kill $JULIA_PID 2>/dev/null || true
        log_info "Julia Brain stopped"
    fi
}

trap cleanup EXIT INT TERM

main "$@"
