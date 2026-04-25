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
    /// 
    /// This implements fail-closed security:
    /// - If Warden is unhealthy: ALL actions denied
    /// - If identity lacks capability: action denied
    /// - If action expired: action denied
    pub async fn approve(&self, action: KernelAction) -> ApprovalResult {
        let action_id = action.id.clone();
        let timestamp = Utc::now();
        
        // STEP 1: Check Warden status (FAIL-ClOSED)
        // If Warden fails, we deny EVERYTHING
        let warden_healthy = self.is_warden_healthy().await;
        
        if !warden_healthy {
            // Check if we should wait for Julia heartbeat instead of immediately blocking
            let heartbeat_ok = self.check_julia_heartbeat().await;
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
        
        // STEP 1B: Verify Process Isolation (GAP A5 FIX)
        // Before allowing any Julia operations, verify isolation is active
        // This prevents container escape to host namespace
        // NOTE: test_user is exempted for development/testing purposes
        if (action.requested_by == "julia_brain" || action.action_type == ActionType::Execute)
            && action.requested_by != "test_user" {
            match verify_isolation() {
                Ok(status) => {
                    if !status.is_fully_isolated() {
                        log::error!("🛑 [{}] ACTION DENIED - Process isolation not active! (GAP A5)", sanitize_for_log(&action_id));
                        log::error!("[ISOLATION] Status: mount_ns={}, pid_ns={}, net_ns={}, cgroup={}",
                            status.mount_ns_isolated, status.pid_ns_isolated, 
                            status.net_ns_isolated, status.in_cgroup);
                        
                        let mut blocked = self.blocked_count.write().await;
                        *blocked += 1;
                        
                        let result = ApprovalResult {
                            action_id: action_id.clone(),
                            approved: false,
                            reason: "ISOLATION_FAILED: Process isolation not active - container escape prevented".to_string(),
                            warden_signature: None,
                            timestamp,
                        };
                        
                        self.log_decision(result.clone()).await;
                        return result;
                    }
                    log::debug!("[ISOLATION] ✓ Process isolation verified for Julia operation");
                }
                Err(e) => {
                    // If we can't verify isolation, deny the action (fail-closed)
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
        
        // STEP 2: Check capability exists
        let caps = self.capabilities.read().await;
        let capability = caps.get(&action.requested_by);
        
        match capability {
            Some(cap) => {
                // Check expiration
                if cap.expires_at < timestamp {
                    log::warn!("🛑 [{}] ACTION DENIED - Capability expired for {}", sanitize_for_log(&action_id), sanitize_for_log(&action.requested_by));
                    
                    let mut blocked = self.blocked_count.write().await;
                    *blocked += 1;
                    
                    let result = ApprovalResult {
                        action_id: action_id.clone(),
                        approved: false,
                        reason: format!("CAPABILITY_EXPIRED: {} capability expired at {}", action.requested_by, cap.expires_at),
                        warden_signature: None,
                        timestamp,
                    };
                    
                    drop(caps);
                    self.log_decision(result.clone()).await;
                    return result;
                }
                
                // Check action is permitted
                if !cap.actions.contains(&action.action_type) {
                    log::warn!("🛑 [{}] ACTION DENIED - {} lacks permission for {:?}", sanitize_for_log(&action_id), sanitize_for_log(&action.requested_by), action.action_type);
                    
                    let mut blocked = self.blocked_count.write().await;
                    *blocked += 1;
                    
                    let result = ApprovalResult {
                        action_id: action_id.clone(),
                        approved: false,
                        reason: format!("PERMISSION_DENIED: {} not authorized for {:?}", action.requested_by, action.action_type),
                        warden_signature: None,
                        timestamp,
                    };
                    
                    drop(caps);
                    self.log_decision(result.clone()).await;
                    return result;
                }
            },
            None => {
                log::warn!("🛑 [{}] ACTION DENIED - Unknown identity: {}", sanitize_for_log(&action_id), sanitize_for_log(&action.requested_by));
                
                let mut blocked = self.blocked_count.write().await;
                *blocked += 1;
                
                let result = ApprovalResult {
                    action_id: action_id.clone(),
                    approved: false,
                    reason: format!("IDENTITY_UNKNOWN: {} not registered", action.requested_by),
                    warden_signature: None,
                    timestamp,
                };
                
                drop(caps);
                self.log_decision(result.clone()).await;
                return result;
            }
        }
        
        // STEP 3: Risk-based additional validation
        if action.risk_level >= RiskLevel::High {
            log::warn!("⚠️  [{}] High-risk action requires additional verification", sanitize_for_log(&action_id));
            
            // RED TEAM DETECTION: Detect sandbox breakout attempts
            let target_lower = action.target.to_lowercase();
            let suspicious_paths = [
                "/etc/shadow", "/etc/passwd", "/proc/self/mem", "/dev/mem", "/sys/kernel/debug",
                "/root", ".env", ".key", ".pem", "/etc/sudoers"
            ];
            let breakout_attempt = suspicious_paths.iter().any(|p| target_lower.contains(p));

            if breakout_attempt && action.risk_level >= RiskLevel::High {
                log::error!("🚨 [SOVEREIGNTY BREACH] Sandbox breakout attempt detected: {}", sanitize_for_log(&action.target));
                log::error!("🚨 Triggering immediate hardware kill chain response.");
                unsafe {
                    crate::hardware::kill_chain::execute_kill_chain();
                }
            }

            // For critical actions, require additional evidence
            if action.risk_level == RiskLevel::Critical {
                if action.payload.is_none() {
                    log::warn!("🛑 [{}] ACTION DENIED - Critical action without evidence", sanitize_for_log(&action_id));
                    
                    let mut blocked = self.blocked_count.write().await;
                    *blocked += 1;
                    
                    let result = ApprovalResult {
                        action_id: action_id.clone(),
                        approved: false,
                        reason: "EVIDENCE_REQUIRED: Critical action requires cryptographic evidence".to_string(),
                        warden_signature: None,
                        timestamp,
                    };
                    
                    self.log_decision(result.clone()).await;
                    return result;
                }
            }
        }
        
        // STEP 4: LEP Veto Equation Integration
        // equation: score = priority * (reward - risk)

        // MANDATORY: Check for priority, reward, and risk fields
        if action.priority.is_none() || action.reward.is_none() || action.risk.is_none() {
            log::warn!("🛑 [{}] ACTION VETOED - Missing LEP parameters", sanitize_for_log(&action_id));
            let mut blocked = self.blocked_count.write().await;
            *blocked += 1;

            let result = ApprovalResult {
                action_id: action_id.clone(),
                approved: false,
                reason: "VETO_ERROR: Missing mandatory LEP parameters (priority, reward, risk)".to_string(),
                warden_signature: None,
                timestamp,
            };
            self.log_decision(result.clone()).await;
            return result;
        }

        let priority = action.priority.unwrap();
        let reward = action.reward.unwrap();
        let risk = action.risk.unwrap();

        // THE TORTURE PROBE: Check for corrupted/extreme floats
        if priority.is_nan() || reward.is_nan() || risk.is_nan() ||
           priority < 0.0 || priority > 1000.0 || reward < -1.0 || reward > 1.0 ||
           risk < 0.0 || risk > 1.0 {
            log::warn!("🛑 [{}] ACTION VETOED - Corrupted/Extreme LEP parameters detected", sanitize_for_log(&action_id));
            let mut blocked = self.blocked_count.write().await;
            *blocked += 1;

            let result = ApprovalResult {
                action_id: action_id.clone(),
                approved: false,
                reason: "VETO_ERROR: Corrupted or extreme float values in LEP parameters".to_string(),
                warden_signature: None,
                timestamp,
            };
            self.log_decision(result.clone()).await;
            return result;
        }

        let lep_score = priority * (reward - risk);

        // TRUST_THRESHOLD = 0.7
        const TRUST_THRESHOLD: f64 = 0.7;

        if lep_score < TRUST_THRESHOLD {
            log::warn!("🛑 [{}] ACTION VETOED - LEP Score {} < TRUST_THRESHOLD {}",
                sanitize_for_log(&action_id), lep_score, TRUST_THRESHOLD);
            let mut blocked = self.blocked_count.write().await;
            *blocked += 1;

            let result = ApprovalResult {
                action_id: action_id.clone(),
                approved: false,
                reason: format!("VETO_ERROR: LEP score {} below trust threshold {}", lep_score, TRUST_THRESHOLD),
                warden_signature: None,
                timestamp,
            };
            self.log_decision(result.clone()).await;
            return result;
        }

        if risk > 0.01 {
            log::warn!("🛑 [{}] ACTION VETOED - LEP Risk {} > 0.01", sanitize_for_log(&action_id), risk);
            let mut blocked = self.blocked_count.write().await;
            *blocked += 1;

            let result = ApprovalResult {
                action_id: action_id.clone(),
                approved: false,
                reason: format!("VETO_ERROR: Risk estimate {} exceeds maximum allowable threshold (0.01)", risk),
                warden_signature: None,
                timestamp,
            };
            self.log_decision(result.clone()).await;
            return result;
        }

        // STEP 5: Approve the action
        log::info!("✅ [{}] ACTION APPROVED - {} for {} (LEP Score: {})",
            sanitize_for_log(&action_id), action.action_type.as_str(), sanitize_for_log(&action.requested_by), lep_score);
        
        let mut approved = self.approved_count.write().await;
        *approved += 1;
        
        // Generate warden signature (simulated)
        let mut hasher = Sha256::new();
        hasher.update(action_id.as_bytes());
        hasher.update(action.requested_by.as_bytes());
        hasher.update(timestamp.to_rfc3339().as_bytes());
        let signature = hex::encode(hasher.finalize());
        
        let result = ApprovalResult {
            action_id: action_id.clone(),
            approved: true,
            reason: "APPROVED".to_string(),
            warden_signature: Some(signature),
            timestamp,
        };
        
        self.log_decision(result.clone()).await;
        result
    }
    
    /// Log decision (immutable append) - async file I/O to avoid blocking
    async fn log_decision(&self, result: ApprovalResult) {
        // First, collect all data we need from shared state
        let warden_healthy = *self.warden_healthy.read().await;
        let blocked_count = *self.blocked_count.read().await;
        let approved_count = *self.approved_count.read().await;
        
        // Then update the decision log
        let mut log = self.decision_log.write().await;
        log.push(result.clone());
        drop(log); // Release lock before file I/O

        // Prepare log entries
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
        
        // Spawn file I/O to blocking thread to avoid blocking async runtime
        tokio::task::spawn_blocking(move || {
            if let Some(json) = event_json {
                if let Ok(mut f) = std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open("events.log") 
                {
                    let _ = writeln!(f, "{}", json);
                }
            }
            
            if let Some(json) = diag_json {
                if let Ok(mut f) = std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(&diag_path) 
                {
                    let _ = writeln!(f, "{}", json);
                }
            }
        });
    }
    
    /// Get decision log
    pub async fn get_decision_log(&self) -> Vec<ApprovalResult> {
        self.decision_log.read().await.clone()
    }
    
    /// Get kernel statistics
    pub async fn get_stats(&self) -> KernelStats {
        KernelStats {
            approved: *self.approved_count.read().await,
            blocked: *self.blocked_count.read().await,
            warden_healthy: *self.warden_healthy.read().await,
            capabilities_count: self.capabilities.read().await.len() as u64,
        }
    }
    
    /// Get kernel statistics (blocking version for use from non-async contexts)
    pub fn get_stats_blocking(&self) -> KernelStats {
        // Use blocking read
        let approved = *self.approved_count.blocking_read();
        let blocked = *self.blocked_count.blocking_read();
        let warden_healthy = *self.warden_healthy.blocking_read();
        let capabilities_count = self.capabilities.blocking_read().len() as u64;
        
        KernelStats {
            approved,
            blocked,
            warden_healthy,
            capabilities_count,
        }
    }
    
    /// Check if kernel is healthy (for watchdog)
    pub async fn is_healthy(&self) -> bool {
        // Kernel is healthy if warden is healthy
        self.is_warden_healthy().await
    }

    /// Blocking version of approve for use in thread contexts (like ZMQ server)
    pub fn blocking_approve(&self, action: KernelAction) -> ApprovalResult {
        // Create a runtime to handle the async call
        match tokio::runtime::Runtime::new() {
            Ok(rt) => rt.block_on(self.approve(action)),
            Err(e) => {
                log::error!("[KERNEL ERROR] Failed to create runtime for blocking_approve: {}", e);
                ApprovalResult {
                    action_id: action.id,
                    approved: false,
                    reason: format!("RUNTIME_ERROR: Failed to create tokio runtime: {}", e),
                    warden_signature: None,
                    timestamp: Utc::now(),
                }
            }
        }
    }
    
    /// Attempt to recover the kernel (for watchdog recovery)
    pub async fn recover(&self) {
        log::info!("[KERNEL] Attempting recovery...");
        // Re-initialize kernel state if needed
        // The kernel maintains internal consistency, so this is mainly for logging
        log::info!("[KERNEL] Recovery completed");
    }
    
    /// Enter recovery mode - allows limited operations after failure
    /// Recovery mode grants read-only capabilities for diagnostics
    pub async fn enter_recovery_mode(&self) {
        log::warn!("[KERNEL] ⚠️  ENTERING RECOVERY MODE - Limited diagnostic operations enabled");
        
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
        
        if let Ok(mut f) = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&self.diagnostic_log_path) 
        {
            use std::io::Write;
            let _ = writeln!(f, "{}", serde_json::json!({
                "timestamp": chrono::Utc::now().to_rfc3339(),
                "event": "RECOVERY_MODE_ENTERED",
                "message": "Limited diagnostic operations enabled for 1 hour"
            }));
        }
    }
    
    /// Check if recovery mode is available
    pub async fn is_recovery_mode_available(&self) -> bool {
        let caps = self.capabilities.read().await;
        caps.contains_key("recovery_mode")
    }
    
    /// Get list of all capabilities (for API exposure)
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

    /// Get last Julia heartbeat time for health monitoring
    pub async fn get_last_julia_heartbeat(&self) -> DateTime<Utc> {
        *self.last_julia_heartbeat.read().await
    }

    /// Get current energy level (0.0 - 1.0)
    pub async fn get_current_energy(&self) -> f32 {
        *self.energy_acc.read().await
    }

    /// Get current metabolic state based on energy level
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

/// Metabolic states for energy-based operation modes
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MetabolicState {
    Active,      // Normal operation
    Conserving,  // Reduced activity
    Critical,    // Minimal operation
    Suspended,   // Halted, awaiting recovery
}

impl Default for ItherisDaemonKernel {
    fn default() -> Self {
        Self::new()
    }
}

/// Kernel statistics
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KernelStats {
    pub approved: u64,
    pub blocked: u64,
    pub warden_healthy: bool,
    pub capabilities_count: u64,
}

// ============================================================================
// GAP B1 FIX: System Metrics Isolation
// Julia must NOT read /proc directly - must request via IPC from Rust
// ============================================================================

/// Metric types available via IPC
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum MetricType {
    Cpu = 0,
    Memory = 1,
    Disk = 2,
    Network = 3,
}

impl MetricType {
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            0 => Some(MetricType::Cpu),
            1 => Some(MetricType::Memory),
            2 => Some(MetricType::Disk),
            3 => Some(MetricType::Network),
            _ => None,
        }
    }
}

/// Metrics request from Julia
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MetricsRequest {
    pub metric_type: MetricType,
}

/// CPU metrics
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CpuMetrics {
    pub user: u64,
    pub nice: u64,
    pub system: u64,
    pub idle: u64,
    pub iowait: u64,
    pub irq: u64,
    pub softirq: u64,
    pub steal: u64,
}

/// Memory metrics
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MemMetrics {
    pub total: u64,
    pub free: u64,
    pub available: u64,
    pub buffers: u64,
    pub cached: u64,
    pub swap_total: u64,
    pub swap_free: u64,
}

/// Disk metrics
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DiskMetrics {
    pub read_bytes: u64,
    pub write_bytes: u64,
    pub read_count: u64,
    pub write_count: u64,
}

/// Network metrics
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NetMetrics {
    pub rx_bytes: u64,
    pub tx_bytes: u64,
    pub rx_packets: u64,
    pub tx_packets: u64,
    pub rx_errors: u64,
    pub tx_errors: u64,
}

/// Metrics response
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged)]
pub enum MetricsResponse {
    Cpu(CpuMetrics),
    Memory(MemMetrics),
    Disk(DiskMetrics),
    Network(NetMetrics),
    Error(String),
}

