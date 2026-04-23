#!/bin/bash
# =============================================================================
# ITHERIS - Single Point System Launcher
# =============================================================================
# Starts the complete ITHERIS sovereign system:
#   - Rust Security Kernel (Warden)
#   - Julia Cognitive Brain
#   - Python Desktop GUI (optional)
#
# Usage:
#   ./itheris.sh                    # Full system start
#   ./itheris.sh status            # Check system status
#   ./itheris.sh stop              # Stop all components
#   ./itheris.sh restart           # Restart all components
#   ./itheris.sh logs              # View logs
#   ./itheris.sh gui               # Start GUI only
#   ./itheris.sh brain             # Start brain only
#   ./itheris.sh daemon            # Start daemon only
# =============================================================================

# DEPRECATED: kept for historical compatibility only.
# Canonical entrypoint is ./run_itheris.sh
if [ "${ALLOW_LEGACY_STARTUP:-0}" != "1" ]; then
  echo "[DEPRECATED] itheris.sh is disabled by default."
  echo "Use ./run_itheris.sh (canonical runtime)."
  echo "Set ALLOW_LEGACY_STARTUP=1 to run this legacy script intentionally."
  exit 1
fi

set -euo pipefail

# =============================================================================
# Configuration
# =============================================================================

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ADAPTIVE_KERNEL="$PROJECT_ROOT/adaptive-kernel"
ITHERIS_DAEMON="$PROJECT_ROOT/itheris-daemon"
GUI_PATH="$PROJECT_ROOT/gui/itheris_gui.py"

SOCKET_PATH="/run/itheris/itheris.sock"
ACTION_SOCKET="/home/badra/.itheris/run/itheris_actions.sock"
SENSOR_SOCKET="/home/badra/.itheris/run/itheris_sensor.sock"
SHM_PATH="/dev/shm/itheris_ipc"

WARDEN_BINARY="${ITHERIS_DAEMON}/target/release/itheris-daemon"
JULIA_ENTRY="$ADAPTIVE_KERNEL/run_kernel.jl"
JULIA_PROJECT="$ADAPTIVE_KERNEL"

LOG_DIR="/home/badra/.itheris/logs"
DATA_DIR="/home/badra/.itheris/data"
RUNTIME_DIR="/home/badra/.itheris/run"

WARDEN_PID_FILE="/home/badra/.itheris/warden.pid"
BRAIN_PID_FILE="/home/badra/.itheris/brain.pid"
GUI_PID_FILE="/home/badra/.itheris/gui.pid"

CONNECT_TIMEOUT=30
SOCKET_WAIT=3

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# =============================================================================
# Logging Functions
# =============================================================================

log() {
    echo -e "${GREEN}[ITHERIS]${NC} $*"
}

log_info() {
    echo -e "${BLUE}[INFO]${NC} $*"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $*"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $*" >&2
}

log_step() {
    echo ""
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${CYAN}  ◆ $*${NC}"
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
}

# =============================================================================
# Utility Functions
# =============================================================================

write_pid() {
    echo $1 > "$2" 2>/dev/null || true
}

read_pid() {
    [ -f "$1" ] && cat "$1" || echo ""
}

