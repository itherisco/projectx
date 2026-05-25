//! # ITHERIS ConfigManager - Unified Configuration Management
//!
//! Centralized configuration management with fail-fast validation.
//! Loads configuration from ~/.itheris/itheris-config.json and validates
//! all critical parameters before daemon initialization.

use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::Read;
use std::path::Path;

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct SuperNanoConfig {
    pub hardware_profile: String,
    pub enable_ensemble: bool,
    pub enable_rag: bool,
    pub model_root: String,
}

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct SystemConfig {
    pub version: String,
    pub environment: String,
    pub log_level: String,
    pub execution_mode: String,
    pub supernano: Option<SuperNanoConfig>,
}

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct IpcConfig {
    pub base_socket_path: String,
}

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct LlmProviders {
    pub groq_api_key: String,
    pub openai_api_key: String,
    pub elevenlabs_api_key: String,
}

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct SecurityConfig {
    pub risk_threshold_limit: f64,
    pub enforce_kernel_gates: bool,
}

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct MasterConfig {
    pub system: SystemConfig,
    pub ipc: IpcConfig,
    pub llm_providers: LlmProviders,
    pub security: SecurityConfig,
}

pub struct ConfigManager;

impl ConfigManager {
    /// Resolves the default configuration path portably across environments
    pub fn get_default_config_path() -> std::path::PathBuf {
        std::env::var("HOME")
            .map(std::path::PathBuf::from)
            .unwrap_or_else(|_| {
                // Fallback to current working directory if HOME environment variable is wiped
                std::env::current_dir().unwrap_or_else(|_| std::path::PathBuf::from("."))
            })
            .join(".itheris")
            .join("itheris-config.json")
    }

    pub fn load_and_validate<P: AsRef<Path>>(path: P) -> Result<MasterConfig, String> {
        let mut file = File::open(path.as_ref())
            .map_err(|e| format!("CRITICAL: Configuration file missing: {}", e))?;

        let mut contents = String::new();
        file.read_to_string(&mut contents)
            .map_err(|e| format!("CRITICAL: Failed to read config file: {}", e))?;

        let config: MasterConfig = serde_json::from_str(&contents)
            .map_err(|e| format!("CRITICAL: Configuration schema validation failed: {}", e))?;

        // Skip provider validation when execution_mode is "supernano"
        // Also skip groq_api_key validation when hardware_profile is "local" or "airgapped"
        let is_airgapped_local = config
            .system
            .supernano
            .as_ref()
            .map(|sn| sn.hardware_profile == "local" || sn.hardware_profile == "airgapped")
            .unwrap_or(false);

        if config.system.execution_mode != "supernano" {
            // Check if hardware_profile is local or airgapped for groq_api_key bypass
            let skip_groq_validation = is_airgapped_local;

            // 1. Comprehensive Template Credential Validation for all providers
            let provider_keys: &[&str] = &[
                &config.llm_providers.groq_api_key,
                &config.llm_providers.openai_api_key,
                &config.llm_providers.elevenlabs_api_key,
            ];
            let provider_templates: &[&str] = &["gsk_...", "sk-proj-...", "el-..."];
            let provider_names = ["groq_api_key", "openai_api_key", "elevenlabs_api_key"];

            for (i, (key, template)) in provider_keys
                .iter()
                .zip(provider_templates.iter())
                .enumerate()
            {
                if skip_groq_validation && i == 0 {
                    continue;
                }
                if key.is_empty() || *key == *template {
                    return Err(format!(
                        "CRITICAL: {} is unconfigured, empty, or using baseline template values.",
                        provider_names[i]
                    ));
                }
            }
        }

        // 2. Deep Structural Field Validations
        if config.system.version.is_empty() {
            return Err(
                "CRITICAL: Configuration validation failed: system.version is empty.".to_string(),
            );
        }

        if config.ipc.base_socket_path.is_empty() {
            return Err(
                "CRITICAL: Configuration validation failed: ipc.base_socket_path is empty."
                    .to_string(),
            );
        }

        if config.security.risk_threshold_limit < 0.0 || config.security.risk_threshold_limit > 1.0
        {
            return Err(format!(
                "CRITICAL: security.risk_threshold_limit ({}) must be a valid probability float between 0.0 and 1.0.",
                config.security.risk_threshold_limit
            ));
        }

        // 3. SuperNano-specific validations
        if config.system.execution_mode == "supernano" {
            if let Some(ref sn_config) = config.system.supernano {
                if sn_config.model_root.is_empty() {
                    return Err(
                        "CRITICAL: supernano.model_root must be set in supernano execution mode."
                            .to_string(),
                    );
                }
            } else {
                return Err(
                    "CRITICAL: supernano config block must be present in supernano execution mode."
                        .to_string(),
                );
            }
        }

        Ok(config)
    }