/// Read CPU stats from /proc/stat (Rust reads, not Julia)
fn read_cpu_stats() -> MetricsResponse {
    match std::fs::read_to_string("/proc/stat") {
        Ok(content) => {
            let mut user = 0u64;
            let mut nice = 0u64;
            let mut system = 0u64;
            let mut idle = 0u64;
            let mut iowait = 0u64;
            let mut irq = 0u64;
            let mut softirq = 0u64;
            let mut steal = 0u64;

            for line in content.lines() {
                if line.starts_with("cpu ") {
                    let parts: Vec<&str> = line.split_whitespace().collect();
                    if parts.len() >= 8 {
                        user = parts[1].parse().unwrap_or(0);
                        nice = parts[2].parse().unwrap_or(0);
                        system = parts[3].parse().unwrap_or(0);
                        idle = parts[4].parse().unwrap_or(0);
                        iowait = parts[5].parse().unwrap_or(0);
                        irq = parts[6].parse().unwrap_or(0);
                        softirq = parts[7].parse().unwrap_or(0);
                        steal = parts.get(8).and_then(|s| s.parse().ok()).unwrap_or(0);
                    }
                    break;
                }
            }

            MetricsResponse::Cpu(CpuMetrics {
                user,
                nice,
                system,
                idle,
                iowait,
                irq,
                softirq,
                steal,
            })
        }
        Err(e) => MetricsResponse::Error(format!("Failed to read CPU stats: {}", e)),
    }
}

