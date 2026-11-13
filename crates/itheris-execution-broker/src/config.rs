use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BrokerConfig {
    pub broker_socket: PathBuf,
    pub sim_socket: PathBuf,
    pub authority_db_path: PathBuf,
    pub sim_ledger_path: PathBuf,
    pub key_dir: PathBuf,
    pub policy_version: String,
    /// Map principal (unix:<uid>:<gid>) -> authorized entity_id
    pub entity_bindings: HashMap<String, String>,
    /// Principal allowed to act as broker when connecting to SIM actuator (if empty, same uid/gid as sim process startup is expected via tests/config)
    #[serde(default)]
    pub authorized_broker_principals: Vec<String>,
    /// Principals allowed to proxy authenticated IPC requests to the broker (e.g. itheris-daemon),
    /// asserting proxied_requester_principal that was derived from OS peer credentials on the daemon.
    #[serde(default)]
    pub authorized_proxy_principals: Vec<String>,
    #[serde(default)]
    pub receipt_ttl_ms: i64,
    #[serde(default)]
    pub allow_ephemeral_test_keys: bool,
}

impl BrokerConfig {
    pub fn load(path: &Path) -> Result<Self, String> {
        let data = fs::read_to_string(path).map_err(|e| format!("config read: {e}"))?;
        let mut cfg: Self = serde_json::from_str(&data).map_err(|e| format!("config parse: {e}"))?;
        if cfg.receipt_ttl_ms <= 0 { cfg.receipt_ttl_ms = 60_000; }
        cfg.validate()?;
        Ok(cfg)
    }

    pub fn validate(&self) -> Result<(), String> {
        if self.policy_version.trim().is_empty() { return Err("policy_version required".into()); }
        if self.entity_bindings.is_empty() { return Err("entity_bindings required (fail closed)".into()); }
        Ok(())
    }

    pub fn resolve_entity(&self, principal: &str, hint: Option<&str>) -> Result<String, String> {
        let entity = self.entity_bindings.get(principal).ok_or_else(|| "REQUESTER_NOT_AUTHORIZED".to_string())?;
        if let Some(h) = hint {
            if !h.is_empty() && h != entity {
                return Err("ENTITY_BINDING_MISMATCH".to_string());
            }
        }
        Ok(entity.clone())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SimActuatorConfig {
    pub sim_socket: PathBuf,
    pub sim_ledger_path: PathBuf,
    #[serde(default)]
    pub authorized_broker_principals: Vec<String>,
}

impl SimActuatorConfig {
    pub fn load(path: &Path) -> Result<Self, String> {
        let data = fs::read_to_string(path).map_err(|e| format!("config read: {e}"))?;
        serde_json::from_str(&data).map_err(|e| format!("config parse: {e}"))
    }
}
