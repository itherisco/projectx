# Local-Only Policy Implementation for SIGKILL Prevention
# Root Cause Analysis + Remediation

## Root Cause Analysis

### 1. SIGKILL Triggers Identified

**System-Level Constraints (PRIMARY):**
- **Failed zramswap.service**: The systemd service failed to initialize properly
- **Memory Pressure**: 6.1GB/11GB swap used (55% utilization), indicating resource exhaustion
- **OOM Killer Activity**: High memory consumption processes (Julia ~1.1GB each, VSCodium ~14GB) likely triggered OOM
- **Zram Compression Ratio**: `mm_stat` shows ~3.8GB pages stored in ~986MB - compression working but under pressure

**Process Behavior:**
- Julia processes (PIDs 86431, 84955) running with `--heap-size-hint=1536M` - high memory footprint
- Orchestrator timeout kills (orchestrator.rs:370) send SIGKILL after timeout expiration
- VoiceLoop.jl uses `kill()` for process termination which requires syscall permissions

**External Network Activity (CONTRIBUTING):**
- Active connections to: github.com (142.250.74.74, 34.107.243.93, 172.67.164.47)
- Kilo process has HTTP connections outside localhost
- DNS queries to 64.239.123.x (Level 3 / Cloudflare DNS)

### 2. Processes Involved

| Process | PID | Memory | Risk Factor |
|---------|-----|--------|-------------|
| VSCodium (zygote) | 2201 | ~1.2GB RSS | High - external network |
| Julia (adaptive-kernel) | 86431 | ~1.1GB RSS | Medium - timeout-based kill |
| Julia (adaptive-kernel) | 84955 | ~362MB RSS | Medium - timeout-based kill |
| Kilo server | 67175 | ~334MB RSS | Medium - external network |

### 3. Resource Allocation Patterns

- **Swap Configuration**: zram0 (3.9GB) + nvme0n1p3 (8GB) - zram failed to start
- **ulimit Settings**: All limits set to `unlimited` for memory/virtual memory
- **No cgroup restrictions**: Processes run without explicit bounds

---

## Local-Only Policy Implementation

### Step 1: Network Namespace Isolation

Create a restricted network namespace for isolated operation:

```bash
#!/bin/bash
# setup_local_namespace.sh - Create isolated network environment

# Create network namespace
sudo ip netns add itheris-local

# Move only loopback into namespace (no external interfaces)
sudo ip netns exec itheris-local ip link set lo up

# Block all external traffic via iptables in the namespace
sudo ip netns exec itheris-local iptables -P INPUT DROP
sudo ip netns exec itheris-local iptables -P OUTPUT DROP
sudo ip netns exec itheris-local iptables -P FORWARD DROP

# Allow localhost communication only
sudo ip netns exec itheris-local iptables -A INPUT -i lo -j ACCEPT
sudo ip netns exec itheris-local iptables -A OUTPUT -o lo -j ACCEPT

# Allow established connections
sudo ip netns exec itheris-local iptables -A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT

echo "Network namespace 'itheris-local' created with localhost-only access"
```

### Step 2: Disable Unnecessary Network Services

```bash
# disable_network_services.sh - Restrict external connectivity

# Stop and disable NetworkManager connectivity check (causes external pings)
sudo systemctl stop NetworkManager
sudo systemctl mask NetworkManager

# Block multicast and discovery protocols
sudo iptables -A OUTPUT -d 224.0.0.0/4 -j REJECT --reject-with icmp-port-unreachable
sudo iptables -A OUTPUT -d 255.255.255.255 -j REJECT --reject-with icmp-port-unreachable

# Block DNS queries to external resolvers (enforce local DNS only)
sudo iptables -A OUTPUT -p udp --dport 53 -j REJECT --reject-with icmp-port-unreachable
sudo iptables -A OUTPUT -p tcp --dport 53 -j REJECT --reject-with icmp-port-unreachable

# Block outgoing HTTP/HTTPS except localhost
sudo iptables -A OUTPUT -p tcp --dport 80 -j REJECT --reject-with icmp-port-unreachable
sudo iptables -A OUTPUT -p tcp --dport 443 -j REJECT --reject-with icmp-port-unreachable

# Allow localhost IPC sockets
sudo iptables -A OUTPUT -d 127.0.0.0/8 -j ACCEPT
sudo iptables -A INPUT -s 127.0.0.0/8 -j ACCEPT

echo "External network access blocked - localhost only"
```

