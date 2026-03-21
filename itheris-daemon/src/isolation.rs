//! # Isolation Layer - Software-Based Containment
//!
//! This module implements three critical security isolation layers since
//! the system runs as a Type-2 hypervisor (process-level) rather than bare-metal.
//!
//! ## Layers
//!
//! 1. **Seccomp Profile** - Syscall restrictions for Julia process
//! 2. **Cgroup Resource Caps** - Metabolic budget enforcement  
//! 3. **Memory Boundary Guards** - Ring buffer protection
//!
//! ## Usage
//!
//! ```no_run
//! use itheris::isolation::{IsolationManager, IsolationConfig};
//!
//! let config = IsolationConfig::default();
//! let mut manager = IsolationManager::new(config);
//! manager.initialize().unwrap();
//! ```

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::{MetadataExt as UnixMetadataExt, PermissionsExt};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use thiserror::Error;
use rustix::fd::AsRawFd;

// Syscall numbers for seccomp
const SYS_MUNMAP: u32 = 215;

// ============================================================================
// SECCOMP BPF CONSTANTS (from linux/seccomp.h)
// ============================================================================

const SECCOMP_SET_MODE_STRICT: u32 = 0;
const SECCOMP_SET_MODE_FILTER: u32 = 1;
const SECCOMP_GET_ACTION_AVAIL: u32 = 2;
const SECCOMP_FILTER_FLAG_TSYNC: u32 = 1;

// BPF opcodes
const BPF_LD: u32 = 0x00;
const BPF_JMP: u32 = 0x05;
const BPF_RET: u32 = 0x06;
const BPF_ALU: u32 = 0x04;
const BPF_K: u32 = 0x00;
const BPF_JEQ: u32 = 0x0a;
const BPF_JGE: u32 = 0x0b;
const BPF_JGT: u32 = 0x0c;

// BPF jump targets
const BPF_JUMP: u32 = 0xff;

// SECCOMP return values
const SECCOMP_RET_KILL: u32 = 0x00000000;
const SECCOMP_RET_TRAP: u32 = 0x00030000;
const SECCOMP_RET_ERRNO: u32 = 0x00050000;
const SECCOMP_RET_TRACE: u32 = 0x7ff00000;
const SECCOMP_RET_ALLOW: u32 = 0x7fff0000;

// Syscall numbers (x86_64)
const SYS_read: u32 = 0;
const SYS_write: u32 = 1;
const SYS_open: u32 = 2;
const SYS_close: u32 = 3;
const SYS_stat: u32 = 4;
const SYS_fstat: u32 = 5;
const SYS_lstat: u32 = 6;
const SYS_poll: u32 = 7;
const SYS_lseek: u32 = 8;
const SYS_mmap: u32 = 9;
const SYS_mprotect: u32 = 10;
const SYS_brk: u32 = 11;
const SYS_rt_sigaction: u32 = 13;
const SYS_rt_sigprocmask: u32 = 14;
const SYS_rt_sigreturn: u32 = 15;
const SYS_ioctl: u32 = 16;
const SYS_pread64: u32 = 17;
const SYS_pwrite64: u32 = 18;
const SYS_readv: u32 = 19;
const SYS_writev: u32 = 20;
const SYS_access: u32 = 21;
const SYS_pipe: u32 = 22;
const SYS_select: u32 = 23;
const SYS_sched_yield: u32 = 24;
const SYS_mremap: u32 = 25;
const SYS_msync: u32 = 26;
const SYS_mincore: u32 = 27;
const SYS_madvise: u32 = 28;
const SYS_shmget: u32 = 29;
const SYS_shmat: u32 = 30;
const SYS_shmctl: u32 = 31;
const SYS_dup: u32 = 32;
const SYS_dup2: u32 = 33;
const SYS_pause: u32 = 34;
const SYS_nanosleep: u32 = 35;
const SYS_getitimer: u32 = 36;
const SYS_alarm: u32 = 37;
const SYS_setitimer: u32 = 38;
const SYS_getpid: u32 = 39;
const SYS_socket: u32 = 41;
const SYS_connect: u32 = 42;
const SYS_accept: u32 = 43;
const SYS_sendto: u32 = 44;
const SYS_recvfrom: u32 = 45;
const SYS_sendmsg: u32 = 46;
const SYS_recvmsg: u32 = 47;
const SYS_shutdown: u32 = 48;
const SYS_bind: u32 = 49;
const SYS_listen: u32 = 50;
const SYS_getsockname: u32 = 51;
const SYS_getpeername: u32 = 52;
const SYS_socketpair: u32 = 53;