    pub fn default_config_path() -> std::path::PathBuf {
        Self::get_default_config_path()
    }

    pub fn load_from_default_location() -> Result<MasterConfig, String> {
        Self::load_and_validate(Self::default_config_path())
    }
}

impl MasterConfig {
    pub fn get_groq_api_key(&self) -> &str {
        &self.llm_providers.groq_api_key
    }

    pub fn get_openai_api_key(&self) -> &str {
        &self.llm_providers.openai_api_key
    }

    pub fn get_elevenlabs_api_key(&self) -> &str {
        &self.llm_providers.elevenlabs_api_key
    }

    pub fn get_socket_path(&self) -> &str {
        &self.ipc.base_socket_path
    }

    pub fn get_risk_threshold(&self) -> f64 {
        self.security.risk_threshold_limit
    }

    pub fn is_kernel_gate_enforced(&self) -> bool {
        self.security.enforce_kernel_gates
    }

    pub fn get_execution_mode(&self) -> &str {
        &self.system.execution_mode
    }

    pub fn is_supernano_mode(&self) -> bool {
        self.system.execution_mode == "supernano"
    }

    pub fn get_supernano_config(&self) -> Option<&SuperNanoConfig> {
        self.system.supernano.as_ref()
    }

    pub fn get_supernano_hardware_profile(&self) -> String {
        self.system
            .supernano
            .as_ref()
            .map(|sn| sn.hardware_profile.clone())
            .unwrap_or_else(|| "laptop_8gb".to_string())
    }

    pub fn get_supernano_model_root(&self) -> String {
        self.system
            .supernano
            .as_ref()
            .map(|sn| sn.model_root.clone())
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use tempfile::NamedTempFile;

    #[test]
    fn test_load_valid_config() {
        let mut temp_file = NamedTempFile::new().unwrap();
        let config_json = r#"{
            "system": {"version": "3.0.0", "environment": "production", "log_level": "info", "execution_mode": "cloud"},
            "ipc": {"base_socket_path": "/tmp/test.sock"},
            "llm_providers": {
                "groq_api_key": "gsk_valid_key",
                "openai_api_key": "sk-valid",
                "elevenlabs_api_key": "el-valid"
            },
            "security": {"risk_threshold_limit": 0.75, "enforce_kernel_gates": true}
        }"#;
        temp_file.write_all(config_json.as_bytes()).unwrap();

        let result = ConfigManager::load_and_validate(temp_file.path());
        assert!(result.is_ok());
        let config = result.unwrap();
        assert_eq!(config.system.version, "3.0.0");
        assert_eq!(config.ipc.base_socket_path, "/tmp/test.sock");
    }

    #[test]
    fn test_missing_groq_key_fails() {
        let mut temp_file = NamedTempFile::new().unwrap();
        let config_json = r#"{
            "system": {"version": "3.0.0", "environment": "production", "log_level": "info", "execution_mode": "cloud"},
            "ipc": {"base_socket_path": "/tmp/test.sock"},
            "llm_providers": {
                "groq_api_key": "gsk_...",
                "openai_api_key": "sk-valid",
                "elevenlabs_api_key": "el-valid"
            },
            "security": {"risk_threshold_limit": 0.75, "enforce_kernel_gates": true}
        }"#;
        temp_file.write_all(config_json.as_bytes()).unwrap();

