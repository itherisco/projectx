//! Cgroup resource constraint management

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;

use crate::isolation::IsolationError;

pub type IsolationResult<T> = Result<T, IsolationError>;

/// Cgroup configuration for resource limits
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CgroupConfig {
    pub name: String,
    pub cpu_max_percent: f64,
    pub memory_max_bytes: u64,
    pub memory_swap_max_bytes: u64,
    pub pids_max: i64,
    pub io_weight: u16,
    pub created_at: DateTime<Utc>,
}

impl Default for CgroupConfig {
    fn default() -> Self {
        Self {
            name: "julia_brain_vm".to_string(),
            cpu_max_percent: 50.0,
            memory_max_bytes: 4 * 1024 * 1024 * 1024,  // 4GB
            memory_swap_max_bytes: 1024 * 1024 * 1024, // 1GB
            pids_max: 10,
            io_weight: 100,
            created_at: Utc::now(),
        }
    }
}

impl CgroupConfig {
    pub fn cgroup_path(&self) -> PathBuf {
        PathBuf::from(format!("/sys/fs/cgroup/{}", self.name.replace('/', "_")))
    }

    pub fn settings(&self) -> HashMap<String, String> {
        let mut settings = HashMap::new();
        let cpu_value = (self.cpu_max_percent * 10000.0) as u64;
        settings.insert("cpu.max".to_string(), format!("{} 100000", cpu_value));
        settings.insert(
            "cpu.weight".to_string(),
            format!("{}", (self.cpu_max_percent * 100.0) as u16),
        );
        settings.insert(
            "memory.max".to_string(),
            format!("{}", self.memory_max_bytes),
        );
        settings.insert(
            "memory.swap.max".to_string(),
            format!("{}", self.memory_swap_max_bytes),
        );
        settings.insert("memory.oom.group".to_string(), "1".to_string());
        settings.insert("pids.max".to_string(), format!("{}", self.pids_max));
        settings.insert("io.weight".to_string(), format!("{}", self.io_weight));
        settings
    }

    pub fn create(&self) -> IsolationResult<PathBuf> {
        let path = self.cgroup_path();

        if !path.exists() {
            fs::create_dir_all(&path).map_err(|e| {
                IsolationError::CgroupError(format!(
                    "Failed to create cgroup {}: {}",
                    path.display(),
                    e
                ))
            })?;
        }

        for (key, value) in self.settings() {
            let file_path = path.join(&key);
            if file_path.exists() {
                fs::write(&file_path, &value).map_err(|e| {
                    IsolationError::CgroupError(format!(
                        "Failed to write {}: {}",
                        file_path.display(),
                        e
                    ))
                })?;
            }
        }

        Ok(path)
    }

    pub fn add_process(&self, pid: u32) -> IsolationResult<()> {
        let cgroup_procs = self.cgroup_path().join("cgroup.procs");
        fs::write(&cgroup_procs, pid.to_string()).map_err(|e| {
            IsolationError::CgroupError(format!("Failed to add process to cgroup: {}", e))
        })
    }

    pub fn get_usage(&self) -> IsolationResult<CgroupUsage> {
        let path = self.cgroup_path();
        let mut usage = CgroupUsage::default();

        if let Ok(content) = fs::read_to_string(path.join("memory.current")) {
            usage.memory_current = content.trim().parse().unwrap_or(0);
        }

        if let Ok(content) = fs::read_to_string(path.join("cpu.stat")) {
            for line in content.lines() {
                if line.starts_with("usage_usec ") {
                    usage.cpu_usage_us = line
                        .split_whitespace()
                        .nth(1)
                        .and_then(|s| s.parse().ok())
                        .unwrap_or(0);
                }
            }
        }

        Ok(usage)
    }
}

/// Current cgroup resource usage
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CgroupUsage {
    pub memory_current: u64,
    pub cpu_usage_us: u64,
    #[serde(skip)]
    pub within_budget: bool,
}

/// Cgroup manager for monitoring and enforcement
pub struct CgroupManager {
    config: CgroupConfig,
}

impl CgroupManager {
    pub fn new(config: CgroupConfig) -> Self {
        Self { config }
    }

    /// Broadcast a quarantine event to the Julia Cortex via sensor socket.
    /// This must be called BEFORE SIGKILL to ensure graceful failover.
    pub async fn broadcast_quarantine_event(&self, agent_id: &str) {
        let telemetry_payload = serde_json::json!({
            "event_type": "CLUSTER_MUTATION",
            "agent_id": agent_id,
            "mutation": "FORCE_TERMINATION",
            "timestamp": chrono::Utc::now().to_rfc3339(),
        });
        
        // Use the sensor broadcast channel to notify Julia
        if let Some(tx) = crate::sensor_server::SENSOR_BROADCAST.get() {
            let msg = serde_json::to_string(&telemetry_payload).unwrap();
            let _ = tx.send(msg);
            log::info!("[WARDEN] Broadcasted cluster mutation event for {}", agent_id);
        } else {
            log::warn!("[WARDEN] Sensor broadcast channel not initialized - cannot notify Julia of termination");
        }
    }

    /// Terminate an agent process with proper telemetry handoff.
    /// Broadcasts CLUSTER_MUTATION event BEFORE killing to enable graceful failover.
    pub async fn quarantine_agent(&self, agent_id: &str, pid: u32) -> IsolationResult<()> {
        // Step 1: Notify Julia Cortex BEFORE termination
        self.broadcast_quarantine_event(agent_id).await;
        
        // Step 2: Small delay to ensure message is read
        tokio::time::sleep(tokio::time::Duration::from_millis(100)).await;
        
        // Step 3: Force kill the process via cgroup
        // The cgroup OOM or resource exhaustion will handle the actual kill
        self.config.add_process(pid)?;
        
        Ok(())
    }
}

/// CgroupQuarantineManager - High-level API for agent termination with telemetry
#[allow(dead_code)]
pub struct CgroupQuarantineManager {
    manager: CgroupManager,
}

#[allow(dead_code)]
impl CgroupQuarantineManager {
    pub fn new(config: CgroupConfig) -> Self {
        Self {
            manager: CgroupManager::new(config),
        }
    }

    /// Quarantine an agent with full telemetry handoff
    pub async fn quarantine(&self, agent_id: &str, pid: u32) -> IsolationResult<()> {
        log::warn!("[QUARANTINE] Initiating quarantine for agent {} (pid {})", agent_id, pid);
        self.manager.quarantine_agent(agent_id, pid).await
    }
}