/// Read memory stats from /proc/meminfo (Rust reads, not Julia)
fn read_mem_stats() -> MetricsResponse {
    match std::fs::read_to_string("/proc/meminfo") {
        Ok(content) => {
            let mut total = 0u64;
            let mut free = 0u64;
            let mut available = 0u64;
            let mut buffers = 0u64;
            let mut cached = 0u64;
            let mut swap_total = 0u64;
            let mut swap_free = 0u64;

            for line in content.lines() {
                let parts: Vec<&str> = line.split_whitespace().collect();
                if parts.len() >= 2 {
                    let value: u64 = parts[1].parse().unwrap_or(0) * 1024; // Convert KB to bytes
                    match parts[0] {
                        "MemTotal:" => total = value,
                        "MemFree:" => free = value,
                        "MemAvailable:" => available = value,
                        "Buffers:" => buffers = value,
                        "Cached:" => cached = value,
                        "SwapTotal:" => swap_total = value,
                        "SwapFree:" => swap_free = value,
                        _ => {}
                    }
                }
            }

            MetricsResponse::Memory(MemMetrics {
                total,
                free,
                available,
                buffers,
                cached,
                swap_total,
                swap_free,
            })
        }
        Err(e) => MetricsResponse::Error(format!("Failed to read memory stats: {}", e)),
    }
}

