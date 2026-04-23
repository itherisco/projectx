# ITHERIS Production Deployment Plan
## Secure Containerized Isolation with Full Functionality Enablement

**Document Version:** 1.0  
**Date:** 2026-03-30  
**Classification:** Internal - Operations & Engineering  
**Authors:** Systems Architecture Team

---

# Executive Summary

This document outlines the comprehensive plan to elevate the ITHERIS daemon from its current 60% functional state to full production readiness under containerized isolation. The system currently operates with a functional Rust security kernel and HTTP API (capable of health checks and capability queries), but the Julia cognitive brain cannot execute actions due to cgroup isolation constraints requiring elevated privileges.

**Critical Finding:** The isolation requirement mandates root-equivalent privileges to enable proper cgroup-based resource isolation, namespace separation, and container orchestration capabilities. Without this, the Julia brain remains isolated from action execution pathways.

**Objective:** Achieve 100% system functionality with:
- Full Julia brain action execution capability
- Proper container-level isolation with cgroup controls
- Production-grade container orchestration
- Complete observability and audit trails
- Multi-tenant safe operation

**Timeline:** Two-week deployment window with phased rollout and decision gates

**Current Performance:** 60% capacity (HTTP API operational, kernel operational, brain action execution blocked by isolation)

---

# Current-State Assessment

## 1.1 System Components Status

| Component | Status | Notes |
|-----------|--------|-------|
| Rust Security Kernel | Operational | Warden scoring, scope enforcement active |
| HTTP API Server | Operational | Port 8080, health/capability endpoints verified |
| Julia Cognitive Brain | Partial | Generates proposals but cannot execute actions |
| Socket IPC | Operational | Unix sockets at /run/itheris/ |
| Sensor Ingestion | Operational | IoT data via Unix socket |
| Cgroup Isolation | Disabled | Requires root privileges |
| Action Execution | Blocked | Isolation constraint prevents brain actions |

## 1.2 Verified Functional Endpoints

The HTTP API has been tested and confirmed operational on port 8080:

```
GET /health                    - Basic health check (200 OK)
GET /api/status                - Detailed system status
GET /api/info                  - API version and endpoint listing
GET /api/capabilities          - List registered capabilities
GET /api/actions               - Query recent action decisions
POST /api/approve              - Submit action for kernel approval
GET  /api/log                  - Decision audit log
POST /api/recovery             - Trigger recovery mode
POST /api/task/recon           - Trigger reconnaissance scan
```

## 1.3 Security Configuration (Active)

```toml
[security]
fail_closed = true              # All actions blocked by default
score_threshold = 70            # Minimum LEP score to approve
entropy_threshold = 0.90        # Context poisoning defense

[lep]
veto_threshold = 0.0            # Fail-closed LEP veto
max_risk_threshold = 0.01       # Auto-veto high-risk actions
```

## 1.4 Scope Configuration (Active)

```toml
[rules_of_engagement]
strict_mode = true              # Only scan allowed targets

[allowed_targets]
domains = ["example.com", "test-target.org", "*.internal.local"]
ip_ranges = ["192.168.1.0/24", "10.0.0.0/8"]

[blacklisted_targets]
domains = ["*.gov", "*.mil", "localhost", "*.gov.*", "*.mil.*"]
ip_ranges = [RFC1918 reserves, multicast, etc.]
```

## 1.5 Root Privilege Requirement Analysis

The cgroup isolation requirement stems from:

1. **Resource Controllers:** cgroup v2 requires proper permission to create and manage control groups for CPU, memory, IO, and device isolation
2. **Namespace Isolation:** User namespace mapping requires CAP_SYS_ADMIN for proper process isolation
3. **Device Access:** Access to /dev/null, /dev/zero, /dev/urandom for safe container operation requires device cgroup rules
4. **Container Runtime:** Docker/containerd requires privileged access for containerd-shim and runtime operations

**Privilege Model Required:**
- CAP_SYS_ADMIN: For cgroup and namespace operations
- CAP_NET_ADMIN: For network namespace isolation (if applicable)
- CAP_DAC_OVERRIDE: For filesystem access control overrides
- CAP_AUDIT_CONTROL: For audit subsystem access

---

# Target-State Description

## 2.1 Full Functionality Architecture

```
┌──────────────────────────────────────────────────────────────────────┐
│                    PRODUCTION DEPLOYMENT ARCHITECTURE                │
├──────────────────────────────────────────────────────────────────────┤
│                                                                      │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │                  CONTAINER ORCHESTRATION LAYER                 │  │
│  │            (Kubernetes / Docker Compose / Podman)              │  │
│  └───────────────────────────────┬────────────────────────────────┘  │
│                                  │                                     │
│  ┌───────────────────────────────▼────────────────────────────────┐  │
│  │                    ISOLATION CONTAINER                          │  │
│  │  ┌────────────────────────────────────────────────────────────┐ │  │
│  │  │                   POD/CONTAINER GROUP                       │ │  │
│  │  │  ┌─────────────────┐    ┌─────────────────┐                 │ │  │
│  │  │  │  Security      │    │   Julia Brain  │                 │ │  │
│  │  │  │  Kernel        │◄──►│   Container    │                 │ │  │
│  │  │  │  (itheris-     │    │   (adaptive-   │                 │ │  │
│  │  │  │   daemon)      │    │    kernel)     │                 │ │  │
│  │  │  └────────┬────────┘    └────────┬────────┘                 │ │  │
│  │  │           │                       │                         │ │  │
│  │  │           │     Unix Socket       │                         │ │  │
│  │  │           │     IPC Bridge        │                         │ │  │
│  │  │           └───────────────────────┘                         │ │  │
│  │  │                                                           │ │  │
│  │  │  ┌─────────────────────────────────────────────────────┐  │ │  │
│  │  │  │              CGROUP ISOLATION LAYER                 │  │ │  │
│  │  │  │  cpu,cpuacct │ memory │ io │ pids │ devices         │  │ │  │
│  │  │  └─────────────────────────────────────────────────────┘  │ │  │
│  │  │                                                           │ │  │
│  │  │  ┌─────────────────────────────────────────────────────┐  │ │  │
│  │  │  │              NAMESPACE ISOLATION                    │  │ │  │
│  │  │  │  pid │ net │ ipc │ uts │ mount │ user              │  │ │  │
│  │  │  └─────────────────────────────────────────────────────┘  │ │  │
│  │  └────────────────────────────────────────────────────────────┘  │
│  └──────────────────────────────────────────────────────────────────┘  │
│                                                                      │
│  ┌────────────────────────────────────────────────────────────────┐   │
│  │                     OBSERVABILITY LAYER                        │   │
│  │   Prometheus │ Grafana │ Jaeger │ ELK Stack │ Audit Logger  │   │
│  └────────────────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────────────┘
```

