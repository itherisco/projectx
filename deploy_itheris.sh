#!/bin/bash
# =============================================================================
# ITHERIS Deployment Script
# =============================================================================
# Starts the complete ITHERIS sovereign system:
#   - Rust Security Kernel (Warden) on port 8080
#   - ZMQ Bridge for GUI communication (ports 5555, 5556)
#   - Unix Domain Sockets for IPC
#
# Usage:
#   ./deploy_itheris.sh              # Start system
#   ./deploy_itheris.sh status       # Check status
#   ./deploy_itheris.sh stop        # Stop system
#   ./deploy_itheris.sh test         # Run tests
# =============================================================================

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOCKET_DIR="/run/itheris"
LOG_DIR="$HOME/.itheris/logs"
DAEMON_PID_FILE="$LOG_DIR/daemon.pid"

GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $*"; }
log_ok() { echo -e "${GREEN}✓${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

# =============================================================================
# Environment Check
# =============================================================================
if [ -z "${GROQ_API_KEY:-}" ]; then
    log_warn "GROQ_API_KEY not set - some features may be limited"
fi

setup_dirs() {
    # Create /run/itheris with proper permissions for IPC sockets
    # This directory is the canonical location per SOP
    mkdir -p "$SOCKET_DIR" "$LOG_DIR"
    chmod 750 "$SOCKET_DIR"
    chown "$(whoami):$(whoami)" "$SOCKET_DIR" 2>/dev/null || true
}

cleanup_sockets() {
    rm -f "$SOCKET_DIR"/*.sock 2>/dev/null || true
}

get_daemon_pid() {
    if [ -f "$DAEMON_PID_FILE" ]; then
        cat "$DAEMON_PID_FILE"
    fi
}

is_running() {
    local pid=$1
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

do_start() {
    log_info "Starting ITHERIS system..."
    
    # Check dependencies
    if ! command -v cargo &>/dev/null; then
        log_error "cargo (Rust) not found"
        exit 1
    fi
    
    # Production: Copy libitheris.so to /usr/lib if building and not already there
    if [ "${PRODUCTION:-}" = "1" ]; then
        SO_FILE="$PROJECT_ROOT/itheris-daemon/target/release/libitheris.so"
        if [ -f "$SO_FILE" ]; then
            if [ ! -f "/usr/lib/libitheris.so" ] || [ "$SO_FILE" -nt "/usr/lib/libitheris.so" ]; then
                log_info "Installing libitheris.so to /usr/lib for production deployment..."
                sudo cp "$SO_FILE" /usr/lib/ 2>/dev/null || log_warn "Could not copy libitheris.so to /usr/lib (may need sudo)"
            fi
        fi
    fi
    
    # Setup
    setup_dirs
    cleanup_sockets
    
    # Check if daemon already running
    DAEMON_PID=$(get_daemon_pid)
    if [ -n "$DAEMON_PID" ] && is_running "$DAEMON_PID"; then
        log_warn "Daemon already running (PID: $DAEMON_PID)"
        return 0
    fi
    
    # Start daemon (GROQ_API_KEY optional - some features may be limited)
    log_info "Starting Warden daemon..."
    exec ./itheris-daemon/target/release/itheris-daemon > "$LOG_DIR/daemon.log" 2>&1 &
    DAEMON_PID=$!
    echo "$DAEMON_PID" > "$DAEMON_PID_FILE"
    
    # Wait for startup
    sleep 8
    
    # Verify
    if python3 -c "import urllib.request; urllib.request.urlopen('http://localhost:8080/health')" 2>/dev/null; then
        log_ok "Warden HTTP API is healthy"
    else
        log_error "Failed to start daemon"
        exit 1
    fi
    
    log_ok "ITHERIS system started successfully"
    echo ""
    echo "========================================"
    echo "  ITHERIS System Active"
    echo "========================================"
    echo ""
    echo "  HTTP API: http://localhost:8080"
    echo "  Endpoints:"
    echo "    - /health"
    echo "    - /api/status"
    echo "    - /api/capabilities"
    echo "    - /api/actions"
    echo "    - /api/log"
    echo ""
    echo "  Unix Sockets:"
    echo "    - $SOCKET_DIR/itheris.sock"
    echo "    - $SOCKET_DIR/itheris_actions.sock"
    echo "    - $SOCKET_DIR/itheris_bridge.sock"
    echo "    - $SOCKET_DIR/itheris_sensor.sock"
    echo ""
    echo "========================================"
}

do_status() {
    log_info "Checking ITHERIS system status..."
    echo ""
    
    # Check daemon
    DAEMON_PID=$(get_daemon_pid)
    if [ -n "$DAEMON_PID" ] && is_running "$DAEMON_PID"; then
        echo -e "  Warden (Rust):  ${GREEN}Running${NC} (PID: $DAEMON_PID)"
    else
        echo -e "  Warden (Rust):  ${RED}Not running${NC}"
    fi
    
    # Check HTTP API
    if python3 -c "import urllib.request; urllib.request.urlopen('http://localhost:8080/health')" 2>/dev/null; then
        echo -e "  HTTP API:       ${GREEN}Healthy${NC} (http://localhost:8080)"
    else
        echo -e "  HTTP API:       ${RED}Not responding${NC}"
    fi
    
    # Check sockets
    echo ""
    echo "  Unix Sockets:"
    for sock in "$SOCKET_DIR"/*.sock; do
        if [ -e "$sock" ]; then
            basename=$(basename "$sock")
            echo -e "    ${GREEN}✓${NC} $basename"
        fi
    done
    
    # Check brain (if running externally)
    if pgrep -f "julia.*run.jl" >/dev/null 2>&1; then
        echo -e "  Brain (Julia):  ${GREEN}Running${NC}"
    else
        echo -e "  Brain (Julia):  ${YELLOW}Not started${NC} (optional)"
    fi
}

do_stop() {
    log_info "Stopping ITHERIS system..."
    
    # Kill daemon
    DAEMON_PID=$(get_daemon_pid)
    if [ -n "$DAEMON_PID" ] && is_running "$DAEMON_PID"; then
        kill "$DAEMON_PID" 2>/dev/null || true
        sleep 2
        kill -9 "$DAEMON_PID" 2>/dev/null || true
    fi
    
    # Kill any brain processes
    pkill -f "julia.*run.jl" 2>/dev/null || true
    pkill -f "julia.*adaptive-kernel" 2>/dev/null || true
    
    # Cleanup
    cleanup_sockets
    rm -f "$DAEMON_PID_FILE"
    
    log_ok "System stopped"
}

do_test() {
    log_info "Running system tests..."
    echo ""
    
    python3 -c "
import urllib.request, json

tests = [
    ('/health', 'Health'),
    ('/api/status', 'Status'),
    ('/api/capabilities', 'Capabilities'),
    ('/api/info', 'Info'),
    ('/api/actions', 'Actions'),
    ('/api/log', 'Log')
]

passed = 0
failed = 0

for path, name in tests:
    try:
        r = urllib.request.urlopen(f'http://localhost:8080{path}', timeout=5)
        d = json.loads(r.read().decode())
        print(f'  ✓ {name}: OK')
        passed += 1
    except Exception as e:
        print(f'  ✗ {name}: FAIL')
        failed += 1

print()
print(f'Results: {passed} passed, {failed} failed')
"
}

# Main
case "${1:-start}" in
    start) do_start ;;
    status) do_status ;;
    stop) do_stop ;;
    test) do_test ;;
    *) echo "Usage: $0 [start|status|stop|test]" ;;
esac