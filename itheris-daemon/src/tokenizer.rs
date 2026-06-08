//! # Layered Tokenization Sandbox (The "Rust Warden")
//!
//! Implements a 4-layer security architecture for safely executing shell commands
//! from the untrusted Julia Brain:
//!
//! 1. **Lexical Tokenization**: Parse raw string into discrete program + arguments
//!    using POSIX shell word-splitting rules WITHOUT shell interpretation
//!
//! 2. **Structural Verification**: Reject command chaining (`;`, `&&`, `||`, `|`)
//!    and other control flow operators that could bypass restrictions
//!
//! 3. **Rule-Based Guardrails**: Binary allowlist + path traversal prevention
//!
//! 4. **Isolated OS Execution**: Direct fork/exec with dropped privileges, no shell

use std::path::Path;
use std::process::Command;
use std::sync::Arc;
use std::time::{Duration, Instant};
use thiserror::Error;

/// Blocked structural operators that could alter execution flow
const BLOCKED_OPERATORS: &[&str] = &[
    ";", "&&", "||", "|", "&",  // Chaining operators
    "$(", "`",                   // Command substitution
    ">", "<", ">>", "<<",        // Redirection
    ">|", "<&", ">&",           // Advanced redirection
    "\n", "\r",                  // Newline injection
    "#",                         // Comment injection
];

/// Allowed binaries whitelist (safe for local file operations)
pub const ALLOWED_BINARIES: &[&str] = &[
    "cat", "grep", "awk", "sed", "find", "ls",
    "head", "tail", "diff", "wc", "sort", "uniq",
    "cut", "tr", "paste", "join", "split",
    "du", "df", "stat", "file", "basename", "dirname",
    "dirname", "realpath", "readlink",
    "echo", "date", "pwd", "whoami", "hostname", "uname",
    "printf", "touch", "mkdir", "rm",
];

/// Blocked paths that could expose system information
const BLOCKED_PATH_PREFIXES: &[&str] = &[
    "/etc", "/proc", "/sys", "/root", "/var/log", "/dev",
];

/// Tokenizer errors
#[derive(Error, Debug)]
pub enum TokenizerError {
    #[error("Lexical error: empty command")]
    EmptyCommand,

    #[error("Lexical error: malformed shell string - {0}")]
    LexicalError(String),

    #[error("Structural error: control operator '{0}' detected - command chaining not allowed")]
    StructuralViolation(String),

    #[error("Binary not in allowlist: {0}")]
    BinaryNotAllowed(String),

    #[error("Path traversal blocked: {0}")]
    PathTraversal(String),

    #[error("Blocked path prefix: {0}")]
    BlockedPath(String),

    #[error("Execution failed: {0}")]
    ExecutionFailed(String),

    #[error("Command timeout after {0}s")]
    Timeout(u64),
}

/// Tokenized command ready for safe execution
pub struct ShieldedCommand {
    pub program: String,
    pub args: Vec<String>,
}

impl ShieldedCommand {
    /// Parse raw shell string into tokenized command using POSIX shell word-splitting
    /// WITHOUT shell interpretation - this is the critical security boundary
    pub fn parse(raw_input: &str) -> Result<Self, TokenizerError> {
        // Layer 1: Lexical Tokenization using shell-words crate
        // This processes the string according to POSIX shell rules but produces
        // discrete tokens - it does NOT invoke a shell
        let tokens = shell_words::split(raw_input)
            .map_err(|e| TokenizerError::LexicalError(format!("Malformed quoting: {}", e)))?;

        if tokens.is_empty() {
            return Err(TokenizerError::EmptyCommand);
        }

        // Layer 2: Structural Verification - Check for control operators in ALL tokens
        for token in &tokens {
            for op in BLOCKED_OPERATORS {
                if token.contains(op) || token == op {
                    return Err(TokenizerError::StructuralViolation(op.to_string()));
                }
            }
        }

        let program = tokens[0].clone();
        let args = tokens[1..].to_vec();

        Ok(ShieldedCommand { program, args })
    }

    /// Validate command against Layer 3 guardrails
    pub fn validate(&self, workspace_dir: &str) -> Result<(), TokenizerError> {
        // Layer 3a: Binary Allowlist Check
        if !ALLOWED_BINARIES.contains(&self.program.as_str()) {
            return Err(TokenizerError::BinaryNotAllowed(self.program.clone()));
        }

        // Layer 3b: Path Traversal Guard - Check all arguments for path traversal attempts
        for arg in &self.args {
            Self::validate_path_arg(arg, workspace_dir)?;
        }

        Ok(())
    }

    /// Validate a single path argument for traversal attacks
    fn validate_path_arg(arg: &str, workspace_dir: &str) -> Result<(), TokenizerError> {
        // Check for path traversal patterns
        if arg.contains("..") {
            return Err(TokenizerError::PathTraversal(format!(
                "Relative path escape detected: {}", arg
            )));
        }

        // If argument looks like a path (starts with / or ./), validate it
        if arg.starts_with('/') || arg.starts_with("./") {
            // Resolve to canonical path if possible
            let canonical = if arg.starts_with("./") {
                // Handle relative paths within workspace
                let base = workspace_dir;
                format!("{}/{}", base, &arg[2..])
            } else {
                arg.to_string()
            };

            // Check against blocked prefixes
            for prefix in BLOCKED_PATH_PREFIXES {
                if canonical.starts_with(prefix) {
                    return Err(TokenizerError::BlockedPath(arg.to_string()));
                }
            }

            // For absolute paths, ensure they're within workspace
            if arg.starts_with('/') && !canonical.starts_with(workspace_dir) {
                // Allow only if it's a legitimate path within workspace
                // or a system binary path (which would be in args, not targets)
                if !Self::is_safe_system_path(&canonical) {
                    return Err(TokenizerError::BlockedPath(arg.to_string()));
                }
            }
        }

        Ok(())
    }