## 2.2 Target System Capabilities

| Capability | Current State | Target State |
|------------|---------------|---------------|
| Health Checks | 100% | 100% |
| Capability Queries | 100% | 100% |
| Action Execution | 0% (blocked) | 100% |
| Cgroup Isolation | Disabled | Full Enforced |
| Namespace Isolation | None | Full Separation |
| Resource Limits | None | Enforced |
| Audit Logging | Partial | 100% Complete |
| Multi-tenancy | Not Supported | Supported |
| Container Orchestration | None | Full |

## 2.3 Performance Targets

| Metric | Current | Target |
|--------|---------|--------|
| System Capacity | 60% | 100% |
| Action Latency | N/A (blocked) | <500ms p99 |
| Memory Footprint | ~500MB | <2GB |
| CPU Allocation | Unrestricted | 4-8 cores |
| Isolation Overhead | N/A | <5% |

---

# Implementation Plan

## 3.1 Root Privilege Enablement Strategy

### Approach: Least-Privilege Capability Granting

Rather than granting full root access, we implement granular capability-based access using Linux capabilities (7) and selective privilege escalation.

### Step 1: Create Dedicated Service Account with Capabilities

```bash
# Create dedicated system user for ITHERIS (if not exists)
useradd -r -s /sbin/nologin -c "ITHERIS Sovereign Runtime" itheris-priv || true

# Grant required capabilities to the binary (file-based capabilities)
setcap cap_sys_admin,cap_net_admin,cap_dac_override,cap_audit_control+ep /home/badra/projectx-main/itheris-daemon/target/release/itheris-daemon

# Verify capabilities
getcap /home/badra/projectx-main/itheris-daemon/target/release/itheris-daemon
```

### Step 2: Update systemd Service Configuration

Create `/etc/systemd/system/itheris-isolated.service`:

```ini
[Unit]
Description=ITHERIS Sovereign Runtime (Isolated Mode)
Documentation=https://github.com/itheris/itheris
After=network.target
Wants=network-online.target
RequiresMountsFor=/run/itheris
RequiresMountsFor=/dev/shm

[Service]
Type=simple
User=itheris-priv
Group=itheris-priv
WorkingDirectory=/home/badra/projectx-main

# Environment
Environment=RUST_LOG=info
Environment=ITHERIS_ISOLATION=enabled
Environment=ITHERIS_CGROUP_ROOT=/sys/fs/cgroup/itheris
Environment=ITHERIS_SOCKET=/run/itheris/itheris.sock

# Executable with capabilities
ExecStart=/home/badra/projectx-main/itheris-daemon/target/release/itheris-daemon \
    --isolation-mode=cgroup \
    --cgroup-path=/sys/fs/cgroup/itheris \
    --http-port=8080

# Restart policy
Restart=always
RestartSec=10

# SECURITY HARDENING
# Drop all capabilities except those we need
AmbientCapabilities=CAP_SYS_ADMIN CAP_NET_ADMIN CAP_DAC_OVERRIDE CAP_AUDIT_CONTROL
CapabilityBoundingSet=CAP_SYS_ADMIN CAP_NET_ADMIN CAP_DAC_OVERRIDE CAP_AUDIT_CONTROL

# Namespace isolation (enable but don't require)
# Use PrivateUsers=true for user namespace isolation if needed
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=read-only
ProtectClock=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true

# Restrict system calls
SystemCallFilter=@system-service
SystemCallArchitectures=native
LockPersonality=true
MemoryDenyWriteExecute=true
NoNewPrivileges=false  # REQUIRED for capability-based access

# Resource limits
LimitNOFILE=65536
LimitNPROC=4096
LimitCORE=0
LimitMEMLOCK=infinity

# CPU and memory constraints (cgroup will manage these)
CPUAccounting=true
MemoryAccounting=true
TasksMax=512

# Logging
StandardOutput=journal
StandardError=journal
SyslogIdentifier=itheris-isolated

# Watchdog for fail-safe
WatchdogSec=30
TimeoutStartSec=60
TimeoutStopSec=30

# Runtime directory
RuntimeDirectory=itheris
RuntimeDirectoryMode=0755
ReadWritePaths=/var/log/itheris
ReadWritePaths=/run/itheris
ReadWritePaths=/home/badra/.itheris

[Install]
WantedBy=multi-user.target
```

### Step 3: Configure cgroup Controllers

Create `/etc/cgconfig.d/itheris.conf` (if cgconfig available, otherwise use cgroup v2 directly):

```conf
group /itheris {
    cpu {
        cpu.cfs_quota_us = 800000;  # 8 cores worth
        cpu.cfs_period_us = 100000;
        cpu.shares = 1024;
    }
    memory {
        memory.limit_in_bytes = 2147483648;  # 2GB
        memory.soft_limit_in_bytes = 1073741824;  # 1GB
        memory.max = 2147483648;
        memory.swap.max = 0;  # No swap
    }
    io {
        io.max = "1048576";  # 1GB/s IO limit
        io.latency = 100;  # 100ms target latency
    }
    pids {
        pids.max = 512;
    }
    devices {
        device.allow = "c 1:3 rwm";  # /dev/null
        device.allow = "c 1:5 rwm";  # /dev/zero
        device.allow = "c 1:8 rwm";  # /dev/random
        device.allow = "c 1:9 rwm";  # /dev/urandom
        device.allow = "c 5:0 rwm";  # /dev/tty
        device.allow = "c 5:1 rwm";  # /dev/console
        device.allow = "c 136:* rwm";  # Block devices ( SCSI, SATA)
        device.deny = "a";  # Deny all by default
    }
}
```

For cgroup v2 (modern systems), create `/sys/fs/cgroup/itheris/cgroup.subtree_control` with controllers enabled.

### Step 4: Container Runtime Configuration

If using Docker, create `/etc/itheris/containerd-config.toml`:

```toml
# ITHERIS Container Runtime Configuration
[plugins]
  [plugins."io.containerd.grpc.v1.cri"]
    [plugins."io.containerd.grpc.v1.cri".containerd]
      [plugins."io.containerd.grpc.v1.cri".containerd.runtimes]
        [plugins."io.containerd.grpc.v1.cri".containerd.runtimes.itheris]
          privileged_without_host_devices = false
          runtime_type = "io.containerd.runc.v2"
          [plugins."io.containerd.grpc.v1.cri".containerd.runtimes.itheris.options]
            BinaryName = "/usr/local/bin/runc"
            # ITHERIS-specific namespace config
            Namespace = "itheris"
```