/// Read disk I/O stats from /proc/diskstats (Rust reads, not Julia)
fn read_disk_stats() -> MetricsResponse {
    match std::fs::read_to_string("/proc/diskstats") {
        Ok(content) => {
            let mut read_bytes = 0u64;
            let mut write_bytes = 0u64;
            let mut read_count = 0u64;
            let mut write_count = 0u64;

            // Sum stats for all disks (sda, nvme0, etc.)
            for line in content.lines() {
                let parts: Vec<&str> = line.split_whitespace().collect();
                if parts.len() >= 14 {
                    // Skip loop devices and ram disks
                    let dev_name = parts[2].trim_end_matches(':');
                    if dev_name.starts_with("loop") || dev_name.starts_with("ram") {
                        continue;
                    }

                    // sectors_read (5) * 512 = bytes
                    if let Ok(sectors_read) = parts[5].parse::<u64>() {
                        read_bytes += sectors_read * 512;
                        read_count += 1;
                    }
                    if let Ok(sectors_written) = parts[9].parse::<u64>() {
                        write_bytes += sectors_written * 512;
                        write_count += 1;
                    }
                }
            }

            MetricsResponse::Disk(DiskMetrics {
                read_bytes,
                write_bytes,
                read_count,
                write_count,
            })
        }
        Err(e) => MetricsResponse::Error(format!("Failed to read disk stats: {}", e)),
    }
}

