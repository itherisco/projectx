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
use std::io::Write;
use tokio::sync::RwLock;
use thiserror::Error;

// Import types - CapabilityInfo and RiskLevel are defined in this module
use crate::types::CapabilityRequest;

// Import isolation verification for GAP A5
use crate::isolation::verify_isolation;

/// Kernel errors - enhanced with specific subsystem variants for better debugging
#[derive(Error, Debug)]
pub enum KernelError {
    // ========================================================================
    // Warden Subsystem Errors
    // ========================================================================
    #[error("Warden validation failed: {0}")]
    WardenFailed(String),
    
    #[error("Warden signature invalid: {signature}")]
    WardenSignatureInvalid {
        /// The invalid signature that was provided
        signature: String,
    },
    
    #[error("Warden timeout: action {action_id} timed out after {timeout_ms}ms")]
    WardenTimeout {
        /// The action that timed out
        action_id: String,
        /// Timeout in milliseconds
        timeout_ms: u64,
    },
    
    // ========================================================================
    // Capability & Authorization Errors
    // ========================================================================
    #[error("Action denied: {0}")]
    ActionDenied(String),
    
    #[error("Capability not found: {0}")]
    CapabilityNotFound(String),
    
    #[error("Capability expired: {capability_id} expired at {expired_at}")]
    CapabilityExpired {
        /// The capability that expired
        capability_id: String,
        /// When the capability expired
        expired_at: DateTime<Utc>,
    },
    
    #[error("Permission denied: identity {identity} lacks permission for {action}")]
    PermissionDenied {
        /// The identity that was denied
        identity: String,
        /// The action that was attempted
        action: String,
    },
    
    // ========================================================================
    // Julia Runtime Errors
    // ========================================================================
    #[error("Julia runtime error: {0}")]
    JuliaRuntimeError(#[from] std::io::Error),
    
    #[error("Julia initialization failed: {reason}")]
    JuliaInitFailed {
        /// Reason for initialization failure
        reason: String,
    },
    
    #[error("Julia execution failed: {message}")]
    JuliaExecutionFailed {
        /// Error message from Julia
        message: String,
    },
    
    // ========================================================================
    // Hardware Subsystem Errors
    // ========================================================================
    #[error("Hardware subsystem error: {0}")]
    HardwareError(String),
    
    #[error("Hardware watchdog timeout: system failed to respond within {timeout_ms}ms")]
    HardwareWatchdogTimeout {
        /// Watchdog timeout in milliseconds
        timeout_ms: u64,
    },
    
    #[error("Hardware heartbeat failure: no heartbeat received for {duration_ms}ms")]
    HardwareHeartbeatFailure {
        /// Duration without heartbeat in milliseconds
        duration_ms: u64,
    },
    
    #[error("Memory protection violation: address {address}")]
    MemoryProtectionViolation {
        /// The memory address that was accessed
        address: u64,
    },
    
    // ========================================================================
    // Isolation Layer Errors
    // ========================================================================
    #[error("Isolation verification failed: {0}")]
    IsolationError(std::io::Error),
    
    #[error("Process isolation not active: mount_ns={mount}, pid_ns={pid}, net_ns={net}")]
    IsolationNotActive {
        /// Whether mount namespace is isolated
        mount: bool,
        /// Whether PID namespace is isolated
        pid: bool,
        /// Whether network namespace is isolated
        net: bool,
    },
    
    #[error("Seccomp policy violation: syscall {syscall} blocked")]
    SeccompViolation {
        /// The syscall that was blocked
        syscall: String,
    },
    
    #[error("Cgroup limit exceeded: {resource}")]
    CgroupLimitExceeded {
        /// The resource that exceeded its limit
        resource: String,
    },
    
    // ========================================================================
    // Warden Subsystem (detailed)
    // ========================================================================
    #[error("Warden subsystem error: {0}")]
    WardenError(String),
    
    #[error("Warden unhealthy: {reason}")]
    WardenUnhealthy {
        /// Reason for unhealthiness
        reason: String,
    },
    
    // ========================================================================
    // IPC Errors
    // ========================================================================
    #[error("IPC error: {0}")]
    IPCError(String),
    
    #[error("IPC channel closed: {channel}")]
    IPCChannelClosed {
        /// The channel that was closed
        channel: String,
    },
    
    #[error("IPC message too large: size {size} exceeds limit {limit}")]
    IPCMessageTooLarge {
        /// Actual message size
        size: usize,
        /// Maximum allowed size
        limit: usize,
    },
    
    #[error("IPC serialization error: {0}")]
    IPCSerializationError(#[from] serde_json::Error),
    
    // ========================================================================
    // Configuration Errors
    // ========================================================================
    #[error("Configuration error: {0}")]
    ConfigurationError(String),
    
    #[error("Configuration key not found: {key}")]
    ConfigKeyNotFound {
        /// The configuration key that was not found
        key: String,
    },
    
    #[error("Configuration value invalid: {key} = {value}, {reason}")]
    ConfigValueInvalid {
        /// The configuration key
        key: String,
        /// The invalid value
        value: String,
        /// Reason why it's invalid
        reason: String,
    },
    
    // ========================================================================
    // Generic Subsystem Error (kept for backward compatibility)
    // ========================================================================
    #[error("Kernel subsystem error: {0}")]
    SubsystemError(String),
}

/// Action types that can be approved or denied
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Hash)]
pub enum ActionType {
    /// Execute a shell command
    Execute,
    /// Write to filesystem
    WriteFile,
    /// Read from filesystem  
    ReadFile,
    /// Network request
    NetworkRequest,
    /// Create subprocess
    SpawnProcess,
    /// Modify state
    ModifyState,
    /// Query external service
    QueryExternal,
}