### Step 5: Enable Isolation in Daemon Configuration

Update `config.toml` to enable isolation:

```toml
[isolation]
# Enable cgroup-based isolation
enabled = true

# Cgroup root path
cgroup_path = "/sys/fs/cgroup/itheris"

# Isolation level: "container" | "pod" | "process"
isolation_level = "pod"

# Resource limits
[isolation.resources]
cpu_limit = 8.0          # 8 CPU cores
memory_limit = 2147483648  # 2GB
memory_guarantee = 1073741824  # 1GB guaranteed
io_limit = 1048576       # 1MB/s
pids_limit = 512

# Network isolation (if required)
[isolation.network]
mode = "bridge"           # bridge | host | none
isolation_enabled = true

# Security settings
[isolation.security]
# Drop capabilities after startup
drop_capabilities = ["CAP_SYS_ADMIN", "CAP_NET_ADMIN"]
# Keep these capabilities for runtime
retain_capabilities = ["CAP_DAC_OVERRIDE", "CAP_AUDIT_READ"]
# Enable seccomp profile
seccomp_profile = "/etc/itheris/seccomp.json"
# AppArmor profile
apparmor_profile = "itheris-isolated"
```

### Step 6: Create Seccomp Profile

Create `/etc/itheris/seccomp.json`:

```json
{
  "defaultAction": "SCMP_ACT_LOG",
  "architectures": ["SCMP_ARCH_X86_64"],
  "syscalls": [
    {
      "names": [
        "accept", "accept4", "access", "arch_prctl", "bind", "brk",
        "capget", "capset", "chdir", "chmod", "chown", "chown32",
        "clock_gettime", "clone", "close", "connect", "creat",
        "dup", "dup2", "dup3", "epoll_create", "epoll_create1",
        "epoll_ctl", "epoll_wait", "eventfd2", "execve", "exit",
        "exit_group", "faccessat", "fadvise64", "fadvise64_64",
        "fallocate", "fanotify_init", "fanotify_mark", "fchdir",
        "fchmod", "fchmodat", "fchown", "fchown32", "fchownat",
        "fcntl", "fcntl64", "fdatasync", "fgetxattr", "flistxattr",
        "flock", "fstat", "fstat64", "fstatat", "fstatat64",
        "fstatfs", "fstatfs64", "fsync", "ftruncate", "ftruncate64",
        "futex", "getcwd", "getdents", "getdents64", "getegid",
        "getegid32", "geteuid", "geteuid32", "getgid", "getgid32",
        "getgroups", "getgroups32", "getitimer", "getpgid", "getpgrp",
        "getpid", "getppid", "getpriority", "getrandom", "getresgid",
        "getresgid32", "getresuid", "getresuid32", "getrlimit",
        "get_robust_list", "getrusage", "getsid", "gettid", "gettimeofday",
        "getuid", "getuid32", "getxattr", "inotify_add_watch",
        "inotify_init", "inotify_init1", "inotify_rm_watch", "io_cancel",
        "ioctl", "io_destroy", "io_getevents", "ioprio_get", "ioprio_set",
        "io_setup", "io_submit", "kill", "lchown", "lchown32", "lgetxattr",
        "link", "linkat", "listen", "listxattr", "llistxattr", "_llseek",
        "lremovexattr", "lseek", "lsetxattr", "lstat", "lstat64",
        "madvise", "mbind", "memfd_create", "mincore", "mkdir", "mkdirat",
        "mknod", "mknodat", "mlock", "mlock2", "mlockall", "mmap", "mmap64",
        "mprotect", "mq_getsetattr", "mq_notify", "mq_open", "mq_timedreceive",
        "mq_timedsend", "mq_unlink", "msgctl", "msgget", "msgsnd", "msync",
        "munlock", "munlockall", "munmap", "nanosleep", "newfstatat",
        "open", "openat", "openat2", "pause", "pipe", "pipe2", "poll",
        "ppoll", "prctl", "pread64", "preadv", "prlimit64", "process_vm_readv",
        "process_vm_writev", "pselect6", "pwrite64", "pwritev", "read",
        "readahead", "readlink", "readlinkat", "readv", "recv", "recvfrom",
        "recvmmsg", "recvmsg", "remap_file_pages", "removexattr", "rename",
        "renameat", "renameat2", "restart_syscall", "rmdir", "rt_sigaction",
        "rt_sigpending", "rt_sigprocmask", "rt_sigqueueinfo", "rt_sigsuspend",
        "rt_sigtimedwait", "rt_tgsigqueueinfo", "sched_getaffinity",
        "sched_getattr", "sched_getparam", "sched_get_priority_max",
        "sched_get_priority_min", "sched_getscheduler", "sched_rr_get_interval",
        "sched_setaffinity", "sched_setattr", "sched_setparam", "sched_setscheduler",
        "sched_yield", "seccomp", "select", "semctl", "semget", "semop",
        "semtimedop", "send", "sendfile", "sendfile64", "sendmsg", "sendto",
        "setfsgid", "setfsgid32", "setfsuid", "setfsuid32", "setgid",
        "setgid32", "setgroups", "setgroups32", "setitimer", "setpgid",
        "setpriority", "setregid", "setregid32", "setresgid", "setresgid32",
        "setresuid", "setresuid32", "setreuid", "setreuid32", "setrlimit",
        "set_robust_list", "setsid", "setuid", "setuid32", "setxattr",
        "shmat", "shmctl", "shmdt", "shmget", "shutdown", "sigaltstack",
        "signal", "signalfd4", "socket", "socketpair", "splice", "stat",
        "stat64", "statfs", "statfs64", "stime", "strace", "symlink",
        "symlinkat", "sync", "sync_file_range", "syncfs", "sysinfo", "syslog",
        "tee", "tgkill", "time", "timer_create", "timer_delete",
        "timer_getoverrun", "timer_gettime", "timer_settime", "times",
        "tkill", "truncate", "truncate64", "ugetrlimit", "umask", "uname",
        "unlink", "unlinkat", "unshare", "utimensat", "utimes", "vfork",
        "vmsplice", "wait4", "waitid", "waitpid", "write", "writev", "xattr"
      ],
      "action": "SCMP_ACT_ALLOW"
    },
    {
      "names": [
        "unshare"
      ],
      "action": "SCMP_ACT_ALLOW",
      "args": [
        {
          "index": 0,
          "value": 0,
          "op": "SCMP_CMP_MASKED_EQ",
          "comment": "Allow unshare without CLONE_NEWUSER"
        }
      ]
    }
  ]
}
```

---

# Testing Plan