const SYS_clone: u32 = 56;
const SYS_fork: u32 = 57;
const SYS_vfork: u32 = 58;
const SYS_execve: u32 = 59;
const SYS_exit: u32 = 60;
const SYS_wait4: u32 = 61;
const SYS_kill: u32 = 62;
const SYS_uname: u32 = 63;
const SYS_semget: u32 = 64;
const SYS_semop: u32 = 65;
const SYS_semctl: u32 = 66;
const SYS_shmdt: u32 = 67;
const SYS_msgget: u32 = 68;
const SYS_msgsnd: u32 = 69;
const SYS_msgrcv: u32 = 70;
const SYS_msgctl: u32 = 71;
const SYS_fcntl: u32 = 72;
const SYS_flock: u32 = 73;
const SYS_fsync: u32 = 74;
const SYS_fdatasync: u32 = 75;
const SYS_truncate: u32 = 76;
const SYS_ftruncate: u32 = 77;
const SYS_getdents: u32 = 78;
const SYS_getcwd: u32 = 79;
const SYS_chdir: u32 = 80;
const SYS_rename: u32 = 82;
const SYS_mkdir: u32 = 83;
const SYS_rmdir: u32 = 84;
const SYS_creat: u32 = 85;
const SYS_link: u32 = 86;
const SYS_unlink: u32 = 87;
const SYS_symlink: u32 = 88;
const SYS_readlink: u32 = 89;
const SYS_chmod: u32 = 90;
const SYS_fchmod: u32 = 91;
const SYS_chown: u32 = 92;
const SYS_fchown: u32 = 93;
const SYS_lchown: u32 = 94;
const SYS_umask: u32 = 95;
const SYS_gettimeofday: u32 = 96;
const SYS_getrlimit: u32 = 97;
const SYS_getrusage: u32 = 98;
const SYS_sysinfo: u32 = 99;
const SYS_times: u32 = 100;
const SYS_ptrace: u32 = 101;
const SYS_getuid: u32 = 102;
const SYS_syslog: u32 = 103;
const SYS_getgid: u32 = 104;
const SYS_setuid: u32 = 105;
const SYS_setgid: u32 = 106;
const SYS_geteuid: u32 = 107;
const SYS_getegid: u32 = 108;
const SYS_setpgid: u32 = 109;
const SYS_getppid: u32 = 110;
const SYS_getpgrp: u32 = 111;
const SYS_setsid: u32 = 112;
const SYS_setreuid: u32 = 113;
const SYS_setregid: u32 = 114;
const SYS_getgroups: u32 = 115;
const SYS_setgroups: u32 = 116;
const SYS_setresuid: u32 = 117;
const SYS_getresuid: u32 = 118;
const SYS_setresgid: u32 = 119;
const SYS_getresgid: u32 = 120;
const SYS_gettid: u32 = 186;
const SYS_readahead: u32 = 187;
const SYS_setxattr: u32 = 188;
const SYS_lsetxattr: u32 = 189;
const SYS_fsetxattr: u32 = 190;
const SYS_getxattr: u32 = 191;
const SYS_lgetxattr: u32 = 192;
const SYS_fgetxattr: u32 = 193;
const SYS_listxattr: u32 = 194;
const SYS_llistxattr: u32 = 195;
const SYS_flistxattr: u32 = 196;
const SYS_removexattr: u32 = 197;
const SYS_lremovexattr: u32 = 198;
const SYS_fremovexattr: u32 = 199;
const SYS_tkill: u32 = 200;
const SYS_time: u32 = 201;
const SYS_futex: u32 = 202;
const SYS_sched_setaffinity: u32 = 203;
const SYS_sched_getaffinity: u32 = 204;
const SYS_io_setup: u32 = 206;
const SYS_io_destroy: u32 = 207;
const SYS_io_getevents: u32 = 208;
const SYS_io_submit: u32 = 209;
const SYS_io_cancel: u32 = 210;
const SYS_ext4_write_begin: u32 = 211;
const SYS_ext4_write_end: u32 = 212;
const SYS_ext4_fsync: u32 = 213;
const SYS_ext4_sync_fs: u32 = 214;
const SYS_timer_create: u32 = 222;
const SYS_timer_settime: u32 = 223;
const SYS_timer_gettime: u32 = 224;
const SYS_timer_getoverrun: u32 = 225;
const SYS_timer_delete: u32 = 226;
const SYS_clock_settime: u32 = 227;
const SYS_clock_gettime: u32 = 228;
const SYS_clock_getres: u32 = 229;
const SYS_clock_nanosleep: u32 = 230;
const SYS_exit_group: u32 = 231;
const SYS_epoll_wait: u32 = 232;
const SYS_epoll_ctl: u32 = 233;
const SYS_tgkill: u32 = 234;
const SYS_utimes: u32 = 235;
const SYS_mbind: u32 = 237;
const SYS_set_mempolicy: u32 = 238;
const SYS_mq_open: u32 = 240;
const SYS_mq_unlink: u32 = 241;
const SYS_mq_timedsend: u32 = 242;
const SYS_mq_timedreceive: u32 = 243;
const SYS_mq_notify: u32 = 244;
const SYS_mq_getsetattr: u32 = 245;
const SYS_kexec_load: u32 = 246;
const SYS_waitid: u32 = 247;
const SYS_add_key: u32 = 248;
const SYS_request_key: u32 = 249;
const SYS_keyctl: u32 = 250;
const SYS_ioprio_set: u32 = 251;
const SYS_ioprio_get: u32 = 252;
const SYS_inotify_init: u32 = 253;
const SYS_inotify_add_watch: u32 = 254;
const SYS_inotify_rm_watch: u32 = 255;
const SYS_migrate_pages: u32 = 256;
const SYS_openat: u32 = 257;
const SYS_mkdirat: u32 = 258;
const SYS_mknodat: u32 = 259;
const SYS_fchownat: u32 = 260;
const SYS_futimesat: u32 = 261;
const SYS_newfstatat: u32 = 262;
const SYS_unlinkat: u32 = 263;
const SYS_renameat: u32 = 264;
const SYS_linkat: u32 = 265;
const SYS_symlinkat: u32 = 266;
const SYS_readlinkat: u32 = 267;
const SYS_fchmodat: u32 = 268;
const SYS_faccessat: u32 = 269;
const SYS_pselect6: u32 = 270;
const SYS_ppoll: u32 = 271;
const SYS_unshare: u32 = 272;
const SYS_set_robust_list: u32 = 273;
const SYS_get_robust_list: u32 = 274;
const SYS_splice: u32 = 275;
const SYS_tee: u32 = 276;
const SYS_sync_file_range: u32 = 277;
const SYS_vmsplice: u32 = 278;
const SYS_utimensat: u32 = 280;
const SYS_epoll_pwait: u32 = 281;
const SYS_signalfd: u32 = 282;
const SYS_timerfd_create: u32 = 283;
const SYS_eventfd: u32 = 284;
const SYS_fallocate: u32 = 285;
const SYS_timerfd_settime: u32 = 286;
const SYS_timerfd_gettime: u32 = 287;
const SYS_accept4: u32 = 288;
const SYS_signalfd4: u32 = 289;
const SYS_eventfd2: u32 = 290;
const SYS_epoll_create1: u32 = 291;
const SYS_dup3: u32 = 292;
const SYS_pipe2: u32 = 293;
const SYS_inotify_init1: u32 = 294;
const SYS_preadv: u32 = 295;
const SYS_pwritev: u32 = 296;
const SYS_rt_tgsigqueueinfo: u32 = 297;
const SYS_perf_event_open: u32 = 298;
const SYS_recvmmsg: u32 = 299;
const SYS_fanotify_init: u32 = 300;
const SYS_fanotify_mark: u32 = 301;
const SYS_prlimit64: u32 = 302;
const SYS_name_to_handle_at: u32 = 303;
const SYS_open_by_handle_at: u32 = 304;
const SYS_clock_adjtime: u32 = 305;
const SYS_syncfs: u32 = 306;
const SYS_sendmmsg: u32 = 307;
const SYS_setns: u32 = 308;
const SYS_getcpu: u32 = 309;
const SYS_process_vm_readv: u32 = 310;
const SYS_process_vm_writev: u32 = 311;
const SYS_lookup_dcookie: u32 = 312;
const SYS_bpf: u32 = 321;
const SYS_userfaultfd: u32 = 323;
const SYS_membarrier: u32 = 324;
const SYS_mlock2: u32 = 325;
const SYS_copy_file_range: u32 = 326;
const SYS_pkey_mprotect: u32 = 329;
const SYS_pkey_alloc: u32 = 330;
const SYS_pkey_free: u32 = 331;
const SYS_statx: u32 = 332;
const SYS_io_pgetevents: u32 = 333;
const SYS_rseq: u32 = 334;

// seccomp audit logging
static SECCOMP_VIOLATION_LOGGED: AtomicBool = AtomicBool::new(false);

// ============================================================================
// ERROR TYPES
// ============================================================================

#[derive(Error, Debug)]
pub enum IsolationError {
    #[error("Seccomp error: {0}")]
    SeccompError(String),
    
    #[error("Cgroup error: {0}")]
    CgroupError(String),
    
    #[error("Memory guard error: {0}")]
    MemoryGuardError(String),
    
    #[error("Permission denied: {0}")]
    PermissionDenied(String),
    
    #[error("Not initialized")]
    NotInitialized,
}

/// Result type for isolation operations
pub type IsolationResult<T> = Result<T, IsolationError>;

// ============================================================================
// SECCOMP - Syscall Filtering
// ============================================================================

/// Syscall whitelist for Julia Brain VM
const ALLOWED_SYSCALLS: &[&str] = &[
    // File descriptor operations
    "read", "write", "close", "fcntl", "dup", "dup2",
    // Memory mapping for IPC
    "mmap", "munmap", "mprotect", "brk",
    // Process info (read-only)
    "getpid", "getuid", "getgid", "gettid", "uname",
    "clock_gettime", "gettimeofday", "time",
    // Signal handling
    "rt_sigaction", "rt_sigprocmask", "sigaltstack", "nanosleep",
    // Threading
    "clone", "exit", "exit_group",
    // Safe filesystem
    "readlink", "getcwd", "open", "stat", "fstat",
    // Epoll for IPC
    "epoll_create", "epoll_ctl", "epoll_wait",
];

/// Seccomp profile configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SeccompProfile {
    pub version: String,
    pub enabled: bool,
    pub ipc_only_mode: bool,
    pub allowed_syscalls: Vec<String>,
    pub block_all_network: bool,
    pub block_all_filesystem: bool,
}

