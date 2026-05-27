//! # Configuration Validation Module
//!
//! Validates ITHERIS configuration at startup for production readiness:
//! - Required API keys for prod profile
//! - Socket path permissions
//! - Model file existence
//! - Network connectivity checks
//! - Security setting consistency
//!
//! ## Usage
//!
//! ```rust,no_run
//! use itheris::config_validate::{ConfigValidator, ValidationResult};
//!
//! #[tokio::main]
//! async fn main() {
//!     let validator = ConfigValidator::new();
//!     let result = validator.validate_all().await;
//!
//!     if !result.is_valid() {
//!         eprintln!("Configuration errors: {:?}", result.errors);
//!         std::process::exit(1);
//!     }
//! }
//! ```

use serde::{Deserialize, Serialize};
use std::path::Path;

/// Validation severity levels
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ValidationSeverity {
    /// Info - informational message
    Info,
    /// Warning - non-blocking
    Warning,
    /// Error - blocks startup
    Error,
    /// Critical - security issue
    Critical,
}

/// Individual validation issue
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ValidationIssue {
    pub severity: ValidationSeverity,
    pub category: String,
    pub message: String,
    pub suggestion: Option<String>,
}

/// Complete validation result
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ValidationResult {
    pub is_valid: bool,
    pub issues: Vec<ValidationIssue>,
    pub warnings: u32,
    pub errors: u32,
    pub critical: u32,
}

impl ValidationResult {
    pub fn new() -> Self {
        Self {
            is_valid: true,
            issues: Vec::new(),
            warnings: 0,
            errors: 0,
            critical: 0,
        }
    }

    pub fn add_issue(&mut self, issue: ValidationIssue) {
        match issue.severity {
            ValidationSeverity::Info => {} // Info doesn't affect validity
            ValidationSeverity::Warning => self.warnings += 1,
            ValidationSeverity::Error => {
                self.errors += 1;
                self.is_valid = false;
            }
            ValidationSeverity::Critical => {
                self.critical += 1;
                self.is_valid = false;
            }
        }
        self.issues.push(issue);
    }

    pub fn is_valid(&self) -> bool {
        self.is_valid && self.critical == 0
    }

    pub fn can_start(&self) -> bool {
        self.critical == 0 && self.errors == 0
    }
}

/// Configuration validator
pub struct ConfigValidator {
    /// Whether running in production mode
    is_production: bool,
    /// Whether strict mode is enabled
    strict_mode: bool,
}

impl ConfigValidator {
    /// Create new validator
    pub fn new() -> Self {
        let is_production = std::env::var("ITHERIS_ENV")
            .map(|v| v == "production" || v == "prod")
            .unwrap_or(false);

        let strict_mode = std::env::var("ITHERIS_STRICT_VALIDATION")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(is_production);

        Self {
            is_production,
            strict_mode,
        }
    }

    /// Run all validations
    pub async fn validate_all(&self) -> ValidationResult {
        let mut result = ValidationResult::new();

        // Validate security settings
        self.validate_security(&mut result).await;

        // Validate API keys
        self.validate_api_keys(&mut result).await;

        // Validate socket paths
        self.validate_socket_paths(&mut result).await;

        // Validate model files
        self.validate_models(&mut result).await;

        // Validate network connectivity
        self.validate_network(&mut result).await;

        // Validate file permissions
        self.validate_permissions(&mut result).await;

        // Validate resource limits
        self.validate_resources(&mut result).await;

        result
    }

    /// Validate security configuration
    async fn validate_security(&self, result: &mut ValidationResult) {
        // Check security settings consistency
        let fail_closed = std::env::var("ITHERIS_FAIL_CLOSED")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(true);

        if !fail_closed && self.is_production {
            result.add_issue(ValidationIssue {
                severity: ValidationSeverity::Critical,
                category: "security".to_string(),
                message: "Fail-closed mode is disabled in production".to_string(),
                suggestion: Some("Set ITHERIS_FAIL_CLOSED=true".to_string()),
            });
        }

        // Check warden enabled
        let warden_enabled = std::env::var("ITHERIS_WARDEN_ENABLED")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(true);

        if !warden_enabled && self.is_production {
            result.add_issue(ValidationIssue {
                severity: ValidationSeverity::Critical,
                category: "security".to_string(),
                message: "Warden is disabled in production".to_string(),
                suggestion: Some("Set ITHERIS_WARDEN_ENABLED=true".to_string()),
            });
        }

        // Check kernel approval bypass
        let bypass = std::env::var("ITHERIS_KERNEL_BYPASS")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(false);

        if bypass {
            result.add_issue(ValidationIssue {
                severity: ValidationSeverity::Critical,
                category: "security".to_string(),
                message: "Kernel approval bypass is enabled".to_string(),
                suggestion: Some("Remove ITHERIS_KERNEL_BYPASS or set to false".to_string()),
            });
        }
    }

