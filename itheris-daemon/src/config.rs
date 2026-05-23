//! # ITHERIS Configuration Module
//!
//! Centralized configuration management with environment variable support.
//! Socket paths are synchronized across Rust and Julia - set ITHERIS_SOCKET_PATH to control all derived paths.
//!
//! ## Environment Variables
//!
//! - `ITHERIS_SOCKET_PATH` - Main IPC socket path (default: /run/itheris/itheris.sock)
//! - `ITHERIS_ACTIONS_SOCKET_PATH` - Action listener socket (default: derived from ITHERIS_SOCKET_PATH)
//! - `ITHERIS_BRIDGE_SOCKET_PATH` - Bridge protocol socket (default: derived from ITHERIS_SOCKET_PATH)
//! - `ITHERIS_SENSOR_SOCKET_PATH` - Sensor ingestion socket (default: derived from ITHERIS_SOCKET_PATH)
//! - `ITHERIS_DATA_DIR` - Data directory (default: ~/.itheris)
//! - `ITHERIS_LOG_DIR` - Log directory (default: ~/.itheris/logs)

use std::path::PathBuf;

/// Itheris configuration with environment variable support
pub struct ItherisConfig {
    /// Main IPC socket path (used by Julia SocketConnector.jl)
    pub socket_path: String,
    /// Action listener socket path (Julia: SOCKET_PATH_ACTIONS)
    pub actions_socket_path: String,
    /// Bridge protocol socket path (Julia: SOCKET_PATH_BRIDGE)
    pub bridge_socket_path: String,
    /// Sensor ingestion socket path (Julia: SOCKET_PATH_SENSOR)
    pub sensor_socket_path: String,
    /// Data directory for persistent storage
    pub data_dir: PathBuf,
    /// Log directory
    pub log_dir: PathBuf,
    /// Runtime directory for sockets (derived from ITHERIS_SOCKET_PATH)
    pub runtime_dir: PathBuf,
}

impl Default for ItherisConfig {
    fn default() -> Self {
        Self::from_env()
    }
}

impl ItherisConfig {
    /// Load configuration from environment variables.
    /// Socket paths are derived from ITHERIS_SOCKET_PATH directory.
    pub fn from_env() -> Self {
        // Get socket path from environment (single source of truth)
        let socket_path = std::env::var("ITHERIS_SOCKET_PATH").unwrap_or_else(|_| {
            let home = std::env::var("HOME")
                .or_else(|_| std::env::var("USERPROFILE"))
                .unwrap_or_else(|_| "/tmp".to_string());
            format!("{}/.itheris/run/itheris.sock", home)
        });

        // Derive base directory from socket path
        let runtime_dir = std::path::Path::new(&socket_path)
            .parent()
            .map(|p| p.to_path_buf())
            .unwrap_or_else(|| PathBuf::from("/run/itheris"));

        // Data directory (persistent storage) - can be overridden via env
        let home = std::env::var("HOME")
            .or_else(|_| std::env::var("USERPROFILE"))
            .unwrap_or_else(|_| ".".to_string());

        let data_dir = std::env::var("ITHERIS_DATA_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                let mut path = PathBuf::from(&home);
                path.push(".itheris");
                path
            });