## 4.1 Test Environment Setup

### Test Infrastructure

| Component | Specification |
|-----------|---------------|
| Test Cluster | 3-node Kubernetes or Docker Swarm |
| Node Spec | 8 vCPU, 16GB RAM, 100GB SSD |
| Network | Isolated VLAN (10.100.0.0/24) |
| Test Namespace | `itheris-test` |

### Prerequisites Validation

Before deployment, verify:

1. Root access available: `sudo -i` (password: 1234)
2. System capabilities support: `cat /proc/sys/kernel/unprivileged_userns_clone`
3. Cgroup v2 is active: `stat -fc %T /sys/fs/cgroup/`
4. Container runtime operational: `docker version` or `podman version`

## 4.2 HTTP API Testing

### Test Suite 1: Health Check Endpoints

```bash
# Test 1.1: Basic health check
curl -s http://localhost:8080/health | jq .
# Expected: {"status": "healthy", "state": "Running", "uptime_secs": N}

# Test 1.2: Detailed status
curl -s http://localhost:8080/api/status | jq .
# Expected: Complete system status with all subsystems

# Test 1.3: API information
curl -s http://localhost:8080/api/info | jq .
# Expected: API version, available endpoints
```

### Test Suite 2: Capability Queries

```bash
# Test 2.1: List capabilities
curl -s http://localhost:8080/api/capabilities | jq .
# Expected: JSON array of registered capabilities

# Test 2.2: Query specific capability
curl -s "http://localhost:8080/api/capabilities?module=recon" | jq .
# Expected: Recon module capabilities
```

### Test Suite 3: Action Queries

```bash
# Test 3.1: Recent actions
curl -s "http://localhost:8080/api/actions?limit=10" | jq .
# Expected: Array of recent action decisions

# Test 3.2: Decision log
curl -s "http://localhost:8080/api/log?start_time=$(date -d '1 hour ago' +%s)" | jq .
# Expected: Audit log entries
```

## 4.3 Isolation Enabled Testing

### Test Suite 4: Cgroup Isolation Verification

```bash
# Test 4.1: Verify cgroup creation
ls -la /sys/fs/cgroup/itheris/
# Expected: cgroup directory exists with controllers

# Test 4.2: Verify process is in correct cgroup
cat /proc/$(pgrep -f itheris-daemon)/cgroup
# Expected: Shows /itheris in cgroup path

# Test 4.3: Verify resource limits applied
cat /sys/fs/cgroup/itheris/cpu.max
# Expected: Shows quota/period values

# Test 4.4: Verify memory limits
cat /sys/fs/cgroup/itheris/memory.max
# Expected: Shows max memory value
```

### Test Suite 5: Namespace Isolation Verification

```bash
# Test 5.1: Verify process namespaces
nsenter -t $(pgrep -f itheris-daemon) -p cat /proc/self/status | grep ^NS
# Expected: Shows unique namespace IDs

# Test 5.2: Verify network isolation (if enabled)
nsenter -t $(pgrep -f itheris-daemon) -n ip addr
# Expected: Shows isolated network namespace
```

## 4.4 End-to-End Action Execution Testing

### Test Suite 6: Julia Brain Action Execution

```bash
# Test 6.1: Trigger reconnaissance action (allowed target)
curl -s -X POST http://localhost:8080/api/task/recon \
  -H "Content-Type: application/json" \
  -d '{"target": "example.com", "scan_type": "full"}' | jq .
# Expected: Action approved and executed, result returned

# Test 6.2: Verify action in decision log
curl -s "http://localhost:8080/api/actions?limit=1" | jq .
# Expected: Shows the executed action with APPROVED status

# Test 6.3: Test scope enforcement (blocked target)
curl -s -X POST http://localhost:8080/api/task/recon \
  -H "Content-Type: application/json" \
  -d '{"target": "localhost", "scan_type": "quick"}' | jq .
# Expected: Action denied with scope violation reason
```

### Test Suite 7: LEP Scoring Validation

```bash
# Test 7.1: High-risk action (should be auto-vetoed)
# Create action with max_risk_threshold > 0.01
curl -s -X POST http://localhost:8080/api/approve \
  -H "Content-Type: application/json" \
  -d '{"action": "destructive_scan", "target": "example.com", "priority": 1.0, "risk": 0.5, "reward": 1.0}' | jq .
# Expected: DENIED with risk threshold veto

# Test 7.2: Low-risk action (should be approved)
curl -s -X POST http://localhost:8080/api/approve \
  -H "Content-Type: application/json" \
  -d '{"action": "recon", "target": "example.com", "priority": 0.8, "risk": 0.005, "reward": 0.9}' | jq .
# Expected: APPROVED
```

## 4.5 Regression Safety Testing

### Test Suite 8: Pre-Isolation vs Post-Isolation Comparison

| Test Case | Pre-Isolation | Post-Isolation | Pass Criteria |
|-----------|---------------|----------------|----------------|
| Health check response time | <100ms | <100ms | ±10% variance |
| Capability query response | <200ms | <200ms | ±10% variance |
| Action approval latency | N/A | <500ms | Within threshold |
| Memory usage | ~500MB | <2GB | Below limit |
| CPU usage (idle) | <5% | <10% | Below limit |

### Test Suite 9: Failure Mode Testing

```bash
# Test 9.1: Graceful degradation on cgroup failure
# (Simulate cgroup mount failure)
# Expected: Daemon continues with warnings, limited functionality

# Test 9.2: Recovery from isolation loss
kill -STOP $(pgrep -f itheris-daemon)
# Expected: Watchdog triggers recovery within 30 seconds

# Test 9.3: Audit continuity
# (Verify audit log persists across daemon restarts)
```

---

# Production Architecture and Deployment Plan

## 5.1 Container Orchestration Choice

### Recommended: Kubernetes with Pod Security Standards

For production deployment, Kubernetes provides:

1. **Native cgroup integration** - Pod resource limits translate directly to cgroup settings
2. **Pod Security Standards** - Built-in admission control for privileged pods
3. **Network Policies** - Namespace-level network isolation
4. **RBAC** - Fine-grained access control
5. **Horizontal Pod Autoscaler** - For load-based scaling
6. **Secrets Management** - Integrated with external secret stores

### Alternative: Docker Compose (Development/Small Scale)

```yaml
# docker-compose.yml for development
version: '3.9'

services:
  itheris-daemon:
    image: itheris/daemon:latest
    privileged: true  # Required for cgroup access
    cap_add:
      - SYS_ADMIN
      - NET_ADMIN
      - AUDIT_CONTROL
    volumes:
      - /sys/fs/cgroup:/sys/fs/cgroup:rw
      - itheris-run:/run/itheris
      - itheris-log:/var/log/itheris
    environment:
      - RUST_LOG=info
      - ITHERIS_ISOLATION=enabled
    restart: unless-stopped
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:8080/health"]
      interval: 30s
      timeout: 10s
      retries: 3

volumes:
  itheris-run:
  itheris-log:
```