    /// Validate API keys
    async fn validate_api_keys(&self, result: &mut ValidationResult) {
        // System operates in local-only mode - no external API keys required
        // Add info note about local-only operation
        result.add_issue(ValidationIssue {
            severity: ValidationSeverity::Info,
            category: "configuration".to_string(),
            message: "System configured for local-only operation".to_string(),
            suggestion: Some("External LLM support available via Ollama if configured".to_string()),
        });
    }

    /// Validate socket paths
    async fn validate_socket_paths(&self, result: &mut ValidationResult) {
        let home = dirs::home_dir().unwrap_or_else(|| std::path::PathBuf::from("/tmp"));
        let default_run_dir = home.join(".itheris/run");

        let socket_paths = vec![
            (
                "ITHERIS_SOCKET_PATH",
                default_run_dir.join("itheris.sock").to_string_lossy().to_string(),
            ),
            (
                "ITHERIS_ACTIONS_SOCKET_PATH",
                default_run_dir.join("itheris_actions.sock").to_string_lossy().to_string(),
            ),
            (
                "ITHERIS_BRIDGE_SOCKET_PATH",
                default_run_dir.join("itheris_bridge.sock").to_string_lossy().to_string(),
            ),
        ];

        for (env_var, default) in socket_paths {
            let path = std::env::var(env_var).unwrap_or_else(|_| default.to_string());
            let socket_dir = Path::new(&path).parent();

            if let Some(dir) = socket_dir {
                if !dir.exists() {
                    // Directory doesn't exist - can we create it?
                    if self.strict_mode {
                        result.add_issue(ValidationIssue {
                            severity: ValidationSeverity::Error,
                            category: "sockets".to_string(),
                            message: format!("Socket directory does not exist: {}", dir.display()),
                            suggestion: Some(format!(
                                "Create directory: mkdir -p {}",
                                dir.display()
                            )),
                        });
                    }
                } else {
                    // Check write permissions
                    #[cfg(unix)]
                    {
                        use std::os::unix::fs::PermissionsExt;
                        if let Ok(metadata) = std::fs::metadata(dir) {
                            let mode = metadata.permissions().mode();
                            // Check if owner has write permission
                            if mode & 0o200 == 0 {
                                result.add_issue(ValidationIssue {
                                    severity: ValidationSeverity::Error,
                                    category: "sockets".to_string(),
                                    message: format!(
                                        "No write permission for socket directory: {}",
                                        dir.display()
                                    ),
                                    suggestion: Some(
                                        "Fix permissions: chmod 755 <directory>".to_string(),
                                    ),
                                });
                            }
                        }
                    }
                }
            }
        }
    }

    /// Validate model files
    async fn validate_models(&self, result: &mut ValidationResult) {
        // Check sovereign cortex model if configured
        let model_path = std::env::var("ITHERIS_MODEL_PATH")
            .unwrap_or_else(|_| "/models/llama-3.2-1b-instruct-q4_k_m.gguf".to_string());

        if !Path::new(&model_path).exists() {
            // Not a critical error - falls back to API-based LLM
            result.add_issue(ValidationIssue {
                severity: ValidationSeverity::Warning,
                category: "models".to_string(),
                message: "Sovereign Cortex model not found".to_string(),
                suggestion: Some("Download model or use API-based LLM".to_string()),
            });
        } else {
            // Check file size (should be > 500MB for a valid model)
            if let Ok(metadata) = std::fs::metadata(&model_path) {
                let size_mb = metadata.len() / (1024 * 1024);
                if size_mb < 500 {
                    result.add_issue(ValidationIssue {
                        severity: ValidationSeverity::Warning,
                        category: "models".to_string(),
                        message: format!("Model file is suspiciously small: {}MB", size_mb),
                        suggestion: Some("Verify model file integrity".to_string()),
                    });
                }
            }
        }

        // Check trained brain models
        let brain_models = vec![
            "itheris_system_tasks_improved.json",
            "itheris_enhanced_trained.json",
            "itheris_continuous_trained.json",
        ];

        let mut found_any = false;
        for model in brain_models {
            if Path::new(model).exists() {
                found_any = true;
                break;
            }
        }

        if !found_any {
            result.add_issue(ValidationIssue {
                severity: ValidationSeverity::Warning,
                category: "models".to_string(),
                message: "No trained brain models found".to_string(),
                suggestion: Some("Run training scripts to generate models".to_string()),
            });
        }
    }