        // Log directory - default to user-writable location
        let log_dir = std::env::var("ITHERIS_LOG_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                let mut path = PathBuf::from(&home);
                path.push(".itheris/logs");
                path
            });

        // Action/Bridge/Sensor paths - can be individually overridden or derived from runtime_dir
        let actions_socket_path =
            std::env::var("ITHERIS_ACTIONS_SOCKET_PATH").unwrap_or_else(|_| {
                runtime_dir
                    .join("itheris_actions.sock")
                    .to_string_lossy()
                    .to_string()
            });

        let bridge_socket_path = std::env::var("ITHERIS_BRIDGE_SOCKET_PATH").unwrap_or_else(|_| {
            runtime_dir
                .join("itheris_bridge.sock")
                .to_string_lossy()
                .to_string()
        });

        let sensor_socket_path = std::env::var("ITHERIS_SENSOR_SOCKET_PATH").unwrap_or_else(|_| {
            runtime_dir
                .join("itheris_sensor.sock")
                .to_string_lossy()
                .to_string()
        });

        Self {
            socket_path,
            actions_socket_path,
            bridge_socket_path,
            sensor_socket_path,
            data_dir,
            log_dir,
            runtime_dir,
        }
    }

    /// Get the audit log file path
    pub fn audit_log_path(&self) -> PathBuf {
        self.log_dir.join("itheris_audit.log")
    }

    /// Get the security audit log path
    pub fn security_audit_path(&self) -> PathBuf {
        self.data_dir.join("logs").join("security_audit.log")
    }

    /// Get the seccomp audit log path
    pub fn seccomp_audit_path(&self) -> PathBuf {
        self.log_dir.join("seccomp_audit.log")
    }

    /// Get the path audit log path
    pub fn path_audit_path(&self) -> PathBuf {
        self.log_dir.join("path_audit.log")
    }

    /// Ensure all directories exist
    pub fn ensure_directories(&self) -> std::io::Result<()> {
        std::fs::create_dir_all(&self.data_dir)?;
        std::fs::create_dir_all(&self.log_dir)?;
        std::fs::create_dir_all(&self.runtime_dir)?;
        std::fs::create_dir_all(self.data_dir.join("logs"))?;
        Ok(())
    }
}

/// Global configuration accessor
pub fn config() -> ItherisConfig {
    ItherisConfig::from_env()
}

#[cfg(test)]
#[serial_test::serial]
mod tests {
    use super::*;

    // Helper to clear socket env vars before each test
    fn clear_socket_env_vars() {
        std::env::remove_var("ITHERIS_SOCKET_PATH");
        std::env::remove_var("ITHERIS_ACTIONS_SOCKET_PATH");
        std::env::remove_var("ITHERIS_BRIDGE_SOCKET_PATH");
        std::env::remove_var("ITHERIS_SENSOR_SOCKET_PATH");
    }

    #[test]
    fn test_default_config() {
        clear_socket_env_vars();
        let config = ItherisConfig::default();

        // Socket paths should be derived from HOME/.itheris/run
        assert!(
            config.socket_path.contains("itheris.sock"),
            "Expected socket_path to contain 'itheris.sock', got {}",
            config.socket_path
        );
        assert!(
            config.actions_socket_path.contains("itheris_actions.sock"),
            "Expected actions_socket_path to contain 'itheris_actions.sock', got {}",
            config.actions_socket_path
        );
        assert!(
            config.bridge_socket_path.contains("itheris_bridge.sock"),
            "Expected bridge_socket_path to contain 'itheris_bridge.sock', got {}",
            config.bridge_socket_path
        );
        assert!(
            config.sensor_socket_path.contains("itheris_sensor.sock"),
            "Expected sensor_socket_path to contain 'itheris_sensor.sock', got {}",
            config.sensor_socket_path
        );
    }

    #[test]
    fn test_env_override() {
        clear_socket_env_vars();
        // Set environment variable
        std::env::set_var("ITHERIS_SOCKET_PATH", "/tmp/test.sock");

        let config = ItherisConfig::from_env();
        assert_eq!(config.socket_path, "/tmp/test.sock");
        assert_eq!(config.actions_socket_path, "/tmp/itheris_actions.sock");

        // Clean up - restore default behavior
        std::env::remove_var("ITHERIS_SOCKET_PATH");
    }

    #[test]
    fn test_path_derivation() {
        clear_socket_env_vars();

        // When ITHERIS_SOCKET_PATH is set, other paths should derive from same directory
        std::env::set_var("ITHERIS_SOCKET_PATH", "/custom/path/itheris.sock");

        let config = ItherisConfig::from_env();

        assert_eq!(config.socket_path, "/custom/path/itheris.sock");
        assert_eq!(
            config.actions_socket_path,
            "/custom/path/itheris_actions.sock"
        );
        assert_eq!(
            config.bridge_socket_path,
            "/custom/path/itheris_bridge.sock"
        );
        assert_eq!(
            config.sensor_socket_path,
            "/custom/path/itheris_sensor.sock"
        );
        assert_eq!(config.runtime_dir, PathBuf::from("/custom/path"));

        std::env::remove_var("ITHERIS_SOCKET_PATH");
    }
}