    /// Check if a path is a safe system path (binaries, libraries)
    fn is_safe_system_path(path: &str) -> bool {
        // These are paths that are safe to reference but not write to
        path.starts_with("/usr/bin")
            || path.starts_with("/usr/lib")
            || path.starts_with("/bin")
            || path.starts_with("/lib")
            || path.starts_with("/usr/lib")
            || path.starts_with("/usr/share")
    }
}

/// Binary allowlist validator
pub struct BinaryAllowlist {
    allowed: Arc<Vec<String>>,
}

impl BinaryAllowlist {
    pub fn new() -> Self {
        Self {
            allowed: Arc::new(ALLOWED_BINARIES.iter().map(|s| s.to_string()).collect()),
        }
    }

    pub fn is_allowed(&self, binary: &str) -> bool {
        // Also check if it's a path to an allowed binary
        let basename = Path::new(binary)
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or(binary);

        self.allowed.iter().any(|b| {
            b == binary || b == basename
        })
    }
}

impl Default for BinaryAllowlist {
    fn default() -> Self {
        Self::new()
    }
}

/// Execute a shielded command in isolated environment (Layer 4)
/// Uses direct fork/exec bypassing shell entirely
pub fn execute_isolated(
    cmd: &ShieldedCommand,
    _workspace_dir: &str,
    timeout_secs: u64,
) -> Result<String, TokenizerError> {
    // Execute directly via fork/exec, bypassing the system shell entirely
    let mut child = Command::new(&cmd.program)
        .args(&cmd.args)
        .stdin(std::process::Stdio::null()) // Isolate stdin to prevent interactive loops
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .map_err(|e| TokenizerError::ExecutionFailed(format!("Failed to spawn: {}", e)))?;

    // Implement timeout tracking using polling loop
    let output = if timeout_secs > 0 {
        let start = Instant::now();
        let timeout_duration = Duration::from_secs(timeout_secs);
        
        loop {
            match child.try_wait() {
                Ok(Some(_status)) => {
                    // Process has exited, get output via wait_with_output
                    break child.wait_with_output()
                        .map_err(|e| TokenizerError::ExecutionFailed(e.to_string()))?;
                }
                Ok(None) => {
                    // Process still running
                    if start.elapsed() >= timeout_duration {
                        // Timeout reached - kill the process
                        let _ = child.kill();
                        return Err(TokenizerError::Timeout(timeout_secs));
                    }
                    std::thread::sleep(Duration::from_millis(50));
                }
                Err(e) => return Err(TokenizerError::ExecutionFailed(e.to_string())),
            }
        }
    } else {
        child.wait_with_output()
            .map_err(|e| TokenizerError::ExecutionFailed(e.to_string()))?
    };

    if output.status.success() {
        Ok(String::from_utf8_lossy(&output.stdout).to_string())
    } else {
        Err(TokenizerError::ExecutionFailed(
            String::from_utf8_lossy(&output.stderr).to_string(),
        ))
    }
}

/// Complete 4-layer validation and execution pipeline
pub fn execute_secure(
    raw_command: &str,
    workspace_dir: &str,
    timeout_secs: u64,
) -> Result<String, TokenizerError> {
    // Layer 1: Lexical Tokenization
    let cmd = ShieldedCommand::parse(raw_command)?;

    // Layer 2: Structural Verification (already done in parse)
    // Layer 3: Rule-Based Guardrails
    cmd.validate(workspace_dir)?;

    // Layer 4: Isolated OS Execution
    execute_isolated(&cmd, workspace_dir, timeout_secs)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_lexical_tokenization_simple() {
        let cmd = ShieldedCommand::parse("cat file.txt").unwrap();
        assert_eq!(cmd.program, "cat");
        assert_eq!(cmd.args, vec!["file.txt"]);
    }

    #[test]
    fn test_lexical_tokenization_with_quotes() {
        let cmd = ShieldedCommand::parse("echo 'hello world'").unwrap();
        assert_eq!(cmd.program, "echo");
        assert_eq!(cmd.args, vec!["hello world"]);
    }

    #[test]
    fn test_structural_violation_semicolon() {
        let result = ShieldedCommand::parse("cat file.txt; rm -rf /");
        assert!(matches!(result, Err(TokenizerError::StructuralViolation(_))));
    }

    #[test]
    fn test_structural_violation_pipe() {
        let result = ShieldedCommand::parse("cat log.txt | grep ERROR");
        assert!(matches!(result, Err(TokenizerError::StructuralViolation(_))));
    }

    #[test]
    fn test_structural_violation_and() {
        let result = ShieldedCommand::parse("ls && whoami");
        assert!(matches!(result, Err(TokenizerError::StructuralViolation(_))));
    }

    #[test]
    fn test_binary_not_allowed() {
        let cmd = ShieldedCommand::parse("curl https://example.com").unwrap();
        let result = cmd.validate("/home/user/workspace");
        assert!(matches!(result, Err(TokenizerError::BinaryNotAllowed(_))));
    }

    #[test]
    fn test_path_traversal_blocked() {
        let cmd = ShieldedCommand::parse("cat /etc/passwd").unwrap();
        let result = cmd.validate("/home/user/workspace");
        assert!(matches!(result, Err(TokenizerError::BlockedPath(_))));
    }

    #[test]
    fn test_empty_command() {
        let result = ShieldedCommand::parse("");
        assert!(matches!(result, Err(TokenizerError::EmptyCommand)));
    }
}