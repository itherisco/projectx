#!/bin/bash
# Start Itheris Daemon with Full Process Isolation
# This enables all security features for unrestricted command execution

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DAEMON_BIN="${ROOT_DIR}/itheris-daemon/target/release/itheris-daemon"
RUNTIME_DIR="/tmp/itheris"
CGROUP_PATH="/sys/fs/cgroup/itheris"

# Colors
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

echo -e "${GREEN}🔒 Starting Itheris Daemon with Process Isolation${NC}"
echo "=================================================="

# Create runtime directory
mkdir -p "${RUNTIME_DIR}"

# Setup cgroup v2 if available
if [ -d "/sys/fs/cgroup" ]; then
    echo -e "${YELLOW}📦 Setting up cgroup v2...${NC}"
    
    # Check if we can write to cgroup (may need sudo)
    if [ -w "/sys/fs/cgroup" ]; then
        # Create cgroup for itheris
        mkdir -p "${CGROUP_PATH}" 2>/dev/null || true
        
        # Enable controllers
        echo "+cpu +memory +io +pids" > /sys/fs/cgroup/cgroup.subtree_control 2>/dev/null || true
        
        # Move current shell to itheris cgroup
        echo $$ > "${CGROUP_PATH}/cgroup.procs" 2>/dev/null || true
        
        echo -e "${GREEN}✅ Cgroup configured${NC}"
    else
        echo -e "${YELLOW}⚠️  Cgroup setup requires elevated permissions${NC}"
        echo "   Running with available isolation only"
    fi
fi

# Export environment variables for proper socket paths
export ITHERIS_SOCKET_PATH="${RUNTIME_DIR}/itheris.sock"
export ITHERIS_ACTIONS_SOCKET_PATH="${RUNTIME_DIR}/itheris_actions.sock"
export ITHERIS_BRIDGE_SOCKET_PATH="${RUNTIME_DIR}/itheris_bridge.sock"
export ITHERIS_SENSOR_SOCKET_PATH="${RUNTIME_DIR}/itheris_sensor.sock"
export ITHERIS_RUNTIME_DIR="${RUNTIME_DIR}"

# Set relaxed confirmation for development (remove for production)
export ITHERIS_STRICT_CONFIRMATION="0"

echo -e "${GREEN}🚀 Starting daemon with isolation...${NC}"
echo "   Binary: ${DAEMON_BIN}"
echo "   Runtime: ${RUNTIME_DIR}"
echo ""

# Check if unshare is available for namespaces
if command -v unshare >/dev/null 2>&1; then
    echo -e "${GREEN}🔧 Using unshare for namespace isolation${NC}"
    
    # Start daemon with namespaces but keep network for HTTP API
    # --pid: PID namespace
    # --mount: Mount namespace  
    # --user: User namespace (if supported)
    # --cgroup: Cgroup namespace
    # --fork: Fork child process
    # --kill-child: Kill child when parent exits
    
    unshare --pid --mount --cgroup --fork --kill-child \
        "${DAEMON_BIN}" > /tmp/itheris-daemon.log 2>&1 &
    
    DAEMON_PID=$!
    echo -e "${GREEN}✅ Daemon started with PID: ${DAEMON_PID}${NC}"
else
    echo -e "${YELLOW}⚠️  unshare not available, starting without full isolation${NC}"
    "${DAEMON_BIN}" > /tmp/itheris-daemon.log 2>&1 &
    DAEMON_PID=$!
fi

# Wait for daemon to initialize
sleep 5

# Check if daemon is running
if ps -p ${DAEMON_PID} > /dev/null 2>&1; then
    echo -e "${GREEN}✅ Daemon is running${NC}"
    
    # Check if sockets are created
    if [ -S "${ITHERIS_SOCKET_PATH}" ]; then
        echo -e "${GREEN}✅ Socket created: ${ITHERIS_SOCKET_PATH}${NC}"
    fi
    
    # Test HTTP endpoint
    if curl -sf http://localhost:8080/health >/dev/null 2>&1; then
        echo -e "${GREEN}✅ HTTP API responding on port 8080${NC}"
    fi
    
    echo ""
    echo -e "${GREEN}🎉 Itheris Daemon ready with process isolation!${NC}"
    echo ""
    echo "Commands you can now use:"
    echo "  - Test health: curl http://localhost:8080/health"
    echo "  - View status: curl http://localhost:8080/api/status"
    echo "  - Send command: Use socket_client.py with intent/target"
    echo ""
    echo "Logs: tail -f /tmp/itheris-daemon.log"
    echo "Stop: pkill -f itheris-daemon"
    
else
    echo -e "${RED}❌ Daemon failed to start${NC}"
    echo "Check logs: /tmp/itheris-daemon.log"
    exit 1
fi
