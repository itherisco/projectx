//! # Itheris Bridge Protocol
//!
//! Unix Domain Socket server at /run/itheris/itheris.sock that implements the
//! Action/Result pattern for communication with the Julia Brain.
//!
//! ## Protocol
//! - Client sends: `{"Action": "string", "Payload": "string", "Lego": "string"}`
//! - Server responds: `{"Result": "string", "Status": "approved|denied", "Reason": "string"}`
//!
//! ## Lego Manifest Verification
//! Every Lego must have a corresponding .json manifest with permissions:
//! - `allow_network`: bool - allow network operations
//! - `allow_shell`: bool - allow shell execution
//! - `allow_file_write`: bool - allow file writes
//! - `allow_file_read`: bool - allow file reads
//! - `max_duration`: u32 - max execution time in seconds

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;
use std::sync::Arc;
use tokio::net::UnixListener;
use tokio::io::{AsyncBufReadExt, BufReader, AsyncWriteExt};
use tokio::sync::RwLock;
use uuid::Uuid;
use chrono::Utc;

use crate::grpc::WardenServiceState;
use crate::kernel::{KernelAction, ActionType, RiskLevel};

// ============================================================================
// Protocol Types
// ============================================================================

/// Maximum payload size: 64KB
const MAX_PAYLOAD_SIZE: usize = 64 * 1024;

/// Bridge Protocol Action request from Julia Brain
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BridgeAction {
    /// Action type (e.g., "EXECUTE_LEGO", "NETWORK_SCAN", "SCRAPE_DATA")
    pub action: String,
    /// Target/payload for the action
    pub payload: String,
    /// Lego name to execute (optional)
    #[serde(default)]
    pub lego: Option<String>,
    /// Whether to speak the result
    #[serde(default)]
    pub speak: bool,
    /// Flow token for verification
    #[serde(default)]
    pub flow_token: Option<String>,
}

/// Bridge Protocol Result response to Julia Brain
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BridgeResult {
    /// Result status
    pub status: String,  // "approved" or "denied"
    /// Human-readable result message
    pub result: String,
    /// Reason for denial (if applicable)
    #[serde(default)]
    pub reason: Option<String>,
    /// Execution ID for tracking
    pub execution_id: String,
    /// Timestamp
    pub timestamp: String,
}

// ============================================================================
// Lego Manifest with Permissions
// ============================================================================

/// Lego manifest with permission fields for Warden verification
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LegoManifest {
    /// Lego name
    pub name: String,
    /// Command template (e.g., "nmap -T4 {}")
    #[serde(default)]
    pub command_template: Option<String>,
    /// Category (cyber, agrotech, scraping, etc.)
    #[serde(default)]
    pub category: Option<String>,
    /// Priority level
    #[serde(default)]
    pub priority: Option<u32>,
    /// Human-readable description
    #[serde(default)]
    pub description: Option<String>,
    /// PERMISSION: Allow network operations
    #[serde(default = "default_false")]
    pub allow_network: Option<bool>,
    /// PERMISSION: Allow shell execution
    #[serde(default = "default_false")]
    pub allow_shell: Option<bool>,
    /// PERMISSION: Allow file writes
    #[serde(default = "default_false")]
    pub allow_file_write: Option<bool>,
    /// PERMISSION: Allow file reads
    #[serde(default = "default_false")]
    pub allow_file_read: Option<bool>,
    /// PERMISSION: Max execution duration in seconds
    #[serde(default)]
    pub max_duration: Option<u32>,
    /// PERMISSION: Required trust level (standard, elevated, privileged)
    #[serde(default)]
    pub required_trust_level: Option<String>,
}

fn default_false() -> Option<bool> {
    Some(false)
}

impl Default for LegoManifest {
    fn default() -> Self {
        Self {
            name: String::new(),
            command_template: None,
            category: None,
            priority: Some(1),
            description: None,
            allow_network: Some(false),
            allow_shell: Some(false),
            allow_file_write: Some(false),
            allow_file_read: Some(false),
            max_duration: Some(30),
            required_trust_level: Some("standard".to_string()),
        }
    }
}

// ============================================================================
// Bridge Protocol Server State
// ============================================================================

/// Bridge Protocol server state
pub struct BridgeProtocolState {
    /// Lego manifest directory
    legos_dir: PathBuf,
    /// Discovered lego manifests
    manifests: Arc<RwLock<HashMap<String, LegoManifest>>>,
    /// Reference to WardenServiceState
    grpc_state: Arc<WardenServiceState>,
}

