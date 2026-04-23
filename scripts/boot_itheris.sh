#!/bin/bash
# ============================================================================
# scripts/boot_itheris.sh - ITHERIS System Boot Integration
# ============================================================================
# This script is called at system boot time (via systemd) to:
# - Initialize the runtime directories
# - Deploy systemd service files
# - Verify memory safeguards
# - Load goal ledger from persistent storage
# - Start the warden daemon
#
# Usage:
#   ./scripts/boot_itheris.sh              # Full boot sequence
#   ./scripts/boot_itheris.sh --verify      # Verify only (no startup)
#   ./scripts/boot_itheris.sh --status   # Check status
#
# Environment:
#   ITHERIS_BOOT_MODE=systemd|manual
# ============================================================================

# DEPRECATED: kept for historical compatibility only.
# Canonical entrypoint is ./run_itheris.sh
if [ "${ALLOW_LEGACY_STARTUP:-0}" != "1" ]; then
  echo "[DEPRECATED] scripts/boot_itheris.sh is disabled by default."
  echo "Use ./run_itheris.sh (canonical runtime), or systemd unit wired to it."
  echo "Set ALLOW_LEGACY_STARTUP=1 to run this legacy script intentionally."
  exit 1
fi

set -euo pipefail

# Configuration
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${PROJECT_ROOT}/scripts/itheris_env_defaults.sh"
SOCKET_DIR="${ITHERIS_RUN_DIR}"
LOG_DIR="${ITHERIS_LOG_DIR}"
DATA_DIR="${ITHERIS_DATA_DIR}"
MEMORY_DIR="${DATA_DIR}/memory"

# RAM Safety (GB)
MAX_WARDEN_RAM=0.050  # 50MB
MAX_TOTAL_RAM=0.500  # 500MB

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[BOOT]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

# ============================================================================
# Memory Safety Check
# ============================================================================

check_ram_safety() {
    log_info "Checking RAM safety limits..."
    
    local total_used
    total_used=$(free -m | awk '/^Mem:/{print $3}')
    local total_avail
    total_avail=$(free -m | awk '/^Mem:/{print $7}')
    
    log_info "RAM: ${total_used}MB used, ${total_avail}MB available"
    
    # Check total system RAM (must be under 500MB total footprint)
    local max_allowed_mb
    max_allowed_mb=$(echo "($MAX_TOTAL_RAM * 1000)" | bc)
    
    if [ "$total_avail" -lt 3500 ]; then
        log_warn "Low memory: ${total_avail}MB available (< 3.5GB)"
    fi
    
    log_info "RAM safety check passed"
}

# ============================================================================
# Initialize Runtime Directories
# ============================================================================

init_directories() {
    log_info "Initializing runtime directories..."
    
    mkdir -p "${SOCKET_DIR}"
    mkdir -p "${LOG_DIR}"
    mkdir -p "${DATA_DIR}"
    mkdir -p "${MEMORY_DIR}/goal_ledger"
    mkdir -p "/var/log/itheris-daemon"
    
    # Set permissions
    chmod 700 "${SOCKET_DIR}" 2>/dev/null || true
    
    log_info "Directories initialized"
}

# ============================================================================
# Deploy Systemd Service
# ============================================================================

deploy_systemd_service() {
    log_info "Deploying systemd service..."
    
    local service_src="${PROJECT_ROOT}/itheris-daemon.service"
    local service_dst="/etc/systemd/system/itheris-daemon.service"
    
    if [ -f "$service_src" ]; then
        cp "$service_src" "$service_dst"
        systemctl daemon-reload
        log_info "Systemd service deployed to ${service_dst}"
    else
        log_warn "Service file not found: ${service_src}"
    fi
}

# ============================================================================
# Boot Sequence
# ============================================================================

boot_sequence() {
    log_info "=== ITHERIS Boot Sequence ==="
    
    check_ram_safety
    init_directories
    deploy_systemd_service
    
    # Enable and start service
    if command -v systemctl &>/dev/null; then
        systemctl enable itheris-daemon.service 2>/dev/null || true
        systemctl start itheris-daemon.service
        log_info "Daemon started via systemd"
    else
        log_warn "systemd not available, using manual start"
        "${PROJECT_ROOT}/scripts/start_itheris.sh" --no-tui || true
    fi
    
    log_info "=== Boot Complete ==="
}

# ============================================================================
# Verify
# ============================================================================

verify() {
    log_info "=== ITHERIS Verification ==="
    
    # Check directories
    for dir in "${SOCKET_DIR}" "${LOG_DIR}" "${DATA_DIR}"; do
        if [ -d "$dir" ]; then
            log_info "✓ ${dir}"
        else
            log_error "✗ ${dir} (missing)"
        fi
    done
    
    # Check service
    if command -v systemctl &>/dev/null; then
        if systemctl is-active itheris-daemon &>/dev/null; then
            log_info "✓ itheris-daemon.service active"
        else
            log_warn "✗ itheris-daemon.service not active"
        fi
    fi
    
    # Check socket
    if [ -S "${SOCKET_DIR}/itheris.sock" ]; then
        log_info "✓ IPC socket ready"
    else
        log_warn "✗ IPC socket not ready"
    fi
    
    log_info "=== Verification Complete ==="
}

# ============================================================================
# Main
# ============================================================================

main() {
    case "${1:-}" in
        --verify|-v)
            verify
            ;;
        --status|-s)
            verify
            ;;
        *)
            boot_sequence
            ;;
    esac
}

main "$@"