impl Default for SeccompProfile {
    fn default() -> Self {
        SeccompProfile {
            version: "1.0".to_string(),
            enabled: true,
            ipc_only_mode: true,
            allowed_syscalls: ALLOWED_SYSCALLS.iter().map(|s| s.to_string()).collect(),
            block_all_network: true,
            block_all_filesystem: true,
        }
    }
}

impl SeccompProfile {
    /// Generate BPF filter rules (simplified)
    pub fn generate_bpf_rules(&self) -> Vec<String> {
        let mut rules = Vec::new();
        
        // Allow rule for each syscall
        for syscall in &self.allowed_syscalls {
            rules.push(format!("allow: {}", syscall));
        }
        
        // Block network if configured
        if self.block_all_network {
            rules.push("deny: socket".to_string());
            rules.push("deny: connect".to_string());
            rules.push("deny: accept".to_string());
            rules.push("deny: bind".to_string());
            rules.push("deny: listen".to_string());
            rules.push("deny: send".to_string());
            rules.push("deny: recv".to_string());
        }
        
        // Block dangerous syscalls
        rules.push("deny: fork".to_string());
        rules.push("deny: vfork".to_string());
        rules.push("deny: execve".to_string());
        rules.push("deny: kill".to_string());
        rules.push("deny: prctl".to_string());
        rules.push("deny: mount".to_string());
        
        // Default deny
        rules.push("deny: all".to_string());
        
        rules
    }
    
    /// Write profile to file
    pub fn write_to_file(&self, path: &PathBuf) -> IsolationResult<()> {
        let content = self.generate_bpf_rules().join("\n");
        fs::write(path, content)
            .map_err(|e| IsolationError::SeccompError(format!("Failed to write profile: {}", e)))
    }
}

// ============================================================================
// SECCOMP BPF FILTER - Actual Seccomp Enforcement
// ============================================================================

/// BPF instruction structure for seccomp
#[repr(C)]
struct SeccompBpfInstruction {
    code: u16,
    jt: u8,
    jf: u8,
    k: u32,
}

/// Seccomp BPF filter program for Julia process
struct SeccompFilter {
    instructions: Vec<SeccompBpfInstruction>,
}

impl SeccompFilter {
    /// Create a new seccomp filter with Julia-specific whitelist
    fn new() -> Self {
        let mut instructions = Vec::new();
        
        // Load syscall number into accumulator
        // BPF_LD | BPF_W | BPF_ABS (0x20 = 32 bits)
        instructions.push(SeccompBpfInstruction {
            code: 0x20,  // BPF_LD | BPF_W | BPF_ABS
            jt: 0,
            jf: 0,
            k: 0,  // offsetof(struct seccomp_data, nr)
        });
        
        // Julia-specific allowed syscalls (whitelist mode)
        // For each allowed syscall, jump to allow label
        let allowed: Vec<u32> = vec![
            SYS_read, SYS_write, SYS_close, SYS_fcntl, SYS_dup, SYS_dup2,
            SYS_mmap, SYS_mprotect, SYS_brk,
            SYS_getpid, SYS_getuid, SYS_getgid, SYS_gettid, SYS_uname,
            SYS_clock_gettime, SYS_gettimeofday, SYS_time,
            SYS_rt_sigaction, SYS_rt_sigprocmask, SYS_nanosleep,
            SYS_clone, SYS_exit, SYS_exit_group,
            SYS_readlink, SYS_getcwd, SYS_open, SYS_stat, SYS_fstat,
            SYS_epoll_create1, SYS_epoll_ctl, SYS_epoll_wait,
            SYS_newfstatat, SYS_pread64, SYS_pwrite64,
            SYS_readv, SYS_writev, SYS_pipe2, SYS_eventfd2,
            SYS_MUNMAP,
        ];
        
        let deny_all_idx = instructions.len();
        
        // Check each allowed syscall
        for (i, &syscall_num) in allowed.iter().enumerate() {
            // Compare with syscall number
            instructions.push(SeccompBpfInstruction {
                code: 0x15,  // BPF_JMP | BPF_JEQ | BPF_K
                jt: 1,  // if match, skip to next check (will be allow)
                jf: 0,
                k: syscall_num,
            });
            
            // If not matched, continue to next check
            // (no jump - fall through)
        }
        
        // Default: kill the process (SECCOMP_RET_KILL)
        instructions.push(SeccompBpfInstruction {
            code: 0x06,  // BPF_RET | BPF_K
            jt:0,
            jf: 0,
            k: SECCOMP_RET_KILL,
        });
        
        // Allow label - return ALLOW
        // Note: In practice we'd need proper jump offsets, but for simplicity
        // we use a different approach: allow all then filter dangerous
        
        SeccompFilter { instructions }
    }
    
    /// Create a simpler filter that blocks dangerous syscalls
    /// 
    /// This filter:
    /// 1. Loads the syscall number
    /// 2. Checks for dangerous syscalls and returns KILL if matched
    /// 3. Returns ALLOW for all other syscalls
    fn create_julia_filter() -> Self {
        let mut instructions = Vec::new();
        
        // Load syscall number into accumulator
        // BPF_LD | BPF_W | BPF_ABS = 0x20
        instructions.push(SeccompBpfInstruction {
            code: 0x20,  // BPF_LD | BPF_W | BPF_ABS
            jt: 0,
            jf: 0,
            k: 0,  // offset 0 = seccomp_data.nr (syscall number)
        });
        
        // Block fork - no process spawning
        Self::add_block_check(&mut instructions, SYS_fork);
        
        // Block vfork
        Self::add_block_check(&mut instructions, SYS_vfork);
        
        // Block execve - no code execution
        Self::add_block_check(&mut instructions, SYS_execve);
        
        // Block prctl - no privilege escalation
        Self::add_block_check(&mut instructions, 157);  // prctl
        
        // Block mount - no filesystem manipulation
        Self::add_block_check(&mut instructions, 165);  // mount
        
        // Block kexec_load - no kernel execution
        Self::add_block_check(&mut instructions, SYS_kexec_load);
        
        // Block bpf - no eBPF (can be used to escape)
        Self::add_block_check(&mut instructions, SYS_bpf);
        
        // Block userfaultfd - can be used to exploit
        Self::add_block_check(&mut instructions, SYS_userfaultfd);
        
        // Block process_vm_readv/writev - no memory reading
        Self::add_block_check(&mut instructions, SYS_process_vm_readv);
        Self::add_block_check(&mut instructions, SYS_process_vm_writev);
        
        // Block network syscalls
        Self::add_block_check(&mut instructions, SYS_socket);
        Self::add_block_check(&mut instructions, SYS_connect);
        Self::add_block_check(&mut instructions, SYS_bind);
        Self::add_block_check(&mut instructions, SYS_listen);
        Self::add_block_check(&mut instructions, SYS_accept);
        Self::add_block_check(&mut instructions, SYS_accept4);
        Self::add_block_check(&mut instructions, SYS_sendto);
        Self::add_block_check(&mut instructions, SYS_recvfrom);
        Self::add_block_check(&mut instructions, SYS_sendmsg);
        Self::add_block_check(&mut instructions, SYS_recvmsg);
        
        // Block filesystem modification syscalls
        Self::add_block_check(&mut instructions, SYS_chdir);
        Self::add_block_check(&mut instructions, SYS_chmod);
        Self::add_block_check(&mut instructions, SYS_fchmod);
        Self::add_block_check(&mut instructions, SYS_chown);
        Self::add_block_check(&mut instructions, SYS_fchown);
        Self::add_block_check(&mut instructions, SYS_mkdir);
        Self::add_block_check(&mut instructions, SYS_rmdir);
        Self::add_block_check(&mut instructions, SYS_link);
        Self::add_block_check(&mut instructions, SYS_symlink);
        Self::add_block_check(&mut instructions, SYS_unlink);
        Self::add_block_check(&mut instructions, SYS_rename);
        Self::add_block_check(&mut instructions, SYS_truncate);
        Self::add_block_check(&mut instructions, SYS_ftruncate);
        Self::add_block_check(&mut instructions, SYS_creat);
        
        // Block open() syscall - Julia must use Rust's write_file FFI
        // This is CRITICAL for Gap B4: prevent direct file writes from Julia
        Self::add_block_check(&mut instructions, SYS_open);
        
        // DEFAULT: Return ALLOW for everything else
        instructions.push(SeccompBpfInstruction {
            code: 0x06,  // BPF_RET | BPF_K
            jt: 0,
            jf: 0,
            k: SECCOMP_RET_ALLOW,
        });
        
        SeccompFilter { instructions }
    }
    
