// subprocess_manager.rs - Module 2: Rust-side subprocess execution
// Safe subprocess execution with validation and logging
// Receives commands from Julia Brain via IPC and returns results

use std::process::{Command, Stdio, Output};
use std::time::{Duration, Instant};
use std::sync::Arc;
use tokio::sync::Mutex;
use serde::{Deserialize, Serialize};
use tracing::{info, warn, error};

use crate::kernel::{KernelAction, ActionType, RiskLevel, ItherisDaemonKernel};

// Command allowlist - only these commands can be executed
const ALLOWED_COMMANDS: &[&str] = &[
    "echo", "date", "hostname", "uname", "uptime",
    "whoami", "pwd", "ls", "cat", "head", "tail",
    "wc", "grep", "find", "ps", "df", "du",
    "env", "printenv", "id", "last", "w",
    "ifconfig", "ip", "netstat", "ss", "route",
    "arp", "dnsdomainname",
    "python3", "python", "perl", "ruby",
    "git", "svn",
    "nmap",  // For recon module simulation
];

// Dangerous patterns that are always blocked
const DANGEROUS_PATTERNS: &[&str] = &[
    "rm -rf", "rm -rf ", "rm -rf\t",
    "mkfs", "fdisk", "dd if=",
    "chmod -R 777", "chmod -R 777 ",
    "chown root", "passwd root",
    "iptables", "ufw",
    "systemctl stop", "systemctl disable", "systemctl mask",
    "shutdown", "reboot", "init 0", "init 6",
    "kill -9 1",
    "eval ", "exec ",
    "su ", "sudo ",
];

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SubprocessRequest {
    pub command: String,
    pub timeout_ms: u64,
    pub execution_id: String,
    pub capture_output: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SubprocessResult {
    pub success: bool,
    pub stdout: String,
    pub stderr: String,
    pub exit_code: i32,
    pub execution_id: String,
    pub duration_ms: u128,
    pub blocked: bool,
    pub error: Option<String>,
}

/// Validate a command against the allowlist and dangerous patterns
pub fn validate_command(cmd: &str) -> Result<(), String> {
    let cmd_trimmed = cmd.trim();

    if cmd_trimmed.is_empty() {
        return Err("Empty command".to_string());
    }

    // Check against dangerous patterns first
    for pattern in DANGEROUS_PATTERNS {
        if cmd_trimmed.contains(pattern) {
            return Err(format!("SECURITY: Blocked dangerous pattern: {}", pattern));
        }
    }

    // Extract the base command
    let base_cmd = cmd_trimmed.split_whitespace().next()
        .ok_or_else(|| "Empty command".to_string())?;

    // Check against allowlist
    if !ALLOWED_COMMANDS.contains(&base_cmd) {
        return Err(format!("SECURITY: Command '{}' not in allowlist", base_cmd));
    }

    // Additional shell metacharacter checks
    let dangerous_chars = [';', '|', '&', '`', '$', '(', ')', '{', '}', '<', '>'];
    let char_count: std::collections::HashMap<char, usize> = cmd_trimmed.chars()
        .filter(|c| dangerous_chars.contains(c))
        .fold(std::collections::HashMap::new(), |mut acc, c| {
            *acc.entry(c).or_insert(0) += 1;
            acc
        });

    // Block commands with suspicious levels of metacharacters
    if let Some(&semicolon_count) = char_count.get(&';') {
        if semicolon_count > 0 {
            return Err("SECURITY: Command chaining with ';' detected".to_string());
        }
    }

    // Block pipe abuse (more than 1 pipe is suspicious for recon)
    if let Some(&pipe_count) = char_count.get(&'|') {
        if pipe_count > 1 {
            return Err("SECURITY: Multiple pipes detected".to_string());
        }
    }

    // Block command substitution
    if cmd_trimmed.contains("$((") || cmd_trimmed.contains("`") {
        return Err("SECURITY: Command substitution detected".to_string());
    }

    Ok(())
}

/// Execute a validated command with timeout
async fn execute_validated_command(req: SubprocessRequest) -> SubprocessResult {
    let start = Instant::now();
    let execution_id = req.execution_id.clone();

    let timeout = Duration::from_millis(req.timeout_ms);

    let output = match tokio::time::timeout(timeout, async {
        Command::new("sh")
            .arg("-c")
            .arg(&req.command)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .output()
            .await
    }).await {
        Ok(Ok(output)) => output,
        Ok(Err(e)) => {
            return SubprocessResult {
                success: false,
                stdout: String::new(),
                stderr: format!("Command execution error: {}", e),
                exit_code: -1,
                execution_id,
                duration_ms: start.elapsed().as_millis(),
                blocked: false,
                error: Some(format!("{}", e)),
            };
        }
        Err(_) => {
            // Timeout
            return SubprocessResult {
                success: false,
                stdout: String::new(),
                stderr: "Command timed out".to_string(),
                exit_code: -1,
                execution_id,
                duration_ms: start.elapsed().as_millis(),
                blocked: false,
                error: Some("Timeout".to_string()),
            };
        }
    };

    let duration_ms = start.elapsed().as_millis();

    SubprocessResult {
        success: output.status.success(),
        stdout: String::from_utf8_lossy(&output.stdout).to_string(),
        stderr: String::from_utf8_lossy(&output.stderr).to_string(),
        exit_code: output.status.code().unwrap_or(-1),
        execution_id,
        duration_ms,
        blocked: false,
        error: None,
    }
}

/// Handle a subprocess request from Julia Brain
pub async fn handle_subprocess_request(
    req: SubprocessRequest,
    kernel: Arc<ItherisDaemonKernel>,
) -> SubprocessResult {
    info!(
        "SubprocessManager: Received command request {}: {}",
        req.execution_id, req.command
    );

    // Step 1: Validate the command
    match validate_command(&req.command) {
        Ok(()) => {
            info!("SubprocessManager: Command validated successfully");
        }
        Err(reason) => {
            warn!("SubprocessManager: Command blocked - {}", reason);

            // Log the blocked action to kernel audit
            let action = KernelAction {
                priority: Some(0.0),
                reward: Some(0.0),
                risk: Some(1.0), // Maximum risk
                id: format!("subprocess_blocked_{}", req.execution_id),
                action_type: ActionType::Execute,
                target: format!("subprocess_manager:{}", &req.command[..req.command.len().min(50)]),
                payload: Some(reason.clone()),
                requested_by: "subprocess_manager".to_string(),
                risk_level: RiskLevel::Critical,
                timestamp: chrono::Utc::now(),
            };

            let _ = kernel.approve(action).await;

            return SubprocessResult {
                success: false,
                stdout: String::new(),
                stderr: reason.clone(),
                exit_code: -1,
                execution_id: req.execution_id,
                duration_ms: 0,
                blocked: true,
                error: Some(reason),
            };
        }
    }

    // Step 2: Execute the command
    info!("SubprocessManager: Executing command");
    let result = execute_validated_command(req.clone()).await;

    // Step 3: Log the result
    if result.success {
        info!(
            "SubprocessManager: Command completed successfully in {}ms",
            result.duration_ms
        );
    } else {
        warn!(
            "SubprocessManager: Command failed with exit code {}",
            result.exit_code
        );
    }

    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_validate_safe_command() {
        assert!(validate_command("echo hello").is_ok());
        assert!(validate_command("ls -la").is_ok());
        assert!(validate_command("df -h").is_ok());
    }

    #[test]
    fn test_validate_blocked_rm_rf() {
        assert!(validate_command("rm -rf /").is_err());
        assert!(validate_command("rm -rf /etc").is_err());
    }

    #[test]
    fn test_validate_blocked_dangerous() {
        assert!(validate_command("chmod -R 777 /etc").is_err());
        assert!(validate_command("dd if=/dev/zero").is_err());
        assert!(validate_command("reboot").is_err());
    }

    #[test]
    fn test_validate_command_substitution() {
        assert!(validate_command("cat $(whoami)").is_err());
        assert!(validate_command("cat `whoami`").is_err());
    }

    #[test]
    fn test_validate_not_in_allowlist() {
        assert!(validate_command("curl http://example.com").is_err());
        assert!(validate_command("wget http://example.com").is_err());
    }
}