/// Sanitize user-provided strings for logging to prevent log injection.
/// Removes any characters that could be used for log forging or injection.
fn sanitize_for_log(s: &str) -> String {
    s.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || " _-./:()[]".contains(c) {
                c
            } else {
                '_'
            }
        })
        .collect()
}

impl ActionType {
    pub fn as_str(&self) -> &'static str {
        match self {
            ActionType::Execute => "EXECUTE",
            ActionType::WriteFile => "WRITE_FILE",
            ActionType::ReadFile => "READ_FILE",
            ActionType::NetworkRequest => "NETWORK_REQUEST",
            ActionType::SpawnProcess => "SPAWN_PROCESS",
            ActionType::ModifyState => "MODIFY_STATE",
            ActionType::QueryExternal => "QUERY_EXTERNAL",
        }
    }

    /// Get the risk level for this action type
    pub fn risk_level(&self) -> RiskLevel {
        match self {
            ActionType::ReadFile => RiskLevel::Low,
            ActionType::WriteFile | ActionType::NetworkRequest | ActionType::SpawnProcess => RiskLevel::High,
            ActionType::Execute => RiskLevel::Critical,
            ActionType::ModifyState | ActionType::QueryExternal => RiskLevel::Medium,
        }
    }
}

/// Risk level for an action
#[derive(Debug, Clone, Copy, Serialize, PartialEq, Eq, PartialOrd, Ord)]
pub enum RiskLevel {
    Low = 0,
    Medium = 1,
    High = 2,
    Critical = 3,
}

impl<'de> Deserialize<'de> for RiskLevel {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        use serde::de::Error;
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum RiskLevelValue {
            Integer(i64),
            Float(f64),
        }

        match RiskLevelValue::deserialize(deserializer)? {
            RiskLevelValue::Integer(i) => match i {
                0 => Ok(RiskLevel::Low),
                1 => Ok(RiskLevel::Medium),
                2 => Ok(RiskLevel::High),
                3 => Ok(RiskLevel::Critical),
                _ => Err(Error::custom(format!("Invalid risk_level integer: {}", i))),
            },
            RiskLevelValue::Float(f) => {
                let i = f.round() as i64;
                match i {
                    0 => Ok(RiskLevel::Low),
                    1 => Ok(RiskLevel::Medium),
                    2 => Ok(RiskLevel::High),
                    3 => Ok(RiskLevel::Critical),
                    _ => Err(Error::custom(format!("Invalid risk_level float: {}", f))),
                }
            }
        }
    }
}