impl BridgeProtocolState {
    pub fn new(legos_dir: PathBuf, grpc_state: Arc<WardenServiceState>) -> Self {
        Self {
            legos_dir,
            manifests: Arc::new(RwLock::new(HashMap::new())),
            grpc_state,
        }
    }

    /// Load all Lego manifests from the legos directory
    pub async fn load_manifests(&self) -> Result<(), String> {
        let mut manifests = self.manifests.write().await;
        manifests.clear();

        if !self.legos_dir.exists() {
            return Err(format!("Legos directory does not exist: {:?}", self.legandos_dir));
        }

        for entry in fs::read_dir(&self.legos_dir).map_err(|e| e.to_string())? {
            let entry = entry.map_err(|e| e.to_string())?;
            let path = entry.path();

            if path.extension().and_then(|s| s.to_str()) == Some("json") {
                match fs::read_to_string(&path) {
                    Ok(content) => {
                        match serde_json::from_str::<LegoManifest>(&content) {
                            Ok(manifest) => {
                                let name = manifest.name.clone();
                                manifests.insert(name.clone(), manifest);
                                log::info!("📦 Loaded Lego manifest: {}", name);
                            }
                            Err(e) => {
                                log::warn!("⚠️ Failed to parse {}: {}", path.display(), e);
                            }
                        }
                    }
                    Err(e) => {
                        log::warn!("⚠️ Failed to read {}: {}", path.display(), e);
                    }
                }
            }
        }

        log::info!("🎯 Loaded {} Lego manifest(s)", manifests.len());
        Ok(())
    }

    /// Get a specific lego manifest
    pub async fn get_manifest(&self, name: &str) -> Option<LegoManifest> {
        self.manifests.read().await.get(name).cloned()
    }

    /// Verify if a Lego action is allowed based on its manifest
    pub async fn verify_lego_permission(&self, lego_name: &str, action_type: &str) -> (bool, String) {
        let manifest = match self.get_manifest(lego_name).await {
            Some(m) => m,
            None => return (false, format!("Lego '{}' not found in manifest", lego_name)),
        };

        // Check permissions based on action type
        match action_type {
            "NETWORK_SCAN" | "HTTP_REQUEST" | "WEB_SCRAPE" => {
                if !manifest.allow_network.unwrap_or(false) {
                    return (false, format!("Lego '{}' does not allow network operations", lego_name));
                }
            }
            "SHELL_EXECUTE" | "EXECUTE" => {
                if !manifest.allow_shell.unwrap_or(false) {
                    return (false, format!("Lego '{}' does not allow shell execution", lego_name));
                }
            }
            "WRITE_FILE" => {
                if !manifest.allow_file_write.unwrap_or(false) {
                    return (false, format!("Lego '{}' does not allow file writes", lego_name));
                }
            }
            "READ_FILE" => {
                if !manifest.allow_file_read.unwrap_or(false) {
                    return (false, format!("Lego '{}' does not allow file reads", lego_name));
                }
            }
            _ => {}
        }

        (true, "Permission granted".to_string())
    }
}

impl Clone for BridgeProtocolState {
    fn clone(&self) -> Self {
        Self {
            legos_dir: self.legos_dir.clone(),
            manifests: self.manifests.clone(),
            grpc_state: self.grpc_state.clone(),
        }
    }
}

// ============================================================================
// Bridge Protocol Server
// ============================================================================

/// Start the Bridge Protocol Unix Domain Socket server
pub async fn start_bridge_server(socket_path: &str, state: BridgeProtocolState) {
    // Remove existing socket file if present
    let _ = std::fs::remove_file(socket_path);

    // Load Lego manifests
    if let Err(e) = state.load_manifests().await {
        eprintln!("[BRIDGE ERROR] Failed to load Lego manifests: {}", e);
    }

    let listener = match UnixListener::bind(socket_path) {
        Ok(l) => {
            println!("[BRIDGE] Itheris Bridge Protocol listening on {}", socket_path);
            l
        }
        Err(e) => {
            eprintln!("[BRIDGE ERROR] Failed to bind socket at {}: {}", socket_path, e);
            return;
        }
    };

    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                let state_clone = state.clone();
                tokio::spawn(async move {
                    handle_bridge_connection(stream, state_clone).await;
                });
            }
            Err(err) => {
                eprintln!("[BRIDGE ERROR] Failed to accept connection: {}", err);
            }
        }
    }
}

