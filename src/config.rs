//! Centralized Configuration for ITHERIS Warden
//! 
//! All hardcoded values are extracted here and can be configured via:
//! 1. Environment variables (prefix: ITHERIS_)
//! 2. Config file (config.toml)
//! 3. Default values (fallback)

use serde::{Deserialize, Serialize};
use std::path::PathBuf;

/// Top-level configuration container
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ItherisConfig {
    /// IPC and networking configuration
    pub ipc: IpcConfig,
    /// Brain/cortex configuration
    pub brain: BrainConfig,
    /// Sovereign Cortex (LLM) configuration
    pub sovereign_cortex: SovereignCortexConfig,
    /// System/operational configuration
    pub system: SystemConfig,
}

impl Default for ItherisConfig {
    fn default() -> Self {
        Self {
            ipc: IpcConfig::default(),
            brain: BrainConfig::default(),
            sovereign_cortex: SovereignCortexConfig::default(),
            system: SystemConfig::default(),
        }
    }
}

impl ItherisConfig {
    /// Load configuration from environment variables with ITHERIS_ prefix
    pub fn from_env() -> Self {
        Self {
            ipc: IpcConfig::from_env(),
            brain: BrainConfig::from_env(),
            sovereign_cortex: SovereignCortexConfig::from_env(),
            system: SystemConfig::from_env(),
        }
    }
    
    /// Load from config file if it exists, otherwise use defaults
    pub fn load() -> Self {
        // Try to load from config.toml
        if let Ok(config_str) = std::fs::read_to_string("config.toml") {
            if let Ok(config) = toml::from_str::<toml::Value>(&config_str) {
                return Self::from_toml(config);
            }
        }
        Self::from_env()
    }
    
    fn from_toml(value: toml::Value) -> Self {
        Self {
            ipc: IpcConfig::from_toml(value.get("ipc")),
            brain: BrainConfig::from_toml(value.get("brain")),
            sovereign_cortex: SovereignCortexConfig::from_toml(value.get("sovereign_cortex")),
            system: SystemConfig::from_toml(value.get("system")),
        }
    }
}

/// IPC Configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IpcConfig {
    /// UDP buffer size in bytes (default: 65536 = 64KB)
    pub buffer_size: usize,
    /// Minimum polling interval in milliseconds (default: 1)
    pub poll_min_ms: u64,
    /// Maximum polling interval in milliseconds (default: 100)
    pub poll_max_ms: u64,
    /// Adaptive backoff multiplier (default: 1.5)
    pub backoff_multiplier: f64,
    /// UDP socket bind address (default: "127.0.0.1:9000")
    pub bind_addr: String,
    /// Socket timeout in seconds (default: 30)
    pub socket_timeout: f64,
    /// Max socket retries (default: 3)
    pub max_retries: u32,
}

impl Default for IpcConfig {
    fn default() -> Self {
        Self {
            buffer_size: 65536,
            poll_min_ms: 1,
            poll_max_ms: 100,
            backoff_multiplier: 1.5,
            bind_addr: "127.0.0.1:9000".to_string(),
            socket_timeout: 30.0,
            max_retries: 3,
        }
    }
}

impl IpcConfig {
    pub fn from_env() -> Self {
        Self {
            buffer_size: env_or("ITHERIS_IPC_BUFFER_SIZE", 65536),
            poll_min_ms: env_or("ITHERIS_IPC_POLL_MIN_MS", 1),
            poll_max_ms: env_or("ITHERIS_IPC_POLL_MAX_MS", 100),
            backoff_multiplier: env_or("ITHERIS_IPC_BACKOFF_MULT", 1.5),
            bind_addr: env_or_default("ITHERIS_UDP_BIND", "127.0.0.1:9000"),
            socket_timeout: env_or("ITHERIS_SOCKET_TIMEOUT", 30.0),
            max_retries: env_or("ITHERIS_MAX_RETRIES", 3),
        }
    }
    
    fn from_toml(value: Option<&toml::Value>) -> Self {
        let mut config = Self::default();
        if let Some(v) = value {
            if let Some(table) = v.as_table() {
                if let Some(val) = table.get("buffer_size").and_then(|v| v.as_integer()) {
                    config.buffer_size = val as usize;
                }
                if let Some(val) = table.get("poll_min_ms").and_then(|v| v.as_integer()) {
                    config.poll_min_ms = val as u64;
                }
                if let Some(val) = table.get("poll_max_ms").and_then(|v| v.as_integer()) {
                    config.poll_max_ms = val as u64;
                }
                if let Some(val) = table.get("backoff_multiplier").and_then(|v| v.as_float()) {
                    config.backoff_multiplier = val;
                }
                if let Some(val) = table.get("bind_addr").and_then(|v| v.as_str()) {
                    config.bind_addr = val.to_string();
                }
            }
        }
        config
    }
}

