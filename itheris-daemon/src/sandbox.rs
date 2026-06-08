//! # Sandbox - bwrap-based Execution Isolation
//!
//! Provides hardened execution environment using bubblewrap (bwrap) for:
//! - User namespace isolation
//! - Read-only filesystem mounts
//! - Ephemeral tmpfs for writes
//! - Network isolation control
//! - Workspace binding

use serde::{Deserialize, Serialize};
use std::process::{Command, Output};
use std::io;
use std::thread;
use std::time::{Duration, Instant};

/// Sandbox profile configurations
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
pub enum SandboxProfile {
    /// Safe Mode: Strictest isolation, no network, minimal filesystem
    Safe,
    /// Network Mode: Allows network access, still read-only filesystem
    Network,
    /// Workspace Mode: Binds specific workspace, no network
    Workspace,
}

impl Default for SandboxProfile {
    fn default() -> Self {
        SandboxProfile::Safe
    }
}

/// Sandbox configuration for bwrap execution
#[derive(Clone)]
pub struct SandboxConfig {
    /// Whether to allow network access
    pub allow_network: bool,
    /// Read-only mounts to apply
    pub read_only_mounts: Vec<String>,
    /// Working directory to bind
    pub work_dir: String,
    /// Profile to use
    pub profile: SandboxProfile,
}

impl Default for SandboxConfig {
    fn default() -> Self {
        let work_dir = std::env::var("HOME")
            .map(|h| format!("{}/.itheris/workspace", h))
            .unwrap_or_else(|_| "/tmp/itheris_workspace".to_string());
        
        Self {
            allow_network: false,
            read_only_mounts: vec![
                "/usr".to_string(),
                "/lib".to_string(),
                "/lib64".to_string(),
                "/bin".to_string(),
            ],
            work_dir,
            profile: SandboxProfile::Safe,
        }
    }
}

impl SandboxConfig {
    /// Create configuration for a specific profile
    pub fn with_profile(profile: SandboxProfile) -> Self {
        let mut config = Self::default();
        config.profile = profile;
        match profile {
            SandboxProfile::Safe => {
                config.allow_network = false;
            }
            SandboxProfile::Network => {
                config.allow_network = true;
            }
            SandboxProfile::Workspace => {
                config.allow_network = false;
            }
        }
        config
    }

    /// Execute command in sandboxed environment
    pub fn execute(&self, command_str: &str) -> io::Result<Output> {
        let mut bwrap = Command::new("bwrap");

        // Base isolation: create new user namespace, unshare all namespaces
        bwrap.args(["--unshare-all", "--new-session"]);

        // Drop privileges to ensure the payload can't escalate
        bwrap.args(["--uid", "1000", "--gid", "1000"]);

        // Mount essential minimal read-only filesystem
        for mount in &self.read_only_mounts {
            bwrap.args(["--ro-bind", mount, mount]);
        }

        // Create an ephemeral tmpfs for the process to write to
        bwrap.args(["--tmpfs", "/tmp"]);

        // Bind the specific working directory
        bwrap.args(["--bind", &self.work_dir, "/workspace"]);
        bwrap.args(["--chdir", "/workspace"]);

        // Network isolation handling
        if !self.allow_network {
            bwrap.args(["--unshare-net"]);
        }

        // Pass the command to bash inside the sandbox
        bwrap.args(["--", "/bin/bash", "-c", command_str]);

        log::info!("[SANDBOX] Executing sandboxed payload: {}", command_str);
        log::debug!("[SANDBOX] Profile: {:?}, Network: {}", self.profile, self.allow_network);

        bwrap.output()
    }

    /// Execute with timeout protection
    pub fn execute_timed(&self, command_str: &str, timeout_secs: u64) -> io::Result<Output> {
        // Clone self to work around lifetime issues
        let config = self.clone();
        let cmd = command_str.to_string();
        
        let result = thread::spawn(move || {
            config.execute(&cmd)
        });

        let start = Instant::now();
        loop {
            if result.is_finished() {
                return result.join().map_err(|_| {
                    io::Error::new(io::ErrorKind::Other, "Sandbox thread panicked")
                })?;
            }
            if start.elapsed() > Duration::from_secs(timeout_secs) {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    format!("Sandbox execution exceeded {} seconds", timeout_secs)
                ));
            }
            thread::sleep(Duration::from_millis(50));
        }
    }
}

/// Execute command with safe_shell whitelist first, then sandbox
pub fn execute_sandboxed(command: &str, config: &SandboxConfig) -> io::Result<Output> {
    // First check if command is allowed via safe_shell whitelist
    let shell = crate::safe_shell::SafeShell::new();
    if shell.execute(command).is_err() {
        log::warn!("[SANDBOX] Command blocked by safe_shell whitelist: {}", command);
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            format!("Command not allowed: {}", command)
        ));
    }

    // Then execute in sandbox for additional isolation
    config.execute(command)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_sandbox_config_default() {
        let config = SandboxConfig::default();
        assert!(!config.allow_network);
        assert!(!config.read_only_mounts.is_empty());
    }

    #[test]
    fn test_sandbox_config_profiles() {
        let safe = SandboxConfig::with_profile(SandboxProfile::Safe);
        assert!(!safe.allow_network);

        let network = SandboxConfig::with_profile(SandboxProfile::Network);
        assert!(network.allow_network);

        let workspace = SandboxConfig::with_profile(SandboxProfile::Workspace);
        assert!(!workspace.allow_network);
    }
}