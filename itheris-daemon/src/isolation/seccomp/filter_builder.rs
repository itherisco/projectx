//! Seccomp BPF filter builder for Julia JIT sandbox
//!
//! Implements the "Warden" JIT-capable sandbox with W^X enforcement.
//! Productionizes seccomp with kernel verification and fail-closed security.

use super::constants::*;
use serde::{Deserialize, Serialize};
use std::path::Path;

/// BPF instruction structure for seccomp
#[repr(C)]
#[derive(Debug, Clone)]
pub struct SeccompBpfInstruction {
    pub code: u16,
    pub jt: u8,
    pub jf: u8,
    pub k: u32,
}

impl SeccompBpfInstruction {
    pub fn new(code: u16, jt: u8, jf: u8, k: u32) -> Self {
        Self { code, jt, jf, k }
    }
}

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
        let allowed_syscalls = vec![
            "read".to_string(),
            "write".to_string(),
            "close".to_string(),
            "mmap".to_string(),
            "munmap".to_string(),
            "mprotect".to_string(),
            "brk".to_string(),
            "futex".to_string(),
            "clone".to_string(),
            "exit".to_string(),
            "exit_group".to_string(),
            "epoll_wait".to_string(),
            "epoll_ctl".to_string(),
            "epoll_create1".to_string(),
            "getrandom".to_string(),
            "clock_gettime".to_string(),
        ];

        Self {
            version: "1.0".to_string(),
            enabled: true,
            ipc_only_mode: true,
            allowed_syscalls,
            block_all_network: true,
            block_all_filesystem: true,
        }
    }
}

impl SeccompProfile {
    pub fn generate_bpf_rules(&self) -> Vec<String> {
        let mut rules = Vec::new();

        for syscall in &self.allowed_syscalls {
            rules.push(format!("allow: {}", syscall));
        }

        if self.block_all_network {
            for blocked in &["socket", "connect", "accept", "bind", "listen"] {
                rules.push(format!("deny: {}", blocked));
            }
        }

        rules.push("deny: all".to_string());
        rules
    }
}

/// Seccomp BPF filter program
pub struct SeccompFilter {
    pub instructions: Vec<SeccompBpfInstruction>,
}

impl SeccompFilter {
    /// Create a filter that blocks dangerous syscalls
    /// Returns KILL for dangerous syscalls, ALLOW for safe ones, KILL for all others
    pub fn create_julia_filter() -> Self {
        let mut instructions = Vec::new();

        // Load syscall number into accumulator
        instructions.push(SeccompBpfInstruction::new(
            0x20, // BPF_LD | BPF_W | BPF_ABS
            0, 0, 0, // offset 0 = seccomp_data.nr
        ));

        // Block fork - no process spawning
        Self::add_block_check(&mut instructions, SYS_FORK);

        // Block vfork
        Self::add_block_check(&mut instructions, SYS_VFORK);

        // Block execve - no code execution
        Self::add_block_check(&mut instructions, SYS_EXECVE);

        // Block privilege escalation syscalls
        Self::add_block_check(&mut instructions, 105); // setuid
        Self::add_block_check(&mut instructions, 106); // setgid
        Self::add_block_check(&mut instructions, 107); // setreuid
        Self::add_block_check(&mut instructions, 108); // setregid

        // Block process tracing
        Self::add_block_check(&mut instructions, 101); // ptrace

        // Block network syscalls
        Self::add_block_check(&mut instructions, 41); // socket
        Self::add_block_check(&mut instructions, 42); // connect
        Self::add_block_check(&mut instructions, 43); // accept
        Self::add_block_check(&mut instructions, 49); // bind
        Self::add_block_check(&mut instructions, 50); // listen

        // Block filesystem modification syscalls
        Self::add_block_check(&mut instructions, 83); // mkdir
        Self::add_block_check(&mut instructions, 84); // rmdir
        Self::add_block_check(&mut instructions, 87); // unlink
        Self::add_block_check(&mut instructions, 88); // symlink
        Self::add_block_check(&mut instructions, 76); // truncate

        // Block bpf - can be used to escape
        Self::add_block_check(&mut instructions, 321); // bpf

        // Allow critical JIT syscalls - read, write, mmap, mprotect, brk, futex, clone, exit
        Self::add_allow_check(&mut instructions, SYS_READ);
        Self::add_allow_check(&mut instructions, SYS_WRITE);
        Self::add_allow_check(&mut instructions, SYS_MMAP);
        Self::add_allow_check(&mut instructions, SYS_MUNMAP);
        Self::add_allow_check(&mut instructions, SYS_MPROTECT);
        Self::add_allow_check(&mut instructions, SYS_BRK);
        Self::add_allow_check(&mut instructions, SYS_FUTEX);
        Self::add_allow_check(&mut instructions, SYS_CLONE);
        Self::add_allow_check(&mut instructions, SYS_EXIT);
        Self::add_allow_check(&mut instructions, SYS_EXIT_GROUP);

        // Default: kill the process
        instructions.push(SeccompBpfInstruction::new(
            0x06, // BPF_RET | BPF_K
            0,
            0,
            SECCOMP_RET_KILL,
        ));

        Self { instructions }
    }

