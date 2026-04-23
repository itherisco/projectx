#!/bin/bash
# ============================================================================
# install_services.sh - Install and enable ITHERIS systemd services
# ============================================================================
#
# This script installs the ITHERIS service files and enables them in systemd.
# Must be run as root or with sudo.
#
# Usage:
#   sudo ./scripts/install_services.sh
#
# ============================================================================

set -euo pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Logging functions
log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Check if running as root
if [[ $EUID -ne 0 ]]; then
   log_error "This script must be run as root or with sudo"
   exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SERVICE_DIR="${PROJECT_ROOT}"
SYSTEMD_DIR="/etc/systemd/system"

log_info "Installing ITHERIS services from ${SERVICE_DIR}"

# Create necessary directories
log_info "Creating runtime directories..."
mkdir -p /run/itheris
chmod 770 /run/itheris

mkdir -p /var/log/itheris
chmod 755 /var/log/itheris

mkdir -p /home/badra/.itheris/logs
chmod 755 /home/badra/.itheris

# Install service files
SERVICES=(
    "itheris.service"
    "itheris-daemon.service"
    "itheris-watchdog.service"
    "heartbeat-monitor.service"
    "morning-briefing.service"
)

log_info "Installing systemd service files..."
for service in "${SERVICES[@]}"; do
    src="${SERVICE_DIR}/${service}"
    dest="${SYSTEMD_DIR}/${service}"
    
    if [[ -f "${src}" ]]; then
        cp "${src}" "${dest}"
        log_info "Installed ${service}"
    else
        log_warn "Service file not found: ${src}"
    fi
done

# Install gpio-bridge service if it exists
if [[ -f "${SERVICE_DIR}/gpio-bridge/gpio-bridge.service" ]]; then
    cp "${SERVICE_DIR}/gpio-bridge/gpio-bridge.service" "${SYSTEMD_DIR}/itheris-gpio-bridge.service"
    log_info "Installed itheris-gpio-bridge.service"
fi

# Reload systemd
log_info "Reloading systemd daemon..."
systemctl daemon-reload

# Enable services (but don't start them yet)
log_info "Enabling services..."
systemctl enable itheris.service || log_warn "Failed to enable itheris.service"
systemctl enable itheris-daemon.service || log_warn "Failed to enable itheris-daemon.service"
systemctl enable heartbeat-monitor.service || log_warn "Failed to enable heartbeat-monitor.service"
systemctl enable morning-briefing.timer || log_warn "Failed to enable morning-briefing.timer"

# Create environment file for secrets (more secure than hardcoding in service files)
ENV_FILE="/etc/itheris/environment"
log_info "Creating environment file at ${ENV_FILE}"
mkdir -p /etc/itheris
cat > "${ENV_FILE}" << 'EOF'
# ITHERIS Environment Configuration
# This file contains sensitive configuration - ensure proper permissions (600)

# API Keys (move from service files to here)
# ITHERIS_GROQ_API_KEY=your-key-here
# ITHERIS_OPENAI_API_KEY=your-key-here
# ITHERIS_ELEVENLABS_API_KEY=your-key-here
# JARVIS_KERNEL_SECRET=your-secret-here

# Path Configuration (override defaults if needed)
# ITHERIS_SOCKET_PATH=/run/itheris/itheris.sock
# ITHERIS_DATA_DIR=/home/badra/.itheris
# ITHERIS_LOG_DIR=/var/log/itheris
EOF

chmod 600 "${ENV_FILE}"
log_warn "IMPORTANT: Edit ${ENV_FILE} to add your API keys and secrets"

# Fix ownership for badra user
chown -R badra:badra /home/badra/.itheris 2>/dev/null || true
chown badra:badra /run/itheris

log_info "=============================================="
log_info "Service installation complete!"
log_info "=============================================="
log_info ""
log_info "To start the services:"
log_info "  sudo systemctl start itheris.service"
log_info "  sudo systemctl start itheris-daemon.service"
log_info "  sudo systemctl start heartbeat-monitor.service"
log_info ""
log_info "To check status:"
log_info "  sudo systemctl status itheris.service"
log_info ""
log_info "To view logs:"
log_info "  sudo journalctl -u itheris.service -f"
log_info ""
log_warn "Remember to:"
log_warn "  1. Edit ${ENV_FILE} to add API keys"
log_warn "  2. Update service files to load from ${ENV_FILE} if needed"
log_warn "  3. Build the daemon: cd ${PROJECT_ROOT}/itheris-daemon && cargo build --release"