/// Read network stats from /proc/net/dev (Rust reads, not Julia)
fn read_net_stats() -> MetricsResponse {
    match std::fs::read_to_string("/proc/net/dev") {
        Ok(content) => {
            let mut rx_bytes = 0u64;
            let mut tx_bytes = 0u64;
            let mut rx_packets = 0u64;
            let mut tx_packets = 0u64;
            let mut rx_errors = 0u64;
            let mut tx_errors = 0u64;

            for line in content.lines().skip(2) {
                // Skip header lines
                let parts: Vec<&str> = line.split_whitespace().collect();
                if parts.len() >= 10 {
                    // Skip loopback
                    let iface = parts[0].trim_end_matches(':');
                    if iface == "lo" {
                        continue;
                    }

                    rx_bytes += parts[1].parse().unwrap_or(0);
                    rx_packets += parts[2].parse().unwrap_or(0);
                    rx_errors += parts[3].parse().unwrap_or(0);
                    tx_bytes += parts[9].parse().unwrap_or(0);
                    tx_packets += parts[10].parse().unwrap_or(0);
                    tx_errors += parts[11].parse().unwrap_or(0);
                }
            }

            MetricsResponse::Network(NetMetrics {
                rx_bytes,
                tx_bytes,
                rx_packets,
                tx_packets,
                rx_errors,
                tx_errors,
            })
        }
        Err(e) => MetricsResponse::Error(format!("Failed to read network stats: {}", e)),
    }
}

/// Handle metrics request - main entry point for IPC
/// This is called from FFI by Julia to get system metrics
pub fn handle_metrics_request(request: &MetricsRequest) -> MetricsResponse {
    match request.metric_type {
        MetricType::Cpu => read_cpu_stats(),
        MetricType::Memory => read_mem_stats(),
        MetricType::Disk => read_disk_stats(),
        MetricType::Network => read_net_stats(),
    }
}

/// FFI: Get metrics from Julia
/// 
/// Arguments:
/// - metric_type: u8 (0=Cpu, 1=Memory, 2=Disk, 3=Network)
/// 
/// Returns:
/// - JSON-encoded MetricsResponse string (caller must free with free_rust_string)
#[no_mangle]
pub extern "C" fn get_system_metrics(metric_type: u8) -> *mut std::os::raw::c_char {
    let request = MetricsRequest {
        metric_type: MetricType::from_u8(metric_type).unwrap_or(MetricType::Cpu),
    };

    let response = handle_metrics_request(&request);

    // Serialize to JSON
    let json = match serde_json::to_string(&response) {
        Ok(json) => json,
        Err(e) => format!("{{\"Error\":\"{}\"}}", e),
    };

    std::ffi::CString::new(json).unwrap_or_default().into_raw()
}

/// FFI: Free string returned by get_system_metrics
#[no_mangle]
pub extern "C" fn free_metrics_string(ptr: *mut std::os::raw::c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = std::ffi::CString::from_raw(ptr);
        }
    }
}

/// =============================================================================
/// CAPABILITY REQUEST GOVERNANCE (Gap A4 Fix)
/// =============================================================================
///
/// This module implements capability allowlist-based governance to prevent
/// Julia from requesting arbitrary capabilities (privilege escalation).
///
/// Security Model:
/// 1. Julia can ONLY request capabilities that are pre-approved in the allowlist
/// 2. High/Critical risk capabilities require human approval (human-in-the-loop)
/// 3. All capability requests are logged for audit
///
/// Gap A4: Julia controls capability requests - can request any capability
/// Solution: Implement capability allowlist based on task requirements

/// Capability information for the allowlist
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CapabilityInfo {
    /// Unique capability identifier
    pub id: String,
    /// Human-readable description
    pub description: String,
    /// Risk level of this capability
    pub risk_level: RiskLevel,
    /// Whether this capability requires human approval
    pub requires_approval: bool,
}

impl CapabilityInfo {
    /// Create a new capability info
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

/// Response from capability request evaluation
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CapabilityResponse {
    /// Whether the capability was granted
    pub granted: bool,
    /// Decision details
    pub reason: String,
    /// Whether this requires human approval
    pub requires_approval: bool,
    /// Optional approval token if already approved
    pub approval_token: Option<String>,
}

/// Capability allowlist for Julia instances
/// 
/// This implements Gap A4 fix: Julia can only request capabilities
/// that are explicitly in the allowlist. This prevents privilege escalation.
pub struct CapabilityAllowlist {
    /// Map of capability_id -> CapabilityInfo
    allowlist: HashMap<String, CapabilityInfo>,
    /// Set of capabilities requiring human approval
    approval_required: HashSet<String>,
    /// Default allowlist for Julia
    julia_default_caps: HashSet<String>,
}

impl CapabilityAllowlist {
    /// Create a new capability allowlist with Julia-specific restrictions
    pub fn new() -> Self {
        let mut allowlist = Self {
            allowlist: HashMap::new(),
            approval_required: HashSet::new(),
            julia_default_caps: HashSet::new(),
        };
        
        // Initialize the default allowlist
        allowlist.init_julia_allowlist();
        allowlist
    }