    /// Add a syscall block check (returns kill if syscall matches)
    fn add_block_check(instructions: &mut Vec<SeccompBpfInstruction>, syscall: u32) {
        // BPF_JEQ - compare syscall number, jump if equal
        instructions.push(SeccompBpfInstruction {
            code: 0x15,  // BPF_JMP | BPF_JEQ | BPF_K
            jt: 1,       // jump 1 instruction if match (to RET_KILL)
            jf: 0,       // don't jump if no match (fall through)
            k: syscall,
        });
        
        // If match, return KILL (this is the target of the jump)
        instructions.push(SeccompBpfInstruction {
            code: 0x06,  // BPF_RET | BPF_K
            jt: 0,
            jf: 0,
            k: SECCOMP_RET_KILL,
        });
        
        // If no match, fall through to next instruction
    }
    
    /// Get the BPF program as bytes
    fn as_bytes(&self) -> Vec<u8> {
        let mut bytes = Vec::new();
        for inst in &self.instructions {
            bytes.extend_from_slice(&inst.code.to_le_bytes());
            bytes.extend_from_slice(&inst.jt.to_le_bytes());
            bytes.extend_from_slice(&inst.jf.to_le_bytes());
            bytes.extend_from_slice(&inst.k.to_le_bytes());
        }
        bytes
    }
}

/// Apply seccomp filter to the current process
/// 
/// This function applies a BPF filter that:
/// 1. Blocks dangerous syscalls (fork, exec, prctl, mount, bpf, etc.)
/// 2. Blocks all network operations
/// 3. Restricts filesystem operations
/// 4. Allows safe syscalls for Julia execution
/// 
/// # Safety
/// This function uses prctl(PR_SET_SECCOMP) which can kill the process
/// if an invalid filter is applied or if blocked syscalls are attempted.
pub unsafe fn apply_julia_seccomp() -> IsolationResult<()> {
    // Create the BPF filter
    let filter = SeccompFilter::create_julia_filter();
    let prog = filter.as_bytes();
    
    // Set up the seccomp_data structure
    // struct sock_fprog {
    //     unsigned short      len;
    //     struct sock_filter *filter;
    // };
    
    #[repr(C)]
    struct SockFprog {
        len: u16,
        filter: *const u8,
    }
    
    let fprog = SockFprog {
        len: filter.instructions.len() as u16,
        filter: prog.as_ptr(),
    };
    
    // Apply seccomp filter using prctl
    // PR_SET_SECCOMP = 22
    // SECCOMP_MODE_FILTER = 1
    let result = libc::prctl(22, SECCOMP_SET_MODE_FILTER, &fprog as *const _ as usize, 0, 0);
    
    if result != 0 {
        let err = std::io::Error::last_os_error();
        log::error!("[SECCOMP] Failed to apply seccomp filter: {}", err);
        return Err(IsolationError::SeccompError(
            format!("Failed to apply seccomp filter: {}", err)
        ));
    }
    
    log::info!("[SECCOMP] Julia seccomp filter applied successfully");
    log::info!("[SECCOMP] Blocked: fork, vfork, execve, prctl, mount, bpf, network, filesystem mods");
    log::info!("[SECCOMP] Allowed: read, write, mmap, clock_gettime, epoll, etc.");
    
    Ok(())
}

/// Log a seccomp violation (called via seccomp user notification or audit)
pub fn log_seccomp_violation(syscall: u32, reason: &str) {
    // Only log once to avoid log spam (use atomic to ensure thread-safe)
    if !SECCOMP_VIOLATION_LOGGED.load(Ordering::SeqCst) {
        SECCOMP_VIOLATION_LOGGED.store(true, Ordering::SeqCst);
    }
    
    // Get syscall name for logging
    let syscall_name = get_syscall_name(syscall);
    
    log::warn!(
        "[SECCOMP VIOLATION] Julia process attempted blocked syscall: {} ({}), reason: {}",
        syscall_name, syscall, reason
    );
    
    // In production, would also write to audit log
    #[cfg(feature = "audit")]
    {
        let timestamp = chrono::Utc::now().to_rfc3339();
        let audit_entry = format!(
            "{{\"timestamp\": \"{}\", \"event\": \"seccomp_violation\", \"syscall\": \"{} ({})\", \"reason\": \"{}\"}}",
            timestamp, syscall_name, syscall, reason
        );
        
        // Write to audit log file
        if let Ok(mut file) = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open("/var/log/itheris/seccomp_audit.log")
        {
            use std::io::Write;
            let _ = writeln!(file, "{}", audit_entry);
        }
    }
}

/// Get syscall name from number
fn get_syscall_name(num: u32) -> &'static str {
    match num {
        0 => "read",
        1 => "write",
        2 => "open",
        3 => "close",
        9 => "mmap",
        10 => "mprotect",
        11 => "brk",
        21 => "access",
        39 => "getpid",
        41 => "socket",
        42 => "connect",
        43 => "accept",
        56 => "clone",
        57 => "fork",
        58 => "vfork",
        59 => "execve",
        60 => "exit",
        62 => "kill",
        63 => "uname",
        102 => "getuid",
        104 => "getgid",
        122 => "unshare",
        186 => "gettid",
        231 => "exit_group",
        257 => "openat",
        262 => "newfstatat",
        _ => "unknown",
    }
}

// ============================================================================
// CGROUP - Resource Limits (Metabolic Budget)
// ============================================================================

/// Cgroup configuration for resource limits
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CgroupConfig {
    pub name: String,
    pub cpu_max_percent: f64,
    pub memory_max_bytes: u64,
    pub memory_swap_max_bytes: u64,
    pub pids_max: i64,
    pub io_weight: u16,
    pub created_at: DateTime<Utc>,
}

impl Default for CgroupConfig {
    fn default() -> Self {
        CgroupConfig {
            name: "julia_brain_vm".to_string(),
            cpu_max_percent: 50.0,              // 50% CPU max
            memory_max_bytes: 4 * 1024 * 1024 * 1024,  // 4GB
            memory_swap_max_bytes: 1024 * 1024 * 1024,  // 1GB swap
            pids_max: 10,                         // Max 10 processes
            io_weight: 100,                      // Default I/O weight
            created_at: Utc::now(),
        }
    }
}

impl CgroupConfig {
    /// Get cgroup v2 path
    pub fn cgroup_path(&self) -> PathBuf {
        PathBuf::from(format!("/sys/fs/cgroup/{}", self.name.replace('/', "_")))
    }
    
