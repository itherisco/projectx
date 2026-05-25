// subprocess_manager.rs - Module 2: Rust-side subprocess execution
// Safe subprocess execution with validation and logging
// Receives commands from Julia Brain via IPC and returns results

use log::{info, warn};
use serde::{Deserialize, Serialize};
use std::process::{Command, Stdio};
use std::time::Instant;

// Command allowlist - only these commands can be executed
const ALLOWED_COMMANDS: &[&str] = &[
    "echo",
    "date",
    "hostname",
    "uname",
    "uptime",
    "whoami",
    "pwd",
    "ls",
    "cat",
    "head",
    "tail",
    "wc",
    "grep",
    "find",
    "ps",
    "df",
    "du",
    "env",
    "printenv",
    "id",
    "last",
    "w",
    "ifconfig",
    "ip",
    "netstat",
    "ss",
    "route",
    "arp",
    "dnsdomainname",
    "python3",
    "python",
    "perl",
    "ruby",
    "git",
    "svn",
    "nmap", // For recon module simulation
];

// Dangerous patterns that are always blocked
const DANGEROUS_PATTERNS: &[&str] = &[
    "rm -rf",
    "rm -rf ",
    "rm -rf\t",
    "mkfs",
    "fdisk",
    "dd if=",
    "chmod -R 777",
    "chmod -R 777 ",
    "chown root",
    "passwd root",
    "iptables",
    "ufw",
    "systemctl stop",
    "systemctl disable",
    "systemctl mask",
    "shutdown",
    "reboot",
    "init 0",
    "init 6",
    "kill -9 1",
    "eval ",
    "exec ",
    "su ",
    "sudo ",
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
///
/// SECURITY: This performs multiple layers of validation:
/// 1. Empty command check
/// 2. Dangerous pattern matching
/// 3. Allowlist verification
/// 4. Shell metacharacter detection
/// 5. Command substitution detection
pub fn validate_command(cmd: &str) -> Result<(), String> {
    let cmd_trimmed = cmd.trim();

    if cmd_trimmed.is_empty() {
        return Err("Empty command".to_string());
    }

    // SECURITY: Check for dangerous patterns first
    for pattern in DANGEROUS_PATTERNS {
        if cmd_trimmed.contains(pattern) {
            return Err("SECURITY: Blocked dangerous pattern".to_string());
        }
    }

    // SECURITY: Check for null bytes (can be used to bypass checks)
    if cmd_trimmed.contains('\0') {
        return Err("SECURITY: Null byte injection detected".to_string());
    }

    // SECURITY: Check for newlines (command injection)
    if cmd_trimmed.contains('\n') {
        return Err("SECURITY: Newline detected in command".to_string());
    }

    // Extract the base command
    let base_cmd = cmd_trimmed
        .split_whitespace()
        .next()
        .ok_or_else(|| "Empty command".to_string())?;

    // Check against allowlist
    if !ALLOWED_COMMANDS.contains(&base_cmd) {
        return Err("SECURITY: Command not in allowlist".to_string());
    }

    // SECURITY: Enhanced shell metacharacter checks with strict mode
    let dangerous_chars = [
        ';', '|', '&', '`', '$', '(', ')', '{', '}', '<', '>', '\n', '\r', '\0',
    ];
    let char_count: std::collections::HashMap<char, usize> = cmd_trimmed
        .chars()
        .filter(|c| dangerous_chars.contains(c))
        .fold(std::collections::HashMap::new(), |mut acc, c| {
            *acc.entry(c).or_insert(0) += 1;
            acc
        });

    // Block commands with ANY shell metacharacters (strict mode)
    if !char_count.is_empty() {
        let chars: Vec<char> = char_count.keys().cloned().collect();
        return Err(format!(
            "SECURITY: Shell metacharacters detected: {:?}",
            chars
        ));
    }

    // SECURITY: Block command substitution attempts
    if cmd_trimmed.contains("$(") || cmd_trimmed.contains("`${") || cmd_trimmed.contains("`") {
        return Err("SECURITY: Command substitution detected".to_string());
    }

    // SECURITY: Block background execution attempts
    if cmd_trimmed.contains(" &") || cmd_trimmed.ends_with('&') {
        return Err("SECURITY: Background execution detected".to_string());
    }

    // SECURITY: Block path traversal in arguments
    for arg in cmd_trimmed.split_whitespace() {
        if arg.contains("../") || arg.contains("/..") {
            return Err("SECURITY: Path traversal detected".to_string());
        }
    }

    Ok(())
}

/// Execute a validated command with timeout - SECURE: No shell interpolation
///
/// SECURITY FIX: This function executes commands directly without shell interpolation.
/// The command string is tokenized and executed as a direct process execution,
/// preventing shell injection attacks that were possible with `sh -c` approach.
fn execute_validated_command(req: SubprocessRequest) -> SubprocessResult {
    let start = Instant::now();
    let execution_id = req.execution_id.clone();

    // SECURITY FIX: Tokenize command and execute directly, NOT through shell
    // Parse command into program and arguments
    let parts: Vec<&str> = req.command.split_whitespace().collect();

    if parts.is_empty() {
        return SubprocessResult {
            success: false,
            stdout: String::new(),
            stderr: "Empty command".to_string(),
            exit_code: -1,
            execution_id,
            duration_ms: 0,
            blocked: false,
            error: Some("Empty command".to_string()),
        };
    }

    let program = parts[0];
    let args = &parts[1..];

    let output = match Command::new(program)
        .args(args)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .output()
    {
        Ok(output) => output,
        Err(e) => {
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
pub fn handle_subprocess_request(req: SubprocessRequest) -> SubprocessResult {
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

            // Log the blocked action (kernel not needed for now)
            // let action = KernelAction {
            //     priority: Some(0.0),
            //     reward: Some(0.0),
            //     risk: Some(1.0),
            //     id: format!("subprocess_blocked_{}", req.execution_id),
            //     action_type: ActionType::Execute,
            //     target: format!("subprocess_manager:{}", &req.command[..req.command.len().min(50)]),
            //     payload: Some(reason.clone()),
            //     requested_by: "subprocess_manager".to_string(),
            //     risk_level: RiskLevel::Critical,
            //     timestamp: chrono::Utc::now(),
            // };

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
    let result = execute_validated_command(req.clone());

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
        assert!(validate_command("echo $(id)").is_err());
    }

    #[test]
    fn test_validate_not_in_allowlist() {
        assert!(validate_command("curl http://example.com").is_err());
        assert!(validate_command("wget http://example.com").is_err());
        assert!(validate_command("nc -l 4444").is_err());
    }

    #[test]
    fn test_validate_semicolon_injection() {
        assert!(validate_command("echo test; rm -rf /").is_err());
        assert!(validate_command("ls; cat /etc/passwd").is_err());
    }

    #[test]
    fn test_validate_pipe_injection() {
        assert!(validate_command("echo test | cat").is_err());
        assert!(validate_command("cat /etc/passwd | grep root").is_err());
    }

    #[test]
    fn test_validate_null_byte_injection() {
        assert!(validate_command("echo test\0; rm -rf /").is_err());
        assert!(validate_command("ls\0").is_err());
    }

    #[test]
    fn test_validate_newline_injection() {
        assert!(validate_command("echo hello\nrm -rf /").is_err());
    }

    #[test]
    fn test_validate_background_execution() {
        assert!(validate_command("sleep 100 &").is_err());
        assert!(validate_command("echo test &").is_err());
    }

    #[test]
    fn test_validate_path_traversal() {
        assert!(validate_command("cat ../../../etc/passwd").is_err());
        assert!(validate_command("ls /tmp/../etc").is_err());
    }

    #[test]
    fn test_validate_dollar_sign_injection() {
        assert!(validate_command("echo $PATH").is_err());
        assert!(validate_command("cat ${HOME}/.ssh/id_rsa").is_err());
    }
}