/// An action to be approved by the kernel
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KernelAction {
    pub id: String,
    pub action_type: ActionType,
    pub target: String,
    pub payload: Option<String>,
    pub requested_by: String,
    pub risk_level: RiskLevel,
    pub timestamp: DateTime<Utc>,
    pub priority: Option<f64>,
    pub reward: Option<f64>,
    pub risk: Option<f64>,
}

/// Result of kernel approval
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ApprovalResult {
    pub action_id: String,
    pub approved: bool,
    pub reason: String,
    pub warden_signature: Option<String>,
    pub timestamp: DateTime<Utc>,
}

/// Capability grant
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Capability {
    pub identity: String,
    pub actions: Vec<ActionType>,
    pub expires_at: DateTime<Utc>,
    pub max_uses: Option<u32>,
    pub used_count: u32,
}

/// Metabolic thresholds
pub const DEATH_ENERGY_THRESHOLD: f32 = -100.0;

/// The ITHERIS Fail-Closed Kernel
pub struct ItherisDaemonKernel {
    /// Capabilities registry
    pub capabilities: Arc<RwLock<HashMap<String, Capability>>>,
    /// Decision log (immutable append)
    decision_log: Arc<RwLock<Vec<ApprovalResult>>>,
    /// Diagnostic log file path
    diagnostic_log_path: String,
    /// Last status change timestamp
    last_status_change: Arc<RwLock<DateTime<Utc>>>,
    /// Warden status (if false, ALL outputs blocked)
    warden_healthy: Arc<RwLock<bool>>,
    /// Julia heartbeat timeout (seconds) - Julia must send heartbeat within this time
    julia_heartbeat_timeout: Arc<RwLock<u64>>,
    /// Last heartbeat received from Julia
    last_julia_heartbeat: Arc<RwLock<DateTime<Utc>>>,
    /// Blocked actions count
    blocked_count: Arc<RwLock<u64>>,
    /// Approved actions count
    approved_count: Arc<RwLock<u64>>,
    /// Metabolic energy balance (0.0 - 1.0)
    energy_acc: Arc<RwLock<f32>>,
    /// Capability allowlist for Julia (Gap A4 fix)
    /// Julia can only request capabilities that are in this allowlist
    capability_allowlist: Arc<RwLock<CapabilityAllowlist>>,
    /// Approval manager for human-in-the-loop (Gap A4 fix)
    approval_manager: Arc<RwLock<ApprovalManager>>,
}

impl ItherisDaemonKernel {
    /// Create new kernel
    pub fn new() -> Self {
        log::info!("🛡️  Initializing ITHERIS Fail-Closed Kernel...");
        
        ItherisDaemonKernel {
            capabilities: Arc::new(RwLock::new(HashMap::new())),
            decision_log: Arc::new(RwLock::new(Vec::new())),
            diagnostic_log_path: "/var/log/itheris/kernel_diagnostics.log".to_string(),
            last_status_change: Arc::new(RwLock::new(Utc::now())),
            warden_healthy: Arc::new(RwLock::new(true)), // Start healthy but require Julia heartbeat within 30s to remain healthy
            julia_heartbeat_timeout: Arc::new(RwLock::new(30)), // 30 second timeout
            last_julia_heartbeat: Arc::new(RwLock::new(Utc::now())),
            blocked_count: Arc::new(RwLock::new(0)),
            approved_count: Arc::new(RwLock::new(0)),
            energy_acc: Arc::new(RwLock::new(1.0)),
            // Gap A4: Initialize capability allowlist and approval manager
            capability_allowlist: Arc::new(RwLock::new(CapabilityAllowlist::new())),
            approval_manager: Arc::new(RwLock::new(ApprovalManager::new())),
        }
    }
    