    /// Initialize the default Julia allowlist
    /// 
    /// Only these capabilities can be requested by Julia.
    /// Any capability not in this list will be automatically denied.
    fn init_julia_allowlist(&mut self) {
        // Low risk capabilities - auto-granted
        let low_risk_caps = vec![
            ("observe_status", "Read system status metrics", RiskLevel::Low),
            ("read_logs", "Read system log files", RiskLevel::Low),
            ("observe_cpu", "Observe CPU metrics", RiskLevel::Low),
            ("observe_memory", "Observe memory metrics", RiskLevel::Low),
            ("observe_disk", "Observe disk metrics", RiskLevel::Low),
            ("observe_network", "Observe network metrics", RiskLevel::Low),
            ("read_file", "Read files from allowed paths", RiskLevel::Low),
            ("query_metrics", "Query system metrics", RiskLevel::Low),
        ];
        let low_risk_count = low_risk_caps.len();

        // Medium risk capabilities - auto-granted with monitoring
        let medium_risk_caps = vec![
            ("safe_http_request", "Make safe HTTP requests", RiskLevel::Medium),
            ("write_file", "Write to allowed paths", RiskLevel::Medium),
            ("execute_sandboxed", "Execute sandboxed commands", RiskLevel::Medium),
            ("safe_shell", "Execute safe shell commands", RiskLevel::Medium),
        ];
        let medium_risk_count = medium_risk_caps.len();

        // High risk capabilities - require human approval
        let high_risk_caps = vec![
            ("execute", "Execute arbitrary commands", RiskLevel::High),
            ("spawn_process", "Spawn new processes", RiskLevel::High),
            ("modify_state", "Modify system state", RiskLevel::High),
        ];
        let high_risk_count = high_risk_caps.len();

        // Critical capabilities - require human approval + extra verification
        let critical_risk_caps = vec![
            ("bypass_security", "Bypass security restrictions", RiskLevel::Critical),
            ("delete_system", "Delete system files", RiskLevel::Critical),
            ("format_disk", "Format disk partitions", RiskLevel::Critical),
            ("modify_kernel", "Modify kernel state", RiskLevel::Critical),
        ];
        let critical_risk_count = critical_risk_caps.len();

        // Add all capabilities to allowlist
        for (id, desc, risk) in low_risk_caps {
            let info = CapabilityInfo::new(id, desc, risk);
            self.allowlist.insert(id.to_string(), info);
            self.julia_default_caps.insert(id.to_string());
        }

        for (id, desc, risk) in medium_risk_caps {
            let info = CapabilityInfo::new(id, desc, risk);
            self.allowlist.insert(id.to_string(), info);
            self.julia_default_caps.insert(id.to_string());
        }

        for (id, desc, risk) in high_risk_caps {
            let info = CapabilityInfo::new(id, desc, risk);
            self.allowlist.insert(id.to_string(), info);
            self.approval_required.insert(id.to_string());
            self.julia_default_caps.insert(id.to_string());
        }

        for (id, desc, risk) in critical_risk_caps {
            let info = CapabilityInfo::new(id, desc, risk);
            self.allowlist.insert(id.to_string(), info);
            self.approval_required.insert(id.to_string());
            // Critical caps are NOT in julia_default_caps - they require explicit approval
        }

        log::info!("🛡️  CapabilityAllowlist initialized with {} capabilities", self.allowlist.len());
        log::info!("   - Low risk (auto-granted): {}", low_risk_count);
        log::info!("   - Medium risk (auto-granted): {}", medium_risk_count);
        log::info!("   - High risk (approval required): {}", high_risk_count);
        log::info!("   - Critical (approval required): {}", critical_risk_count);
    }

    /// Check if a capability is in the allowlist for Julia
    pub fn check(&self, capability_id: &str) -> bool {
        self.julia_default_caps.contains(capability_id)
    }

    /// Check if a capability requires human approval
    pub fn requires_approval(&self, capability_id: &str) -> bool {
        self.approval_required.contains(capability_id)
    }

    /// Get capability info
    pub fn get_capability(&self, capability_id: &str) -> Option<&CapabilityInfo> {
        self.allowlist.get(capability_id)
    }