## 5.2 Namespace and Cgroup Configuration

### Kubernetes Pod Specification

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: itheris-isolated
  namespace: production
  labels:
    app: itheris
    tier: security
spec:
  securityContext:
    runAsNonRoot: false  # Required for cgroup management
    runAsUser: 0
    fsGroup: 1000
    seccompProfile:
      type: RuntimeDefault
  containers:
  - name: daemon
    image: itheris/daemon:v1.0.0
    imagePullPolicy: Always
    securityContext:
      allowPrivilegeEscalation: true  # Required for capability switching
      capabilities:
        add:
          - SYS_ADMIN
          - NET_ADMIN
          - DAC_OVERRIDE
          - AUDIT_CONTROL
        drop:
          - ALL
    resources:
      requests:
        memory: "1Gi"
        cpu: "2"
      limits:
        memory: "2Gi"
        cpu: "8"
    volumeMounts:
      - name: cgroup
        mountPath: /sys/fs/cgroup
        readOnly: false
      - name: socket
        mountPath: /run/itheris
      - name: audit
        mountPath: /var/log/itheris
    livenessProbe:
      httpGet:
        path: /health
        port: 8080
      initialDelaySeconds: 30
      periodSeconds: 10
    readinessProbe:
      httpGet:
        path: /api/status
        port: 8080
      initialDelaySeconds: 10
      periodSeconds: 5
    env:
      - name: RUST_LOG
        value: "info"
      - name: ITHERIS_ISOLATION
        value: "enabled"
      - name: ITHERIS_CGROUP_ROOT
        value: "/sys/fs/cgroup/itheris"
  volumes:
    - name: cgroup
      hostPath:
        path: /sys/fs/cgroup
        type: Directory
    - name: socket
      emptyDir: {}
    - name: audit
      persistentVolumeClaim:
        claimName: itheris-audit-pvc
```

## 5.3 Resource Isolation Policies

### CPU Isolation

```yaml
# CPU resource policy
resources:
  limits:
    cpu: "8"
  requests:
    cpu: "4"
# cgroup settings applied:
# cpu.cfs_quota_us = 800000 (8 cores * 100000)
# cpu.cfs_period_us = 100000
# cpu.shares = 1024
```

### Memory Isolation

```yaml
resources:
  limits:
    memory: "2Gi"
  requests:
    memory: "1Gi"
# cgroup settings applied:
# memory.max = 2147483648
# memory.high = 1610612736 (soft limit)
# memory.swap.max = 0 (no swap allowed)
```

### IO Isolation

```yaml
# For cgroup v2
resources:
  limits:
    hugepage-2Mi: "100Mi"
# IO controller configured separately via Pod annotation:
annotations:
  io.kubernetes.container.blkio: "1048576"  # 1MB/s limit
