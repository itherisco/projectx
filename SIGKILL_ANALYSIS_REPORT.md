# SIGKILL Root Cause Analysis Report

## Executive Summary
The ITHERIS system is experiencing SIGKILL signals (exit status 256 = signal 9) due to **OOM (Out of Memory) killer** intervention. The Julia brain processes are being terminated when system memory pressure exceeds available resources.

## Key Findings

### 1. Exit Status Analysis
- **Exit status 256** = Unix wait status encoding: `256 = 0x100 = signal 9 (SIGKILL)`
- Signal 9 is sent by the Linux OOM killer, NOT by the application itself
- 9 SIGKILL events in daemon.log correlated with high memory warnings

### 2. Memory Pressure Evidence
From daemon.log analysis:
- Memory consistently at 85-90% usage
- Available memory dropped as low as 761MB during events
- High memory warnings trigger just before Julia brain exits with status 256
- Current swap: 5.6G used of 11G total

### 3. Root Cause Determination
The OOM killer is terminating Julia processes because:
1. **No explicit memory limits** in systemd service (MemoryMax not set)
2. **OOMScoreAdjust not configured** - ITHERIS processes have default priority
3. **Julia memory footprint** is high due to JIT compilation without system image

### 4. Network Activity Analysis
Non-local network connections found:
- UDP on port 5353 (mDNS/Avahi)
- UDP on port 37521 (system ports)
- These are NOT caused by ITHERIS but indicate the host system has broader network activity

## Local-Only Policy Implementation

### Files Created/Modified:
1. **itheris-daemon.service** - Enhanced with:
   - `MemoryMax=2G` - Hard memory limit to prevent OOM
   - `MemorySwapMax=1G` - Swap limit to prevent thrashing  
   - `OOMScoreAdjust=-500` - Protect from OOM killer
   - `IPAddressDeny=any` + `IPAddressAllow=127.0.0.0/8` - Network isolation

2. **src/handlers/network.rs** - Added:
   - `enforce_local_only_policy()` - Runtime network policy enforcement
   - `validate_localhost_target()` - Hostname validation for local-only mode

3. **local-only-policy.yaml** - Configuration template for:
   - Network namespace isolation
   - Firewall rules (iptables)
   - Resource limits specification

4. **apply_local-only_policy.sh** - Implementation script for:
   - Network namespace setup
   - Firewall rule application
   - Systemd drop-in creation
   - Zram configuration

## Verification Checklist

### After Applying Local-Only Policy:

```bash
# 1. Check systemd resource limits are applied
systemctl show itheris-daemon --property=MemoryMax,MemorySwapMax,OOMScoreAdjust
# Expected: MemoryMax=2G, MemorySwapMax=1G, OOMScoreAdjust=-500

# 2. Verify zram is active (reduces memory pressure)
cat /proc/swaps | grep zram
# Expected: Should show /dev/zram0 partition

# 3. Monitor for OOM events after restart
journalctl -fu itheris-daemon 2>/dev/null | grep -i "oom\|kill"
# Expected: No OOM kill messages after fix

# 4. Check no non-local network sockets
ss -tulpn | grep -v "127.0.0.1\|::1\|Local" | head -5
# Expected: No ITHERIS processes on external interfaces

# 5. Verify firewall rules (if iptables applied)
sudo iptables -L -n -v 2>/dev/null | head -10
# Expected: Default policies DROP with lo ACCEPT exceptions
```

### One-liner Memory Check:
```bash
free -h && echo "--- Swap ---" && cat /proc/swaps | grep -E "(zram|partition)"
```

## Immediate Actions Required

1. **Reload systemd daemon** after applying changes:
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl restart itheris-daemon
   ```

2. **Build Julia system image** to reduce memory footprint:
   ```bash
   ./scripts/build_sysimage.sh
   ```

3. **Monitor memory usage**:
   ```bash
   watch -n 5 'free -h && echo "---" && cat /proc/swaps'
   ```

## Conclusion
The SIGKILL signals are **system-level OOM kills**, not unauthorized access or external activity. The implemented local-only policy with memory limits and network isolation will:
- Prevent OOM kills by capping memory at 2G
- Protect ITHERIS from kernel OOM killer via OOMScoreAdjust
- Restrict all network to localhost only
- Improve system stability on constrained hardware