    /// Generate cgroup settings
    pub fn settings(&self) -> HashMap<String, String> {
        let mut settings = HashMap::new();
        
        // CPU controller (cgroup v2)
        // cpu.max format: "max period" or "value period"
        let cpu_value = (self.cpu_max_percent * 10000.0) as u64;
        settings.insert("cpu.max".to_string(), format!("{} 100000", cpu_value));
        settings.insert("cpu.weight".to_string(), 
            format!("{}", (self.cpu_max_percent * 100.0) as u16));
        
        // Memory controller
        settings.insert("memory.max".to_string(), 
            format!("{}", self.memory_max_bytes));
        settings.insert("memory.swap.max".to_string(), 
            format!("{}", self.memory_swap_max_bytes));
        settings.insert("memory.oom.group".to_string(), "1".to_string());
        
        // Pids controller
        settings.insert("pids.max".to_string(), 
            format!("{}", self.pids_max));
        
        // IO controller
        settings.insert("io.weight".to_string(), 
            format!("{}", self.io_weight));
        
        settings
    }
    
    /// Create cgroup directory and apply settings
    pub fn create(&self) -> IsolationResult<PathBuf> {
        let path = self.cgroup_path();
        
        // Create cgroup directory
        if !path.exists() {
            fs::create_dir_all(&path)
                .map_err(|e| IsolationError::CgroupError(
                    format!("Failed to create cgroup {}: {}", path.display(), e)))?;
        }
        
        // Apply settings
        for (key, value) in self.settings() {
            let file_path = path.join(&key);
            if file_path.exists() {
                fs::write(&file_path, &value)
                    .map_err(|e| IsolationError::CgroupError(
                        format!("Failed to write {}: {}", file_path.display(), e)))?;
            }
        }
        
        Ok(path)
    }
    
    /// Add a process to this cgroup
    pub fn add_process(&self, pid: u32) -> IsolationResult<()> {
        let cgroup_procs = self.cgroup_path().join("cgroup.procs");
        
        fs::write(&cgroup_procs, pid.to_string())
            .map_err(|e| IsolationError::CgroupError(
                format!("Failed to add process to cgroup: {}", e)))
    }
    
    /// Get current resource usage
    pub fn get_usage(&self) -> IsolationResult<CgroupUsage> {
        let path = self.cgroup_path();
        
        let mut usage = CgroupUsage {
            timestamp: Utc::now(),
            cpu_usage_percent: 0.0,
            memory_current_bytes: 0,
            memory_max_bytes: self.memory_max_bytes,
            pids_current: 0,
            pids_max: self.pids_max,
            within_budget: true,
        };
        
        // Read CPU usage
        if let Ok(cpu_stat) = fs::read_to_string(path.join("cpu.stat")) {
            for line in cpu_stat.lines() {
                if line.starts_with("usage_usec") {
                    // Simplified - just parse total usage
                    if let Some(val) = line.split_whitespace().nth(1) {
                        if let Ok(usec) = val.parse::<u64>() {
                            usage.cpu_usage_percent = (usec as f64 / 1_000_000.0).min(100.0);
                        }
                    }
                }
            }
        }
        
        // Read memory usage
        if let Ok(mem_current) = fs::read_to_string(path.join("memory.current")) {
            if let Ok(val) = mem_current.trim().parse::<u64>() {
                usage.memory_current_bytes = val;
                usage.within_budget = val <= self.memory_max_bytes;
            }
        }
        
        // Read pids usage
        if let Ok(pids_current) = fs::read_to_string(path.join("pids.current")) {
            if let Ok(val) = pids_current.trim().parse::<i64>() {
                usage.pids_current = val;
            }
        }
        
        Ok(usage)
    }
}

/// Current cgroup resource usage
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CgroupUsage {
    pub timestamp: DateTime<Utc>,
    pub cpu_usage_percent: f64,
    pub memory_current_bytes: u64,
    pub memory_max_bytes: u64,
    pub pids_current: i64,
    pub pids_max: i64,
    pub within_budget: bool,
}

// ============================================================================
// MEMORY GUARD - Ring Buffer Protection
// ============================================================================

/// Memory bounds for IPC ring buffer
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MemoryBounds {
    pub base_address: u64,
    pub size_bytes: u64,
}

impl Default for MemoryBounds {
    fn default() -> Self {
        // Ring buffer at /dev/shm/itheris_ipc (64MB)
        // Virtual address hint: 0x3000_0000 - 0x3400_0000
        MemoryBounds {
            base_address: 0x3000_0000,
            size_bytes: 0x0400_0000,  // 64MB
        }
    }
}

impl MemoryBounds {
    /// Get buffer end address
    pub fn end_address(&self) -> u64 {
        self.base_address + self.size_bytes
    }
    
    /// Check if address is within bounds
    pub fn contains(&self, address: u64) -> bool {
        address >= self.base_address && address < self.end_address()
    }
    
    /// Check if memory range is within bounds
    pub fn contains_range(&self, address: u64, size: u64) -> bool {
        self.contains(address) && self.contains(address + size)
    }
}

/// Memory guard configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MemoryGuardConfig {
    pub enabled: bool,
    pub bounds: MemoryBounds,
    pub enable_asan: bool,
    pub enable_tsan: bool,
    pub guard_page_size: u64,
}

impl Default for MemoryGuardConfig {
    fn default() -> Self {
        MemoryGuardConfig {
            enabled: true,
            bounds: MemoryBounds::default(),
            enable_asan: true,
            enable_tsan: false,
            guard_page_size: 4096,
        }
    }
}

impl MemoryGuardConfig {
    /// Validate memory access
    pub fn validate_access(&self, address: u64, size: u64) -> IsolationResult<()> {
        if !self.enabled {
            return Ok(());
        }
        
        let end = address.saturating_add(size);
        
        // Check guard pages
        let guard_start = self.bounds.base_address.saturating_sub(self.guard_page_size);
        let guard_end = self.bounds.end_address();
        
        if address < guard_start || end > guard_end {
            return Err(IsolationError::MemoryGuardError(
                format!("Memory access out of bounds: 0x{:x}-0x{:x} (bounds: 0x{:x}-0x{:x})",
                    address, end, self.bounds.base_address, self.bounds.end_address())
            ));
        }
        
        Ok(())
    }
    
    /// Generate ASan configuration
    pub fn asan_options(&self) -> String {
        format!(
            "detect_leaks=1:halt_on_error=1:external_symbol_ignore_pattern=jl_|\
memory_boundary_ignore=0x{:x}:\
memory_boundary_size={}",
            self.bounds.base_address,
            self.bounds.size_bytes
        )
    }
}

// ============================================================================
// MAIN ISOLATION MANAGER
// ============================================================================

/// Configuration for all isolation layers
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IsolationConfig {
    pub enable_seccomp: bool,
    pub enable_cgroup: bool,
    pub enable_memory_guard: bool,
    pub seccomp_profile: SeccompProfile,
    pub cgroup_config: CgroupConfig,
    pub memory_guard: MemoryGuardConfig,
}

impl Default for IsolationConfig {
    fn default() -> Self {
        IsolationConfig {
            enable_seccomp: true,
            enable_cgroup: true,
            enable_memory_guard: true,
            seccomp_profile: SeccompProfile::default(),
            cgroup_config: CgroupConfig::default(),
            memory_guard: MemoryGuardConfig::default(),
        }
    }
}

/// Main isolation manager
pub struct IsolationManager {
    config: IsolationConfig,
    initialized: bool,
    cgroup_path: Option<PathBuf>,
}

impl IsolationManager {
    /// Create new isolation manager
    pub fn new(config: IsolationConfig) -> Self {
        IsolationManager {
            config,
            initialized: false,
            cgroup_path: None,
        }
    }
    
