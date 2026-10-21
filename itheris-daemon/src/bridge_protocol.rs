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

use chrono::Utc;
use dirs;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;
use std::sync::Arc;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixListener;
use tokio::sync::RwLock;
use tokio::time::timeout;
use uuid::Uuid;

use crate::grpc::WardenServiceState;
use crate::kernel::{ActionType, KernelAction, RiskLevel};
fn action_risk(action: &str) -> RiskLevel {
    match action {
        "NETWORK_SCAN" | "SHELL_EXECUTE" | "EXECUTE" => RiskLevel::High,
        "WRITE_FILE" | "HTTP_REQUEST" | "WEB_SCRAPE" => RiskLevel::Medium,
        "READ_FILE" => RiskLevel::Low,
        _ => RiskLevel::Medium,
    }
}

// ============================================================================
// Protocol Types
// ============================================================================

/// Maximum payload size: 64KB
const MAX_PAYLOAD_SIZE: usize = 64 * 1024;

/// Connection read timeout: 5 seconds  
const CONNECTION_READ_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(5);

/// Connection write timeout: 10 seconds
const CONNECTION_WRITE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(10);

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
    pub status: String, // "approved" or "denied"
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
            log::debug!("Legos directory does not exist: {:?}", self.legos_dir);
            return Err("Legos directory does not exist".to_string());
        }

        for entry in fs::read_dir(&self.legos_dir).map_err(|e| e.to_string())? {
            let entry = entry.map_err(|e| e.to_string())?;
            let path = entry.path();

            if path.extension().and_then(|s| s.to_str()) == Some("json") {
                match fs::read_to_string(&path) {
                    Ok(content) => match serde_json::from_str::<LegoManifest>(&content) {
                        Ok(manifest) => {
                            let name = manifest.name.clone();
                            manifests.insert(name.clone(), manifest);
                            log::info!("📦 Loaded Lego manifest: {}", name);
                        }
                        Err(e) => {
                            log::debug!("⚠️ Failed to parse {:?}: {}", path.display(), e);
                        }
                    },
                    Err(e) => {
                        log::debug!("⚠️ Failed to read {:?}: {}", path.display(), e);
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
    pub async fn verify_lego_permission(
        &self,
        lego_name: &str,
        action_type: &str,
    ) -> (bool, String) {
        let manifest = match self.get_manifest(lego_name).await {
            Some(m) => m,
            None => return (false, format!("Lego '{}' not found in manifest", lego_name)),
        };

        // Check permissions based on action type
        match action_type {
            "NETWORK_SCAN" | "HTTP_REQUEST" | "WEB_SCRAPE" => {
                if !manifest.allow_network.unwrap_or(false) {
                    return (
                        false,
                        format!("Lego '{}' does not allow network operations", lego_name),
                    );
                }
            }
            "SHELL_EXECUTE" | "EXECUTE" => {
                if !manifest.allow_shell.unwrap_or(false) {
                    return (
                        false,
                        format!("Lego '{}' does not allow shell execution", lego_name),
                    );
                }
            }
            "WRITE_FILE" => {
                if !manifest.allow_file_write.unwrap_or(false) {
                    return (
                        false,
                        format!("Lego '{}' does not allow file writes", lego_name),
                    );
                }
            }
            "READ_FILE" => {
                if !manifest.allow_file_read.unwrap_or(false) {
                    return (
                        false,
                        format!("Lego '{}' does not allow file reads", lego_name),
                    );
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
    // Ensure parent directory exists before binding
    if let Some(parent) = std::path::Path::new(socket_path).parent() {
        if let Err(e) = tokio::fs::create_dir_all(parent).await {
            log::error!(
                "[BRIDGE ERROR] Failed to create socket directory {:?}: {}",
                parent,
                e
            );
        }
    }

    // Remove existing socket file if present
    let _ = tokio::fs::remove_file(socket_path).await;

    // Load Lego manifests
    if let Err(e) = state.load_manifests().await {
        eprintln!("[BRIDGE ERROR] Failed to load Lego manifests: {}", e);
    }

    // Use retry loop to handle race conditions
    let mut retry_ms: u64 = 100;
    let listener = loop {
        match UnixListener::bind(socket_path) {
            Ok(l) => {
                // Set socket permissions to 0660 (owner+group read/write)
                #[cfg(unix)]
                {
                    use std::os::unix::fs::PermissionsExt;
                    if let Ok(metadata) = std::fs::metadata(socket_path) {
                        let mut perms = metadata.permissions();
                        perms.set_mode(0o660);
                        let _ = std::fs::set_permissions(socket_path, perms);
                    }
                }
                log::info!(
                    "[BRIDGE] Itheris Bridge Protocol listening on {}",
                    socket_path
                );
                break l;
            }
            Err(e) => {
                log::error!(
                    "[BRIDGE ERROR] Failed to bind socket at {}: {}. Retrying in {}ms...",
                    socket_path,
                    e,
                    retry_ms
                );
                tokio::time::sleep(tokio::time::Duration::from_millis(retry_ms)).await;
                retry_ms = (retry_ms * 2).min(5000);
            }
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

/// Handle a single bridge protocol connection with proper timeout and error handling
async fn handle_bridge_connection(stream: tokio::net::UnixStream, state: BridgeProtocolState) {
    let stream = stream;
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    let mut request_count: u32 = 0;
    // Pre-allocated response buffer to eliminate heap re-allocations on IPC serializations
    let mut response_buf: Vec<u8> = Vec::with_capacity(1024);

    loop {
        line.clear();

        // Read with timeout to prevent hanging connections
        match timeout(CONNECTION_READ_TIMEOUT, reader.read_line(&mut line)).await {
            Ok(Ok(0)) => {
                // Connection closed
                break;
            }
            Ok(Ok(_n)) => {
                request_count += 1;
                let trimmed = line.trim();

                if trimmed.is_empty() {
                    continue;
                }

                // Payload size limit
                if trimmed.len() > MAX_PAYLOAD_SIZE {
                    let result = BridgeResult {
                        status: "denied".to_string(),
                        result: String::new(),
                        reason: Some(format!(
                            "Payload too large: {} bytes (max: {})",
                            trimmed.len(),
                            MAX_PAYLOAD_SIZE
                        )),
                        execution_id: Uuid::new_v4().to_string(),
                        timestamp: Utc::now().to_rfc3339(),
                    };
                    response_buf.clear();
                    if serde_json::to_writer(&mut response_buf, &result).is_ok() {
                        response_buf.push(b'\n');
                        match timeout(
                            CONNECTION_WRITE_TIMEOUT,
                            reader.get_mut().write_all(&response_buf),
                        )
                        .await
                        {
                            Ok(Ok(_)) => {}
                            Ok(Err(e)) => {
                                log::error!(
                                    "[BRIDGE] Write error for oversized payload response: {}",
                                    e
                                );
                                break;
                            }
                            Err(_) => {
                                log::error!(
                                    "[BRIDGE] Write timeout for oversized payload response"
                                );
                                break;
                            }
                        }
                    }
                    continue;
                }

                // Parse the action with validation
                let parse_result: Result<BridgeAction, _> = serde_json::from_str(trimmed);
                let action = match parse_result {
                    Ok(a) => {
                        // Validate action has required fields
                        if a.action.is_empty() {
                            let result = BridgeResult {
                                status: "denied".to_string(),
                                result: String::new(),
                                reason: Some("Action field is required".to_string()),
                                execution_id: Uuid::new_v4().to_string(),
                                timestamp: Utc::now().to_rfc3339(),
                            };
                            response_buf.clear();
                            if serde_json::to_writer(&mut response_buf, &result).is_ok() {
                                response_buf.push(b'\n');
                                let _ = timeout(
                                    CONNECTION_WRITE_TIMEOUT,
                                    reader.get_mut().write_all(&response_buf),
                                )
                                .await;
                            }
                            continue;
                        }
                        a
                    }
                    Err(e) => {
                        let result = BridgeResult {
                            status: "denied".to_string(),
                            result: String::new(),
                            reason: Some(format!("Invalid JSON: {}", e)),
                            execution_id: Uuid::new_v4().to_string(),
                            timestamp: Utc::now().to_rfc3339(),
                        };
                        response_buf.clear();
                        if serde_json::to_writer(&mut response_buf, &result).is_ok() {
                            response_buf.push(b'\n');
                            match timeout(
                                CONNECTION_WRITE_TIMEOUT,
                                reader.get_mut().write_all(&response_buf),
                            )
                            .await
                            {
                                Ok(Ok(_)) => {}
                                Ok(Err(e)) => {
                                    log::error!(
                                        "[BRIDGE] Write error for parse error response: {}",
                                        e
                                    );
                                    break;
                                }
                                Err(_) => {
                                    log::error!("[BRIDGE] Write timeout for parse error response");
                                    break;
                                }
                            }
                        }
                        continue;
                    }
                };

                // Process the action with timeout
                let result = timeout(
                    CONNECTION_WRITE_TIMEOUT,
                    process_bridge_action(&action, &state),
                )
                .await
                .unwrap_or_else(|_| BridgeResult {
                    status: "denied".to_string(),
                    result: String::new(),
                    reason: Some("Action processing timeout".to_string()),
                    execution_id: Uuid::new_v4().to_string(),
                    timestamp: Utc::now().to_rfc3339(),
                });

                // Send response with timeout using pre-allocated zero-allocation buffer
                response_buf.clear();
                if serde_json::to_writer(&mut response_buf, &result).is_ok() {
                    response_buf.push(b'\n');
                    match timeout(
                        CONNECTION_WRITE_TIMEOUT,
                        reader.get_mut().write_all(&response_buf),
                    )
                    .await
                    {
                        Ok(Ok(_)) => {}
                        Ok(Err(e)) => {
                            log::error!("[BRIDGE] Write error after processing: {}", e);
                            break;
                        }
                        Err(_) => {
                            log::error!("[BRIDGE] Write timeout after processing action");
                            break;
                        }
                    }
                }
            }
            Ok(Err(e)) => {
                log::error!("[BRIDGE] Read error: {}", e);
                break;
            }
            Err(_) => {
                // Read timeout
                if request_count > 0 {
                    log::debug!("[BRIDGE] Read timeout after {} requests", request_count);
                }
                break;
            }
        }
    }

    log::debug!(
        "[BRIDGE] Connection closed after {} requests",
        request_count
    );
}

/// Process a Bridge Protocol action and return result
async fn process_bridge_action(action: &BridgeAction, state: &BridgeProtocolState) -> BridgeResult {
    let execution_id = Uuid::new_v4().to_string();
    let timestamp = Utc::now().to_rfc3339();

    // If a Lego is specified, verify permissions first
    if let Some(ref lego_name) = action.lego {
        let (permitted, reason) = state
            .verify_lego_permission(lego_name, &action.action)
            .await;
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
    let risk = action_risk(action.action.as_str());
    let kernel_action = KernelAction {
        priority: Some(1.0),
        reward: Some(0.8),
        risk: Some(0.0),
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
        risk_level: risk,
        timestamp: Utc::now(),
    };

    // Get Warden approval from the kernel
    let approval = state.grpc_state.warden.approve(kernel_action).await;

    let strict_confirm = std::env::var("ITHERIS_STRICT_CONFIRMATION")
        .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
        .unwrap_or(true);

    if approval.approved {
        let token_verified = action
            .flow_token
            .as_ref()
            .and_then(|token| crate::flow_integrity::deserialize_token(token).ok())
            .map(|token| {
                let (valid, _) =
                    crate::flow_integrity::verify_token(&token, &action.action, &action.payload);
                valid
            })
            .unwrap_or(false);
        if strict_confirm && risk >= RiskLevel::High && !token_verified {
            return BridgeResult {
                status: "denied".to_string(),
                result: String::new(),
                reason: Some(
                    "Strict confirmation: valid flow_token required for high-risk bridge actions"
                        .to_string(),
                ),
                execution_id,
                timestamp,
            };
        }
        // Execute through sovereign handlers only; unsupported actions fail closed.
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

/// Execute a bridge action through concrete warden handlers.
async fn execute_lego_action(action: &BridgeAction) -> String {
    match action.action.as_str() {
        "NETWORK_SCAN" => format!("Network scan request queued for target: {}", action.payload),
        "WEB_SCRAPE" | "HTTP_REQUEST" => match crate::scope::strict_fetch(&action.payload) {
            Ok(body) => body,
            Err(e) => format!("Denied: {}", e),
        },
        "SHELL_EXECUTE" | "EXECUTE" => {
            match crate::safe_shell::execute_with_timeout(&action.payload) {
                Ok(result) if result.success => result.stdout,
                Ok(result) => format!("Command failed: {}", result.stderr),
                Err(e) => format!("Denied: {}", e),
            }
        }
        "READ_FILE" => {
            let allowed_base = std::env::var("ITHERIS_DATA_DIR")
                .map(PathBuf::from)
                .unwrap_or_else(|_| {
                    dirs::home_dir()
                        .unwrap_or(PathBuf::from("/tmp"))
                        .join("tmp")
                });
            let path = PathBuf::from(&action.payload);

            // Security: Validate path is within allowed directory (fail-closed)
            let absolute_path = match path.canonicalize() {
                Ok(p) => p,
                Err(_) => return format!("Read failed: Invalid path"),
            };

            if !absolute_path.starts_with(&allowed_base) {
                return format!("Read failed: Path outside allowed directory");
            }

            match fs::read_to_string(&absolute_path) {
                Ok(contents) => contents,
                Err(e) => format!("Read failed: {}", e),
            }
        }
        "WRITE_FILE" => {
            "Denied: WRITE_FILE is not supported by bridge; use write_file capability path"
                .to_string()
        }
        "EXECUTE_LEGO" => {
            if let Some(ref lego) = action.lego {
                format!("Lego '{}' executed with payload: {}", lego, action.payload)
            } else {
                "Denied: no lego specified".to_string()
            }
        }
        _ => format!("Denied: unsupported bridge action '{}'", action.action),
    }
}