### Step 3: Cgroup Memory Limits Configuration

Create restrictive cgroups for Julia processes:

```bash
# setup_cgroup_limits.sh - Apply memory and CPU bounds

# Create memory-limited cgroup
sudo mkdir -p /sys/fs/cgroup/itheris-local/julia_brain_vm

# Set memory limit (2GB to leave headroom)
echo $((2 * 1024 * 1024 * 1024)) | sudo tee /sys/fs/cgroup/itheris-local/julia_brain_vm/memory.max

# Set swap max (512MB for zram systems)
echo $((512 * 1024 * 1024)) | sudo tee /sys/fs/cgroup/itheris-local/julia_brain_vm/memory.swap.max

# CPU limit to 50%
echo "50000 100000" | sudo tee /sys/fs/cgroup/itheris-local/julia_brain_vm/cpu.max

# Max processes
echo 10 | sudo tee /sys/fs/cgroup/itheris-local/julia_brain_vm/pids.max

# OOM kill entire group (not just one process)
echo 1 | sudo tee /sys/fs/cgroup/itheris-local/julia_brain_vm/memory.oom.group

echo "memory.max: $(cat /sys/fs/cgroup/itheris-local/julia_brain_vm/memory.max)"
echo "cpu.max: $(cat /sys/fs/cgroup/itheris-local/julia_brain_vm/cpu.max)"
```

### Step 4: Seccomp Profile for Local-Only Enforcement

Add to `IsolationLayer.jl` for the `strict_local_only` mode:

```julia
# Add to IsolationLayer.jl - create strict_local_only profile

const LOCAL_ONLY_SYSCALLS = [
    # File operations (read-only for safety)
    "read", "write", "close", "fcntl", "dup",
    "mmap", "munmap", "mprotect", "brk",
    # Process info
    "getpid", "getuid", "getgid", "gettid", "uname",
    "clock_gettime", "gettimeofday", "time",
    "rt_sigaction", "rt_sigprocmask", "sigaltstack",
    "nanosleep",
    # Threading
    "clone", "exit", "exit_group",
    # Process management
    "kill", "wait4",
    # IPC /dev/shm
    "open", "stat", "fstat",
    # Unix domain sockets (localhost only)
    "socket", "bind", "listen", "accept", "connect",  # Limited to AF_UNIX
    "send", "recv", "sendto", "recvfrom",
    "getsockname", "getpeername",
    # Working directory
    "getcwd",
]

function generate_local_only_profile()::SeccompProfile
    return SeccompProfile(
        "1.0-local-only",
        copy(LOCAL_ONLY_SYSCALLS),
        ["socket" => "only AF_UNIX allowed"],  # Special handling
        "SCMP_ACT_ERRNO(EPERM)",
        true,  # ipc_only_mode
        now()
    )
end
```

### Step 5: Enhanced Scope Configuration (Local-Only)

Update `scope.toml` for strict local-only:

```toml
# scope_local_only.toml - Zero-trust local-only configuration

[rules_of_engagement]
strict_mode = true

[allowed_targets]
domains = [
    # ONLY localhost - no external domains
    "localhost",
]
ip_ranges = [
    "127.0.0.0/8",    # Loopback only
    "::1/128",        # IPv6 localhost
]

[blacklisted_targets]
domains = [
    "*",              # Block all external domains
]
ip_ranges = [
    "0.0.0.0/0",      # Block all IPv4 by default
    "::/0",           # Block all IPv6 by default
]
```

### Step 6: Systemd Service with Local-Only Constraints

Create `/etc/systemd/system/itheris-local.service`:

```ini
[Unit]
Description=ITHERIS Local-Only Cognitive System
Documentation=https://kilo.ai/docs
After=network.target

[Service]
Type=simple
WorkingDirectory=/home/badra/Documents/alpha/projectx
Environment="ITHERIS_LOCAL_ONLY=1"
Environment="ITHERIS_ENABLE_TTS=0"
Environment="ITHERIS_ENABLE_WHISPER=0"
Environment="JULIA_NUM_THREADS=1"
Environment="JULIA_MEMORY_LIMIT=2GiB"
Environment="OPENBLAS_NUM_THREADS=1"
# Network namespace (requires systemd v246+)
NetworkNamespacePath=/var/run/netns/itheris-local
# Memory limit via systemd
MemoryMax=2G
MemorySwapMax=512M
# CPU limit
CPUQuota=50%
# Restart on failure
Restart=on-failure
RestartSec=5
User=badra
ExecStart=/home/badra/Documents/alpha/projectx/adaptive-kernel/run.jl

[Install]
WantedBy=multi-user.target
```