/// Brain/Cortex Configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BrainConfig {
    /// Decision cache size (default: 128)
    pub cache_size: usize,
    /// Feature quantization precision (default: 2 decimal places)
    pub quantization_precision: u32,
    /// State vector size (default: 25)
    pub state_vector_size: usize,
    /// Number of policy outputs (default: 8)
    pub num_policy_outputs: usize,
    /// Model load paths (in priority order)
    pub model_paths: Vec<PathBuf>,
}

impl Default for BrainConfig {
    fn default() -> Self {
        Self {
            cache_size: 128,
            quantization_precision: 2,
            state_vector_size: 25,
            num_policy_outputs: 8,
            model_paths: vec![
                PathBuf::from("itheris_system_tasks_improved.json"),
                PathBuf::from("itheris_enhanced_trained.json"),
                PathBuf::from("itheris_continuous_trained.json"),
            ],
        }
    }
}

impl BrainConfig {
    pub fn from_env() -> Self {
        Self {
            cache_size: env_or("ITHERIS_BRAIN_CACHE_SIZE", 128),
            quantization_precision: env_or("ITHERIS_QUANT_PRECISION", 2),
            state_vector_size: env_or("ITHERIS_STATE_SIZE", 25),
            num_policy_outputs: env_or("ITHERIS_POLICY_OUTPUTS", 8),
            model_paths: env_paths_or_default(
                "ITHERIS_MODEL_PATHS",
                vec![
                    PathBuf::from("itheris_system_tasks_improved.json"),
                    PathBuf::from("itheris_enhanced_trained.json"),
                    PathBuf::from("itheris_continuous_trained.json"),
                ]
            ),
        }
    }
    
    fn from_toml(value: Option<&toml::Value>) -> Self {
        let mut config = Self::default();
        if let Some(v) = value {
            if let Some(table) = v.as_table() {
                if let Some(val) = table.get("cache_size").and_then(|v| v.as_integer()) {
                    config.cache_size = val as usize;
                }
                if let Some(val) = table.get("quantization_precision").and_then(|v| v.as_integer()) {
                    config.quantization_precision = val as u32;
                }
            }
        }
        config
    }
}

/// Sovereign Cortex (LLM) Configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SovereignCortexConfig {
    /// Path to GGUF model file
    pub model_path: PathBuf,
    /// Maximum tokens to generate (default: 128)
    pub max_tokens: u32,
    /// Session context size (default: 2048)
    pub context_size: u32,
    /// CPU thread count (default: 4)
    pub threads: u32,
    /// Batch size for generation (default: 8)
    pub batch_size: u32,
}

impl Default for SovereignCortexConfig {
    fn default() -> Self {
        Self {
            model_path: PathBuf::from("/models/llama-3.2-1b-instruct-q4_k_m.gguf"),
            max_tokens: 128,
            context_size: 2048,
            threads: 4,
            batch_size: 8,
        }
    }
}

impl SovereignCortexConfig {
    pub fn from_env() -> Self {
        Self {
            model_path: env_path_or_default(
                "ITHERIS_MODEL_PATH",
                PathBuf::from("/models/llama-3.2-1b-instruct-q4_k_m.gguf")
            ),
            max_tokens: env_or("ITHERIS_MAX_TOKENS", 128),
            context_size: env_or("ITHERIS_CONTEXT_SIZE", 2048),
            threads: env_or("ITHERIS_THREADS", 4),
            batch_size: env_or("ITHERIS_BATCH_SIZE", 8),
        }
    }
    
    fn from_toml(value: Option<&toml::Value>) -> Self {
        let mut config = Self::default();
        if let Some(v) = value {
            if let Some(table) = v.as_table() {
                if let Some(val) = table.get("max_tokens").and_then(|v| v.as_integer()) {
                    config.max_tokens = val as u32;
                }
                if let Some(val) = table.get("threads").and_then(|v| v.as_integer()) {
                    config.threads = val as u32;
                }
            }
        }
        config
    }
}

/// System/Operational Configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SystemConfig {
    /// Julia restart delay in seconds (default: 5)
    pub restart_delay_secs: u64,
    /// Daemon startup timeout in seconds (default: 30)
    pub startup_timeout: u64,
    /// IPC handshake timeout in seconds (default: 30)
    pub ipc_handshake_timeout: u64,
    /// Max IPC handshake retries (default: 5)
    pub ipc_max_retries: u32,
    /// IPC retry delay in seconds (default: 2)
    pub ipc_retry_delay: u64,
    /// CPU affinity mask for process pinning (e.g., "0-1" or "0,2")
    /// Reduces interrupt frequency on i5 cores by pinning threads to specific cores
    pub cpu_affinity_mask: Option<String>,
}

