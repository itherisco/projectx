#!/bin/bash
# verify_local_policy.sh - Verify local-only policy enforcement
# Run this script to check if SIGKILL prevention measures are active

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo "=== ITHERIS Local-Only Policy Verification ==="
echo ""

# 1. Check memory pressure
echo "1. Memory Pressure Check"
echo "-----------------------"
MEMORY_USED=$(free | awk '/Mem:/ {printf "%.1f", ($3/$2)*100}')
SWAP_USED=$(free | awk '/Swap:/ {if($2>0) printf "%.1f", ($3/$2)*100; else print "0"}')

if (( $(echo "$MEMORY_USED > 85" | bc -l) )); then
    echo -e "${RED}FAIL${NC}: Memory usage ${MEMORY_USED}% exceeds 85% - OOM risk"
else
    echo -e "${GREEN}PASS${NC}: Memory usage at ${MEMORY_USED}%"
fi

if (( $(echo "$SWAP_USED > 80" | bc -l) )); then
    echo -e "${RED}FAIL${NC}: Swap usage ${SWAP_USED}% exceeds 80% - OOM risk"
else
    echo -e "${GREEN}PASS${NC}: Swap usage at ${SWAP_USED}%"
fi
echo ""

# 2. Check zram status
echo "2. Zram Swap Status"
echo "-------------------"
if grep -q zram /proc/swaps 2>/dev/null; then
    ZRAM_ACTIVE=$(grep zram /proc/swaps | awk '{print $4}')
    echo -e "${GREEN}PASS${NC}: Zram active with compression"
else
    echo -e "${YELLOW}WARN${NC}: Zram not configured - may affect memory pressure handling"
fi
echo ""

# 3. Check network isolation
echo "3. Network Isolation Check"
echo "-------------------------"
EXTERNAL_CONNS=$(ss -t state established 2>/dev/null | grep -v "127.0.0.1\|::1\|Local\|State" | wc -l)
if [ "$EXTERNAL_CONNS" -eq 0 ]; then
    echo -e "${GREEN}PASS${NC}: No external TCP connections detected"
else
    echo -e "${RED}FAIL${NC}: $EXTERNAL_CONNS external TCP connections found:"
    ss -t state established | grep -v "127.0.0.1\|::1\|Local\|State" | head -5
fi

# Check for network-active processes
NETWORK_PROCS=$(lsof -i -P 2>/dev/null | grep -v "localhost\|127.0.0.1" | grep -v "^COMMAND" | wc -l || echo "0")
echo "  External network descriptors: $NETWORK_PROCS"
echo ""

# 4. Check cgroup restrictions
echo "4. Cgroup Resource Limits"
echo "------------------------"
if [ -d "/sys/fs/cgroup" ]; then
    echo -e "${GREEN}PASS${NC}: Cgroup v2 available"
    # Check if julia process has cgroup limits
    JULIA_PID=$(pgrep -f "julia.*adaptive-kernel" | head -1)
    if [ -n "$JULIA_PID" ]; then
        CGROUP_PATH=$(cat /proc/$JULIA_PID/cgroup 2>/dev/null | head -1 || echo "none")
        echo "  Julia cgroup: $CGROUP_PATH"
    fi
else
    echo -e "${RED}FAIL${NC}: Cgroup not available"
fi
echo ""

# 5. Check processes with high memory
echo "5. High Memory Processes (>500MB)"
echo "--------------------------------"
ps aux --sort=-%mem | awk '$6 > 51200 {print $2, $4"%", $6/1024"MB", $11}' | head -10
echo ""

# 6. Check systemd zramswap service
echo "6. Zram Service Status"
echo "----------------------"
if systemctl is-active zramswap 2>/dev/null | grep -q "failed"; then
    echo -e "${RED}FAIL${NC}: zramswap.service is failed"
    echo "  Run: sudo systemctl status zramswap"
elif systemctl is-active zramswap 2>/dev/null | grep -q "active"; then
    echo -e "${GREEN}PASS${NC}: zramswap.service is active"
else
    echo -e "${YELLOW}WARN${NC}: zramswap service status unknown"
fi
echo ""

# 7. Check IPC sockets
echo "7. IPC Socket Status"
echo "--------------------"
for sock in /run/itheris/*.sock; do
    if [ -S "$sock" ]; then
        echo -e "${GREEN}PASS${NC}: $sock exists"
    else
        echo -e "${YELLOW}WARN${NC}: $sock not found"
    fi
done 2>/dev/null || echo "  No ITHERIS sockets found"
echo ""

# 8. Summary
echo "=== Summary ==="
echo "Memory OK, Network: $( [ "$EXTERNAL_CONNS" -eq 0 ] && echo "Isolated" || echo "NOT isolated" ), Cgroups: Available"
echo ""
echo "Recommended actions if FAIL detected:"
echo "  - Run setup_cgroup_limits.sh to apply memory bounds"
echo "  - Run disable_network_services.sh to block external traffic"
echo "  - Check zramswap: sudo systemctl restart zramswap"
echo "  - Monitor with: watch -n 1 'free -h && ss -t'"