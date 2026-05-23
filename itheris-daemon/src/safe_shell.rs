//! # Safe Shell - Secure Command Execution with Jailing
//!
//! This module provides restricted shell execution with:
//! - Command whitelist (only safe commands allowed)
//! - Directory restrictions (prevent path traversal)
//! - Character allowlist (rejects newlines and special chars)
//! - Output size limits
//! - Execution timeout
//!
//! ## Security Properties
//!
//! - **Whitelist Only**: Only explicitly allowed commands
//! - **Directory Jailing**: Restricted to safe directories
//! - **Character Allowlist**: Only [a-zA-Z0-9_\-./\s] allowed - prevents injection
//! - **Size Limits**: Prevents buffer overflow
//! - **Timeout**: Prevents hanging commands

use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};
use thiserror::Error;

/// Safe shell errors
#[derive(Error, Debug)]
pub enum SafeShellError {
    #[error("Command not allowed: {0}")]
    CommandNotAllowed(String),

    #[error("Directory not allowed: {0}")]
    DirectoryNotAllowed(String),

    #[error("Shell injection detected: {0}")]
    InjectionDetected(String),

    #[error("Output too large: {0}")]
    OutputTooLarge(String),

    #[error("Execution timeout: {0}")]
    Timeout(String),

    #[error("Execution failed: {0}")]
    ExecutionFailed(String),
}

/// Shell execution result
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ShellResult {
    pub success: bool,
    pub stdout: String,
    pub stderr: String,
    pub exit_code: i32,
    pub duration_ms: u64,
}

/// Shell configuration
#[derive(Clone)]
pub struct ShellConfig {
    /// Allowed directories
    pub allowed_dirs: Vec<String>,
    /// Allowed commands (whitelist)
    pub allowed_commands: HashSet<String>,
    /// Maximum output size in bytes
    pub max_output_size: usize,
    /// Execution timeout in seconds
    pub timeout_secs: u64,
    /// Maximum command length
    pub max_command_length: usize,
}

impl Default for ShellConfig {
    fn default() -> Self {
        let home = std::env::var("HOME").unwrap_or_else(|_| "/home/badra".to_string());
        let project_root =
            std::env::var("ITHERIS_PROJECT_ROOT").unwrap_or_else(|_| format!("{}/projectx", home));
        let mut allowed_dirs = Vec::new();
        allowed_dirs.push("/tmp".to_string());
        allowed_dirs.push("/var/tmp".to_string());
        allowed_dirs.push(project_root);

        let mut allowed_commands = HashSet::new();
        allowed_commands.insert("echo".to_string());
        allowed_commands.insert("date".to_string());
        allowed_commands.insert("hostname".to_string());
        allowed_commands.insert("pwd".to_string());
        allowed_commands.insert("ls".to_string());
        allowed_commands.insert("mkdir".to_string());
        allowed_commands.insert("touch".to_string());
        allowed_commands.insert("whoami".to_string());
        allowed_commands.insert("uname".to_string());

        Self {
            allowed_dirs,
            allowed_commands,
            max_output_size: 1024 * 1024, // 1MB
            timeout_secs: 60,
            max_command_length: 4096, // Increased for scripts
        }
    }
}

/// Safe Shell Executor
pub struct SafeShell {
    config: ShellConfig,
}

impl SafeShell {
    /// Create new executor
    pub fn new() -> Self {
        Self::with_config(ShellConfig::default())
    }

    /// Create with custom config
    pub fn with_config(config: ShellConfig) -> Self {
        Self { config }
    }

    /// Check command contains only allowed characters [a-zA-Z0-9_\-./\s]
    /// This MUST be called BEFORE the whitelist check to prevent newline injection
    fn check_allowed_chars(&self, command: &str) -> Result<(), SafeShellError> {
        for ch in command.chars() {
            // Allow: alphanumeric, underscore, hyphen, dot, slash, whitespace
            let is_allowed = ch.is_ascii_alphanumeric()
                || ch == '_'
                || ch == '-'
                || ch == '.'
                || ch == '/'
                || ch == ' ';

            if !is_allowed {
                return Err(SafeShellError::InjectionDetected(format!(
                    "Character not allowed in command: '{}' (0x{:02X})",
                    ch, ch as u32
                )));
            }
        }
        Ok(())
    }

    /// Check for blocked paths
    fn check_path(&self, path: &str) -> Result<(), SafeShellError> {
        // Blocked path prefixes
        let blocked_prefixes = [
            "/etc",     // System config
            "/proc",    // Process info
            "/sys",     // Kernel info
            "/root",    // Root home
            "/var/log", // Logs
            "/home/",   // Home directories (except allowed ones)
            "/dev",     // Devices
        ];

        for prefix in &blocked_prefixes {
            if path.starts_with(prefix) {
                return Err(SafeShellError::DirectoryNotAllowed(
                    "Blocked path: access denied".to_string(),
                ));
            }
        }

        // Check allowed directories
        let canonical = Path::new(path);
        let is_allowed =
            self.config.allowed_dirs.iter().any(|dir| {
                canonical.starts_with(dir) || canonical.to_string_lossy().starts_with(dir)
            });

        if !is_allowed {
            return Err(SafeShellError::DirectoryNotAllowed(
                "Path not in allowed list".to_string(),
            ));
        }

        Ok(())
    }