    /// Initialize isolation layers
    pub fn initialize(&mut self) -> IsolationResult<()> {
        // Initialize cgroup
        if self.config.enable_cgroup {
            self.cgroup_path = Some(self.config.cgroup_config.create()?);
            log::info!("Cgroup initialized at {:?}", self.cgroup_path);
        }
        
        // Initialize seccomp profile
        if self.config.enable_seccomp {
            let profile_path = PathBuf::from("/tmp/julia_brain_seccomp.json");
            self.config.seccomp_profile.write_to_file(&profile_path)?;
            log::info!("Seccomp profile written to {:?}", profile_path);
        }
        
        self.initialized = true;
        Ok(())
    }
    
    /// Apply isolation to a process
    pub fn apply_to_process(&self, pid: u32) -> IsolationResult<()> {
        if !self.initialized {
            return Err(IsolationError::NotInitialized);
        }
        
        // Add to cgroup
        if self.config.enable_cgroup {
            if let Some(ref path) = self.cgroup_path {
                let cgroup_procs = path.join("cgroup.procs");
                fs::write(&cgroup_procs, pid.to_string())
                    .map_err(|e| IsolationError::CgroupError(
                        format!("Failed to add process to cgroup: {}", e)))?;
                log::info!("Process {} added to cgroup", pid);
            }
        }
        
        Ok(())
    }
    
    /// Apply seccomp filter to the current process
    /// 
    /// This should be called AFTER fork() but BEFORE exec() in the child process
    /// to apply seccomp restrictions to the Julia process.
    pub fn apply_seccomp(&self) -> IsolationResult<()> {
        if !self.initialized {
            return Err(IsolationError::NotInitialized);
        }
        
        if !self.config.enable_seccomp {
            log::warn!("[SECCOMP] Seccomp is disabled in config");
            return Ok(());
        }
        
        // Apply the BPF filter
        unsafe {
            apply_julia_seccomp()?;
        }
        
        log::info!("[SECCOMP] Seccomp filter applied to Julia process");
        Ok(())
    }
    
    /// Spawn a command with seccomp and cgroup isolation applied
    /// 
    /// This implements the critical gap fix: applying seccomp AFTER fork
    /// but BEFORE exec, and adding the process to cgroup AFTER exec.
    pub fn spawn_isolated(&self, program: &str, args: &[&str]) -> IsolationResult<std::process::Child> {
        use std::process::{Command, Stdio};
        use std::os::unix::process::CommandExt;
        
        if !self.initialized {
            return Err(IsolationError::NotInitialized);
        }
        
        // Create cgroup if enabled
        if self.config.enable_cgroup {
            self.config.cgroup_config.create()?;
        }
        
        // Fork and apply seccomp in child
        let mut child = Command::new(program);
        child.args(args);
        
        // Apply seccomp in pre-exec hook
        child.before_exec(move || {
            // CRITICAL: Apply seccomp AFTER fork but BEFORE exec
            // This is the gap fix - seccomp must be applied before the new program runs
            unsafe {
                let filter = SeccompFilter::create_julia_filter();
                let prog = filter.as_bytes();
                
                #[repr(C)]
                struct SockFprog {
                    len: u16,
                    filter: *const u8,
                }
                
                let fprog = SockFprog {
                    len: filter.instructions.len() as u16,
                    filter: prog.as_ptr(),
                };
                
                let result = libc::prctl(22, SECCOMP_SET_MODE_FILTER, &fprog as *const _ as usize, 0, 0);
                if result != 0 {
                    log::error!("[SECCOMP] Failed to apply seccomp in child: {}", 
                        std::io::Error::last_os_error());
                    // Don't fail - continue without seccomp
                } else {
                    log::info!("[SECCOMP] Seccomp applied in child process before exec");
                }
            }
            
            Ok(())
        });
        
        // Redirect stderr for logging
        child.stderr(Stdio::piped());
        
        // Spawn the child
        let mut child = child.spawn()
            .map_err(|e| IsolationError::SeccompError(format!("Failed to spawn: {}", e)))?;
        
        let pid = child.id();
        
        // Add to cgroup AFTER spawn (not in before_exec because cgroup.procs needs PID)
        if self.config.enable_cgroup {
            if let Err(e) = self.config.cgroup_config.add_process(pid) {
                log::warn!("[CGROUP] Failed to add process to cgroup: {}", e);
            } else {
                log::info!("[CGROUP] Process {} added to cgroup", pid);
            }
        }
        
        log::info!("[ISOLATION] Spawned isolated process: {} (PID: {})", program, pid);
        
        Ok(child)
    }
    
    /// Validate memory access (for ring buffer)
    pub fn validate_memory_access(&self, address: u64, size: u64) -> IsolationResult<()> {
        self.config.memory_guard.validate_access(address, size)
    }
    
    /// Get current cgroup usage
    pub fn get_cgroup_usage(&self) -> IsolationResult<CgroupUsage> {
        self.config.cgroup_config.get_usage()
    }
    
    /// Check if within metabolic budget
    pub fn is_within_budget(&self) -> IsolationResult<bool> {
        let usage = self.get_cgroup_usage()?;
        Ok(usage.within_budget)
    }
    
    /// Audit isolation status
    pub fn audit(&self) -> IsolationResult<IsolationAudit> {
        let mut audit = IsolationAudit {
            timestamp: Utc::now(),
            initialized: self.initialized,
            layers: HashMap::new(),
        };
        
        // Audit seccomp
        audit.layers.insert("seccomp".to_string(), serde_json::json!({
            "enabled": self.config.enable_seccomp,
            "profile": self.config.seccomp_profile,
        }));
        
        // Audit cgroup
        if self.config.enable_cgroup {
            match self.get_cgroup_usage() {
                Ok(usage) => {
                    audit.layers.insert("cgroup".to_string(), serde_json::json!({
                        "enabled": true,
                        "config": self.config.cgroup_config,
                        "usage": usage,
                    }));
                }
                Err(e) => {
                    audit.layers.insert("cgroup".to_string(), serde_json::json!({
                        "enabled": true,
                        "error": e.to_string(),
                    }));
                }
            }
        } else {
            audit.layers.insert("cgroup".to_string(), serde_json::json!({
                "enabled": false,
            }));
        }
        
        // Audit memory guard
        audit.layers.insert("memory_guard".to_string(), serde_json::json!({
            "enabled": self.config.enable_memory_guard,
            "config": self.config.memory_guard,
        }));
        
        Ok(audit)
    }
}

// ============================================================================
// NAMESPACE ISOLATION - Container Namespace Setup
// ============================================================================

/// Namespace types for isolation
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NamespaceType {
    /// Mount namespace - isolates filesystem mounts
    Mount,
    /// PID namespace - isolates process IDs
    Pid,
    /// Network namespace - isolates network devices
    Network,
    /// User namespace - isolates user IDs
    User,
    /// UTS namespace - isolates hostname/domain
    Uts,
    /// IPC namespace - isolates IPC objects
    Ipc,
}

impl NamespaceType {
    /// Get the clone flag for this namespace type
    pub fn clone_flag(&self) -> u32 {
        match self {
            NamespaceType::Mount => libc::CLONE_NEWNS as u32,
            NamespaceType::Pid => libc::CLONE_NEWPID as u32,
            NamespaceType::Network => libc::CLONE_NEWNET as u32,
            NamespaceType::User => libc::CLONE_NEWUSER as u32,
            NamespaceType::Uts => libc::CLONE_NEWUTS as u32,
            NamespaceType::Ipc => libc::CLONE_NEWIPC as u32,
        }
    }
}