is_running() {
    local pid=$1
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

wait_for_socket() {
    local socket=$1
    local timeout=${2:-$CONNECT_TIMEOUT}
    local waited=0
    while [ $waited -lt $timeout ]; do
        if [ -e "$socket" ]; then
            return 0
        fi
        sleep 1
        ((waited++))
    done
    return 1
}

setup_directories() {
    mkdir -p "$RUNTIME_DIR" "$LOG_DIR" "$DATA_DIR"
    chmod 700 "$RUNTIME_DIR"
}

cleanup_socket() {
    local socket=$1
    if [ -e "$socket" ]; then
        rm -f "$socket" 2>/dev/null || true
    fi
}

# =============================================================================
# Dependency Checks
# =============================================================================

check_dependencies() {
    log_step "Checking Dependencies"
    
    local missing=()
    
    if ! command -v cargo &>/dev/null; then
        missing+=("cargo (Rust)")
    fi
    
    if ! command -v julia &>/dev/null; then
        missing+=("julia")
    fi
    
    if [ ${#missing[@]} -gt 0 ]; then
        log_error "Missing dependencies:"
        for dep in "${missing[@]}"; do
            echo "    - $dep"
        done
        echo ""
        echo "Install Rust: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"
        echo "Install Julia: https://julialang.org/downloads/"
        exit 1
    fi
    
    log_info "Rust: $(rustc --version | head -1)"
    log_info "Julia: $(julia --version)"
    log_info "All dependencies available"
}

# =============================================================================
# Build Functions
# =============================================================================

build_warden() {
    log_step "Building Rust Security Kernel"
    
    if [ -f "$WARDEN_BINARY" ] && [ "$FORCE_CLEAN" != "true" ]; then
        log_info "Warden binary exists, skipping build"
        return 0
    fi
    
    log_info "Building Warden (release mode)..."
    
    cd "$ITHERIS_DAEMON"
    if cargo build --release 2>&1 | tail -5; then
        if [ -f "$WARDEN_BINARY" ]; then
            log_info "Warden built successfully"
            return 0
        fi
    fi
    
    log_error "Warden build failed"
    exit 1
}

resolve_julia_packages() {
    log_step "Resolving Julia Packages"
    
    cd "$ADAPTIVE_KERNEL"
    
    if [ ! -f "Project.toml" ]; then
        log_error "Project.toml not found in $ADAPTIVE_KERNEL"
        exit 1
    fi
    
    log_info "Resolving dependencies..."
    julia --project=. -e 'using Pkg; Pkg.resolve()' 2>&1 | tail -3 || true
    
    log_info "Packages resolved"
}

# =============================================================================
# Component Start Functions
# =============================================================================

start_daemon() {
    log_step "Starting Rust Security Kernel"
    
    cleanup_socket "$SOCKET_PATH"
    cleanup_socket "$ACTION_SOCKET"
    cleanup_socket "$SENSOR_SOCKET"
    
    cd "$PROJECT_ROOT"
    
    export ITHERIS_SOCKET_PATH="$SOCKET_PATH"
    export ITHERIS_ACTION_SOCKET="$ACTION_SOCKET"
    export ITHERIS_SENSOR_SOCKET="$SENSOR_SOCKET"
    export RUST_LOG="${RUST_LOG:-info}"
    
    $WARDEN_BINARY &
    local pid=$!
    
    log_info "Warden started (PID: $pid)"
    write_pid $pid "$WARDEN_PID_FILE"
    
    log_info "Waiting for socket to be ready..."
    if wait_for_socket "$SOCKET_PATH" $SOCKET_WAIT; then
        log_info "Socket ready: $SOCKET_PATH"
    else
        log_warn "Socket not detected within ${SOCKET_WAIT}s"
    fi
    
    return 0
}

start_brain() {
    log_step "Starting Julia Cognitive Brain"
    
    cd "$PROJECT_ROOT"
    
    export ITHERIS_SOCKET_PATH="$SOCKET_PATH"
    export ITHERIS_ACTION_SOCKET="$ACTION_SOCKET"
    export ITHERIS_SHM_PATH="$SHM_PATH"
    
    if [ ! -f "$JULIA_ENTRY" ]; then
        log_warn "Julia entry point not found at $JULIA_ENTRY"
        log_info "Attempting alternative entry: adaptive-kernel/kernel/Kernel.jl"
        JULIA_ENTRY="$ADAPTIVE_KERNEL/kernel/Kernel.jl"
    fi
    
    if [ ! -f "$JULIA_ENTRY" ]; then
        log_error "No valid Julia entry point found"
        exit 1
    fi
    
    log_info "Starting Julia Brain from $JULIA_ENTRY"
    julia --project="$JULIA_PROJECT" "$JULIA_ENTRY" &
    local pid=$!
    
    log_info "Brain started (PID: $pid)"
    write_pid $pid "$BRAIN_PID_FILE"
    
    sleep 3
    
    log_info "Brain initialization complete"
}

start_gui() {
    log_step "Starting Python Desktop GUI"
    
    if [ ! -f "$GUI_PATH" ]; then
        log_error "GUI not found at $GUI_PATH"
        return 1
    fi
    
    if ! command -v python3 &>/dev/null; then
        log_error "python3 not found"
        return 1
    fi
    
    log_info "Starting GUI..."
    python3 "$GUI_PATH" &
    local pid=$!
    
    log_info "GUI started (PID: $pid)"
    write_pid $pid "$GUI_PID_FILE"
}

# =============================================================================
# Control Functions
# =============================================================================

do_start() {
    log_step "ITHERIS System Startup"
    
    check_dependencies
    setup_directories
    
    if [ "$BUILD_WARDEN" == "true" ]; then
        build_warden
    fi
    
    resolve_julia_packages
    
    start_daemon
    start_brain
    
    if [ "$START_GUI" == "true" ]; then
        start_gui
    fi
    
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo -e "  ${GREEN}◆ ITHERIS SYSTEM ACTIVE${NC}"
    echo ""
    echo "  Components:"
    echo "    Warden (Rust):  $([ -f "$WARDEN_PID_FILE" ] && cat "$WARDEN_PID_FILE" || echo 'N/A')"
    echo "    Brain (Julia):  $([ -f "$BRAIN_PID_FILE" ] && cat "$BRAIN_PID_FILE" || echo 'N/A')"
    if [ "$START_GUI" == "true" ]; then
    echo "    GUI (Python):   $([ -f "$GUI_PID_FILE" ] && cat "$GUI_PID_FILE" || echo 'N/A')"
    fi
    echo ""
    echo "  Sockets:"
    echo "    Warden:   $SOCKET_PATH"
    echo "    Actions:  $ACTION_SOCKET"
    echo "    Sensors:  $SENSOR_SOCKET"
    echo ""
    echo "  Logs:  $LOG_DIR"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
}

do_stop() {
    log_step "Stopping ITHERIS System"
    
    log_info "Stopping components..."
    
    for pid_file in "$GUI_PID_FILE" "$BRAIN_PID_FILE" "$WARDEN_PID_FILE"; do
        if [ -f "$pid_file" ]; then
            local pid=$(cat "$pid_file" 2>/dev/null || echo "")
            if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
                log_info "Stopping PID $pid..."
                kill "$pid" 2>/dev/null || true
                sleep 1
                kill -9 "$pid" 2>/dev/null || true
            fi
            rm -f "$pid_file"
        fi
    done
    
    cleanup_socket "$SOCKET_PATH"
    cleanup_socket "$ACTION_SOCKET"
    cleanup_socket "$SENSOR_SOCKET"
    
    log_info "System stopped"
}

do_status() {
    log_step "ITHERIS System Status"
    
    echo ""
    
    local warden_pid=$(read_pid "$WARDEN_PID_FILE")
    local brain_pid=$(read_pid "$BRAIN_PID_FILE")
    local gui_pid=$(read_pid "$GUI_PID_FILE")
    
    echo -e "  ${BLUE}Warden (Rust):${NC}"
    if [ -n "$warden_pid" ] && is_running "$warden_pid"; then
        echo -e "    ${GREEN}◆ Running${NC} (PID: $warden_pid)"
    else
        echo -e "    ${RED}✗ Stopped${NC}"
    fi
    
    echo ""
    echo -e "  ${BLUE}Brain (Julia):${NC}"
    if [ -n "$brain_pid" ] && is_running "$brain_pid"; then
        echo -e "    ${GREEN}◆ Running${NC} (PID: $brain_pid)"
    else
        echo -e "    ${YELLOW}◌ Stopped${NC}"
    fi
    
    echo ""
    echo -e "  ${BLUE}GUI (Python):${NC}"
    if [ -n "$gui_pid" ] && is_running "$gui_pid"; then
        echo -e "    ${GREEN}◆ Running${NC} (PID: $gui_pid)"
    else
        echo -e "    ${YELLOW}◌ Stopped${NC}"
    fi
    
    echo ""
    echo -e "  ${BLUE}Sockets:${NC}"
    for sock in "$SOCKET_PATH" "$ACTION_SOCKET" "$SENSOR_SOCKET"; do
        if [ -e "$sock" ]; then
            echo -e "    ${GREEN}◆${NC} $sock"
        else
            echo -e "    ${RED}✗${NC} $sock"
        fi
    done
    
    echo ""
}

do_logs() {
    if [ -d "$LOG_DIR" ]; then
        tail -f "$LOG_DIR"/*.log 2>/dev/null || echo "No log files found"
    else
        echo "Log directory not found: $LOG_DIR"
    fi
}

do_help() {
    echo ""
    echo -e "${CYAN}ITHERIS - Single Point Launcher${NC}"
    echo ""
    echo "Usage: $0 [command]"
    echo ""
    echo "Commands:"
    echo "  start     Start the full system (default)"
    echo "  stop      Stop all components"
    echo "  restart   Restart all components"
    echo "  status    Check system status"
    echo "  logs      View system logs"
    echo "  gui       Start GUI only"
    echo "  brain     Start brain only"
    echo "  daemon    Start daemon only"
    echo "  help      Show this help"
    echo ""
    echo "Options:"
    echo "  --no-build    Skip Rust build"
    echo "  --no-gui      Don't start GUI"
    echo "  --clean       Force clean rebuild"
    echo ""
}

# =============================================================================
# Main Entry Point
# =============================================================================

BUILD_WARDEN=true
START_GUI=true
FORCE_CLEAN=false
COMMAND="start"

while [[ $# -gt 0 ]]; do
    case "$1" in
        start|stop|restart|status|logs|gui|brain|daemon|help)
            COMMAND="$1"
            shift
            ;;
        --no-build)
            BUILD_WARDEN=false
            shift
            ;;
        --no-gui)
            START_GUI=false
            shift
            ;;
        --clean)
            FORCE_CLEAN=true
            shift
            ;;
        -h|--help|help)
            do_help
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            do_help
            exit 1
            ;;
    esac
done

case "$COMMAND" in
    start)
        do_start
        ;;
    stop)
        do_stop
        ;;
    restart)
        do_stop
        sleep 1
        do_start
        ;;
    status)
        do_status
        ;;
    logs)
        do_logs
        ;;
    gui)
        start_gui
        ;;
    brain)
        resolve_julia_packages
        start_brain
        ;;
    daemon)
        if [ "$BUILD_WARDEN" == "true" ]; then
            build_warden
        fi
        setup_directories
        start_daemon
        ;;
    help)
        do_help
        ;;
    *)
        log_error "Unknown command: $COMMAND"
        do_help
        exit 1
        ;;
esac

wait