impl Default for SystemConfig {
    fn default() -> Self {
        Self {
            restart_delay_secs: 5,
            startup_timeout: 30,
            ipc_handshake_timeout: 30,
            ipc_max_retries: 5,
            ipc_retry_delay: 2,
            cpu_affinity_mask: None,
        }
    }
}

impl SystemConfig {
    pub fn from_env() -> Self {
        Self {
            restart_delay_secs: env_or("ITHERIS_RESTART_DELAY_SECS", 5),
            startup_timeout: env_or("ITHERIS_STARTUP_TIMEOUT", 30),
            ipc_handshake_timeout: env_or("ITHERIS_IPC_HANDSHAKE_TIMEOUT", 30),
            ipc_max_retries: env_or("ITHERIS_IPC_MAX_RETRIES", 5),
            ipc_retry_delay: env_or("ITHERIS_IPC_RETRY_DELAY", 2),
            cpu_affinity_mask: std::env::var("ITHERIS_CPU_AFFINITY_MASK").ok(),
        }
    }
    
    fn from_toml(value: Option<&toml::Value>) -> Self {
        let mut config = Self::default();
        if let Some(v) = value {
            if let Some(table) = v.as_table() {
                if let Some(val) = table.get("restart_delay_secs").and_then(|v| v.as_integer()) {
                    config.restart_delay_secs = val as u64;
                }
                if let Some(val) = table.get("startup_timeout").and_then(|v| v.as_integer()) {
                    config.startup_timeout = val as u64;
                }
                if let Some(val) = table.get("cpu_affinity_mask").and_then(|v| v.as_str()) {
                    config.cpu_affinity_mask = Some(val.to_string());
                }
            }
        }
        config
    }
}

// =============================================================================
// Helper Functions
// =============================================================================

fn env_or<T: std::str::FromStr>(key: &str, default: T) -> T 
where
    T::Err: std::fmt::Debug,
{
    std::env::var(key)
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(default)
}

fn env_or_default(key: &str, default: &str) -> String {
    std::env::var(key).unwrap_or_else(|_| default.to_string())
}

fn env_path_or_default(key: &str, default: PathBuf) -> PathBuf {
    std::env::var(key)
        .map(PathBuf::from)
        .unwrap_or(default)
}

fn env_paths_or_default(key: &str, default: Vec<PathBuf>) -> Vec<PathBuf> {
    std::env::var(key)
        .ok()
        .map(|s| s.split(',').map(PathBuf::from).collect())
        .unwrap_or(default)
}

// =============================================================================
// ADAPTIVE BACKOFF
// =============================================================================

/// Adaptive backoff for polling optimization
/// Increases delay during idle periods, resets on activity
pub struct AdaptiveBackoff {
    current_ms: u64,
    min_ms: u64,
    max_ms: u64,
    multiplier: f64,
}

impl AdaptiveBackoff {
    /// Create new adaptive backoff with specified range
    pub fn new(min_ms: u64, max_ms: u64, multiplier: f64) -> Self {
        Self {
            current_ms: min_ms,
            min_ms,
            max_ms,
            multiplier,
        }
    }

    /// Increase delay when no activity (exponential backoff)
    pub fn backoff(&mut self) -> std::time::Duration {
        let delay = std::time::Duration::from_millis(self.current_ms);
        self.current_ms = ((self.current_ms as f64 * self.multiplier) as u64)
            .min(self.max_ms);
        delay
    }

    /// Reset to minimum on activity
    pub fn reset(&mut self) {
        self.current_ms = self.min_ms;
    }

    /// Get current delay value
    #[allow(dead_code)]
    pub fn current_delay_ms(&self) -> u64 {
        self.current_ms
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_default_config() {
        let config = ItherisConfig::default();
        assert_eq!(config.ipc.buffer_size, 65536);
        assert_eq!(config.brain.cache_size, 128);
        assert_eq!(config.sovereign_cortex.max_tokens, 128);
        assert_eq!(config.system.restart_delay_secs, 5);
    }

    #[test]
    fn test_ipc_config_from_env() {
        std::env::set_var("ITHERIS_IPC_BUFFER_SIZE", "131072");
        let config = IpcConfig::from_env();
        assert_eq!(config.buffer_size, 131072);
        std::env::remove_var("ITHERIS_IPC_BUFFER_SIZE");
    }
}