        let result = ConfigManager::load_and_validate(temp_file.path());
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("groq_api_key"));
    }

    #[test]
    fn test_missing_openai_key_fails() {
        let mut temp_file = NamedTempFile::new().unwrap();
        let config_json = r#"{
            "system": {"version": "3.0.0", "environment": "production", "log_level": "info", "execution_mode": "cloud"},
            "ipc": {"base_socket_path": "/tmp/test.sock"},
            "llm_providers": {
                "groq_api_key": "gsk_valid",
                "openai_api_key": "sk-proj-...",
                "elevenlabs_api_key": "el-valid"
            },
            "security": {"risk_threshold_limit": 0.75, "enforce_kernel_gates": true}
        }"#;
        temp_file.write_all(config_json.as_bytes()).unwrap();

        let result = ConfigManager::load_and_validate(temp_file.path());
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("openai_api_key"));
    }

    #[test]
    fn test_missing_elevenlabs_key_fails() {
        let mut temp_file = NamedTempFile::new().unwrap();
        let config_json = r#"{
            "system": {"version": "3.0.0", "environment": "production", "log_level": "info", "execution_mode": "cloud"},
            "ipc": {"base_socket_path": "/tmp/test.sock"},
            "llm_providers": {
                "groq_api_key": "gsk_valid",
                "openai_api_key": "sk-valid",
                "elevenlabs_api_key": "el-..."
            },
            "security": {"risk_threshold_limit": 0.75, "enforce_kernel_gates": true}
        }"#;
        temp_file.write_all(config_json.as_bytes()).unwrap();

        let result = ConfigManager::load_and_validate(temp_file.path());
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("elevenlabs_api_key"));
    }

    #[test]
    fn test_invalid_risk_threshold_fails() {
        let mut temp_file = NamedTempFile::new().unwrap();
        let config_json = r#"{
            "system": {"version": "3.0.0", "environment": "production", "log_level": "info", "execution_mode": "cloud"},
            "ipc": {"base_socket_path": "/tmp/test.sock"},
            "llm_providers": {
                "groq_api_key": "gsk_valid",
                "openai_api_key": "sk-valid",
                "elevenlabs_api_key": "el-valid"
            },
            "security": {"risk_threshold_limit": 1.5, "enforce_kernel_gates": true}
        }"#;
        temp_file.write_all(config_json.as_bytes()).unwrap();

        let result = ConfigManager::load_and_validate(temp_file.path());
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("risk_threshold_limit"));
    }

    #[test]
    fn test_supernano_mode_skips_provider_validation() {
        let mut temp_file = NamedTempFile::new().unwrap();
        let config_json = r#"{
            "system": {
                "version": "3.0.0",
                "environment": "production",
                "log_level": "info",
                "execution_mode": "supernano",
                "supernano": {
                    "hardware_profile": "laptop_8gb",
                    "enable_ensemble": true,
                    "enable_rag": true,
                    "model_root": "/opt/models/supernano"
                }
            },
            "ipc": {"base_socket_path": "/tmp/test.sock"},
            "llm_providers": {
                "groq_api_key": "gsk_...",
                "openai_api_key": "sk-proj-...",
                "elevenlabs_api_key": "el-..."
            },
            "security": {"risk_threshold_limit": 0.75, "enforce_kernel_gates": true}
        }"#;
        temp_file.write_all(config_json.as_bytes()).unwrap();

        let result = ConfigManager::load_and_validate(temp_file.path());
        assert!(result.is_ok());
        let config = result.unwrap();
        assert!(config.is_supernano_mode());
    }

    #[test]
    fn test_supernano_mode_requires_model_root() {
        let mut temp_file = NamedTempFile::new().unwrap();
        let config_json = r#"{
            "system": {
                "version": "3.0.0",
                "environment": "production",
                "log_level": "info",
                "execution_mode": "supernano",
                "supernano": {
                    "hardware_profile": "laptop_8gb",
                    "enable_ensemble": true,
                    "enable_rag": true,
                    "model_root": ""
                }
            },
            "ipc": {"base_socket_path": "/tmp/test.sock"},
            "llm_providers": {
                "groq_api_key": "gsk_valid",
                "openai_api_key": "sk-valid",
                "elevenlabs_api_key": "el-valid"
            },
            "security": {"risk_threshold_limit": 0.75, "enforce_kernel_gates": true}
        }"#;
        temp_file.write_all(config_json.as_bytes()).unwrap();

        let result = ConfigManager::load_and_validate(temp_file.path());
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("model_root"));
    }

    #[test]
    fn test_missing_file_fails() {
        let result = ConfigManager::load_and_validate("/nonexistent/path/config.json");
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("Configuration file missing"));
    }
}
