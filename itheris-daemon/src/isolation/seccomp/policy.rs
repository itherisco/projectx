//! Seccomp policy definitions for tiered isolation profiles

use super::constants::*;
use serde::{Deserialize, Serialize};

/// Syscall POLL number for completeness
pub const SYS_POLL: u32 = 7;

/// Tiered isolation profiles
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum IsolationTier {
    /// Minimal: Only syscalls for ZeroMQ + Unix sockets + file I/O + logging
    Minimal,
    /// Standard: Adds process management and basic syscalls
    Standard,
    /// Full: All functionality (for debugging only)
    Full,
}

impl IsolationTier {
    pub fn allowed_syscalls(&self) -> Vec<u32> {
        match self {
            IsolationTier::Minimal => {
                let mut syscalls = vec![];
                syscalls.extend_from_slice(&[
                    SYS_READ,
                    SYS_WRITE,
                    SYS_CLOSE,
                    SYS_OPEN,
                    SYS_OPENAT,
                    SYS_STAT,
                    SYS_FSTAT,
                    SYS_GETCWD,
                    SYS_EPOLL_CREATE1,
                    SYS_EPOLL_CTL,
                    SYS_EPOLL_WAIT,
                    SYS_EXIT,
                    SYS_EXIT_GROUP,
                ]);
                syscalls
            }
            IsolationTier::Standard => {
                let mut syscalls = Self::Minimal.allowed_syscalls();
                syscalls.extend_from_slice(&[
                    SYS_MMAP,
                    SYS_MUNMAP,
                    SYS_MPROTECT,
                    SYS_BRK,
                    SYS_FUTEX,
                    SYS_CLONE,
                    SYS_GETPID,
                    SYS_GETTID,
                ]);
                syscalls
            }
            IsolationTier::Full => {
                // Return all known POSIX syscalls
                vec![
                    SYS_READ,
                    SYS_WRITE,
                    SYS_OPEN,
                    SYS_CLOSE,
                    SYS_STAT,
                    SYS_FSTAT,
                    SYS_LSTAT,
                    SYS_POLL,
                    SYS_LSEEK,
                    SYS_MMAP,
                    SYS_MPROTECT,
                    SYS_BRK,
                    SYS_RT_SIGACTION,
                    SYS_RT_SIGPROCMASK,
                    SYS_RT_SIGRETURN,
                    SYS_IOCTL,
                    SYS_PREAD64,
                    SYS_PWRITE64,
                    SYS_READV,
                    SYS_WRITEV,
                    SYS_MUNMAP,
                    SYS_EXIT,
                    SYS_EXIT_GROUP,
                    SYS_FUTEX,
                    SYS_CLONE,
                    SYS_GETPID,
                    SYS_GETTID,
                    SYS_EPOLL_WAIT,
                    SYS_EPOLL_CTL,
                    SYS_OPENAT,
                    SYS_NEWFSTATAT,
                ]
            }
        }
    }
}

/// Seccomp policy validator
pub struct PolicyValidator;

impl PolicyValidator {
    /// Validate that a set of syscalls matches the expected tier
    pub fn validate_tier(syscalls: &[u32], expected: IsolationTier) -> bool {
        let allowed = expected.allowed_syscalls();
        syscalls.iter().all(|s| allowed.contains(s))
    }

    /// Get recommended tier based on required syscalls
    pub fn recommend_tier(syscalls: &[&str]) -> IsolationTier {
        let mut has_minimal = true;
        let mut has_standard = false;

        for s in syscalls {
            if !matches!(
                *s,
                "read"
                    | "write"
                    | "close"
                    | "open"
                    | "stat"
                    | "fstat"
                    | "epoll_wait"
                    | "epoll_ctl"
                    | "epoll_create1"
                    | "exit"
            ) {
                has_minimal = false;
            }
            if matches!(
                *s,
                "mmap"
                    | "munmap"
                    | "mprotect"
                    | "brk"
                    | "futex"
                    | "clone"
                    | "getpid"
                    | "gettid"
                    | "getrandom"
            ) {
                has_standard = true;
            }
        }

        if has_standard && !has_minimal {
            IsolationTier::Standard
        } else if has_minimal {
            IsolationTier::Minimal
        } else {
            IsolationTier::Full
        }
    }
}
