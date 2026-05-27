#!/bin/bash
# =============================================================================
# SIGKILL Root Cause Analysis & Verification
# Analyzes systemd logs, process behavior, and resource allocation patterns
# =============================================================================

set -euo pipefail

echo "============================================"
echo "  ITHERIS SIGKILL Root Cause Analysis"
echo "============================================"
echo ""

# Check systemd journal for OOM events
echo "=== Systemd OOM Killer Events (Last 24h) ==="
journalctl -u itheris-daemon --since "24h ago" 2>/dev/null | grep -i "oom\|kill\|memory" | head -20 || echo "No OOM events found in journal"
echo ""

# Check kernel logs for OOM kills
echo "=== Kernel OOM Killer Log Entries ==="
dmesg 2>/dev/null | grep -i "oom\|kill" | tail -10 || echo "No OOM entries in kernel log"
echo ""

# Check current memory state
echo "=== Current Memory State ==="
free -h
echo ""
echo "Memory pressure indicators:"
cat /proc/meminfo | grep -E "(MemAvailable|SwapTotal|SwapFree|MemAvailable)" 2>/dev/null || true
echo ""

# Check for zram
echo "=== Zram Swap Status ==="
cat /proc/swaps 2>/dev/null | grep zram || echo "No zram configured"
echo ""

# Check systemd resource limits
echo "=== Current Process Resource Limits ==="
if [ -f "itheris-daemon.service.d/50-resources.conf" ]; then
    cat itheris-daemon.service.d/50-resources.conf
else
    echo "No custom resource limits configured"
fi
echo ""

# Check ulimits
echo "=== User Limits ==="
ulimit -n -u 2>/dev/null || echo "Could not read ulimits"
echo ""

# Check for network activity on non-localhost interfaces
echo "=== Non-Local Network Connections ==="
ss -tulpn 2>/dev/null | grep -v "127.0.0.1\|::1\|Local" | head -10 || echo "No non-local connections found"
echo ""

# Check socket bindings
echo "=== ITHERIS Socket Bindings ==="
ss -xl 2>/dev/null | grep itheris || echo "No ITHERIS sockets currently bound"
echo ""

# Analyze Julia brain exit patterns
echo "=== Julia Brain Exit Analysis ==="
echo "Exit codes from daemon.log:"
grep -o "ExitStatus(unix_wait_status([0-9]*))" daemon.log 2>/dev/null | sort | uniq -c | head -10 || echo "No exit status patterns found"
echo ""

echo "=== Recommendations ==="
echo "1. Memory issue: Configure zram or reduce JULIA_MEMORY_LIMIT"
echo "2. Resource limits: Add MemoryMax=2G to systemd service"
echo "3. OOM score: Set OOMScoreAdjust=-500 to protect ITHERIS from OOM killer"
echo "4. Network isolation: Apply iptables rules to restrict to localhost"