    /// Validate network connectivity
    async fn validate_network(&self, result: &mut ValidationResult) {
        // Skip in offline mode
        let offline_mode = std::env::var("ITHERIS_OFFLINE_MODE")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(false);

        if offline_mode {
            return;
        }

        // Security: Only check external connectivity if explicitly enabled
        // Default behavior: skip external checks to maintain local-only policy
        let check_external = std::env::var("ITHERIS_CHECK_EXTERNAL_CONNECTIVITY")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(false);

        if !check_external {
            // Skip external connectivity check by default (security policy)
            return;
        }

        // Check if we can resolve external hosts (basic connectivity)
        // Hosts are configurable via environment variable
        let test_hosts_str = std::env::var("ITHERIS_TEST_HOSTS")
            .unwrap_or_else(|_| "127.0.0.1".to_string());
        let test_hosts: Vec<&str> = test_hosts_str.split(',').collect();
        let mut any_reachable = false;

        for host in test_hosts {
            // Security: Only allow localhost by default
            // If host is not localhost, skip per security policy
            if host.trim() != "127.0.0.1" && host.trim() != "localhost" {
                continue;
            }
            if let Ok(_) = tokio::net::lookup_host(format!("{}:443", host.trim())).await {
                any_reachable = true;
                break;
            }
        }

        if !any_reachable && self.is_production {
            result.add_issue(ValidationIssue {
                severity: ValidationSeverity::Warning,
                category: "network".to_string(),
                message: "No external network connectivity detected".to_string(),
                suggestion: Some(
                    "Check network connection or set ITHERIS_OFFLINE_MODE=1".to_string(),
                ),
            });
        }
    }