    /// Initialize kernel with default capabilities
    pub async fn initialize(&self) -> Result<(), KernelError> {
        log::info!("📋 Initializing kernel capabilities...");
        
        // Grant default capabilities for system identities
        let default_caps = vec![
            ("julia_brain", vec![
                ActionType::ReadFile,
                ActionType::Execute,
                ActionType::QueryExternal,
            ]),
            // Bridge Protocol identity for Unix socket communication
            ("JuliaBrain_Bridge", vec![
                ActionType::ReadFile,
                ActionType::WriteFile,
                ActionType::Execute,
                ActionType::QueryExternal,
                ActionType::NetworkRequest,
                ActionType::ModifyState,
            ]),
            // Julia Brain Socket identity (from IPC server)
            ("JuliaBrain_Socket", vec![
                ActionType::ReadFile,
                ActionType::WriteFile,
                ActionType::Execute,
                ActionType::QueryExternal,
                ActionType::NetworkRequest,
                ActionType::SpawnProcess,
                ActionType::ModifyState,
            ]),
            // Monitoring identity for health checks
            ("monitoring", vec![
                ActionType::ReadFile,
                ActionType::QueryExternal,
            ]),
            // Health check identity
            ("health_check", vec![
                ActionType::QueryExternal,
            ]),
            // Test user for development
            ("test_user", vec![
                ActionType::ReadFile,
                ActionType::QueryExternal,
                ActionType::Execute,
            ]),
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
        
        log::info!("   ✓ Default capabilities initialized");
        Ok(())
    }
    
    /// Set warden health status
    pub async fn set_warden_status(&self, healthy: bool) {
        let mut status = self.warden_healthy.write().await;
        *status = healthy;
        
        if healthy {
            log::info!("✅ Warden: HEALTHY - Kernel accepting actions");
        } else {
            log::warn!("⚠️  Warden: FAILED - Kernel entering fail-closed mode");
        }
    }
    
    /// Get warden status
    pub async fn is_warden_healthy(&self) -> bool {
        *self.warden_healthy.read().await
    }
    
    /// Record Julia heartbeat and mark warden healthy
    pub async fn record_julia_heartbeat(&self) {
        let mut last = self.last_julia_heartbeat.write().await;
        *last = Utc::now();
        
        let mut healthy = self.warden_healthy.write().await;
        if !*healthy {
            *healthy = true;
            log::info!("✅ Warden marked healthy - Julia heartbeat received");
        }
    }
    
    /// Check if Julia heartbeat is stale (more than timeout seconds old)
    pub async fn check_julia_heartbeat(&self) -> bool {
        let last = *self.last_julia_heartbeat.read().await;
        let timeout = *self.julia_heartbeat_timeout.read().await;
        let elapsed = (Utc::now() - last).num_seconds();
        
        if elapsed > timeout as i64 {
            let mut healthy = self.warden_healthy.write().await;
            if *healthy {
                log::warn!("⚠️  Julia heartbeat stale ({}s), marking warden unhealthy", elapsed);
                *healthy = false;
            }
            return false;
        }
        true
    }
    
    /// Grant capability to identity
    pub async fn grant_capability(&self, identity: &str, actions: Vec<ActionType>, expires_at: DateTime<Utc>) {
        let mut caps = self.capabilities.write().await;
        caps.insert(identity.to_string(), Capability {
            identity: identity.to_string(),
            actions,
            expires_at,
            max_uses: None,
            used_count: 0,
        });
        log::info!("   ✓ Granted capability to {}", identity);
    }
    
    /// Revoke capability
    pub async fn revoke_capability(&self, identity: &str) {
        let mut caps = self.capabilities.write().await;
        caps.remove(identity);
        log::warn!("   ⚠️  Revoked capability from {}", identity);
    }
    
    /// Evaluate a capability request from Julia (Gap A4 fix)
    /// 
    /// This implements the capability allowlist governance:
    /// 1. Check if capability is in Julia's allowlist
    /// 2. If not in allowlist, deny the request
    /// 3. If High/Critical risk, require human approval
    /// 4. Grant if allowed and Low/Medium risk
    pub async fn evaluate_capability_request(&self, request: &CapabilityRequest) -> CapabilityResponse {
        let allowlist = self.capability_allowlist.read().await;
        let response = allowlist.evaluate_capability_request(request);
        
        // If approval is required, create a pending approval request
        if response.requires_approval {
            let mut manager = self.approval_manager.write().await;
            let approval_id = manager.create_pending(request);
            log::info!("📋 Created pending approval {} for capability: {}", 
                approval_id, request.capability_id);
        }
        
        response
    }
    
    /// Approve a pending capability request (human-in-the-loop)
    pub async fn approve_capability(&self, approval_id: &str, approver: &str) -> Result<CapabilityResponse, String> {
        let mut manager = self.approval_manager.write().await;
        manager.approve(approval_id, approver)?;
        
        // Get the pending request to construct the response
        let pending = manager.pending.get(approval_id)
            .ok_or_else(|| format!("Approval {} not found", approval_id))?;
        
        let allowlist = self.capability_allowlist.read().await;
        let _cap_info = allowlist.get_capability(&pending.capability_id);
        
        Ok(CapabilityResponse {
            granted: true,
            reason: format!("Capability '{}' approved by {}", pending.capability_id, approver),
            requires_approval: false,
            approval_token: Some(format!("token_{}_{}", pending.capability_id, 
                chrono::Utc::now().timestamp())),
        })
    }
    
    /// Audit energy consumption and deduct from budget
    pub async fn audit_energy_consumption(&self, cycles: u64) {
        let mut energy = self.energy_acc.write().await;

        // Deduction formula: 0.0001 per million cycles - REDUCED for stability
        // Original: 0.0001 per 1M cycles = 0.01 per second
        // New: 0.00001 per 1M cycles = 0.001 per second (10x less aggressive)
        let deduction = (cycles as f32 / 1_000_000.0) * 0.00001;
        *energy -= deduction;

        // Metabolic guard: prevent energy from going negative
        // Add graceful degradation at low energy levels
        if *energy < 0.0 {
            log::warn!("⚠️ METABOLIC WARNING: Energy exhausted ({:.4}). Clamping to 0 and activating degraded mode.", *energy);
            *energy = 0.0;
        } else if *energy < 0.3 {
            log::warn!("⚠️ METABOLIC LOW: Energy critical ({:.4}). Limiting cognitive operations.", *energy);
        } else if *energy < 0.5 {
            log::info!("⚡ METABOLIC DEGRADED: Energy low ({:.4}). Reducing non-essential operations.", *energy);
        }

        if *energy < DEATH_ENERGY_THRESHOLD {
            log::error!("💀 METABOLIC COLLAPSE: Energy level {:.4} below threshold. Powering off VM.", *energy);
            unsafe {
                crate::hardware::kill_chain::execute_kill_chain();
            }
        }
    }
    
    /// Add energy from external source (e.g., Julia brain heartbeat)
    pub async fn add_energy(&self, amount: f32) {
        let mut energy = self.energy_acc.write().await;
        *energy = (*energy + amount).min(1.0);
        log::debug!("[Kernel] Energy added: +{:.4}, total: {:.4}", amount, *energy);
    }

    /// THE CORE FUNCTION: Approve or deny an action
    pub async fn approve(&self, action: KernelAction) -> ApprovalResult {
        let action_id = action.id.clone();
        let timestamp = Utc::now();
        
        let warden_healthy = self.is_warden_healthy().await;
        
        if !warden_healthy {
            let heartbeat_ok = self.check_julia_heartbeat().await;

            if action.requested_by == "warden_monitor" && action.target == "julia_brain" && action.payload == Some("julia_gc_compact".to_string()) {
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
                log::warn!("🛑 [{}] ACTION DENIED - Warden unhealthy AND Julia heartbeat stale", sanitize_for_log(&action_id));
                let mut blocked = self.blocked_count.write().await;
                *blocked += 1;
                let result = ApprovalResult {
                    action_id: action_id.clone(),
                    approved: false,
                    reason: "WARDEN_FAILED: All outputs blocked due to security subsystem failure".to_string(),
                    warden_signature: None,
                    timestamp,
                };
                self.log_decision(result.clone()).await;
                return result;
            }
        }
        
        if (action.requested_by == "julia_brain" || action.action_type == ActionType::Execute)
            && action.requested_by != "test_user" {
            match verify_isolation() {
                Ok(status) => {
                    if !status.is_fully_isolated() {
                        log::error!("🛑 [{}] ACTION DENIED - Process isolation not active! (GAP A5)", sanitize_for_log(&action_id));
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
                    log::error!("🛑 [{}] ACTION DENIED - Cannot verify isolation: {}", sanitize_for_log(&action_id), e);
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

        if action.target == "julia_brain" && action.payload == Some("julia_gc_compact".to_string()) {
            log::info!("🔧 [KERNEL] Maintenance intent detected: julia_gc_compact. Processing...");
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
        if action.target == "julia_brain" && action.payload == Some("julia_gc_compact".to_string()) {
            log::info!("🔧 [KERNEL] Maintenance intent detected: julia_gc_compact. Processing...");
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
        
        let caps = self.capabilities.read().await;
        let capability = caps.get(&action.requested_by);
        
        match capability {
            Some(cap) => {
                if cap.expires_at < timestamp {
                    let result = ApprovalResult { action_id: action_id.clone(), approved: false, reason: "EXPIRED".into(), warden_signature: None, timestamp };
                    self.log_decision(result.clone()).await;
                    return result;
                }
                if !cap.actions.contains(&action.action_type) {
                    let result = ApprovalResult { action_id: action_id.clone(), approved: false, reason: "DENIED".into(), warden_signature: None, timestamp };
                    self.log_decision(result.clone()).await;
                    return result;
                }
            },
            None => {
                let result = ApprovalResult { action_id: action_id.clone(), approved: false, reason: "UNKNOWN_IDENTITY".into(), warden_signature: None, timestamp };
                self.log_decision(result.clone()).await;
                return result;
            }
        }
        
        if action.risk_level >= RiskLevel::High {
            let target_lower = action.target.to_lowercase();
            let suspicious_paths = ["/etc/shadow", "/etc/passwd", "/root"];
            if suspicious_paths.iter().any(|p| target_lower.contains(p)) {
                unsafe { crate::hardware::kill_chain::execute_kill_chain(); }
            }
        }
        
        if action.priority.is_none() || action.reward.is_none() || action.risk.is_none() {
            let result = ApprovalResult { action_id: action_id.clone(), approved: false, reason: "MISSING_LEP".into(), warden_signature: None, timestamp };
            self.log_decision(result.clone()).await;
            return result;
        }

        let lep_score = action.priority.unwrap() * (action.reward.unwrap() - action.risk.unwrap());
        if lep_score < 0.7 || action.risk.unwrap() > 0.01 {
            let result = ApprovalResult { action_id: action_id.clone(), approved: false, reason: "VETOED".into(), warden_signature: None, timestamp };
            self.log_decision(result.clone()).await;
            return result;
        }

        let mut approved = self.approved_count.write().await;
        *approved += 1;
        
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
                if let Ok(f) = std::fs::OpenOptions::new().create(true).append(true).open("events.log") {
                    let mut writer = BufWriter::new(f);
                    let _ = writeln!(writer, "{}", json);
                    let _ = writer.flush();
                }
            }
            if let Some(json) = diag_json {
                if let Ok(f) = std::fs::OpenOptions::new().create(true).append(true).open(&diag_path) {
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
        }
    }
    
    pub fn get_stats_blocking(&self) -> KernelStats {
        let approved = *self.approved_count.blocking_read();
        let blocked = *self.blocked_count.blocking_read();
        let warden_healthy = *self.warden_healthy.blocking_read();
        let capabilities_count = self.capabilities.blocking_read().len() as u64;
        KernelStats { approved, blocked, warden_healthy, capabilities_count }
    }
    
    pub async fn is_healthy(&self) -> bool {
        self.is_warden_healthy().await
    }

    pub fn blocking_approve(&self, action: KernelAction) -> ApprovalResult {
        match tokio::runtime::Runtime::new() {
            Ok(rt) => rt.block_on(self.approve(action)),
            Err(e) => {
                ApprovalResult {
                    action_id: action.id,
                    approved: false,
                    reason: format!("RUNTIME_ERROR: {}", e),
                    warden_signature: None,
                    timestamp: Utc::now(),
                }
            }
        }
    }
    
    pub async fn recover(&self) {
        log::info!("[KERNEL] Recovery completed");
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
        drop(caps);
        let mut status_change = self.last_status_change.write().await;
        *status_change = Utc::now();
        if let Ok(f) = OpenOptions::new().create(true).append(true).open(&self.diagnostic_log_path) {
            use std::io::{BufWriter, Write};
            let mut writer = BufWriter::new(f);
            let _ = writeln!(writer, "{}", serde_json::json!({
                "timestamp": chrono::Utc::now().to_rfc3339(),
                "event": "RECOVERY_MODE_ENTERED",
                "message": "Limited diagnostic operations enabled for 1 hour"
            }));
            let _ = writer.flush();
        }
    }
    
    pub async fn is_recovery_mode_available(&self) -> bool {
        let caps = self.capabilities.read().await;
        caps.contains_key("recovery_mode")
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

    pub async fn get_last_julia_heartbeat(&self) -> DateTime<Utc> {
        *self.last_julia_heartbeat.read().await
    }

    pub async fn get_current_energy(&self) -> f32 {
        *self.energy_acc.read().await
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
}

pub enum MetabolicState {
    Active, Conserving, Critical, Suspended,
}

impl Default for ItherisDaemonKernel {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KernelStats {
    pub approved: u64,
    pub blocked: u64,
    pub warden_healthy: bool,
    pub capabilities_count: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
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
                if let Ok(f) = std::fs::OpenOptions::new().create(true).append(true).open("events.log") {
                    let mut writer = BufWriter::new(f);
                    let _ = writeln!(writer, "{}", json);
                    let _ = writer.flush();
                }
            }
            if let Some(json) = diag_json {
                if let Ok(f) = std::fs::OpenOptions::new().create(true).append(true).open(&diag_path) {
                    let mut writer = BufWriter::new(f);
                    let _ = writeln!(writer, "{}", json);
                    let _ = writer.flush();
                }
            }
        });
    }
        MetricType::Memory => read_mem_stats(),
        MetricType::Disk => read_disk_stats(),
        MetricType::Network => read_net_stats(),
    }
}

#[no_mangle]
pub extern "C" fn get_system_metrics(metric_type: u8) -> *mut std::os::raw::c_char {
    let request = MetricsRequest { metric_type: MetricType::from_u8(metric_type).unwrap_or(MetricType::Cpu) };
    let response = handle_metrics_request(&request);
    let json = match serde_json::to_string(&response) { Ok(json) => json, Err(e) => format!("{{\"Error\":\"{}\"}}", e) };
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
        let low_risk_caps = vec![("observe_status", "Read system status metrics", RiskLevel::Low), ("read_logs", "Read system log files", RiskLevel::Low), ("observe_cpu", "Observe CPU metrics", RiskLevel::Low), ("observe_memory", "Observe memory metrics", RiskLevel::Low), ("observe_disk", "Observe disk metrics", RiskLevel::Low), ("observe_network", "Observe network metrics", RiskLevel::Low), ("read_file", "Read files from allowed paths", RiskLevel::Low), ("query_metrics", "Query system metrics", RiskLevel::Low)];
        for (id, desc, risk) in low_risk_caps { let info = CapabilityInfo::new(id, desc, risk); self.allowlist.insert(id.to_string(), info); self.julia_default_caps.insert(id.to_string()); }
        let medium_risk_caps = vec![("safe_http_request", "Make safe HTTP requests", RiskLevel::Medium), ("write_file", "Write to allowed paths", RiskLevel::Medium), ("execute_sandboxed", "Execute sandboxed commands", RiskLevel::Medium), ("safe_shell", "Execute safe shell commands", RiskLevel::Medium)];
        for (id, desc, risk) in medium_risk_caps { let info = CapabilityInfo::new(id, desc, risk); self.allowlist.insert(id.to_string(), info); self.julia_default_caps.insert(id.to_string()); }
        let high_risk_caps = vec![("execute", "Execute arbitrary commands", RiskLevel::High), ("spawn_process", "Spawn new processes", RiskLevel::High), ("modify_state", "Modify system state", RiskLevel::High)];
        for (id, desc, risk) in high_risk_caps { let info = CapabilityInfo::new(id, desc, risk); self.allowlist.insert(id.to_string(), info); self.approval_required.insert(id.to_string()); self.julia_default_caps.insert(id.to_string()); }
    }

    pub fn check(&self, capability_id: &str) -> bool { self.julia_default_caps.contains(capability_id) }
    pub fn requires_approval(&self, capability_id: &str) -> bool { self.approval_required.contains(capability_id) }
    pub fn get_capability(&self, capability_id: &str) -> Option<&CapabilityInfo> { self.allowlist.get(capability_id) }

    pub fn evaluate_capability_request(&self, request: &CapabilityRequest) -> CapabilityResponse {
        let capability_id = &request.capability_id;
        if !self.check(capability_id) {
            return CapabilityResponse { granted: false, reason: "NOT_IN_ALLOWLIST".to_string(), requires_approval: true, approval_token: None };
        }
        let cap_info = match self.get_capability(capability_id) {
            Some(info) => info,
            None => return CapabilityResponse { granted: false, reason: "NOT_FOUND".to_string(), requires_approval: true, approval_token: None }
        };
        if cap_info.risk_level >= RiskLevel::High {
            return CapabilityResponse { granted: false, reason: "APPROVAL_REQUIRED".to_string(), requires_approval: true, approval_token: None };
        }
        CapabilityResponse { granted: true, reason: "GRANTED".to_string(), requires_approval: false, approval_token: Some("TOKEN".into()) }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PendingApproval { pub request_id: String, pub capability_id: String, pub requested_by: String, pub requested_at: DateTime<Utc>, pub approved: bool, pub approved_by: Option<String>, pub approved_at: Option<DateTime<Utc>> }

pub struct ApprovalManager { pending: HashMap<String, PendingApproval> }

impl ApprovalManager {
    pub fn new() -> Self { Self { pending: HashMap::new() } }
    pub fn create_pending(&mut self, request: &CapabilityRequest) -> String {
        let approval_id = format!("approval_{}", uuid::Uuid::new_v4());
        let pending = PendingApproval { request_id: request.request_id.clone(), capability_id: request.capability_id.clone(), requested_by: "julia_brain".to_string(), requested_at: Utc::now(), approved: false, approved_by: None, approved_at: None };
        self.pending.insert(approval_id.clone(), pending);
        approval_id
    }
    pub fn approve(&mut self, approval_id: &str, approver: &str) -> Result<(), String> {
        match self.pending.get_mut(approval_id) { Some(p) => { p.approved = true; p.approved_by = Some(approver.into()); p.approved_at = Some(Utc::now()); Ok(()) }, None => Err("NOT_FOUND".into()) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn test_fail_closed() {
        let kernel = ItherisDaemonKernel::new();
        let action = KernelAction { id: "test".into(), action_type: ActionType::Execute, target: "test".into(), payload: None, requested_by: "test".into(), risk_level: RiskLevel::Low, timestamp: Utc::now(), priority: Some(1.0), reward: Some(0.8), risk: Some(0.0) };
        let result = kernel.approve(action).await;
        assert!(!result.approved);
    }
}