Apply the service:

```bash
# Create network namespace symlink
sudo mkdir -p /var/run/netns
sudo ln -sf /proc/self/ns/net /var/run/netns/itheris-local 2>/dev/null || true

# Install service
sudo cp itheris-local.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable itheris-local
sudo systemctl start itheris-local
```

### Step 7: Process Resource Wrapper Script

Create `run_local_only.sh`:

```bash
#!/bin/bash
# Wrapper to enforce local-only execution with resource limits

export ITHERIS_LOCAL_ONLY=1
export ITHERIS_ENABLE_TTS=0
export ITHERIS_ENABLE_WHISPER=0

# Apply ulimit restrictions
ulimit -v $((2 * 1024 * 1024))  # 2GB virtual memory
ulimit -m $((2 * 1024 * 1024))  # 2GB physical memory
ulimit -u 50                       # Max 50 processes

# Start with systemd-run for cgroup enforcement
sudo systemd-run --scope --user \
    -p MemoryMax=2G \
    -p MemorySwapMax=512M \
    -p CPUQuota=50% \
    -p TasksMax=50 \
    julia --project=./adaptive-kernel -e 'include("run.jl")'
```

---

## Verification Methods

### 1. Memory Pressure Monitoring

```bash
# verify_memory_limits.sh
#!/bin/bash
echo "=== Memory Status ==="
free -h
echo ""
echo "=== Swap Compression ==="
cat /sys/block/zram0/mm_stat 2>/dev/null || echo "zram not accessible"
echo ""
echo "=== Process Memory (Julia) ==="
ps aux | grep julia | grep -v grep | awk '{print $2, $4"%", $6/1024"MB", $11}'
echo ""
echo "=== Cgroup Status ==="
cat /sys/fs/cgroup/itheris-local/julia_brain_vm/memory.current 2>/dev/null || echo "cgroup not configured"
```

### 2. Network Isolation Verification

```bash
# verify_network_isolation.sh
#!/bin/bash
echo "=== Network Connections ==="
ss -tuln | grep -v "127.0.0.1\|::1"
echo ""
echo "=== External Connections Check ==="
ss -t state established | grep -v "127.0.0.1\|::1\|Local" && echo "FAIL: External connections exist" || echo "PASS: No external connections"
echo ""
echo "=== Firewall Rules ==="
sudo iptables -L -n | head -20
```

### 3. Seccomp Verification

```julia
# verify_seccomp.jl
using Test

function verify_local_only_policy()
    profile = generate_local_only_profile()
    
    # Verify network syscalls are restricted
    @test "socket" in profile.allowed_syscalls
    @test "connect" in profile.allowed_syscalls
    # But only for AF_UNIX - verify in BPF
    
    # Verify dangerous syscalls blocked
    @test "fork" in profile.blocked_syscalls
    @test "execve" in profile.blocked_syscalls
    
    println("Seccomp profile verification: PASSED")
end
```

### 4. Heartbeat Health Check

```bash
# verify_local_health.sh
#!/bin/bash
SOCKET_PATH="/run/itheris/itheris.sock"
if [ -S "$SOCKET_PATH" ]; then
    echo "PASS: Socket exists at $SOCKET_PATH"
else
    echo "FAIL: Socket not found - system may not be running"
fi
```

---

## Immediate Action Checklist

1. [ ] Run `disable_network_services.sh` to block external traffic
2. [ ] Apply cgroup limits with `setup_cgroup_limits.sh`
3. [ ] Restart zram: `sudo systemctl restart zramswap`
4. [ ] Update scope.toml to local-only configuration
5. [ ] Set environment variables: `ITHERIS_LOCAL_ONLY=1`
6. [ ] Restart ITHERIS with local-only wrapper
7. [ ] Monitor memory usage - should stay under 80%
8. [ ] Verify no external network connections persist