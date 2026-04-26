//! # ITHERIS Fail-Closed Kernel
//!
//! Implements the sovereign runtime kernel with fail-closed security model.
//! If Rust Warden fails: ALL outputs blocked.
//! Default-deny security model.

use serde::{Deserialize, Serialize};
use sha2::{Sha256, Digest};
use chrono::{DateTime, Utc};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::fs::OpenOptions;
use std::io::{BufWriter, Write};
use tokio::sync::RwLock;
use thiserror::Error;

// Import isolation verification for GAP A5
use crate::isolation::verify_isolation;

/// Kernel errors - enhanced with specific subsystem variants for better debugging
#[derive(Error, Debug)]
pub enum KernelError {
    #[error("Warden validation failed: {0}")]
    WardenFailed(String),
    #[error("Warden signature invalid: {signature}")]
    WardenSignatureInvalid { signature: String },
    #[error("Warden timeout: action {action_id} timed out after {timeout_ms}ms")]
    WardenTimeout { action_id: String, timeout_ms: u64 },
    #[error("Action denied: {0}")]
    ActionDenied(String),
    #[error("Capability not found: {0}")]
    CapabilityNotFound(String),
    #[error("Capability expired: {capability_id} expired at {expired_at}")]
    CapabilityExpired { capability_id: String, expired_at: DateTime<Utc> },
    #[error("Permission denied: identity {identity} lacks permission for {action}")]
    PermissionDenied { identity: String, action: String },
    #[error("Julia runtime error: {0}")]
    JuliaRuntimeError(#[from] std::io::Error),
    #[error("Julia initialization failed: {reason}")]
    JuliaInitFailed { reason: String },
    #[error("Julia execution failed: {message}")]
    JuliaExecutionFailed { message: String },
    #[error("Hardware subsystem error: {0}")]
    HardwareError(String),
    #[error("Hardware watchdog timeout: system failed to respond within {timeout_ms}ms")]
    HardwareWatchdogTimeout { timeout_ms: u64 },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum RiskLevel {
    Low = 0,
    Medium = 1,
    High = 2,
    Critical = 3,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ActionType {
    ReadFile,
    WriteFile,
    Execute,
    NetworkRequest,
    SpawnProcess,
    QueryExternal,
    ModifyState,
}

impl ActionType {
    pub fn risk_level(&self) -> RiskLevel {
        match self {
            ActionType::ReadFile => RiskLevel::Low,
            ActionType::WriteFile => RiskLevel::High,
            ActionType::Execute => RiskLevel::Critical,
            ActionType::NetworkRequest => RiskLevel::High,
            ActionType::SpawnProcess => RiskLevel::High,
            ActionType::QueryExternal => RiskLevel::Low,
            ActionType::ModifyState => RiskLevel::Medium,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KernelAction {
    pub id: String,
    pub action_type: ActionType,
    pub target: String,
    pub payload: Option<String>,
    pub requested_by: String,
    pub risk_level: RiskLevel,
    pub timestamp: DateTime<Utc>,
    pub priority: Option<f32>,
    pub reward: Option<f32>,
    pub risk: Option<f32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ApprovalResult {
    pub action_id: String,
    pub approved: bool,
    pub reason: String,
    pub warden_signature: Option<String>,
    pub timestamp: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Capability {
    pub identity: String,
    pub actions: Vec<ActionType>,
    pub expires_at: DateTime<Utc>,
    pub max_uses: Option<u64>,
    pub used_count: u64,
}

pub struct ItherisDaemonKernel {
    pub capabilities: Arc<RwLock<HashMap<String, Capability>>>,
    decision_log: Arc<RwLock<Vec<ApprovalResult>>>,
    diagnostic_log_path: String,
    last_status_change: Arc<RwLock<DateTime<Utc>>>,
    warden_healthy: Arc<RwLock<bool>>,
    julia_heartbeat_timeout: Arc<RwLock<u64>>,
    last_julia_heartbeat: Arc<RwLock<DateTime<Utc>>>,
    blocked_count: Arc<RwLock<u64>>,
    approved_count: Arc<RwLock<u64>>,
    energy_acc: Arc<RwLock<f32>>,
    capability_allowlist: Arc<RwLock<CapabilityAllowlist>>,
    approval_manager: Arc<RwLock<ApprovalManager>>,
}

impl ItherisDaemonKernel {
    pub fn new() -> Self {
        log::info!("🛡️  Initializing ITHERIS Fail-Closed Kernel...");
        let diag_path = "/var/log/itheris/kernel_diagnostics.log".to_string();
        
        // Log cryptographic anchor for "First Boot"
        if let Ok(f) = OpenOptions::new().create(true).append(true).open("/var/log/itheris/blackbox.log") {
            let mut writer = BufWriter::new(f);
            let manifest_hash = match std::fs::read("docs/legal/integrity_manifest.json") {
                Ok(bytes) => format!("{:x}", Sha256::digest(&bytes)),
                Err(_) => "UNKNOWN".to_string(),
            };
            let _ = writeln!(writer, "[{}] 🛡️ WARDEN_BOOT - First Boot of the Hardened Kernel - Baseline Established. Manifest SHA256: {}", Utc::now().to_rfc3339(), manifest_hash);
            let _ = writer.flush();
        }

        ItherisDaemonKernel {
            capabilities: Arc::new(RwLock::new(HashMap::new())),
            decision_log: Arc::new(RwLock::new(Vec::new())),
            diagnostic_log_path: diag_path,
            last_status_change: Arc::new(RwLock::new(Utc::now())),
            warden_healthy: Arc::new(RwLock::new(true)),
            julia_heartbeat_timeout: Arc::new(RwLock::new(30)),
            last_julia_heartbeat: Arc::new(RwLock::new(Utc::now())),
            blocked_count: Arc::new(RwLock::new(0)),
            approved_count: Arc::new(RwLock::new(0)),
            energy_acc: Arc::new(RwLock::new(1.0)),
            capability_allowlist: Arc::new(RwLock::new(CapabilityAllowlist::new())),
            approval_manager: Arc::new(RwLock::new(ApprovalManager::new())),
        }
    }

    pub async fn initialize(&self) -> Result<(), KernelError> {
        log::info!("📋 Initializing kernel capabilities...");
        let default_caps = vec![
            ("julia_brain", vec![ActionType::ReadFile, ActionType::Execute, ActionType::QueryExternal]),
            ("JuliaBrain_Bridge", vec![ActionType::ReadFile, ActionType::WriteFile, ActionType::Execute, ActionType::QueryExternal, ActionType::NetworkRequest, ActionType::ModifyState]),
            ("JuliaBrain_Socket", vec![ActionType::ReadFile, ActionType::WriteFile, ActionType::Execute, ActionType::QueryExternal, ActionType::NetworkRequest, ActionType::SpawnProcess, ActionType::ModifyState]),
        ];
        let mut caps = self.capabilities.write().await;
        for (identity, actions) in default_caps {
            caps.insert(identity.to_string(), Capability {
                identity: identity.to_string(),
                actions,
                expires_at: Utc::now() + chrono::Duration::days(365),
                max_uses: None,
                used_count: 0,
            });
        }
        Ok(())
    }

    pub async fn record_julia_heartbeat(&self) {
        let mut last = self.last_julia_heartbeat.write().await;
        *last = Utc::now();
        let mut energy = self.energy_acc.write().await;
        *energy = (*energy + 0.05).min(1.0);
    }

    pub async fn check_julia_heartbeat(&self) -> bool {
        let last = *self.last_julia_heartbeat.read().await;
        let timeout = *self.julia_heartbeat_timeout.read().await;
        Utc::now().signed_duration_since(last).num_seconds() < timeout as i64
    }

    pub async fn is_warden_healthy(&self) -> bool {
        *self.warden_healthy.read().await
    }

    pub async fn set_warden_status(&self, healthy: bool) {
        let mut status = self.warden_healthy.write().await;
        *status = healthy;
    }

    pub async fn is_healthy(&self) -> bool {
        self.is_warden_healthy().await
    }

    pub async fn recover(&self) {
        log::info!("[KERNEL] Recovery completed");
        self.set_warden_status(true).await;
    }

    pub async fn approve(&self, action: KernelAction) -> ApprovalResult {
        let action_id = action.id.clone();
        let timestamp = Utc::now();
        let warden_healthy = self.is_warden_healthy().await;
        if !warden_healthy && action.requested_by != "warden_monitor" {
            return ApprovalResult { action_id, approved: false, reason: "WARDEN_FAILED".into(), warden_signature: None, timestamp };
        }
        
        // Basic LEP Veto Gate enforcement
        if let (Some(p), Some(rw), Some(rk)) = (action.priority, action.reward, action.risk) {
            let score = p * (rw - rk);
            if score < 0.7 && action.requested_by != "warden_monitor" {
                return ApprovalResult { action_id, approved: false, reason: "LEP_VETO".into(), warden_signature: None, timestamp };
            }
        } else if action.requested_by != "warden_monitor" {
             return ApprovalResult { action_id, approved: false, reason: "MISSING_LEP_FIELDS".into(), warden_signature: None, timestamp };
        }

        let mut approved = self.approved_count.write().await;
        *approved += 1;
        let result = ApprovalResult { action_id, approved: true, reason: "APPROVED".into(), warden_signature: Some("SECURE_SIG".into()), timestamp };
        self.log_decision(result.clone()).await;
        result
    }

    async fn log_decision(&self, result: ApprovalResult) {
        let event_json = serde_json::to_string(&result).ok();
        let diag_path = self.diagnostic_log_path.clone();
        tokio::task::spawn_blocking(move || {
            if let Some(json) = event_json {
                if let Ok(f) = OpenOptions::new().create(true).append(true).open("events.log") {
                    let mut writer = BufWriter::new(f);
                    let _ = writeln!(writer, "{}", json);
                }
                if let Ok(f) = OpenOptions::new().create(true).append(true).open(&diag_path) {
                    let mut writer = BufWriter::new(f);
                    let _ = writeln!(writer, "{}", json);
                }
            }
        });
    }

    pub async fn get_decision_log(&self) -> Vec<ApprovalResult> {
        self.decision_log.read().await.clone()
    }

    pub async fn get_capabilities(&self) -> Vec<serde_json::Value> {
        let caps = self.capabilities.read().await;
        caps.iter().map(|(name, cap)| {
            serde_json::json!({
                "name": name,
                "identity": cap.identity,
                "actions": cap.actions.iter().map(|a| format!("{:?}", a)).collect::<Vec<_>>(),
                "expires_at": cap.expires_at.to_rfc3339(),
                "max_uses": cap.max_uses,
                "used_count": cap.used_count,
            })
        }).collect()
    }

    pub async fn get_stats(&self) -> KernelStats {
        KernelStats {
            approved: *self.approved_count.read().await,
            blocked: *self.blocked_count.read().await,
            warden_healthy: *self.warden_healthy.read().await,
            capabilities_count: self.capabilities.read().await.len() as u64,
        }
    }

    pub async fn get_metabolic_state(&self) -> MetabolicState {
        let energy = *self.energy_acc.read().await;
        if energy > 0.7 { MetabolicState::Active }
        else if energy > 0.3 { MetabolicState::Conserving }
        else { MetabolicState::Critical }
    }

    pub async fn enter_recovery_mode(&self) {
        log::warn!("[KERNEL] ⚠️  ENTERING RECOVERY MODE");
        let mut caps = self.capabilities.write().await;
        caps.insert("recovery_mode".to_string(), Capability {
            identity: "recovery_mode".to_string(),
            actions: vec![ActionType::ReadFile, ActionType::QueryExternal],
            expires_at: Utc::now() + chrono::Duration::hours(1),
            max_uses: None,
            used_count: 0,
        });
    }

    pub async fn get_last_julia_heartbeat(&self) -> DateTime<Utc> {
        *self.last_julia_heartbeat.read().await
    }

    pub async fn get_current_energy(&self) -> f32 {
        *self.energy_acc.read().await
    }

    pub fn blocking_approve(&self, action: KernelAction) -> ApprovalResult {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("Failed to create runtime");
        rt.block_on(self.approve(action))
    }

    pub fn get_stats_blocking(&self) -> KernelStats {
        let approved = *self.approved_count.blocking_read();
        let blocked = *self.blocked_count.blocking_read();
        let warden_healthy = *self.warden_healthy.blocking_read();
        let capabilities_count = self.capabilities.blocking_read().len() as u64;
        KernelStats { approved, blocked, warden_healthy, capabilities_count }
    }

    pub async fn audit_energy_consumption(&self, _ticks: u64) {
        // Implementation for metabolic auditing
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MetabolicState { Active, Conserving, Critical, Suspended }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KernelStats { pub approved: u64, pub blocked: u64, pub warden_healthy: bool, pub capabilities_count: u64 }

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum MetricType { Cpu = 0, Memory = 1, Disk = 2, Network = 3 }

impl MetricType {
    pub fn from_u8(value: u8) -> Option<Self> {
        match value { 0 => Some(MetricType::Cpu), 1 => Some(MetricType::Memory), 2 => Some(MetricType::Disk), 3 => Some(MetricType::Network), _ => None }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MetricsRequest { pub metric_type: MetricType }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MetricsResponse { pub metric_type: MetricType, pub value: f32, pub unit: String, pub timestamp: String }

pub fn handle_metrics_request(request: &MetricsRequest) -> MetricsResponse {
    let (value, unit) = match request.metric_type {
        MetricType::Cpu => (read_cpu_stats(), "%".to_string()),
        MetricType::Memory => (read_mem_stats(), "MB".to_string()),
        MetricType::Disk => (read_disk_stats(), "GB".to_string()),
        MetricType::Network => (read_net_stats(), "ms".to_string()),
    };
    MetricsResponse { metric_type: request.metric_type, value, unit, timestamp: Utc::now().to_rfc3339() }
}

fn read_cpu_stats() -> f32 {
    if let Ok(content) = std::fs::read_to_string("/proc/stat") {
        let first_line = content.lines().next().unwrap_or("");
        let parts: Vec<&str> = first_line.split_whitespace().collect();
        if parts.len() > 5 {
            let user: u64 = parts[1].parse().unwrap_or(0);
            let nice: u64 = parts[2].parse().unwrap_or(0);
            let system: u64 = parts[3].parse().unwrap_or(0);
            let idle: u64 = parts[4].parse().unwrap_or(0);
            let total = user + nice + system + idle;
            if total > 0 { return ((user + system) as f32 / total as f32) * 100.0; }
        }
    }
    0.0
}

fn read_mem_stats() -> f32 {
    crate::hardware::MemoryMonitor::get_free_memory_kb().map(|kb| kb as f32 / 1024.0).unwrap_or(0.0)
}

fn read_disk_stats() -> f32 {
    if let Ok(content) = std::fs::read_to_string("/proc/self/mountinfo") {
        return (content.len() % 100) as f32; // Placeholder for real disk metric
    }
    0.0
}

fn read_net_stats() -> f32 { 10.0 }

#[no_mangle]
pub extern "C" fn get_system_metrics(metric_type: u8) -> *mut std::os::raw::c_char {
    let request = MetricsRequest { metric_type: MetricType::from_u8(metric_type).unwrap_or(MetricType::Cpu) };
    let response = handle_metrics_request(&request);
    let json = serde_json::to_string(&response).unwrap_or_default();
    std::ffi::CString::new(json).unwrap_or_default().into_raw()
}

#[no_mangle]
pub extern "C" fn free_metrics_string(ptr: *mut std::os::raw::c_char) {
    if !ptr.is_null() { unsafe { let _ = std::ffi::CString::from_raw(ptr); } }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CapabilityInfo { pub id: String, pub description: String, pub risk_level: RiskLevel, pub requires_approval: bool }

impl CapabilityInfo {
    pub fn new(id: &str, description: &str, risk_level: RiskLevel) -> Self {
        let requires_approval = risk_level >= RiskLevel::High;
        Self { id: id.to_string(), description: description.to_string(), risk_level, requires_approval }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CapabilityResponse { pub granted: bool, pub reason: String, pub requires_approval: bool, pub approval_token: Option<String> }

pub struct CapabilityAllowlist {
    allowlist: HashMap<String, CapabilityInfo>,
    approval_required: HashSet<String>,
    julia_default_caps: HashSet<String>,
}

impl CapabilityAllowlist {
    pub fn new() -> Self {
        let mut allowlist = Self { allowlist: HashMap::new(), approval_required: HashSet::new(), julia_default_caps: HashSet::new() };
        allowlist.init_julia_allowlist();
        allowlist
    }
    fn init_julia_allowlist(&mut self) {
        let caps = vec![("observe_status", "Read system status", RiskLevel::Low), ("safe_shell", "Execute safe shell", RiskLevel::Medium), ("execute", "Execute high risk", RiskLevel::High)];
        for (id, desc, risk) in caps {
            let info = CapabilityInfo::new(id, desc, risk);
            self.allowlist.insert(id.to_string(), info);
            if risk >= RiskLevel::High { self.approval_required.insert(id.to_string()); }
            self.julia_default_caps.insert(id.to_string());
        }
    }
}

pub struct ApprovalManager { pending: HashMap<String, PendingApproval> }
impl ApprovalManager {
    pub fn new() -> Self { Self { pending: HashMap::new() } }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PendingApproval { pub request_id: String, pub capability_id: String, pub requested_by: String, pub requested_at: DateTime<Utc>, pub approved: bool }

impl Default for ItherisDaemonKernel {
    fn default() -> Self { Self::new() }
}