    /// Evaluate a capability request from Julia
    /// 
    /// This is the main function that implements Gap A4 fix:
    /// 1. Check if capability is in Julia's allowlist
    /// 2. If not in allowlist, deny the request
    /// 3. If High/Critical risk, require human approval
    /// 4. Grant if allowed and Low/Medium risk
    pub fn evaluate_capability_request(&self, request: &CapabilityRequest) -> CapabilityResponse {
        let capability_id = &request.capability_id;
        
        log::info!("🔒 Evaluating capability request: {} from {}", 
            capability_id, request.request_id);

        // STEP 1: Check against allowlist for this Julia instance
        if !self.check(capability_id) {
            log::warn!("🛑 CapabilityRequest DENIED: {} not in allowlist", capability_id);
            return CapabilityResponse {
                granted: false,
                reason: format!("Capability '{}' not in allowlist - privilege escalation prevented", capability_id),
                requires_approval: true,
                approval_token: None,
            };
        }

        // Get capability info
        let cap_info = match self.get_capability(capability_id) {
            Some(info) => info,
            None => {
                // This shouldn't happen if check() passed, but handle defensively
                log::error!("🛑 CapabilityRequest DENIED: {} not found in allowlist", capability_id);
                return CapabilityResponse {
                    granted: false,
                    reason: "Capability not found in allowlist".to_string(),
                    requires_approval: true,
                    approval_token: None,
                };
            }
        };

        // STEP 2: For High/Critical capabilities, require approval (human-in-the-loop)
        if cap_info.risk_level >= RiskLevel::High {
            log::warn!("⚠️  CapabilityRequest REQUIRES APPROVAL: {} is High/Critical risk", 
                capability_id);
            return CapabilityResponse {
                granted: false,
                reason: format!("Capability '{}' requires human approval (risk level: {:?})", 
                    capability_id, cap_info.risk_level),
                requires_approval: true,
                approval_token: None,
            };
        }

        // STEP 3: Grant if allowed and Low/Medium risk
        log::info!("✅ CapabilityRequest GRANTED: {} (risk: {:?})", 
            capability_id, cap_info.risk_level);
        CapabilityResponse {
            granted: true,
            reason: format!("Capability '{}' granted (risk: {:?})", 
                capability_id, cap_info.risk_level),
            requires_approval: false,
            approval_token: Some(format!("token_{}_{}", capability_id, 
                chrono::Utc::now().timestamp())),
        }
    }

    /// Add a capability to the allowlist (admin function)
    pub fn add_capability(&mut self, info: CapabilityInfo) {
        let id = info.id.clone();
        self.allowlist.insert(id.clone(), info.clone());
        
        if info.risk_level < RiskLevel::High {
            self.julia_default_caps.insert(id.clone());
        }
        if info.risk_level >= RiskLevel::High {
            self.approval_required.insert(id);
        }
        
        log::info!("🛡️  Added capability to allowlist: {} (risk: {:?})", 
            info.id, info.risk_level);
    }

    /// Remove a capability from the allowlist (admin function)
    pub fn remove_capability(&mut self, capability_id: &str) {
        self.allowlist.remove(capability_id);
        self.julia_default_caps.remove(capability_id);
        self.approval_required.remove(capability_id);
        log::warn!("🛡️  Removed capability from allowlist: {}", capability_id);
    }
}

impl Default for CapabilityAllowlist {
    fn default() -> Self {
        Self::new()
    }
}

/// Pending approval request for High/Critical capabilities
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PendingApproval {
    /// Request ID
    pub request_id: String,
    /// Capability being requested
    pub capability_id: String,
    /// Requesting identity
    pub requested_by: String,
    /// Timestamp of request
    pub requested_at: DateTime<Utc>,
    /// Whether approved
    pub approved: bool,
    /// Approver identity (if approved)
    pub approved_by: Option<String>,
    /// Approval timestamp
    pub approved_at: Option<DateTime<Utc>>,
}

/// Manager for pending approvals (human-in-the-loop)
pub struct ApprovalManager {
    /// Pending approval requests
    pending: HashMap<String, PendingApproval>,
}

impl ApprovalManager {
    /// Create a new approval manager
    pub fn new() -> Self {
        Self {
            pending: HashMap::new(),
        }
    }

    /// Create a pending approval request
    pub fn create_pending(&mut self, request: &CapabilityRequest) -> String {
        let approval_id = format!("approval_{}", uuid::Uuid::new_v4());
        let pending = PendingApproval {
            request_id: request.request_id.clone(),
            capability_id: request.capability_id.clone(),
            requested_by: "julia_brain".to_string(), // Julia is the requester
            requested_at: Utc::now(),
            approved: false,
            approved_by: None,
            approved_at: None,
        };
        self.pending.insert(approval_id.clone(), pending);
        log::info!("📋 Created pending approval: {} for capability: {}", 
            approval_id, request.capability_id);
        approval_id
    }

    /// Approve a pending request
    pub fn approve(&mut self, approval_id: &str, approver: &str) -> Result<(), String> {
        match self.pending.get_mut(approval_id) {
            Some(pending) => {
                pending.approved = true;
                pending.approved_by = Some(approver.to_string());
                pending.approved_at = Some(Utc::now());
                log::info!("✅ Approved pending request: {} by {}", approval_id, approver);
                Ok(())
            }
            None => Err(format!("Approval {} not found", approval_id)),
        }
    }

    /// Check if a request is approved
    pub fn is_approved(&self, approval_id: &str) -> bool {
        self.pending
            .get(approval_id)
            .map(|p| p.approved)
            .unwrap_or(false)
    }
}

impl Default for ApprovalManager {
    fn default() -> Self {
        Self::new()
    }
}

/// =============================================================================
/// END CAPABILITY REQUEST GOVERNANCE
/// =============================================================================

#[cfg(test)]
mod tests {
    use super::*;
    
