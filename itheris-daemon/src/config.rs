//! # ITHERIS Configuration Module
//!
//! Centralized configuration management with environment variable support.
//! All paths are configurable via environment variables to avoid hardcoding.
//!
//! ## Environment Variables
//!
//! - `ITHERIS_SOCKET_PATH` - Main IPC socket path (default: /run/itheris/itheris.sock)
//! - `ITHERIS_ACTIONS_SOCKET_PATH` - Action listener socket (default: /run/itheris/itheris_actions.sock)
//! - `ITHERIS_BRIDGE_SOCKET_PATH` - Bridge protocol socket (default: /run/itheris/itheris_bridge.sock)
//! - `ITHERIS_SENSOR_SOCKET_PATH` - Sensor ingestion socket (default: /run/itheris/itheris_sensor.sock)
//! - `ITHERIS_DATA_DIR` - Data directory (default: ~/.itheris)
//! - `ITHERIS_LOG_DIR` - Log directory (default: /var/log/itheris)
//! - `ITHERIS_RUNTIME_DIR` - Runtime directory for sockets (default: /run/itheris)
//!

use std::path::PathBuf;

/// Itheris configuration with environment variable support
pub struct ItherisConfig {
    /// Main IPC socket path
    pub socket_path: String,
    /// Action listener socket path
    pub actions_socket_path: String,
    /// Bridge protocol socket path
    pub bridge_socket_path: String,
    /// Sensor ingestion socket path
    pub sensor_socket_path: String,
    /// Data directory for persistent storage
    pub data_dir: PathBuf,
    /// Log directory
    pub log_dir: PathBuf,
    /// Runtime directory for sockets
    pub runtime_dir: PathBuf,
}

impl Default for ItherisConfig {
    fn default() -> Self {
        Self::from_env()
    }
}

impl ItherisConfig {
    /// Load configuration from environment variables with sensible defaults
    pub fn from_env() -> Self {
        // Get home directory for default paths
        let home = std::env::var("HOME")
            .or_else(|_| std::env::var("USERPROFILE"))
            .unwrap_or_else(|_| ".".to_string());
        
        // Runtime directory (systemd sets this to /run/itheris when RuntimeDirectory=itheris)
        // Fall back to user-writable path if /run/itheris is not accessible
        let runtime_dir = std::env::var("RUNTIME_DIRECTORY")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                // Check if /run/itheris is writable (requires root or systemd)
                let system_runtime = PathBuf::from("/run/itheris");
                if std::fs::create_dir_all(&system_runtime).is_ok() {
                    system_runtime
                } else {
                    // Fall back to user-local runtime directory
                    let mut user_runtime = PathBuf::from(&home);
                    user_runtime.push(".itheris");
                    user_runtime.push("run");
                    let _ = std::fs::create_dir_all(&user_runtime);
                    user_runtime
                }
            });
        
        // Data directory (persistent storage)
        let data_dir = std::env::var("ITHERIS_DATA_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                let mut path = PathBuf::from(&home);
                path.push(".itheris");
                path
            });
        
        // Log directory
        let log_dir = std::env::var("ITHERIS_LOG_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| PathBuf::from("/var/log/itheris"));
        
        // Socket paths - prefer runtime directory for system sockets
        let socket_path = std::env::var("ITHERIS_SOCKET_PATH")
            .unwrap_or_else(|_| {
                runtime_dir.join("itheris.sock").to_string_lossy().to_string()
            });
        
        let actions_socket_path = std::env::var("ITHERIS_ACTIONS_SOCKET_PATH")
            .unwrap_or_else(|_| {
                runtime_dir.join("itheris_actions.sock").to_string_lossy().to_string()
            });
        
        let bridge_socket_path = std::env::var("ITHERIS_BRIDGE_SOCKET_PATH")
            .unwrap_or_else(|_| {
                runtime_dir.join("itheris_bridge.sock").to_string_lossy().to_string()
            });
        
        let sensor_socket_path = std::env::var("ITHERIS_SENSOR_SOCKET_PATH")
            .unwrap_or_else(|_| {
                // Sensor socket can be in runtime dir or data dir
                runtime_dir.join("itheris_sensor.sock").to_string_lossy().to_string()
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
mod tests {
    use super::*;
    
    #[test]
    fn test_default_config() {
        let config = ItherisConfig::default();
        
        // Socket paths should be in runtime directory
        assert!(config.socket_path.contains("itheris.sock"));
        assert!(config.actions_socket_path.contains("itheris_actions.sock"));
        
        // Data dir should be under home
        assert!(config.data_dir.to_string_lossy().contains(".itheris") || 
                config.data_dir.to_string_lossy().contains("itheris"));
    }
    
    #[test]
    fn test_env_override() {
        // Set environment variable
        std::env::set_var("ITHERIS_SOCKET_PATH", "/tmp/test.sock");
        
        let config = ItherisConfig::from_env();
        assert_eq!(config.socket_path, "/tmp/test.sock");
        
        // Clean up
        std::env::remove_var("ITHERIS_SOCKET_PATH");
    }
}