/// Handle a single bridge protocol connection
async fn handle_bridge_connection(stream: tokio::net::UnixStream, state: BridgeProtocolState) {
    let mut reader = BufReader::new(stream);
    let mut line = String::new();

    while match reader.read_line(&mut line).await {
        Ok(n) => n > 0,
        Err(_) => false,
    } {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            line.clear();
            continue;
        }

        // Payload size limit
        if trimmed.len() > MAX_PAYLOAD_SIZE {
            let result = BridgeResult {
                status: "denied".to_string(),
                result: String::new(),
                reason: Some(format!("Payload too large: {} bytes (max: {})", trimmed.len(), MAX_PAYLOAD_SIZE)),
                execution_id: Uuid::new_v4().to_string(),
                timestamp: Utc::now().to_rfc3339(),
            };
            if let Ok(json) = serde_json::to_string(&result) {
                let _ = reader.write_all(format!("{}\n", json).as_bytes()).await;
            }
            line.clear();
            continue;
        }

        // Parse the action
        let action: BridgeAction = match serde_json::from_str(trimmed) {
            Ok(a) => a,
            Err(e) => {
                let result = BridgeResult {
                    status: "denied".to_string(),
                    result: String::new(),
                    reason: Some(format!("Invalid JSON: {}", e)),
                    execution_id: Uuid::new_v4().to_string(),
                    timestamp: Utc::now().to_rfc3339(),
                };
                if let Ok(json) = serde_json::to_string(&result) {
                    let _ = reader.write_all(format!("{}\n", json).as_bytes()).await;
                }
                line.clear();
                continue;
            }
        };

        // Process the action
        let result = process_bridge_action(&action, &state).await;

        // Send response
        if let Ok(json) = serde_json::to_string(&result) {
            let _ = reader.write_all(format!("{}\n", json).as_bytes()).await;
        }

        line.clear();
    }
}

/// Process a Bridge Protocol action and return result
async fn process_bridge_action(action: &BridgeAction, state: &BridgeProtocolState) -> BridgeResult {
    let execution_id = Uuid::new_v4().to_string();
    let timestamp = Utc::now().to_rfc3339();

    // If a Lego is specified, verify permissions first
    if let Some(ref lego_name) = action.lego {
        let (permitted, reason) = state.verify_lego_permission(lego_name, &action.action).await;
        if !permitted {
            return BridgeResult {
                status: "denied".to_string(),
                result: String::new(),
                reason: Some(reason),
                execution_id,
                timestamp,
            };
        }
    }

    // Create kernel action for Warden approval
    let kernel_action = KernelAction {
        id: execution_id.clone(),
        action_type: match action.action.as_str() {
            "SHELL_EXECUTE" | "EXECUTE" => ActionType::Execute,
            "WRITE_FILE" => ActionType::WriteFile,
            "READ_FILE" => ActionType::ReadFile,
            "NETWORK_SCAN" | "HTTP_REQUEST" | "WEB_SCRAPE" => ActionType::NetworkRequest,
            _ => ActionType::ModifyState,
        },
        target: action.payload.clone(),
        payload: None,
        requested_by: "JuliaBrain_Bridge".to_string(),
        risk_level: RiskLevel::Medium,
        timestamp: Utc::now(),
    };

    // Get Warden approval from the kernel
    let approval = state.grpc_state.warden.approve(kernel_action).await;

    if approval.approved {
        // Execute the action (simplified - actual execution would use the Lego)
        let result_message = execute_lego_action(action).await;

        BridgeResult {
            status: "approved".to_string(),
            result: result_message,
            reason: None,
            execution_id,
            timestamp,
        }
    } else {
        BridgeResult {
            status: "denied".to_string(),
            result: String::new(),
            reason: Some(approval.reason),
            execution_id,
            timestamp,
        }
    }
}

/// Execute a Lego action (simplified implementation)
async fn execute_lego_action(action: &BridgeAction) -> String {
    // This is a simplified execution - in production, this would actually
    // execute the Lego command template with the payload
    match action.action.as_str() {
        "NETWORK_SCAN" => {
            format!("Network scan executed for target: {}", action.payload)
        }
        "WEB_SCRAPE" => {
            format!("Web scrape executed for target: {}", action.payload)
        }
        "SHELL_EXECUTE" => {
            format!("Shell command executed: {}", action.payload)
        }
        "EXECUTE_LEGO" => {
            if let Some(ref lego) = action.lego {
                format!("Lego '{}' executed with payload: {}", lego, action.payload)
            } else {
                "Lego execution failed: no lego specified".to_string()
            }
        }
        _ => {
            format!("Action '{}' completed", action.action)
        }
    }
}