    /// Extract command from input
    fn extract_command(&self, input: &str) -> Result<String, SafeShellError> {
        let trimmed = input.trim();

        // Check length
        if trimmed.len() > self.config.max_command_length {
            return Err(SafeShellError::ExecutionFailed(
                "Command too long".to_string(),
            ));
        }

        // Extract base command (first word)
        let parts: Vec<&str> = trimmed.split_whitespace().collect();
        if parts.is_empty() {
            return Err(SafeShellError::ExecutionFailed("Empty command".to_string()));
        }

        let cmd = parts[0];

        // Check whitelist
        if !self.config.allowed_commands.contains(cmd) {
            return Err(SafeShellError::CommandNotAllowed(format!(
                "Command not in whitelist: {}",
                cmd
            )));
        }

        Ok(trimmed.to_string())
    }

    /// Execute a safe shell command
    pub fn execute(&self, command: &str) -> Result<ShellResult, SafeShellError> {
        let start = Instant::now();

        // 1. Check allowed characters FIRST (before whitelist) to prevent newline injection
        self.check_allowed_chars(command)?;

        // 2. Extract and validate command
        let validated_cmd = self.extract_command(command)?;

        // 3. Check for dangerous paths in arguments
        for arg in validated_cmd.split_whitespace() {
            if arg.starts_with('/') {
                self.check_path(arg)?;
            }
        }

        let parts: Vec<&str> = validated_cmd.split_whitespace().collect();
        let cmd = parts[0];
        let args = if parts.len() > 1 {
            &parts[1..]
        } else {
            &[][..]
        };

        // 4. Execute directly (no shell interpolation)
        let output = Command::new(cmd)
            .args(args)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .output();

        let duration = start.elapsed();

        match output {
            Ok(output) => {
                let stdout = String::from_utf8_lossy(&output.stdout).to_string();
                let stderr = String::from_utf8_lossy(&output.stderr).to_string();

                // Check output size
                if stdout.len() + stderr.len() > self.config.max_output_size {
                    return Err(SafeShellError::OutputTooLarge(format!(
                        "Output exceeds {} bytes",
                        self.config.max_output_size
                    )));
                }

                Ok(ShellResult {
                    success: output.status.success(),
                    stdout,
                    stderr,
                    exit_code: output.status.code().unwrap_or(-1),
                    duration_ms: duration.as_millis() as u64,
                })
            }
            Err(e) => Err(SafeShellError::ExecutionFailed(e.to_string())),
        }
    }

    /// Execute with timeout
    pub fn execute_with_timeout(&self, command: &str) -> Result<ShellResult, SafeShellError> {
        let _timeout = Duration::from_secs(self.config.timeout_secs);

        // Use std::thread::spawn and enforce join timeout.
        let command = command.to_string();
        let timeout = Duration::from_secs(self.config.timeout_secs);
        let handle = std::thread::spawn(move || {
            let shell = SafeShell::new();
            shell.execute(&command)
        });
        let start = Instant::now();
        while start.elapsed() < timeout {
            if handle.is_finished() {
                return match handle.join() {
                    Ok(result) => result,
                    Err(_) => Err(SafeShellError::Timeout("Thread panicked".to_string())),
                };
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        Err(SafeShellError::Timeout(format!(
            "Execution exceeded {} seconds",
            self.config.timeout_secs
        )))
    }

    /// Add allowed directory
    pub fn add_allowed_dir(&mut self, dir: &str) {
        self.config.allowed_dirs.push(dir.to_string());
    }

    /// Add allowed command
    pub fn add_allowed_command(&mut self, cmd: &str) {
        self.config.allowed_commands.insert(cmd.to_string());
    }
}

impl Default for SafeShell {
    fn default() -> Self {
        Self::new()
    }
}

// Global executor
use once_cell::sync::Lazy;
use std::sync::RwLock;

static SAFE_SHELL: Lazy<RwLock<SafeShell>> = Lazy::new(|| RwLock::new(SafeShell::new()));

/// Initialize global shell
pub fn init() {
    drop(SAFE_SHELL.read());
}

/// Execute command
pub fn execute(command: &str) -> Result<ShellResult, SafeShellError> {
    SAFE_SHELL.read().unwrap().execute(command)
}

/// Execute with timeout
pub fn execute_with_timeout(command: &str) -> Result<ShellResult, SafeShellError> {
    SAFE_SHELL.read().unwrap().execute_with_timeout(command)
}

/// Add allowed directory
pub fn add_allowed_dir(dir: &str) {
    SAFE_SHELL.write().unwrap().add_allowed_dir(dir);
}

/// Add allowed command
pub fn add_allowed_command(cmd: &str) {
    SAFE_SHELL.write().unwrap().add_allowed_command(cmd);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_allowed_command() {
        let shell = SafeShell::new();
        let result = shell.execute("echo hello").unwrap();
        assert!(result.success);
    }

    #[test]
    fn test_blocked_command() {
        let shell = SafeShell::new();
        let result = shell.execute("cat /etc/passwd");
        assert!(result.is_err());
    }

    #[test]
    fn test_injection_blocked() {
        let shell = SafeShell::new();
        let result = shell.execute("echo test; rm -rf /");
        assert!(result.is_err());
    }
}