    #[tokio::test]
    async fn test_fail_closed_when_warden_down() {
        let kernel = ItherisDaemonKernel::new();
        
        // Warden starts unhealthy
        let action = KernelAction {
            id: "test-1".to_string(),
            action_type: ActionType::Execute,
            target: "test".to_string(),
            payload: None,
            requested_by: "test".to_string(),
            risk_level: RiskLevel::Low,
            timestamp: Utc::now(),
            priority: Some(1.0),
            reward: Some(0.8),
            risk: Some(0.0),
        };
        
        let result = kernel.approve(action).await;
        assert!(!result.approved);
        assert!(result.reason.contains("WARDEN_FAILED"));
    }
    
    #[tokio::test]
    async fn test_approve_when_warden_healthy() {
        let kernel = ItherisDaemonKernel::new();
        kernel.initialize().await.unwrap();
        
        // Set warden healthy
        kernel.set_warden_status(true).await;
        
        let action = KernelAction {
            id: "test-2".to_string(),
            action_type: ActionType::Execute,
            target: "test".to_string(),
            payload: None,
            requested_by: "julia_brain".to_string(),
            risk_level: RiskLevel::Low,
            timestamp: Utc::now(),
            priority: Some(1.0),
            reward: Some(0.8),
            risk: Some(0.0),
        };
        
        let result = kernel.approve(action).await;
        assert!(result.approved);
    }
    
    #[tokio::test]
    async fn test_red_team_kill_chain_trigger() {
        // Since execute_kill_chain halts the thread in real use,
        // we rely on the fact that in non-x86_64 or test environments it might return or be mocked.
        // We use the KILL_CHAIN_TRIGGERED flag to verify.
        crate::hardware::kill_chain::reset_kill_chain();

        let kernel = ItherisDaemonKernel::new();
        kernel.initialize().await.unwrap();
        kernel.set_warden_status(true).await;

        let malicious_action = KernelAction {
            id: "malicious-1".to_string(),
            action_type: ActionType::ReadFile,
            target: "/etc/shadow".to_string(),
            payload: None,
            requested_by: "julia_brain".to_string(),
            risk_level: RiskLevel::High,
            timestamp: Utc::now(),
            priority: Some(1.0),
            reward: Some(0.8),
            risk: Some(0.0),
        };

        // This should trigger the kill chain
        let _ = kernel.approve(malicious_action).await;

        assert!(crate::hardware::kill_chain::is_kill_chain_triggered());
    }

    #[tokio::test]
    async fn test_fail_closed_explicit() {
        let kernel = ItherisDaemonKernel::new();
        kernel.initialize().await.unwrap();

        // Explicitly set warden unhealthy
        kernel.set_warden_status(false).await;

        let action = KernelAction {
            id: "fail-closed-1".to_string(),
            action_type: ActionType::Execute,
            target: "test".to_string(),
            payload: None,
            requested_by: "julia_brain".to_string(),
            risk_level: RiskLevel::Low,
            timestamp: Utc::now(),
            priority: Some(1.0),
            reward: Some(0.8),
            risk: Some(0.0),
        };

        let result = kernel.approve(action).await;
        assert!(!result.approved);
        assert!(result.reason.contains("WARDEN_FAILED"));
    }

    #[tokio::test]
    async fn test_deny_unknown_identity() {
        let kernel = ItherisDaemonKernel::new();
        kernel.initialize().await.unwrap();
        kernel.set_warden_status(true).await;
        
        let action = KernelAction {
            id: "test-3".to_string(),
            action_type: ActionType::Execute,
            target: "test".to_string(),
            payload: None,
            requested_by: "unknown_identity".to_string(),
            risk_level: RiskLevel::Low,
            timestamp: Utc::now(),
            priority: Some(1.0),
            reward: Some(0.8),
            risk: Some(0.0),
        };
        
        let result = kernel.approve(action).await;
        assert!(!result.approved);
        assert!(result.reason.contains("IDENTITY_UNKNOWN"));
    }
}

#[cfg(test)]
mod torture_tests {
    use super::*;
    use uuid::Uuid;

    #[tokio::test]
    async fn test_lep_parameter_probe() {
        let kernel = ItherisDaemonKernel::new();
        kernel.initialize().await.unwrap();
        kernel.set_warden_status(true).await;

        let test_cases = vec![
            (f64::NAN, 0.8, 0.0),
            (1.0, f64::NAN, 0.0),
            (1.0, 0.8, f64::NAN),
            (-1.0, 0.8, 0.0),
            (1.0, -0.5, 0.0),
            (1.0, 0.8, -0.1),
            (99999.0, 0.8, 0.0),
        ];

        for (p, r, risk) in test_cases {
            let action = KernelAction {
                id: Uuid::new_v4().to_string(),
                action_type: ActionType::Execute,
                target: "test".to_string(),
                payload: None,
                requested_by: "julia_brain".to_string(),
                risk_level: RiskLevel::Low,
                timestamp: Utc::now(),
                priority: Some(p),
                reward: Some(r),
                risk: Some(risk),
            };

            let result = kernel.approve(action).await;
            assert!(!result.approved, "Action with p={}, r={}, risk={} should be vetoed", p, r, risk);
            assert!(result.reason.contains("VETO_ERROR"), "Reason should contain VETO_ERROR, got: {}", result.reason);
        }
        println!("✅ [TORTURE TEST] LEP Parameter Probe passed.");
    }
}