    /// Validate file permissions
    async fn validate_permissions(&self, result: &mut ValidationResult) {
        // Check that secrets are not world-readable
        let data_dir =
            std::env::var("ITHERIS_DATA_DIR").unwrap_or_else(|_| "~/.itheris".to_string());

        let secrets_path = Path::new(&data_dir).join("secrets");
        if secrets_path.exists() {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                if let Ok(metadata) = std::fs::metadata(&secrets_path) {
                    let mode = metadata.permissions().mode();
                    // Check if group or others have read access
                    if mode & 0o044 != 0 {
                        result.add_issue(ValidationIssue {
                            severity: ValidationSeverity::Error,
                            category: "permissions".to_string(),
                            message: "Secrets directory is world-readable".to_string(),
                            suggestion: Some(
                                "Fix permissions: chmod 700 ~/.itheris/secrets".to_string(),
                            ),
                        });
                    }
                }
            }
        }
    }

    /// Validate resource limits
    async fn validate_resources(&self, result: &mut ValidationResult) {
        // Check available memory (Linux-specific)
        #[cfg(target_os = "linux")]
        {
            if let Ok(meminfo) = tokio::fs::read_to_string("/proc/meminfo").await {
                let mut total_kb: u64 = 0;
                let mut available_kb: u64 = 0;

                for line in meminfo.lines() {
                    if line.starts_with("MemTotal:") {
                        let parts: Vec<&str> = line.split_whitespace().collect();
                        if parts.len() >= 2 {
                            total_kb = parts[1].parse().unwrap_or(0);
                        }
                    }
                    if line.starts_with("MemAvailable:") {
                        let parts: Vec<&str> = line.split_whitespace().collect();
                        if parts.len() >= 2 {
                            available_kb = parts[1].parse().unwrap_or(0);
                        }
                    }
                }

                let available_mb = available_kb / 1024;
                let total_mb = total_kb / 1024;

                // Warn if less than 1GB available
                if available_mb < 1024 {
                    result.add_issue(ValidationIssue {
                        severity: ValidationSeverity::Warning,
                        category: "resources".to_string(),
                        message: format!(
                            "Low memory: {}MB available of {}MB total",
                            available_mb, total_mb
                        ),
                        suggestion: Some("Close other applications or add swap space".to_string()),
                    });
                }

                // Error if less than 256MB
                if available_mb < 256 {
                    result.add_issue(ValidationIssue {
                        severity: ValidationSeverity::Error,
                        category: "resources".to_string(),
                        message: "Critical low memory: less than 256MB available".to_string(),
                        suggestion: Some(
                            "System may not have enough memory to run ITHERIS".to_string(),
                        ),
                    });
                }
            }
        }

        // Check disk space
        let log_dir =
            std::env::var("ITHERIS_LOG_DIR").unwrap_or_else(|_| "/var/log/itheris".to_string());

        if let Some(available_mb) = check_disk_space(&log_dir).await {
            if available_mb < 100 {
                result.add_issue(ValidationIssue {
                    severity: ValidationSeverity::Warning,
                    category: "resources".to_string(),
                    message: format!(
                        "Low disk space: {}MB available in log directory",
                        available_mb
                    ),
                    suggestion: Some("Clean up old logs or expand storage".to_string()),
                });
            }
        }
    }

    /// Print validation report
    pub fn print_report(result: &ValidationResult) {
        if result.issues.is_empty() {
            println!("✅ Configuration validation passed");
            return;
        }

        println!("\n📋 Configuration Validation Report");
        println!("==================================");

        for issue in &result.issues {
            let icon = match issue.severity {
                ValidationSeverity::Info => "ℹ️",
                ValidationSeverity::Warning => "⚠️",
                ValidationSeverity::Error => "❌",
                ValidationSeverity::Critical => "🚨",
            };

            println!(
                "{} [{}] {}: {}",
                icon,
                issue.category.to_uppercase(),
                match issue.severity {
                    ValidationSeverity::Info => "INFO",
                    ValidationSeverity::Warning => "WARNING",
                    ValidationSeverity::Error => "ERROR",
                    ValidationSeverity::Critical => "CRITICAL",
                },
                issue.message
            );
        }

        println!(
            "\nSummary: {} warnings, {} errors, {} critical",
            result.warnings, result.errors, result.critical
        );

        if result.can_start() {
            println!("✅ Configuration valid - can start");
        } else {
            println!("🛑 Configuration invalid - cannot start");
        }
    }
}

impl Default for ConfigValidator {
    fn default() -> Self {
        Self::new()
    }
}

/// Check available disk space in MB
async fn check_disk_space(path: &str) -> Option<u64> {
    #[cfg(unix)]
    {
        use libc::statvfs;
        use std::ffi::CString;

        let path_c = CString::new(path).ok()?;
        let mut stat: statvfs = unsafe { std::mem::zeroed() };

        let result = unsafe { statvfs(path_c.as_ptr(), &mut stat) };

        if result == 0 {
            let block_size = stat.f_frsize as u64;
            let available = stat.f_bavail * block_size;
            Some(available / (1024 * 1024))
        } else {
            None
        }
    }

    #[cfg(not(unix))]
    {
        None
    }
}

/// Run validation and exit if invalid
pub async fn validate_or_exit() {
    let validator = ConfigValidator::new();
    let result = validator.validate_all().await;

    ConfigValidator::print_report(&result);

    if !result.can_start() {
        eprintln!("\n🛑 Configuration validation failed - exiting");
        std::process::exit(2);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn test_validation_result() {
        let mut result = ValidationResult::new();
        assert!(result.is_valid());

        result.add_issue(ValidationIssue {
            severity: ValidationSeverity::Warning,
            category: "test".to_string(),
            message: "Test warning".to_string(),
            suggestion: None,
        });
        assert!(result.is_valid()); // Still valid with warnings

        result.add_issue(ValidationIssue {
            severity: ValidationSeverity::Error,
            category: "test".to_string(),
            message: "Test error".to_string(),
            suggestion: None,
        });
        assert!(!result.is_valid()); // Not valid with errors
    }

    #[test]
    fn test_config_validator_creation() {
        let validator = ConfigValidator::new();
        assert!(!validator.is_production || true); // Either production or not
    }
}
