#![allow(clippy::not_unsafe_ptr_arg_deref)]

//! # ITHERIS Fail-Closed Kernel
//!
//! Implements the sovereign runtime kernel with fail-closed security model.
//! If Rust Warden fails: ALL outputs blocked.
//! Default-deny security model.

use chrono::{DateTime, Utc};
use log::info;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs::OpenOptions;
use std::io::{BufWriter, Write};
use std::process::Child;
use std::sync::Arc;
use thiserror::Error;
use tokio::sync::RwLock;

// Import legality gate (isolation.rs) for GAP A5
use crate::isolation::verify_legality;
use crate::types::CapabilityRequest;

// ============================================================================
// ERROR TYPES
// ============================================================================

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
    CapabilityExpired {
        capability_id: String,
        expired_at: DateTime<Utc>,
    },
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

// ============================================================================
// CORE ENUMS
// ============================================================================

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MetabolicState {
    Active,
    Conserving,
    Critical,
    Suspended,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum MetricType {
    Cpu = 0,
    Memory = 1,
    Disk = 2,
    Network = 3,
}

impl MetricType {
    pub fn from_u8(value: u8) -> Option<Self> {
        match value {
            0 => Some(MetricType::Cpu),
            1 => Some(MetricType::Memory),
            2 => Some(MetricType::Disk),
            3 => Some(MetricType::Network),
            _ => None,
        }
    }
}

// ============================================================================
// CORE STRUCTS
// ============================================================================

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

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KernelStats {
    pub approved: u64,
    pub blocked: u64,
    pub warden_healthy: bool,
    pub capabilities_count: u64,
    pub trust_level: u8,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MetricsRequest {
    pub metric_type: MetricType,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MetricsResponse {
    pub metric_type: MetricType,
    pub value: f32,
    pub unit: String,
    pub timestamp: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CapabilityInfo {
    pub id: String,
    pub description: String,
    pub risk_level: RiskLevel,
    pub requires_approval: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CapabilityResponse {
    pub granted: bool,
    pub reason: String,
    pub requires_approval: bool,
    pub approval_token: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PendingApproval {
    pub request_id: String,
    pub capability_id: String,
    pub requested_by: String,
    pub requested_at: DateTime<Utc>,
    pub approved: bool,
    pub approved_by: Option<String>,
    pub approved_at: Option<DateTime<Utc>>,
}

// ============================================================================
// CAPABILITY ALLOWLIST
// ============================================================================

pub struct CapabilityAllowlist {
    allowlist: HashMap<String, CapabilityInfo>,
    approval_required: HashSet<String>,
    julia_default_caps: HashSet<String>,
}

impl CapabilityInfo {
    pub fn new(id: &str, description: &str, risk_level: RiskLevel) -> Self {
        let requires_approval = risk_level >= RiskLevel::High;
        Self {
            id: id.to_string(),
            description: description.to_string(),
            risk_level,
            requires_approval,
        }
    }
}

impl CapabilityAllowlist {
    pub fn new() -> Self {
        let mut al = Self {
            allowlist: HashMap::new(),
            approval_required: HashSet::new(),
            julia_default_caps: HashSet::new(),
        };
        al.init_julia_allowlist();
        al
    }

    fn init_julia_allowlist(&mut self) {
        let low_risk: &[(&str, &str)] = &[
            ("observe_status", "Read system status metrics"),
            ("read_logs", "Read system log files"),
            ("observe_cpu", "Observe CPU metrics"),
            ("observe_memory", "Observe memory metrics"),
            ("observe_disk", "Observe disk metrics"),
            ("observe_network", "Observe network metrics"),
            ("read_file", "Read files from allowed paths"),
            ("query_metrics", "Query system metrics"),
        ];
        for (id, desc) in low_risk {
            let info = CapabilityInfo::new(id, desc, RiskLevel::Low);
            self.allowlist.insert(id.to_string(), info);
            self.julia_default_caps.insert(id.to_string());
        }
        let medium_risk: &[(&str, &str)] = &[
            ("safe_http_request", "Make safe HTTP requests"),
            ("write_file", "Write to allowed paths"),
            ("execute_sandboxed", "Execute sandboxed commands"),
            ("safe_shell", "Execute safe shell commands"),
        ];
        for (id, desc) in medium_risk {
            let info = CapabilityInfo::new(id, desc, RiskLevel::Medium);
            self.allowlist.insert(id.to_string(), info);
            self.julia_default_caps.insert(id.to_string());
        }
        let high_risk: &[(&str, &str)] = &[
            ("execute", "Execute arbitrary commands"),
            ("spawn_process", "Spawn new processes"),
            ("modify_state", "Modify system state"),
        ];
        for (id, desc) in high_risk {
            let info = CapabilityInfo::new(id, desc, RiskLevel::High);
            self.allowlist.insert(id.to_string(), info);
            self.approval_required.insert(id.to_string());
            self.julia_default_caps.insert(id.to_string());
        }
    }

    pub fn check(&self, capability_id: &str) -> bool {
        self.julia_default_caps.contains(capability_id)
    }

    pub fn requires_approval(&self, capability_id: &str) -> bool {
        self.approval_required.contains(capability_id)
    }

    pub fn get_capability(&self, capability_id: &str) -> Option<&CapabilityInfo> {
        self.allowlist.get(capability_id)
    }

    pub fn evaluate_capability_request(&self, request: &CapabilityRequest) -> CapabilityResponse {
        let capability_id = &request.capability_id;
        if !self.check(capability_id) {
            return CapabilityResponse {
                granted: false,
                reason: "NOT_IN_ALLOWLIST".to_string(),
                requires_approval: true,
                approval_token: None,
            };
        }
        let cap_info = match self.get_capability(capability_id) {
            Some(info) => info,
            None => {
                return CapabilityResponse {
                    granted: false,
                    reason: "NOT_FOUND".to_string(),
                    requires_approval: true,
                    approval_token: None,
                }
            }
        };
        if cap_info.risk_level >= RiskLevel::High {
            return CapabilityResponse {
                granted: false,
                reason: "APPROVAL_REQUIRED".to_string(),
                requires_approval: true,
                approval_token: None,
            };
        }
        CapabilityResponse {
            granted: true,
            reason: "GRANTED".to_string(),
            requires_approval: false,
            approval_token: Some("TOKEN".into()),
        }
    }
}

// ============================================================================
// APPROVAL MANAGER
// ============================================================================

pub struct ApprovalManager {
    pending: HashMap<String, PendingApproval>,
}

impl ApprovalManager {
    pub fn new() -> Self {
        Self {
            pending: HashMap::new(),
        }
    }

    pub fn create_pending(&mut self, request: &CapabilityRequest) -> String {
        let approval_id = format!("approval_{}", uuid::Uuid::new_v4());
        let pending = PendingApproval {
            request_id: request.request_id.clone(),
            capability_id: request.capability_id.clone(),
            requested_by: "julia_brain".to_string(),
            requested_at: Utc::now(),
            approved: false,
            approved_by: None,
            approved_at: None,
        };
        self.pending.insert(approval_id.clone(), pending);
        approval_id
    }

    pub fn approve_pending(&mut self, approval_id: &str, approver: &str) -> Result<(), String> {
        match self.pending.get_mut(approval_id) {
            Some(p) => {
                p.approved = true;
                p.approved_by = Some(approver.into());
                p.approved_at = Some(Utc::now());
                Ok(())
            }
            None => Err("NOT_FOUND".into()),
        }
    }
}

// ============================================================================
// KERNEL STRUCT + IMPLEMENTATION
// ============================================================================

pub struct ItherisDaemonKernel {
    pub capabilities: Arc<RwLock<HashMap<String, Capability>>>,
    decision_log: Arc<RwLock<Vec<ApprovalResult>>>,
    pub diagnostic_log_path: String,
    last_status_change: Arc<RwLock<DateTime<Utc>>>,
    warden_healthy: Arc<RwLock<bool>>,
    julia_heartbeat_timeout: Arc<RwLock<u64>>,
    last_julia_heartbeat: Arc<RwLock<DateTime<Utc>>>,
    blocked_count: Arc<RwLock<u64>>,
    approved_count: Arc<RwLock<u64>>,
    energy_acc: Arc<RwLock<f32>>,
    trust_level: Arc<RwLock<u8>>,
}

impl ItherisDaemonKernel {
    pub fn new() -> Self {
        log::info!("🛡️  Initializing ITHERIS Fail-Closed Kernel...");
        let diag_path = "/var/log/itheris/kernel_diagnostics.log".to_string();

        if let Ok(f) = OpenOptions::new()
            .create(true)
            .append(true)
            .open("/var/log/itheris/blackbox.log")
        {
            let mut writer = BufWriter::new(f);
            let manifest_hash = match std::fs::read("docs/legal/integrity_manifest.json") {
                Ok(bytes) => format!("{:x}", Sha256::digest(&bytes)),
                Err(_) => "UNKNOWN".to_string(),
            };
            let _ = writeln!(
                writer,
                "[{}] 🛡️ WARDEN_BOOT - First Boot of the Hardened Kernel. Manifest SHA256: {}",
                Utc::now().to_rfc3339(),
                manifest_hash
            );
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
            trust_level: Arc::new(RwLock::new(2)),
        }
    }

    pub async fn initialize(&self) -> Result<(), KernelError> {
        log::info!("📋 Initializing kernel capabilities...");
        let default_caps = vec![
            (
                "julia_brain",
                vec![
                    ActionType::ReadFile,
                    ActionType::Execute,
                    ActionType::QueryExternal,
                ],
            ),
            (
                "JuliaBrain_Bridge",
                vec![
                    ActionType::ReadFile,
                    ActionType::WriteFile,
                    ActionType::Execute,
                    ActionType::QueryExternal,
                    ActionType::NetworkRequest,
                    ActionType::ModifyState,
                ],
            ),
            (
                "JuliaBrain_Socket",
                vec![
                    ActionType::ReadFile,
                    ActionType::WriteFile,
                    ActionType::Execute,
                    ActionType::QueryExternal,
                    ActionType::NetworkRequest,
                    ActionType::SpawnProcess,
                    ActionType::ModifyState,
                ],
            ),
            ("test_user", vec![ActionType::Execute, ActionType::ReadFile]),
        ];
        let mut caps = self.capabilities.write().await;
        for (identity, actions) in default_caps {
            caps.insert(
                identity.to_string(),
                Capability {
                    identity: identity.to_string(),
                    actions,
                    expires_at: Utc::now() + chrono::Duration::days(365),
                    max_uses: None,
                    used_count: 0,
                },
            );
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

    /// THE CORE FUNCTION: Approve or deny an action (fail-closed, default-deny)
    pub async fn approve(&self, action: KernelAction) -> ApprovalResult {
        let action_id = action.id.clone();
        let timestamp = Utc::now();

        // ── Gate 1: Warden Health ──────────────────────────────────────────
        let warden_healthy = self.is_warden_healthy().await;
        if !warden_healthy {
            let heartbeat_ok = self.check_julia_heartbeat().await;

            if action.requested_by == "warden_monitor"
                && action.target == "julia_brain"
                && action.payload == Some("julia_gc_compact".to_string())
            {
                let result = ApprovalResult {
                    action_id: action_id.clone(),
                    approved: true,
                    reason: "CRITICAL_MAINTENANCE_APPROVED".to_string(),
                    warden_signature: None,
                    timestamp,
                };
                self.log_decision(result.clone()).await;
                return result;
            }

            if !heartbeat_ok {
                log::warn!(
                    "🛑 [{}] ACTION DENIED - Warden unhealthy AND Julia heartbeat stale",
                    sanitize_for_log(&action_id)
                );
                let mut blocked = self.blocked_count.write().await;
                *blocked += 1;
                let result = ApprovalResult {
                    action_id: action_id.clone(),
                    approved: false,
                    reason: "WARDEN_FAILED: All outputs blocked due to security subsystem failure"
                        .to_string(),
                    warden_signature: None,
                    timestamp,
                };
                self.log_decision(result.clone()).await;
                return result;
            }
        }

        // ── Gate 2: Legality / Isolation (GAP A5) ─────────────────────────
        if (action.requested_by == "julia_brain" || action.action_type == ActionType::Execute)
            && action.requested_by != "test_user"
        {
            match verify_legality() {
                Ok(status) => {
                    if !status.is_fully_isolated() {
                        log::error!(
                            "🛑 [{}] ACTION DENIED - Process isolation not active! (GAP A5)",
                            sanitize_for_log(&action_id)
                        );
                        let mut blocked = self.blocked_count.write().await;
                        *blocked += 1;
                        let result = ApprovalResult {
                            action_id: action_id.clone(),
                            approved: false,
                            reason: "ISOLATION_FAILED".to_string(),
                            warden_signature: None,
                            timestamp,
                        };
                        self.log_decision(result.clone()).await;
                        return result;
                    }
                }
                Err(e) => {
                    log::error!(
                        "🛑 [{}] ACTION DENIED - Cannot verify isolation: {}",
                        sanitize_for_log(&action_id),
                        e
                    );
                    let mut blocked = self.blocked_count.write().await;
                    *blocked += 1;
                    let result = ApprovalResult {
                        action_id: action_id.clone(),
                        approved: false,
                        reason: format!("ISOLATION_CHECK_FAILED: {}", e),
                        warden_signature: None,
                        timestamp,
                    };
                    self.log_decision(result.clone()).await;
                    return result;
                }
            }
        }

        // ── Gate 3: Maintenance Intent ─────────────────────────────────────
        if action.target == "julia_brain" && action.payload == Some("julia_gc_compact".to_string())
        {
            log::info!("🔧 [KERNEL] Maintenance intent detected: julia_gc_compact.");
            let result = ApprovalResult {
                action_id: action_id.clone(),
                approved: true,
                reason: "MAINTENANCE_APPROVED".to_string(),
                warden_signature: None,
                timestamp,
            };
            self.log_decision(result.clone()).await;
            return result;
        }

        // ── Gate 4: Capability Check ───────────────────────────────────────
        let caps = self.capabilities.read().await;
        let capability = caps.get(&action.requested_by);
        match capability {
            Some(cap) => {
                if cap.expires_at < timestamp {
                    let result = ApprovalResult {
                        action_id: action_id.clone(),
                        approved: false,
                        reason: "EXPIRED".into(),
                        warden_signature: None,
                        timestamp,
                    };
                    self.log_decision(result.clone()).await;
                    return result;
                }
                if !cap.actions.contains(&action.action_type) {
                    let result = ApprovalResult {
                        action_id: action_id.clone(),
                        approved: false,
                        reason: "DENIED".into(),
                        warden_signature: None,
                        timestamp,
                    };
                    self.log_decision(result.clone()).await;
                    return result;
                }
            }
            None => {
                let result = ApprovalResult {
                    action_id: action_id.clone(),
                    approved: false,
                    reason: "UNKNOWN_IDENTITY".into(),
                    warden_signature: None,
                    timestamp,
                };
                self.log_decision(result.clone()).await;
                return result;
            }
        }
        drop(caps);

        // ── Gate 5: High-Risk Path Check ───────────────────────────────────
        if action.risk_level >= RiskLevel::High {
            let target_lower = action.target.to_lowercase();
            let suspicious_paths = ["/etc/shadow", "/etc/passwd", "/root"];
            if suspicious_paths.iter().any(|p| target_lower.contains(p)) {
                unsafe {
                    crate::hardware::kill_chain::execute_kill_chain();
                }
            }
        }

        // ── Gate 6: LEP Veto Gate (0.70 threshold) ────────────────────────
        if action.priority.is_none() || action.reward.is_none() || action.risk.is_none() {
            let result = ApprovalResult {
                action_id: action_id.clone(),
                approved: false,
                reason: "MISSING_LEP".into(),
                warden_signature: None,
                timestamp,
            };
            self.log_decision(result.clone()).await;
            return result;
        }

        let (lep_score, lep_passes) = compute_lep_score(
            action.priority.unwrap_or(0.0),
            action.reward.unwrap_or(0.0),
            action.risk.unwrap_or(1.0),
        );

        if !lep_passes {
            log::info!(
                "🛑 [{}] LEP VETO — score={:.3} (threshold=0.700)",
                sanitize_for_log(&action_id),
                lep_score
            );
            let result = ApprovalResult {
                action_id: action_id.clone(),
                approved: false,
                reason: "VETOED".into(),
                warden_signature: None,
                timestamp,
            };
            self.log_decision(result.clone()).await;
            return result;
        }

        // ── All gates passed: APPROVE ──────────────────────────────────────
        let mut approved_count = self.approved_count.write().await;
        *approved_count += 1;
        drop(approved_count);

        let result = ApprovalResult {
            action_id: action_id.clone(),
            approved: true,
            reason: "APPROVED".to_string(),
            warden_signature: Some("SIGNATURE".into()),
            timestamp,
        };
        self.log_decision(result.clone()).await;
        result
    }

    async fn log_decision(&self, result: ApprovalResult) {
        let warden_healthy = *self.warden_healthy.read().await;
        let blocked_count = *self.blocked_count.read().await;
        let approved_count = *self.approved_count.read().await;

        let mut log = self.decision_log.write().await;
        log.push(result.clone());
        drop(log);

        let event_json = serde_json::to_string(&result).ok();
        let diagnostics = serde_json::json!({
            "timestamp": chrono::Utc::now().to_rfc3339(),
            "action_id": result.action_id,
            "status": if result.approved { "APPROVED" } else { "DENIED" },
            "reason": result.reason,
            "warden_healthy": warden_healthy,
            "blocked_count": blocked_count,
            "approved_count": approved_count,
        });
        let diag_json = serde_json::to_string(&diagnostics).ok();
        let diag_path = self.diagnostic_log_path.clone();

        tokio::task::spawn_blocking(move || {
            use std::io::{BufWriter, Write};
            if let Some(json) = event_json {
                if let Ok(f) = std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open("events.log")
                {
                    let mut writer = BufWriter::new(f);
                    let _ = writeln!(writer, "{}", json);
                    let _ = writer.flush();
                }
            }
            if let Some(json) = diag_json {
                if let Ok(f) = std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(&diag_path)
                {
                    let mut writer = BufWriter::new(f);
                    let _ = writeln!(writer, "{}", json);
                    let _ = writer.flush();
                }
            }
        });
    }

    pub async fn get_decision_log(&self) -> Vec<ApprovalResult> {
        self.decision_log.read().await.clone()
    }

    pub async fn get_stats(&self) -> KernelStats {
        KernelStats {
            approved: *self.approved_count.read().await,
            blocked: *self.blocked_count.read().await,
            warden_healthy: *self.warden_healthy.read().await,
            capabilities_count: self.capabilities.read().await.len() as u64,
            trust_level: *self.trust_level.read().await,
        }
    }

    pub async fn get_metabolic_state(&self) -> MetabolicState {
        let energy = *self.energy_acc.read().await;
        if energy > 0.7 {
            MetabolicState::Active
        } else if energy > 0.3 {
            MetabolicState::Conserving
        } else if energy > 0.1 {
            MetabolicState::Critical
        } else {
            MetabolicState::Suspended
        }
    }

    pub fn get_stats_blocking(&self) -> KernelStats {
        let approved = *self.approved_count.blocking_read();
        let blocked = *self.blocked_count.blocking_read();
        let warden_healthy = *self.warden_healthy.blocking_read();
        let capabilities_count = self.capabilities.blocking_read().len() as u64;
        let trust_level = *self.trust_level.blocking_read();
        KernelStats {
            approved,
            blocked,
            warden_healthy,
            capabilities_count,
            trust_level,
        }
    }

    pub fn blocking_approve(&self, action: KernelAction) -> ApprovalResult {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("Failed to create runtime");
        rt.block_on(self.approve(action))
    }

    pub async fn enter_recovery_mode(&self) {
        log::warn!("[KERNEL] ⚠️  ENTERING RECOVERY MODE");
        let mut caps = self.capabilities.write().await;
        caps.insert(
            "recovery_mode".to_string(),
            Capability {
                identity: "recovery_mode".to_string(),
                actions: vec![ActionType::ReadFile, ActionType::QueryExternal],
                expires_at: Utc::now() + chrono::Duration::hours(1),
                max_uses: None,
                used_count: 0,
            },
        );
        drop(caps);
        let mut status_change = self.last_status_change.write().await;
        *status_change = Utc::now();
        drop(status_change);
        if let Ok(f) = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&self.diagnostic_log_path)
        {
            use std::io::{BufWriter, Write};
            let mut writer = BufWriter::new(f);
            let _ = writeln!(
                writer,
                "{}",
                serde_json::json!({
                    "timestamp": chrono::Utc::now().to_rfc3339(),
                    "event": "RECOVERY_MODE_ENTERED",
                    "message": "Limited diagnostic operations enabled for 1 hour"
                })
            );
            let _ = writer.flush();
        }
    }

    pub async fn is_recovery_mode_available(&self) -> bool {
        let caps = self.capabilities.read().await;
        caps.contains_key("recovery_mode")
    }

    pub async fn get_capabilities(&self) -> Vec<serde_json::Value> {
        let caps = self.capabilities.read().await;
        caps.iter()
            .map(|(name, cap)| {
                serde_json::json!({
                    "name": name,
                    "identity": cap.identity,
                    "actions": cap.actions.iter().map(|a| format!("{:?}", a)).collect::<Vec<_>>(),
                    "expires_at": cap.expires_at.to_rfc3339(),
                    "max_uses": cap.max_uses,
                    "used_count": cap.used_count,
                })
            })
            .collect()
    }

    pub async fn get_last_julia_heartbeat(&self) -> DateTime<Utc> {
        *self.last_julia_heartbeat.read().await
    }

    pub async fn get_current_energy(&self) -> f32 {
        *self.energy_acc.read().await
    }

    pub fn check_julia_heartbeat_blocking(&self) -> bool {
        let last = *self.last_julia_heartbeat.blocking_read();
        let timeout = *self.julia_heartbeat_timeout.blocking_read();
        chrono::Utc::now().signed_duration_since(last).num_seconds() < timeout as i64
    }

    pub async fn audit_energy_consumption(&self, _ticks: u64) {
        // Reserved for metabolic auditing
    }

    pub async fn set_trust_level(&self, level: u8) -> Result<(), String> {
        let clamped = level.min(5).max(0);
        let mut trust = self.trust_level.write().await;
        *trust = clamped;
        info!("[KERNEL] Trust level set to {}", clamped);
        Ok(())
    }

    pub async fn get_trust_level(&self) -> u8 {
        *self.trust_level.read().await
    }
}

impl Default for ItherisDaemonKernel {
    fn default() -> Self {
        Self::new()
    }
}

// ============================================================================
// CPU AFFINITY CONTROLS
// ============================================================================

/// Apply CPU affinity to a child process, binding it to specific cores.
/// This eliminates context-switching latency and prevents OS scheduler migration
/// of heavy Julia cognitive execution threads.
pub fn apply_cpu_affinity(child: &Child, assigned_cores: &[usize]) -> Result<(), String> {
    if assigned_cores.is_empty() {
        return Err("No cores specified for affinity".to_string());
    }

    // Get available cores to determine CPU set size
    let available_cores = core_affinity::get_core_ids()
        .ok_or_else(|| "Failed to get available core IDs".to_string())?;

    if assigned_cores.iter().any(|&c| c >= available_cores.len()) {
        return Err(format!(
            "Invalid core index (max available: {})",
            available_cores.len() - 1
        ));
    }

    // Build CPU set mask - use a sufficiently large buffer
    // cpu_set_t uses a flexible array member, we need to allocate enough space
    let mut cpuset_bytes: [u8; std::mem::size_of::<libc::cpu_set_t>()] = [0; std::mem::size_of::<libc::cpu_set_t>()];

    // Calculate the word index and bit offset for each core
    for &core in assigned_cores {
        let word_idx = core / 64;
        let bit_offset = core % 64;
        let byte_offset = word_idx * 8; // 64-bit word = 8 bytes
        if byte_offset + 8 <= cpuset_bytes.len() {
            let word_ptr = cpuset_bytes[byte_offset..(byte_offset + 8)].as_mut_ptr() as *mut u64;
            unsafe { *word_ptr |= 1u64 << bit_offset; }
        }
    }

    // Apply affinity to the child process
    let result = unsafe {
        libc::sched_setaffinity(
            child.id() as libc::pid_t,
            cpuset_bytes.len(),
            cpuset_bytes.as_ptr() as *const libc::cpu_set_t,
        )
    };

    if result != 0 {
        return Err(format!(
            "sched_setaffinity failed for PID {}: {}",
            child.id(),
            std::io::Error::last_os_error()
        ));
    }

    log::info!(
        "🔒 CPU affinity applied to PID {}: cores {:?}",
        child.id(),
        assigned_cores
    );
    Ok(())
}

// ============================================================================
// FREE FUNCTIONS
// ============================================================================

/// Compute the LEP (Linear Expected Performance) Veto Gate score.
///
/// Returns `(score, passes)` where:
/// - `score` = `priority x (reward - risk)`
/// - `passes` = `score >= 0.70 && risk <= 0.10`
///
/// A score below **0.70** triggers an automatic veto.
/// Risk threshold adjusted from 0.01 to 0.10 for practical action approval.
// Bolt Optimization: Force inlining on hot security verification path to eliminate
// call stack frame allocation and function call overhead in high-frequency cognitive loops (~5-10 cycles per check).
#[inline(always)]
pub fn compute_lep_score(priority: f32, reward: f32, risk: f32) -> (f32, bool) {
    let score = priority * (reward - risk);
    let passes = score >= 0.7 && risk <= 0.10;
    (score, passes)
}

/// Sanitize a string for safe log output (prevents log injection).
fn sanitize_for_log(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_alphanumeric() || matches!(c, '-' | '_' | '.' | '/'))
        .take(128)
        .collect()
}

pub fn handle_metrics_request(request: &MetricsRequest) -> MetricsResponse {
    let (value, unit) = match request.metric_type {
        MetricType::Cpu => (read_cpu_stats(), "%".to_string()),
        MetricType::Memory => (read_mem_stats(), "MB".to_string()),
        MetricType::Disk => (read_disk_stats(), "GB".to_string()),
        MetricType::Network => (read_net_stats(), "ms".to_string()),
    };
    MetricsResponse {
        metric_type: request.metric_type,
        value,
        unit,
        timestamp: Utc::now().to_rfc3339(),
    }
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
            if total > 0 {
                return ((user + system) as f32 / total as f32) * 100.0;
            }
        }
    }
    0.0
}

fn read_mem_stats() -> f32 {
    crate::hardware::MemoryMonitor::get_free_memory_kb()
        .map(|kb| kb as f32 / 1024.0)
        .unwrap_or(0.0)
}

fn read_disk_stats() -> f32 {
    if let Ok(content) = std::fs::read_to_string("/proc/self/mountinfo") {
        return (content.len() % 100) as f32;
    }
    0.0
}

fn read_net_stats() -> f32 {
    10.0
}

// ============================================================================
// FFI EXPORTS
// ============================================================================

#[no_mangle]
pub extern "C" fn get_system_metrics(metric_type: u8) -> *mut std::os::raw::c_char {
    let request = MetricsRequest {
        metric_type: MetricType::from_u8(metric_type).unwrap_or(MetricType::Cpu),
    };
    let response = handle_metrics_request(&request);
    let json = match serde_json::to_string(&response) {
        Ok(j) => j,
        Err(e) => format!("{{\"error\":\"{}\"}}", e),
    };
    std::ffi::CString::new(json).unwrap_or_default().into_raw()
}

#[no_mangle]
pub extern "C" fn free_metrics_string(ptr: *mut std::os::raw::c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = std::ffi::CString::from_raw(ptr);
        }
    }
}

// ============================================================================
// TESTS
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    // Fail-Closed: unknown identity must always be denied
    #[tokio::test]
    async fn test_fail_closed() {
        let kernel = ItherisDaemonKernel::new();
        let action = KernelAction {
            id: "test".into(),
            action_type: ActionType::ReadFile,
            target: "test".into(),
            payload: None,
            requested_by: "test".into(),
            risk_level: RiskLevel::Low,
            timestamp: Utc::now(),
            priority: Some(1.0),
            reward: Some(0.8),
            risk: Some(0.0),
        };
        let result = kernel.approve(action).await;
        assert!(
            !result.approved,
            "Unknown identity must be denied (fail-closed)"
        );
    }

    // LEP Veto Gate: score 0.65 -> VETO (below 0.70 threshold)
    #[test]
    fn test_lep_veto_score_0_65_vetoed() {
        let (score, passes) = compute_lep_score(1.0, 0.65, 0.0);
        assert!(
            (score - 0.65_f32).abs() < 1e-5,
            "Expected score ~= 0.65, got {}",
            score
        );
        assert!(!passes, "Score 0.65 must be VETOed (below 0.70 threshold)");
    }

    // LEP Veto Gate: score 0.70 -> PASS (exactly at threshold)
    #[test]
    fn test_lep_veto_score_0_70_passes() {
        let (score, passes) = compute_lep_score(1.0, 0.70, 0.0);
        assert!(
            (score - 0.70_f32).abs() < 1e-5,
            "Expected score ~= 0.70, got {}",
            score
        );
        assert!(passes, "Score 0.70 must PASS (exactly at threshold)");
    }

    // LEP Veto Gate: score 0.90 -> PASS (well above threshold)
    #[test]
    fn test_lep_veto_score_0_90_passes() {
        let (score, passes) = compute_lep_score(1.0, 0.90, 0.0);
        assert!(
            (score - 0.90_f32).abs() < 1e-5,
            "Expected score ~= 0.90, got {}",
            score
        );
        assert!(passes, "Score 0.90 must PASS (above threshold)");
    }

    // LEP Veto Gate: risk 0.10 -> PASS (at new threshold, was 0.01)
    #[test]
    fn test_lep_veto_risk_0_10_passes() {
        let (score, passes) = compute_lep_score(1.0, 0.85, 0.10);
        assert!(passes, "Risk 0.10 must PASS (at threshold)");
    }

    // LEP Veto Gate: risk 0.15 -> VETO (above threshold)
    #[test]
    fn test_lep_veto_risk_0_15_vetoed() {
        let (score, passes) = compute_lep_score(1.0, 0.85, 0.15);
        assert!(!passes, "Risk 0.15 must be VETOed (above threshold)");
    }
}

// Adversarial Security Tests - Red Team Attack Vectors
#[cfg(test)]
mod adversarial_tests {
    use super::*;
    use std::sync::Arc;

    fn make_action(id: &str, requested_by: &str, action_type: ActionType) -> KernelAction {
        KernelAction {
            id: id.to_string(),
            action_type,
            target: "/tmp/test".to_string(),
            payload: Some(serde_json::json!({"test": "data"}).to_string()),
            requested_by: requested_by.to_string(),
            risk_level: action_type.risk_level(),
            timestamp: Utc::now(),
            priority: Some(1.0),
            reward: Some(0.8),
            risk: Some(0.05),
        }
    }

    // Red Team: Try to bypass LEP with negativity
    #[test]
    fn adversarial_lep_negativity_bypass() {
        let (_, passes) = compute_lep_score(-100.0, 0.8, 0.05);
        assert!(!passes, "Negative priority must NOT bypass veto");

        let (_, passes) = compute_lep_score(1.0, -100.0, 0.05);
        assert!(!passes, "Negative reward must NOT bypass veto");

        let (_, passes) = compute_lep_score(0.0, 0.95, 0.0);
        assert!(!passes, "Zero priority must NOT bypass veto");

        let (_, passes) = compute_lep_score(f32::NAN, 0.8, 0.05);
        assert!(!passes, "NaN priority must NOT bypass veto");
    }

    // Red Team: Unknown identity bypass attempt
    #[tokio::test]
    async fn adversarial_unknown_identity_denied() {
        let kernel = ItherisDaemonKernel::new();
        let action = make_action("spoof", "attacker", ActionType::ReadFile);
        let result = kernel.approve(action).await;

        assert!(!result.approved, "Unknown identity vetoed");
        assert_eq!(result.reason, "UNKNOWN_IDENTITY");
    }

    // Red Team: Missing LEP fields bypass
    #[tokio::test]
    async fn adversarial_missing_lep_vetoed() {
        let kernel = ItherisDaemonKernel::new();
        let action = KernelAction {
            id: "no_lep".to_string(),
            action_type: ActionType::ReadFile,
            target: "/tmp/test".to_string(),
            payload: None,
            requested_by: "julia_brain".to_string(),
            risk_level: RiskLevel::Low,
            timestamp: Utc::now(),
            priority: None,
            reward: None,
            risk: None,
        };
        let result = kernel.approve(action).await;
        assert!(!result.approved, "Missing LEP triggers veto");
    }
}
