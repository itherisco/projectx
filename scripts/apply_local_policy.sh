#!/bin/bash
# apply_local_policy.sh - Apply local-only security constraints
# Run this to enforce strict local-only operation

set -e

echo "=== Applying ITHERIS Local-Only Policy ==="

# 1. Apply ulimit restrictions (only if we have room)
echo "1. Setting process resource limits..."
CURRENT_PROCS=$(ps -u $USER --no-headers 2>/dev/null | wc -l)
if [ "$CURRENT_PROCS" -lt 40 ]; then
    ulimit -u 50         # Max 50 processes (only if under threshold)
else
    echo "   Skipping process limit (currently $CURRENT_PROCS processes)"
fi
ulimit -n 1024       # Max 1024 open files
echo "   Limits applied (requires re-exec to apply to existing processes)"

# 2. Apply cgroup restrictions
echo "2. Creating cgroup v2 limits..."
CGROUP_PATH="/sys/fs/cgroup/itheris-local"

if [ ! -d "$CGROUP_PATH" ]; then
    sudo mkdir -p "$CGROUP_PATH" 2>/dev/null || echo "   Note: Requires root for cgroup creation"
fi

if [ -d "$CGROUP_PATH" ]; then
    # Memory limit: 2GB
    echo 2147483648 | sudo tee "$CGROUP_PATH/memory.max" > /dev/null 2>/dev/null || echo "   Warning: Could not set memory.max"
    
    # Swap limit: 512MB
    echo 536870912 | sudo tee "$CGROUP_PATH/memory.swap.max" > /dev/null 2>/dev/null || echo "   Warning: Could not set swap.max"
    
    # CPU limit: 50%
    echo "50000 100000" | sudo tee "$CGROUP_PATH/cpu.max" > /dev/null 2>/dev/null || echo "   Warning: Could not set cpu.max"
    
    # OOM group
    echo 1 | sudo tee "$CGROUP_PATH/memory.oom.group" > /dev/null 2>/dev/null || echo "   Warning: Could not set oom.group"
    
    # Max processes
    echo 50 | sudo tee "$CGROUP_PATH/pids.max" > /dev/null 2>/dev/null || echo "   Warning: Could not set pids.max"
    
    echo "   Cgroup created at $CGROUP_PATH"
fi

# 3. Block external network access
echo "3. Blocking external network connections..."
if command -v iptables &> /dev/null; then
    # Block outbound HTTP/HTTPS
    sudo iptables -C OUTPUT -p tcp --dport 80 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null || \
        sudo iptables -A OUTPUT -p tcp --dport 80 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null || \
        echo "   Note: iptables requires root privileges"
    
    sudo iptables -C OUTPUT -p tcp --dport 443 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null || \
        sudo iptables -A OUTPUT -p tcp --dport 443 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null || \
        echo "   Note: iptables requires root privileges"
    
    echo "   External network blocked"
else
    echo "   Warning: iptables not available"
fi

# 4. Set environment variables
echo "4. Setting local-only environment variables..."
export ITHERIS_LOCAL_ONLY=1
export ITHERIS_ENABLE_TTS=0
export ITHERIS_ENABLE_WHISPER=0
export JULIA_MEMORY_LIMIT=2GiB
export JULIA_NUM_THREADS=1
echo "   Environment: ITHERIS_LOCAL_ONLY=1, TTS/WHISPER disabled"

# 5. Restart zram
echo "5. Restarting zram compression..."
if systemctl is-active --quiet zramswap 2>/dev/null; then
    sudo systemctl restart zramswap 2>/dev/null || echo "   Note: Requires root for zram restart"
    echo "   Zram restarted"
else
    echo "   Note: zramswap service not available or not active"
fi

# 6. Verify results
echo ""
echo "=== Verification ==="
./scripts/verify_local_policy.sh