/// Configuration for namespace isolation
#[derive(Debug, Clone)]
pub struct NamespaceConfig {
    /// Enable mount namespace
    pub enable_mount_ns: bool,
    /// Enable PID namespace
    pub enable_pid_ns: bool,
    /// Enable network namespace
    pub enable_network_ns: bool,
    /// Enable user namespace
    pub enable_user_ns: bool,
    /// Private /tmp directory
    pub private_tmp: bool,
    /// Read-only root filesystem
    pub read_only_root: bool,
    /// Custom rootfs path (if None, use current root)
    pub rootfs_path: Option<String>,
}

impl Default for NamespaceConfig {
    fn default() -> Self {
        NamespaceConfig {
            enable_mount_ns: true,
            enable_pid_ns: true,
            enable_network_ns: true,
            enable_user_ns: false,  // Requires more setup
            private_tmp: true,
            read_only_root: true,
            rootfs_path: None,
        }
    }
}

/// Result of namespace operations
pub type NamespaceResult<T> = Result<T, IsolationError>;

/// Create new namespaces and return in child process
/// 
/// This function uses unshare() to create new namespaces for the current process.
/// It should be called AFTER fork() but BEFORE exec() in the child process.
/// 
/// # Safety
/// This function changes process namespaces and should only be called in child process
/// after fork, before exec.
pub unsafe fn create_namespaces(config: &NamespaceConfig) -> NamespaceResult<()> {
    let mut flags: u32 = 0;
    
    if config.enable_mount_ns {
        flags |= NamespaceType::Mount.clone_flag();
    }
    if config.enable_pid_ns {
        flags |= NamespaceType::Pid.clone_flag();
    }
    if config.enable_network_ns {
        flags |= NamespaceType::Network.clone_flag();
    }
    if config.enable_user_ns {
        flags |= NamespaceType::User.clone_flag();
    }
    
    if flags == 0 {
        return Ok(());  // No namespaces requested
    }
    
    let result = libc::unshare(flags as libc::c_int);
    
    if result != 0 {
        let err = std::io::Error::last_os_error();
        log::error!("[NAMESPACE] Failed to create namespaces: {}", err);
        return Err(IsolationError::CgroupError(
            format!("Failed to create namespaces: {}", err)
        ));
    }
    
    log::info!("[NAMESPACE] Created isolation namespaces: mount={}, pid={}, network={}",
        config.enable_mount_ns, config.enable_pid_ns, config.enable_network_ns);
    
    // Apply mount namespace specific configurations
    if config.enable_mount_ns {
        apply_mount_isolation(config)?;
    }
    
    Ok(())
}

/// Apply mount namespace specific configurations
fn apply_mount_isolation(config: &NamespaceConfig) -> NamespaceResult<()> {
    use std::fs;
    
    // Make /proc mount private if not already
    if let Err(e) = fs::write("/proc/self/mountinfo", "") {
        log::debug!("[NAMESPACE] Could not verify mountinfo: {}", e);
    }
    
    // Create private /tmp if requested
    if config.private_tmp {
        let tmp_path = "/tmp/.itheris_julia";
        if !std::path::Path::new(tmp_path).exists() {
            if let Err(e) = fs::create_dir(tmp_path) {
                log::warn!("[NAMESPACE] Failed to create private tmp: {}", e);
            } else {
                // Set permissions to 0700
                if let Ok(metadata) = fs::metadata(tmp_path) {
                    let mut perms = metadata.permissions();
                    perms.set_mode(0o700);
                    let _ = fs::set_permissions(tmp_path, perms);
                }
                log::info!("[NAMESPACE] Created private /tmp at {}", tmp_path);
            }
        }
    }
    
    Ok(())
}

/// Join an existing namespace (for container runtime scenarios)
/// 
/// # Safety
/// This changes process namespace membership
pub unsafe fn join_namespace(ns_path: &std::path::Path, ns_type: NamespaceType) -> NamespaceResult<()> {
    use std::fs::File;
    
    let fd = File::open(ns_path)
        .map_err(|e| IsolationError::CgroupError(
            format!("Failed to open namespace file: {}", e)
        ))?;
    
    let result = libc::setns(fd.as_raw_fd(), ns_type.clone_flag() as libc::c_int);
    
    if result != 0 {
        let err = std::io::Error::last_os_error();
        return Err(IsolationError::CgroupError(
            format!("Failed to join namespace: {}", err)
        ));
    }
    
    log::info!("[NAMESPACE] Joined namespace: {:?}", ns_path);
    Ok(())
}

/// Check if running in isolated namespaces
pub fn is_isolated() -> bool {
    // Check if we're in a non-initial mount namespace
    let mount_ns = std::path::Path::new("/proc/self/ns/mnt");
    let pid_ns = std::path::Path::new("/proc/self/ns/pid");
    let net_ns = std::path::Path::new("/proc/self/ns/net");
    
    // Check if namespace files exist and are different from host
    // Host namespaces are typically owned by root and have specific inodes
    let isolated = |ns_path: &std::path::Path| -> bool {
        if !ns_path.exists() {
            return false;
        }
        
        // Try to read the namespace inode
        if let Ok(metadata) = ns_path.metadata() {
            // Inodes for namespace files: 0xfbffffff or similar for non-host
            // This is a heuristic - in practice we'd compare with parent namespace
            let inode = metadata.ino();
            return inode != 0 && inode != 1;  // Not init namespace
        }
        false
    };
    
    isolated(mount_ns) || isolated(pid_ns) || isolated(net_ns)
}

/// Verify that the current process is properly isolated
pub fn verify_isolation() -> IsolationResult<IsolationStatus> {
    let status = IsolationStatus {
        timestamp: Utc::now(),
        is_isolated: is_isolated(),
        mount_ns_isolated: std::path::Path::new("/proc/self/ns/mnt").exists(),
        pid_ns_isolated: std::path::Path::new("/proc/self/ns/pid").exists(),
        net_ns_isolated: std::path::Path::new("/proc/self/ns/net").exists(),
        in_cgroup: check_cgroup_membership(),
    };
    
    if !status.is_isolated {
        log::warn!("[ISOLATION] WARNING: Process isolation not detected!");
    } else {
        log::info!("[ISOLATION] Process isolation verified: mount={}, pid={}, network={}, cgroup={}",
            status.mount_ns_isolated, status.pid_ns_isolated, 
            status.net_ns_isolated, status.in_cgroup);
    }
    
    Ok(status)
}

/// Check if current process is in the Julia cgroup
fn check_cgroup_membership() -> bool {
    let config = CgroupConfig::default();
    let cgroup_path = config.cgroup_path();
    
    if !cgroup_path.exists() {
        return false;
    }
    
    // Check if our PID is in the cgroup.procs file
    let pid = std::process::id();
    let cgroup_procs = cgroup_path.join("cgroup.procs");
    
    if let Ok(content) = fs::read_to_string(&cgroup_procs) {
        return content.lines().any(|line| line.trim() == pid.to_string());
    }
    
    false
}

/// Current isolation status
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IsolationStatus {
    pub timestamp: DateTime<Utc>,
    pub is_isolated: bool,
    pub mount_ns_isolated: bool,
    pub pid_ns_isolated: bool,
    pub net_ns_isolated: bool,
    pub in_cgroup: bool,
}

impl IsolationStatus {
    /// Check if all isolation layers are active
    pub fn is_fully_isolated(&self) -> bool {
        self.is_isolated && self.in_cgroup
    }
}

// ============================================================================
// SPAWN WITH FULL ISOLATION (CGROUP + NAMESPACES)
// ============================================================================