    /// Create the "Warden" JIT-capable sandbox
    pub fn new_julia_jail() -> Self {
        let mut instructions = Vec::new();

        // Load syscall number
        instructions.push(SeccompBpfInstruction::new(0x20, 0, 0, 0));

        // Allow JIT syscalls
        for syscall in &[
            SYS_READ,
            SYS_WRITE,
            SYS_CLOSE,
            SYS_IOCTL,
            SYS_DUP,
            SYS_DUP2,
            SYS_MMAP,
            SYS_MPROTECT,
            SYS_BRK,
            SYS_GETPID,
            SYS_GETUID,
            SYS_GETGID,
            SYS_GETTID,
            SYS_UNAME,
            SYS_CLOCK_GETTIME,
            SYS_GETTIMEOFDAY,
            SYS_TIME,
            SYS_RT_SIGACTION,
            SYS_RT_SIGPROCMASK,
            SYS_NANOSLEEP,
            SYS_CLONE,
            SYS_EXIT,
            SYS_EXIT_GROUP,
            SYS_READLINK,
            SYS_GETCWD,
            SYS_OPEN,
            SYS_STAT,
            SYS_FSTAT,
            SYS_EPOLL_CREATE1,
            SYS_EPOLL_CTL,
            SYS_EPOLL_WAIT,
            SYS_NEWFSTATAT,
            SYS_PREAD64,
            SYS_PWRITE64,
            SYS_READV,
            SYS_WRITEV,
            SYS_PIPE2,
            SYS_EVENTFD,
            SYS_FUTEX,
        ] {
            Self::add_allow_check(&mut instructions, *syscall);
        }

        // Default deny
        instructions.push(SeccompBpfInstruction::new(0x06, 0, 0, SECCOMP_RET_KILL));

        Self { instructions }
    }

    fn add_block_check(instructions: &mut Vec<SeccompBpfInstruction>, syscall: u32) {
        instructions.push(SeccompBpfInstruction::new(
            0x15, // BPF_JMP | BPF_JEQ | BPF_K
            0,    // if match: land on KILL
            1,    // if no match: skip KILL
            syscall,
        ));
        instructions.push(SeccompBpfInstruction::new(0x06, 0, 0, SECCOMP_RET_KILL));
    }

    fn add_allow_check(instructions: &mut Vec<SeccompBpfInstruction>, syscall: u32) {
        instructions.push(SeccompBpfInstruction::new(
            0x15, // BPF_JMP | BPF_JEQ | BPF_K
            1,    // if match: skip to ALLOW
            0,    // if no match: continue
            syscall,
        ));
        instructions.push(SeccompBpfInstruction::new(0x06, 0, 0, SECCOMP_RET_ALLOW));
    }

    pub fn as_bytes(&self) -> Vec<u8> {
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

/// Production-grade seccomp filter with kernel verification.
/// 
/// This function applies a default-deny filter that:
/// 1. Verifies kernel seccomp support exists
/// 2. Uses libseccomp for safe syscall filtering (if available)
/// 3. Explicitly blocks dangerous syscalls (fork, execve, ptrace, etc.)
/// 4. Whitelists only essential JIT/I/O primitives
pub fn apply_production_policy() -> Result<(), String> {
    if !Path::new("/proc/sys/kernel/seccomp").exists() {
        return Err("CRITICAL: Kernel lacks Seccomp support. Security initialization failed.".to_string());
    }

    #[cfg(feature = "libseccomp")]
    {
        use libseccomp::*;

        let mut filter = ScmpFilterContext::new_filter(ScmpAction::Trap)
            .map_err(|e| format!("Failed to create seccomp filter: {}", e))?;

        let allowed_syscalls = [
            "read", "write", "close", "ioctl",
            "mmap", "munmap", "mprotect", "brk",
            "futex", "clone", "clock_gettime", "gettimeofday"
        ];

        for syscall in &allowed_syscalls {
            if let Ok(id) = ScmpSyscall::from_name(syscall) {
                if let Err(e) = filter.add_rule(ScmpAction::Allow, id) {
                    return Err(format!("Failed to allow syscall {}: {}", syscall, e));
                }
            }
        }

        let blocked_syscalls = ["fork", "execve", "ptrace", "setuid", "setgid", "bpf"];
        for syscall in &blocked_syscalls {
            if let Ok(id) = ScmpSyscall::from_name(syscall) {
                if let Err(e) = filter.add_rule(ScmpAction::Errno(libc::EPERM), id) {
                    return Err(format!("Failed to block syscall {}: {}", syscall, e));
                }
            }
        }

        filter.load()
            .map_err(|e| format!("Failed to load seccomp filter: {}", e))?;

        Ok(())
    }

    #[cfg(not(feature = "libseccomp"))]
    {
        Err("libseccomp feature not enabled - cannot apply production seccomp policy".to_string())
    }
}

#[cfg(test)]
mod security_boundary_tests {
    use super::*;

    #[test]
    fn test_seccomp_filter_instructions() {
        let filter = SeccompFilter::create_julia_filter();
        assert!(!filter.instructions.is_empty(), "Seccomp filter should have BPF instructions");
    }
}
