#!/bin/bash
# Setup script for ProjectX Jarvis services
# Run with sudo: sudo ./setup_services.sh

set -e

echo "Setting up ProjectX Jarvis services..."

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${SCRIPT_DIR}"

# Copy service files
cp "${PROJECT_ROOT}/heartbeat-monitor.service" /etc/systemd/system/
cp "${PROJECT_ROOT}/morning-briefing.service" /etc/systemd/system/
cp "${PROJECT_ROOT}/heartbeat-monitor.timer" /etc/systemd/system/
cp "${PROJECT_ROOT}/morning-briefing.timer" /etc/systemd/system/

# Reload systemd
systemctl daemon-reload

# Enable and start heartbeat monitor
systemctl enable heartbeat-monitor.timer
systemctl start heartbeat-monitor.timer

# Enable morning briefing timer (will run daily at 7 AM)
systemctl enable morning-briefing.timer
# Don't start it immediately - it will run at the scheduled time

echo "Services installed successfully!"
echo ""
echo "To check status:"
echo "  systemctl list-timers | grep -E '(heartbeat|morning)'"
echo "  systemctl status heartbeat-monitor"
echo "  systemctl status morning-briefing"
echo ""
echo "To view logs:"
echo "  journalctl -u heartbeat-monitor -f"
echo "  journalctl -u morning-briefing -f"
echo ""
echo "Morning briefing will run daily at 7:00 AM (with randomization)"
echo "Heartbeat monitor runs continuously"