```

### Device Isolation

Allowed devices (whitelist):
- `/dev/null` (c 1:3)
- `/dev/zero` (c 1:5)
- `/dev/random` (c 1:8)
- `/dev/urandom` (c 1:9)
- `/dev/pts/*` (character devices)
- Block devices for storage (SCSI/SATA)

Blocked by default: All other devices

## 5.4 Access Control

### Role-Based Access Control (Kubernetes)

```yaml
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  namespace: production
  name: itheris-operator
rules:
- apiGroups: [""]
  resources: ["pods", "services"]
  verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
- apiGroups: [""]
  resources: ["configmaps"]
  verbs: ["get", "list", "watch", "create", "update", "patch"]
- apiGroups: ["apps"]
  resources: ["deployments", "statefulsets"]
  verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]

---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: itheris-operators
  namespace: production
subjects:
- kind: ServiceAccount
  name: itheris-operator
  namespace: production
roleRef:
  kind: Role
  name: itheris-operator
  apiGroup: rbac.authorization.k8s.io
```

### Network Policies

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: itheris-isolation
  namespace: production
spec:
  podSelector:
    matchLabels:
      app: itheris
  policyTypes:
    - Ingress
    - Egress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              name: production
        - podSelector:
            matchLabels:
              app: itheris
      ports:
        - protocol: TCP
          port: 8080
  egress:
    - to:
        - podSelector:
            matchLabels:
              app: itheris
      ports:
        - protocol: TCP
          port: 8080
    - to:
        - namespaceSelector: {}
      ports:
        - protocol: TCP
          port: 443
        - protocol: TCP
          port: 80
```

## 5.5 Multi-Tenant Considerations

### Tenant Isolation Model

For multi-tenant deployment, implement:

1. **Namespace Segregation**
   - Each tenant gets dedicated Kubernetes namespace
   - NetworkPolicy restricts cross-namespace traffic
   - ResourceQuota limits per-tenant resources

2. **cgroup Isolation per Tenant**

```yaml
apiVersion: v1
kind: ResourceQuota
metadata:
  name: tenant-resources
  namespace: tenant-alpha
spec:
  hard:
    requests.cpu: "16"
    requests.memory: "32Gi"
    limits.cpu: "32"
    limits.memory: "64Gi"
    pods: "50"
    persistentvolumeclaims: "10"
```

3. **Security Context Constraints**

```yaml
apiVersion: security.openshift.io/v1
kind: SecurityContextConstraints
metadata:
  name: itheris-tenant-scc
allowPrivilegedContainer: true
allowedCapabilities:
  - SYS_ADMIN
  - NET_ADMIN
  - AUDIT_CONTROL
runAsUser:
  type: MustRunAs
  uid: 1000
seLinuxContext:
  type: MustRunAs
fsGroup:
  type: MustRunAs
  range:
    - min: 1000
      max: 2000
```

4. **Audit Trail per Tenant**
   - Separate audit logs per namespace
   - Tenant-specific labels in all log entries
   - Retention policies per tenant requirements

---

# Operational Considerations

## 6.1 Logging Architecture

### Centralized Logging Stack

```
┌─────────────┐    ┌─────────────┐    ┌─────────────┐
│   Daemon    │    │   Julia     │    │   System   │
│   Logs      │    │   Brain     │    │   Kernel   │
│  (stdout)   │    │   Logs      │    │   Logs     │
└──────┬──────┘    └──────┬──────┘    └──────┬──────┘
       │                  │                  │
       └──────────────────┼──────────────────┘
                          │
                          ▼
              ┌───────────────────────┐
              │      Fluent Bit       │
              │   (Log Aggregator)    │
              └───────────┬───────────┘
                          │
              ┌───────────┴───────────┐
              ▼                       ▼
    ┌─────────────────┐    ┌─────────────────┐
    │   Elasticsearch │    │   S3/GCS       │
    │   (Hot Storage) │    │   (Cold Arch)  │
    └────────┬────────┘    └─────────────────┘
             │
             ▼
    ┌─────────────────┐
    │    Kibana      │
    │   (Dashboard)  │
    └─────────────────┘
```

### Log Retention Policy

| Log Type | Hot Storage | Cold Storage | Retention |
|----------|-------------|---------------|-----------|
| Audit Logs | 30 days | 365 days | 1 year |
| System Logs | 7 days | 90 days | 90 days |
| Application Logs | 7 days | 30 days | 30 days |
| Access Logs | 7 days | 90 days | 90 days |

### Structured Log Format

All logs must be JSON structured:

```json
{
  "timestamp": "2026-03-30T14:34:06.000Z",
  "level": "INFO",
  "component": "warden",
  "action": "APPROVE",
  "target": "example.com",
  "target_type": "domain",
  "lepid_score": 85.5,
  "risk": 0.005,
  "reward": 0.9,
  "user": "julia-brain",
  "namespace": "production",
  "cgroup_path": "/itheris/production/pod-abc123",
  "trace_id": "abc123-def456-ghi789",
  "message": "Action approved by LEP"
}
```

## 6.2 Auditing Requirements

### Audit Events to Capture

| Event Type | Category | Retention |
|------------|----------|-----------|
| Authentication | Security | 1 year |
| Authorization Decisions | Security | 1 year |
| Action Approval/Denial | Operational | 1 year |
| Configuration Changes | Administrative | 2 years |
| Resource Limit Changes | Operational | 1 year |
| Isolation State Changes | Operational | 2 years |
| Multi-tenant Crossings | Security | 2 years |

### Audit Query API

```bash
# Query audit logs via HTTP API
curl -s "http://localhost:8080/api/log?start_time=1700000000&end_time=1700100000&action=APPROVE" | jq .

# Query via external system (e.g., Kibana)
# Index: itheris-audit-*
# Fields: @timestamp, action, target, lepid_score, user, namespace
```

## 6.3 Traceability

### Distributed Tracing Integration

Implement OpenTelemetry for full request tracing:

```rust
// In Rust daemon
use opentelemetry::trace::{Tracer, Span, Status};
use opentelemetry::sdk::export::trace::{ExportResult, SpanExporter};

// Trace context propagation
fn process_action(action: Action) -> Result<ApprovalResult, Error> {
    let tracer = global::tracer("itheris-daemon");
    
    tracer.in_span("action_processing", |ctx| {
        ctx.set_attribute("action.type", action.action_type);
        ctx.set_attribute("target", action.target);
        
        // Scope check
        let scope_result = check_scope(&action.target);
        ctx.set_attribute("scope.approved", scope_result.is_ok());
        
        // LEP scoring
        let lep_result = calculate_lep_score(&action);
        ctx.set_attribute("lepid.score", lep_result.score);
        ctx.set_attribute("lepid.approved", lep_result.approved);
        
        // Execute or deny
        if lep_result.approved {
            execute_action(action)
        } else {
            deny_action(action, lep_result.reason)
        }
    })
}
```

### Trace Export Configuration

```yaml
# OpenTelemetry collector config
exporters:
  otlp:
    endpoint: "http://otel-collector:4317"
    tls:
      insecure: true
  jaeger:
    endpoint: "http://jaeger:14268"
    tls:
      insecure: true
```

## 6.4 Resilience Patterns

### Circuit Breaker

For external dependencies (LLM API, CVE database):

```rust
use circuitbreaker::CircuitBreaker;

struct ExternalServiceBreaker {
    breaker: CircuitBreaker,
}

impl ExternalServiceBreaker {
    async fn call(&self, request: Request) -> Result<Response, Error> {
        if self.breaker.is_open() {
            return Err(Error::CircuitOpen);
        }
        
        match self.breaker.call(|| self.make_request(request)).await {
            Ok(response) => {
                self.breaker.record_success();
                Ok(response)
            }
            Err(e) => {
                self.breaker.record_failure();
                Err(e)
            }
        }
    }
}
```

### Rate Limiting

```rust
use tokio::sync::rateLimiter;

struct ActionRateLimiter {
    // Per-tenant rate limiting
    per_tenant: HashMap<String, RateLimiter>,
    // Global rate limiting
    global: RateLimiter,
}

impl ActionRateLimiter {
    fn check(&self, tenant: &str, action: &Action) -> Result<(), RateLimitExceeded> {
        // Check global limit: 1000 actions/minute
        self.global.try_acquire(1).map_err(|_| RateLimitExceeded {
            limit: 1000,
            window: Duration::from_minutes(1),
        })?;
        
        // Check per-tenant limit: 100 actions/minute
        let tenant_limit = self.per_tenant
            .entry(tenant.to_string())
            .or_insert_with(|| RateLimiter::bucket(100, 1));
            
        tenant_limit.try_acquire(1).map_err(|_| RateLimitExceeded {
            limit: 100,
            window: Duration::from_minutes(1),
        })
    }
}
```

### Graceful Degradation

| Failure Mode | Behavior | Recovery |
|--------------|----------|----------|
| LLM Unavailable | Block autonomous actions, allow manual | Auto-retry with exponential backoff |
| CVE DB Unavailable | Skip CVE enrichment, continue | Background sync when available |
| Julia Brain Unavailable | Warden enters read-only mode | Watchdog triggers restart |
| cgroup Failure | Warn and continue without isolation | Log error, alert on-call |
| Network Partition | Queue actions locally | Sync when connection restored |

---

# Risk Assessment with Mitigations

## 7.1 Risk Register

| ID | Risk | Likelihood | Impact | Score | Mitigation |
|----|------|------------|--------|-------|------------|
| R1 | Privilege Escalation | Medium | Critical | 9 | Capability bounding, seccomp, AppArmor |
| R2 | Container Escape | Low | Critical | 8 | Read-only rootfs, dropped capabilities |
| R3 | Resource Exhaustion | Medium | High | 6 | cgroup limits, resource quotas |
| R4 | Audit Log Tampering | Low | High | 7 | Immutable storage, signed logs |
| R5 | Cross-Tenant Leakage | Low | Critical | 8 | Network policies, namespace isolation |
| R6 | LLM Injection | Medium | High | 6 | Input sanitization, entropy detection |
| R7 | Brain Hijacking | Low | High | 7 | FlowToken enforcement, kernel approval |
| R8 | DoS via Action Flood | Medium | Medium | 5 | Rate limiting, circuit breakers |
| R9 | Cgroup Mount Escape | Low | High | 7 | Read-only cgroup mounts where possible |
| R10 | Kernel Panic | Low | High | 8 | Watchdog, health checks, auto-restart |

## 7.2 Detailed Mitigations

### R1: Privilege Escalation Mitigation

```yaml
# Kubernetes Pod Security
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities:
    drop:
      - ALL
    add:
      - SYS_ADMIN  # Required, managed via SCC
```

### R2: Container Escape Mitigation

```yaml
securityContext:
  privileged: false
  runAsNonRoot: true
  seccompProfile:
    type: RuntimeDefault
# Additional kernel hardening
kernelParameters:
  kernel.dmesg_restrict: "1"
  kernel.kptr_restrict: "2"
```

### R3: Resource Exhaustion Mitigation

```yaml
resources:
  requests:
    memory: "1Gi"
    cpu: "2"
  limits:
    memory: "2Gi"
    cpu: "8"
# Pod-level ResourceQuota
apiVersion: v1
kind: ResourceQuota
metadata:
  name: itheris-quota
spec:
  hard:
    limits.cpu: "32"
    limits.memory: "64Gi"
    pods: "10"
```

### R4: Audit Log Tampering Prevention

```bash
# Immutable audit storage
# Append-only S3 bucket with retention policy
aws s3api put-object-lock-configuration \
  --bucket itheris-audit-logs \
  --object-lock-configuration '{"ObjectLockEnabled": "Enabled", "Rule": {"DefaultRetention": {"Mode": "COMPLIANCE", "Days": 365}}}'

# Log signing for integrity verification
# (Implement in application code)
```

### R5: Cross-Tenant Leakage Prevention

```yaml
# NetworkPolicy - deny all by default
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all
spec:
  podSelector: {}
  policyTypes:
    - Ingress
    - Egress
---
# Allow only within namespace
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-in-namespace
spec:
  podSelector: {}
  ingress:
    - from:
        - podSelector: {}
```

## 7.3 Rollback Procedures

### Rollback Level 1: Configuration Rollback (Instant)

```bash
# If isolation causes issues, revert service config
systemctl stop itheris-isolated
systemctl enable itheris-daemon  # Original config
systemctl start itheris-daemon
# Expected: System returns to 60% capacity without isolation
```

### Rollback Level 2: Image Rollback (5 minutes)

```bash
# Rollback to previous stable version
kubectl rollout undo deployment/itheris-daemon -n production
# Or
docker-compose down && docker-compose -f docker-compose.backup.yml up
```

### Rollback Level 3: Full Cluster Rollback (15 minutes)

```bash
# If Kubernetes-level issues occur
kubectl rollout undo deployment/itheris-daemon -n production --to-revision=PREVIOUS
# Or restore from backup
kubectl apply -f backup/itheris-manifests-2026-03-29.yaml
```

### Emergency Rollback Contact

| Role | Contact | Response Time |
|------|---------|----------------|
| On-Call Engineer | (per rotation) | 15 minutes |
| Security Team | security@itheris.io | 30 minutes |
| Platform Lead | platform@itheris.io | 1 hour |

---

# Rollout Plan with Milestones

## 8.1 Two-Week Deployment Timeline

### Week 1: Infrastructure Preparation

| Day | Milestone | Deliverables | Decision Gate |
|-----|-----------|--------------|---------------|
| 1 | Environment Setup | Test cluster provisioned, networking configured | Go/No-Go |
| 2 | Capability Configuration | Binary capabilities set, systemd updated | Go/No-Go |
| 3 | Cgroup Configuration | cgroup controllers active, limits tested | Go/No-Go |
| 4 | Container Spec Development | K8s Pod spec or Docker Compose ready | Go/No-Go |
| 5 | Security Hardening | Seccomp profile, AppArmor profile tested | Go/No-Go |

### Week 2: Deployment and Validation

| Day | Milestone | Deliverables | Decision Gate |
|-----|-----------|--------------|---------------|
| 6 | Staging Deployment | Isolated mode running in staging | Go/No-Go |
| 7 | API Testing | All HTTP endpoints verified | Go/No-Go |
| 8 | Action Execution Testing | Julia brain can execute actions | Go/No-Go |
| 9 | Load Testing | Performance validated, limits confirmed | Go/No-Go |
| 10 | Production Deployment | Canary deployment (10% traffic) | Go/No-Go |
| 11 | Full Production | 100% traffic on isolated deployment | Go/No-Go |
| 12-14 | Monitoring & Handover | Dashboards active, team trained | Closure |

## 8.2 Decision Gate Criteria

### Gate 1: Environment Ready (Day 1)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| Test cluster accessible | 3/3 nodes | kubectl get nodes |
| Network connectivity | All pods reachable | network-test.sh |
| Storage provisioned | PVCs bound | kubectl get pvc |
| Monitoring active | Dashboards up | Grafana access |

### Gate 2: Capabilities Configured (Day 2)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| Binary has capabilities | CAP_SYS_ADMIN present | getcap binary |
| systemd service starts | Exit code 0 | systemctl start |
| No capability errors | No CAP errors in logs | journalctl -u itheris |

### Gate 3: Cgroups Active (Day 3)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| cgroup directory exists | /sys/fs/cgroup/itheris | ls -la |
| Process in cgroup | Correct cgroup path | cat /proc/PID/cgroup |
| Limits enforced | Resource limits applied | cgroup fs verification |

### Gate 4: Container Spec Ready (Day 4)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| Pod spec validates | No schema errors | kubectl apply --dry-run |
| Security context valid | No privilege escalation | kubectl auth can-i |
| Resources defined | All resources specified | spec review |

### Gate 5: Security Hardened (Day 5)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| Seccomp profile loads | No seccomp errors | audit.log review |
| AppArmor profile active | Profile enforced | aa-status |
| Capabilities limited | Only required caps | capsh --print |

### Gate 6: Staging Deployed (Day 6)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| Pod running | Status = Running | kubectl get pods |
| Health check passes | /health returns 200 | curl test |
| Isolation active | cgroup verified | nsenter check |

### Gate 7: API Verified (Day 7)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| All endpoints respond | 10/10 endpoints | curl test suite |
| Response times | <500ms p99 | load test |
| Error handling | All errors handled | chaos testing |

### Gate 8: Actions Work (Day 8)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| Julia brain executes | Action completes | test_suite_6 |
| Scope enforcement | Blocked targets denied | test_suite_6.3 |
| LEP scoring | Risk actions vetoed | test_suite_7 |

### Gate 9: Load Tested (Day 9)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| 100 RPS sustained | No degradation | load test |
| Resource limits hold | CPU/mem within limits | monitoring |
| Failure recovery | <30s recovery | chaos monkey |

### Gate 10: Canary (Day 10)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| 10% traffic routed | Canary healthy | traffic analysis |
| Error rate | <1% | monitoring |
| Latency | <baseline +10% | monitoring |

### Gate 11: Production Full (Day 11)

| Criteria | Threshold | Validation Method |
|----------|-----------|-------------------|
| 100% traffic | No incidents | monitoring |
| All tests pass | 100% pass rate | test suite |
| Handover complete | Team trained | sign-off |

---

# Metrics and Monitoring Strategy

## 9.1 Success Criteria

### Functional Success Criteria

| Metric | Target | Measurement |
|--------|--------|-------------|
| HTTP API Availability | 99.9% | /health endpoint |
| Health Check Latency | <100ms | p99 from logs |
| Capability Query Latency | <200ms | p99 from logs |
| Action Execution Rate | 100/min | counter |
| Action Execution Latency | <500ms p99 | histogram |
| Isolation Enforcement | 100% | cgroup verification |

### Operational Success Criteria

| Metric | Target | Measurement |
|--------|--------|-------------|
| System Capacity | 100% | compare to baseline |
| CPU Usage | <80% sustained | cgroup CPU stats |
| Memory Usage | <2GB | cgroup memory stats |
| Error Rate | <0.1% | error counter / request |
| Recovery Time | <30s | MTTR measurement |

## 9.2 Monitoring Dashboards

### Dashboard 1: System Health

```
┌─────────────────────────────────────────────────────────────────┐
│                    ITHERIS SYSTEM HEALTH                       │
├─────────────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐           │
│  │   Uptime    │  │   Status    │  │  Capacity    │           │
│  │   99.9%     │  │   HEALTHY    │  │   100%      │           │
│  └─────────────┘  └─────────────┘  └─────────────┘           │
│                                                                 │
│  ┌──────────────────────────────────────────────────────────┐  │
│  │              Action Execution Rate                       │  │
│  │  ████████████████████████████████████ 120/min              │  │
│  └──────────────────────────────────────────────────────────┘  │
│                                                                 │
│  ┌────────────────────┐  ┌────────────────────────────────┐  │
│  │   Approval Rate    │  │     LEP Score Distribution    │  │
│  │   Approved: 95%    │  │   100┤    █                      │  │
│  │   Denied:   5%     │  │    80▤    ███                    │  │
│  │                    │  │    60▦    █████                 │  │
│  └────────────────────┘  │    40▧    ███████               │  │
│                          │    20█    █████████             │  │
│                          └────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────┘
```

### Dashboard 2: Isolation Status

```
┌─────────────────────────────────────────────────────────────────┐
│                    ISOLATION STATUS                            │
├─────────────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐           │
│  │  Cgroup     │  │  Namespace   │  │  Resources  │           │
│  │  ACTIVE ✓   │  │  ISOLATED ✓  │  │  ENFORCED ✓ │           │
│  └─────────────┘  └─────────────┘  └─────────────┘           │
│                                                                 │
│  CPU: [████████░░] 80%    Memory: [██████░░░░] 60%            │
│  I/O:  [███░░░░░░░] 30%    PIDs:   [██░░░░░░░░] 20%            │
└─────────────────────────────────────────────────────────────────┘
```

### Dashboard 3: Audit Trail

```
┌─────────────────────────────────────────────────────────────────┐
│                    AUDIT LOG                                   │
├─────────────────────────────────────────────────────────────────┤
│  Time        │ Action  │ Target      │ Score │ Status        │
│  ────────────┼─────────┼─────────────┼───────┼───────────    │
│  14:34:06    │ APPROVE │ example.com │ 85.5  │ ✓ EXECUTED     │
│  14:34:05    │ DENY    │ localhost   │ N/A   │ ✗ SCOPE        │
│  14:34:04    │ APPROVE │ test-target │ 92.0  │ ✓ EXECUTED     │
│  14:34:03    │ DENY    │ *.gov       │ 0.0   │ ✗ BLACKLIST   │
└─────────────────────────────────────────────────────────────────┘
```

## 9.3 Alert Definitions

### Critical Alerts (Page Immediately)

| Alert | Condition | Response Time |
|-------|-----------|---------------|
| DaemonDown | /health returns non-200 | 15 minutes |
| IsolationLost | cgroup not found for process | 15 minutes |
| HighErrorRate | error rate >5% for 5min | 15 minutes |
| ActionFlood | >1000 actions/min | 15 minutes |

### Warning Alerts (Notify within 1 hour)

| Alert | Condition | Response Time |
|-------|-----------|---------------|
| HighLatency | p99 >1000ms for 5min | 1 hour |
| ResourcePressure | CPU/mem >90% for 10min | 1 hour |
| CapabilityError | CAP_SYS_ADMIN error | 1 hour |
| LLMBrainUnhealthy | Julia heartbeat missing | 30 minutes |

### Info Alerts (Review daily)

| Alert | Condition | Response Time |
|-------|-----------|---------------|
| ActionDenied | Denial rate >20% | Daily review |
| ScopeViolation | Blocked target attempts | Daily review |
| ConfigChange | Daemon config modified | Daily review |

## 9.4 Alert Routing

```yaml
# AlertManager config
route:
  group_by: ['alertname', 'severity']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  routes:
    - match:
        severity: critical
      receiver: 'pagerduty'
      continue: true
    - match:
        severity: warning
      receiver: 'slack-warnings'
    - match:
        severity: info
      receiver: 'email-daily'

receivers:
  - name: 'pagerduty'
    pagerduty_configs:
      - service_key: 'PAGERDUTY_KEY'
        severity: critical
  - name: 'slack-warnings'
    slack_configs:
      - api_url: 'SLACK_WEBHOOK_URL'
        channel: '#itheris-alerts'
  - name: 'email-daily'
    email_configs:
      - to: 'ops-team@itheris.io'
        send_resolved: true
```

---

# Document Control

| Version | Date | Author | Changes |
|---------|------|--------|---------|
| 1.0 | 2026-03-30 | Systems Architecture | Initial deployment plan |

## Approvals

| Role | Name | Date | Signature |
|------|------|------|-----------|
| Platform Lead | | | |
| Security Lead | | | |
| Engineering Lead | | | |
| Operations Lead | | | |

---

*This document is controlled. Any modifications require approval from the Platform Lead and Security Lead.*
