//! Seccomp syscall constants for x86_64 Linux
//!
//! Contains only essential syscalls needed for Julia JIT execution.
//! Reduced from ~50+ constants to essential set per refactoring blueprint.

// Essential syscall numbers for Julia JIT (x86_64)
pub const SYS_READ: u32 = 0;
pub const SYS_WRITE: u32 = 1;
pub const SYS_OPEN: u32 = 2;
pub const SYS_CLOSE: u32 = 3;
pub const SYS_STAT: u32 = 4;
pub const SYS_FSTAT: u32 = 5;
pub const SYS_LSTAT: u32 = 6;
pub const SYS_LSEEK: u32 = 8;
pub const SYS_MMAP: u32 = 9;
pub const SYS_MPROTECT: u32 = 10;
pub const SYS_BRK: u32 = 11;
pub const SYS_RT_SIGACTION: u32 = 13;
pub const SYS_RT_SIGPROCMASK: u32 = 14;
pub const SYS_RT_SIGRETURN: u32 = 15;
pub const SYS_IOCTL: u32 = 16;
pub const SYS_PREAD64: u32 = 17;
pub const SYS_PWRITE64: u32 = 18;
pub const SYS_READV: u32 = 19;
pub const SYS_WRITEV: u32 = 20;
pub const SYS_DUP: u32 = 32;
pub const SYS_DUP2: u32 = 33;
pub const SYS_NANOSLEEP: u32 = 35;
pub const SYS_GETPID: u32 = 39;
pub const SYS_FORK: u32 = 57;
pub const SYS_VFORK: u32 = 58;
pub const SYS_EXECVE: u32 = 59;
pub const SYS_EXIT: u32 = 60;
pub const SYS_UNAME: u32 = 63;
pub const SYS_GETUID: u32 = 102;
pub const SYS_GETGID: u32 = 104;
pub const SYS_GETTID: u32 = 186;
pub const SYS_GETTIMEOFDAY: u32 = 96;
pub const SYS_CLOCK_GETTIME: u32 = 228;
pub const SYS_EPOLL_WAIT: u32 = 232;
pub const SYS_EPOLL_CTL: u32 = 233;
pub const SYS_MUNMAP: u32 = 215;
pub const SYS_FUTEX: u32 = 202;
pub const SYS_CLONE: u32 = 56;
pub const SYS_EXIT_GROUP: u32 = 231;
pub const SYS_OPENAT: u32 = 257;
pub const SYS_NEWFSTATAT: u32 = 262;
pub const SYS_GETCWD: u32 = 79;
pub const SYS_MADVISE: u32 = 28;
pub const SYS_PIPE2: u32 = 293;
pub const SYS_EVENTFD: u32 = 294;
pub const SYS_EPOLL_CREATE1: u32 = 291;
pub const SYS_GETRANDOM: u32 = 318;
pub const SYS_READLINK: u32 = 89;
pub const SYS_TIME: u32 = 201;

// BPF opcodes
pub const BPF_LD: u32 = 0x00;
pub const BPF_JMP: u32 = 0x05;
pub const BPF_RET: u32 = 0x06;
pub const BPF_ALU: u32 = 0x04;
pub const BPF_K: u32 = 0x00;
pub const BPF_JEQ: u32 = 0x0a;
pub const BPF_JGE: u32 = 0x0b;
pub const BPF_JGT: u32 = 0x0c;

// Seccomp return values
pub const SECCOMP_RET_KILL: u32 = 0x00000000;
pub const SECCOMP_RET_ALLOW: u32 = 0x7fff0000;
pub const SECCOMP_SET_MODE_FILTER: u32 = 1;

// Syscall name lookup table
pub fn syscall_name(num: u32) -> &'static str {
    match num {
        SYS_READ => "read",
        SYS_WRITE => "write",
        SYS_OPEN => "open",
        SYS_CLOSE => "close",
        SYS_MMAP => "mmap",
        SYS_MPROTECT => "mprotect",
        SYS_MUNMAP => "munmap",
        SYS_BRK => "brk",
        SYS_EXIT => "exit",
        SYS_EXIT_GROUP => "exit_group",
        SYS_GETPID => "getpid",
        SYS_GETTID => "gettid",
        SYS_CLONE => "clone",
        SYS_FORK => "fork",
        SYS_VFORK => "vfork",
        SYS_EXECVE => "execve",
        SYS_FUTEX => "futex",
        SYS_OPENAT => "openat",
        SYS_NEWFSTATAT => "newfstatat",
        SYS_EPOLL_CREATE1 => "epoll_create1",
        SYS_EPOLL_CTL => "epoll_ctl",
        SYS_EPOLL_WAIT => "epoll_wait",
        _ => "unknown",
    }
}