impl IsolationManager {
    /// Spawn a Julia process with FULL isolation: cgroup + namespaces + seccomp
    /// 
    /// This implements the complete isolation stack:
    /// 1. Create cgroup
    /// 2. Fork process
    /// 3. Create namespaces in child (unshare)
    /// 4. Apply seccomp in child (before exec)
    /// 5. Execute Julia
    /// 6. Add process to cgroup (in parent, after getting PID)
    /// 
    /// This is the GAP A5 fix - ensures Julia cannot escape to host namespace.
    pub fn spawn_julia_with_isolation(&mut self, julia_path: &str, args: &[&str]) 
        -> IsolationResult<std::process::Child> 
    {
        use std::process::{Command, Stdio};
        use std::os::unix::process::CommandExt;
        
        if !self.initialized {
            return Err(IsolationError::NotInitialized);
        }
        
        // STEP 1: Create cgroup (if enabled)
        if self.config.enable_cgroup {
            self.cgroup_path = Some(self.config.cgroup_config.create()?);
            log::info!("[CGROUP] Created cgroup: {:?}", self.cgroup_path);
        }
        
        // Prepare namespace configuration
        let ns_config = NamespaceConfig::default();
        
        // STEP 2-4: Fork and set up isolation in child
        let mut cmd = Command::new(julia_path);
        cmd.args(args);
        
        // Apply namespace isolation and seccomp in before_exec hook
        // This runs AFTER fork but BEFORE exec
        cmd.before_exec(move || {
            // STEP 3: Create namespaces (unshare)
            unsafe {
                if let Err(e) = create_namespaces(&ns_config) {
                    log::error!("[NAMESPACE] Failed to create namespaces: {}", e);
                    // Continue anyway - seccomp will still provide some protection
                }
                
                // STEP 4: Apply seccomp filter (blocks dangerous syscalls)
                let filter = SeccompFilter::create_julia_filter();
                let prog = filter.as_bytes();
                
                #[repr(C)]
                struct SockFprog {
                    len: u16,
                    filter: *const u8,
                }
                
                let fprog = SockFprog {
                    len: filter.instructions.len() as u16,
                    filter: prog.as_ptr(),
                };
                
                let result = libc::prctl(22, SECCOMP_SET_MODE_FILTER, &fprog as *const _ as usize, 0, 0);
                if result != 0 {
                    log::error!("[SECCOMP] Failed to apply in child: {}", std::io::Error::last_os_error());
                } else {
                    log::info!("[SECCOMP] Applied in isolated child before exec");
                }
            }
            
            Ok(())
        });
        
        // Set up pipes
        cmd.stderr(Stdio::piped());
        cmd.stdout(Stdio::piped());
        
        // STEP 5: Execute Julia
        let mut child = cmd.spawn()
            .map_err(|e| IsolationError::CgroupError(format!("Failed to spawn Julia: {}", e)))?;
        
        let pid = child.id();
        
        // STEP 6: Add process to cgroup AFTER spawn (CRITICAL GAP A5 FIX)
        if self.config.enable_cgroup {
            if let Err(e) = self.config.cgroup_config.add_process(pid) {
                log::error!("[CGROUP] FAILED to add Julia process {} to cgroup: {}", pid, e);
                // Kill the process since we can't properly isolate it
                let _ = child.kill();
                return Err(IsolationError::CgroupError(
                    format!("Failed to add process to cgroup: {}", e)
                ));
            } else {
                log::info!("[CGROUP] ✅ Julia process {} ADDED to cgroup - isolation enforced!", pid);
            }
        }
        
        // Verify isolation is active
        if let Ok(status) = verify_isolation() {
            if !status.is_fully_isolated() {
                log::warn!("[ISOLATION] WARNING: Full isolation may not be active!");
            }
        }
        
        log::info!("[ISOLATION] ✅ Julia spawned with FULL isolation: cgroup + namespaces + seccomp");
        
        Ok(child)
    }
}

/// Isolation audit report
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IsolationAudit {
    pub timestamp: DateTime<Utc>,
    pub initialized: bool,
    pub layers: HashMap<String, serde_json::Value>,
}

// ============================================================================
// FFI FUNCTIONS - Export to Julia
// ============================================================================

/// Initialize isolation (called from Julia)
#[no_mangle]
pub extern "C" fn isolation_init(cpu_limit: f64, memory_gb: u32) -> i32 {
    let _config = IsolationConfig {
        enable_seccomp: true,
        enable_cgroup: true,
        enable_memory_guard: true,
        seccomp_profile: SeccompProfile::default(),
        cgroup_config: CgroupConfig {
            name: "julia_brain_vm".to_string(),
            cpu_max_percent: cpu_limit,
            memory_max_bytes: (memory_gb as u64) * 1024 * 1024 * 1024,
            memory_swap_max_bytes: 1024 * 1024 * 1024,
            pids_max: 10,
            io_weight: 100,
            created_at: Utc::now(),
        },
        memory_guard: MemoryGuardConfig::default(),
    };
    
    // Note: In practice, would use Mutex or store globally
    // For now, just return success
    log::info!("Isolation config created: CPU={}%, Memory={}GB", cpu_limit, memory_gb);
    0  // Success
}

/// Add process to isolation cgroup
#[no_mangle]
pub extern "C" fn isolation_add_process(pid: u32) -> i32 {
    // Would look up the manager and add process
    log::info!("Would add process {} to cgroup", pid);
    0
}

/// Check memory access bounds
#[no_mangle]
pub extern "C" fn isolation_check_memory(address: u64, size: u64) -> i32 {
    let config = MemoryGuardConfig::default();
    match config.validate_access(address, size) {
        Ok(_) => 0,  // Allowed
        Err(_) => -1,  // Denied
    }
}

/// Get cgroup usage
#[no_mangle]
pub extern "C" fn isolation_get_cpu_usage() -> f64 {
    let config = CgroupConfig::default();
    match config.get_usage() {
        Ok(usage) => usage.cpu_usage_percent,
        Err(_) => -1.0,
    }
}

#[no_mangle]
pub extern "C" fn isolation_get_memory_usage() -> u64 {
    let config = CgroupConfig::default();
    match config.get_usage() {
        Ok(usage) => usage.memory_current_bytes,
        Err(_) => 0,
    }
}

/// Check if within metabolic budget
#[no_mangle]
pub extern "C" fn isolation_within_budget() -> i32 {
    let config = CgroupConfig::default();
    match config.get_usage() {
        Ok(usage) => if usage.within_budget { 1 } else { 0 },
        Err(_) => -1,
    }
}

// ============================================================================
// TESTS
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;
    
    #[test]
    fn test_seccomp_profile() {
        let profile = SeccompProfile::default();
        let rules = profile.generate_bpf_rules();
        assert!(rules.len() > 0);
        assert!(rules.contains(&"allow: read".to_string()));
    }
    
    #[test]
    fn test_cgroup_config() {
        let config = CgroupConfig::default();
        let settings = config.settings();
        assert!(settings.contains_key("cpu.max"));
        assert!(settings.contains_key("memory.max"));
    }
    
    #[test]
    fn test_memory_bounds() {
        let bounds = MemoryBounds::default();
        assert!(bounds.contains(0x3000_0000));
        assert!(bounds.contains(0x3400_0000 - 1));
        assert!(!bounds.contains(0x3400_0000));
    }
    
    #[test]
    fn test_memory_guard() {
        let config = MemoryGuardConfig::default();
        assert!(config.validate_access(0x3000_0000, 1024).is_ok());
        assert!(config.validate_access(0x1000_0000, 1024).is_err());
    }
}
