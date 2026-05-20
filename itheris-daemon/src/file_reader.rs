use std::fs;
use std::path::PathBuf;
use std::sync::Arc;
use log::debug;
use crate::kernel::{ItherisDaemonKernel, KernelAction, ActionType};

/// File reading utility that works through the ITHERIS kernel approval system
pub struct FileReader {
    kernel: Arc<ItherisDaemonKernel>,
}

impl FileReader {
    /// Create a new file reader with kernel reference
    pub fn new(kernel: Arc<ItherisDaemonKernel>) -> Self {
        FileReader { kernel }
    }

    /// Read a file through the kernel approval system
    /// 
    /// # Arguments
    /// * `path` - Path to the file to read
    /// 
    /// # Returns
    /// * `Ok(String)` - File contents if approved and readable
    /// * `Err(String)` - Error message if denied or failed
    pub async fn read_file(&self, path: &str) -> Result<String, String> {
        // Validate path is within allowed directories
        if !self.is_path_allowed(path).await {
            debug!("Path not allowed for reading: {}", path);
            return Err("Path not allowed".to_string());
        }

        // Create kernel action for file reading
        let action = KernelAction { priority: Some(1.0), reward: Some(0.8), risk: Some(0.0),
            id: uuid::Uuid::new_v4().to_string(),
            action_type: ActionType::ReadFile,
            target: path.to_string(),
            payload: None,
            requested_by: "file_reader".to_string(),
            risk_level: ActionType::ReadFile.risk_level(),
            timestamp: chrono::Utc::now(),
        };

        // Get approval from kernel
        let approval = self.kernel.approve(action).await;

        if !approval.approved {
            debug!("File read denied: {}", approval.reason);
            return Err("File read denied".to_string());
        }

        // Attempt to read the file
        let path_buf = PathBuf::from(path);
        fs::read_to_string(&path_buf)
            .map_err(|e| {
                debug!("Failed to read file {}: {}", path, e);
                "Failed to read file".to_string()
            })
    }

    /// Check if a path is allowed for reading
    /// 
    /// # Arguments
    /// * `path` - Path to check
    /// 
    /// # Returns
    /// * `true` if path is allowed
    /// * `false` if path is restricted
    async fn is_path_allowed(&self, path: &str) -> bool {
        // Define allowed directories for file reading
        let allowed_prefixes = [
            "/tmp/",
            "/home/",
            "./",
            "../data/",
            "/var/log/itheris/",
        ];

        // Check if path starts with any allowed prefix
        allowed_prefixes.iter().any(|&prefix| path.starts_with(prefix))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;
    use tokio::sync::RwLock;

    #[tokio::test]
    async fn test_file_reader_creation() {
        let kernel = Arc::new(ItherisDaemonKernel::new());
        let reader = FileReader::new(kernel);
        assert!(reader.kernel.is_warden_healthy().await);
    }

    #[tokio::test]
    async fn test_path_validation() {
        let kernel = Arc::new(ItherisDaemonKernel::new());
        let reader = FileReader::new(kernel);
        
        // Test allowed paths
        assert!(reader.is_path_allowed("/tmp/test.txt").await);
        assert!(reader.is_path_allowed("./config.toml").await);
        assert!(reader.is_path_allowed("../data/file.txt").await);
        
        // Test disallowed paths (these would depend on actual implementation)
        // Note: In a real implementation, we'd have more sophisticated path validation
    }
}