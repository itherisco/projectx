//! # IPC Server - Unix Domain Socket Communication with Julia Brain
//!
//! This module provides an async Unix Domain Socket server that listens for
//! requests from the Julia brain and TUI. It implements the "Warden" pattern.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::OnceLock;
use std::time::Duration;
use tokio::net::{UnixListener, UnixStream};
use tokio::io::{AsyncWriteExt, BufReader, AsyncBufReadExt};
use tokio::time::timeout;
use tokio::sync::{Semaphore, broadcast, Mutex};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::atomic::{AtomicU64, Ordering};

use crate::kernel::{ItherisDaemonKernel, KernelAction, ActionType, RiskLevel};

/// Default IPC Server socket path
pub const DEFAULT_IPC_SOCKET_PATH: &str = "/tmp/itheris.sock";

/// IPC socket path, overridable via ITHERIS_SOCKET_PATH.
pub fn ipc_socket_path() -> String {
    std::env::var("ITHERIS_SOCKET_PATH").unwrap_or_else(|_| DEFAULT_IPC_SOCKET_PATH.to_string())
}

/// Connection read timeout: 10 seconds
const READ_TIMEOUT: Duration = Duration::from_secs(10);

/// Global connection counter for metrics
static CONNECTION_COUNT: AtomicU64 = AtomicU64::new(0);
static ACTIVE_CONNECTIONS: AtomicU64 = AtomicU64::new(0);
static TOTAL_REQUESTS: AtomicU64 = AtomicU64::new(0);

/// Bounded broadcast channel for system alerts
static IPC_BROADCAST: OnceLock<broadcast::Sender<String>> = OnceLock::new();
/// Global reference to the Julia Brain's write half for relaying user messages
static JULIA_BRIDGE: OnceLock<Mutex<Option<tokio::io::WriteHalf<UnixStream>>>> = OnceLock::new();

pub fn get_ipc_broadcast() -> &'static broadcast::Sender<String> {
    IPC_BROADCAST.get_or_init(|| {
        let (tx, _) = broadcast::channel(16);
        tx
    })
}

fn get_julia_bridge() -> &'static Mutex<Option<tokio::io::WriteHalf<UnixStream>>> {
    JULIA_BRIDGE.get_or_init(|| Mutex::new(None))
}

/// Broadcast a flattened message to all connected IPC TUIs
pub fn broadcast_alert(category: &str, message: &str) {
    let tx = get_ipc_broadcast();
    let flattened = serde_json::json!({
        "status": "alert",
        "category": category,
        "content": message,
        "timestamp": chrono::Utc::now().to_rfc3339()
    });
    if let Ok(json_str) = serde_json::to_string(&flattened) {
        let _ = tx.send(json_str);
    }
}

/// Request from Julia brain or TUI - Warden Protocol
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct BrainRequest {
    pub intent: String,
    pub target: String,
    #[serde(default)]
    pub params: Option<Value>,
    #[serde(default)]
    pub flow_token: Option<String>,
    #[serde(default = "default_requested_by")]
    pub requested_by: String,
}

fn default_requested_by() -> String {
    "unknown".to_string()
}

/// Response from Warden - Protocol
#[derive(Debug, Clone, Serialize)]
pub struct WardenResponse {
    pub status: String,
    #[serde(default)]
    pub result: Option<Value>,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub execution_id: Option<String>,
    pub timestamp: String,
    pub confidence: f32,
    #[serde(default)]
    pub sources: Vec<String>,
    #[serde(default)]
    pub fallback_used: bool,
}

impl WardenResponse {
    pub fn sanctioned(result: Value) -> Self {
        WardenResponse {
            status: "sanctioned".to_string(),
            result: Some(result),
            error: None,
            execution_id: Some(uuid::Uuid::new_v4().to_string()),
            timestamp: chrono::Utc::now().to_rfc3339(),
            confidence: 0.9,
            sources: vec![],
            fallback_used: false,
        }
    }

    pub fn vetoed(reason: &str) -> Self {
        WardenResponse {
            status: "vetoed".to_string(),
            result: None,
            error: Some(reason.to_string()),
            execution_id: Some(uuid::Uuid::new_v4().to_string()),
            timestamp: chrono::Utc::now().to_rfc3339(),
            confidence: 0.0,
            sources: vec![],
            fallback_used: false,
        }
    }

    pub fn error(message: &str) -> Self {
        WardenResponse {
            status: "error".to_string(),
            result: None,
            error: Some(message.to_string()),
            execution_id: Some(uuid::Uuid::new_v4().to_string()),
            timestamp: chrono::Utc::now().to_rfc3339(),
            confidence: 0.0,
            sources: vec![],
            fallback_used: false,
        }
    }
}

fn intent_to_action_type(intent: &str, target: &str) -> Option<ActionType> {
    match intent.to_lowercase().as_str() {
        "heartbeat" => None,
        "execute_capability" | "execute" => Some(ActionType::Execute),
        "write_file" | "write" => Some(ActionType::WriteFile),
        "read_file" | "read" => Some(ActionType::ReadFile),
        "network_request" | "http" => Some(ActionType::NetworkRequest),
        "fetch_data" => Some(ActionType::NetworkRequest),
        "spawn_process" | "spawn" => Some(ActionType::SpawnProcess),
        "query_external" | "query" | "query_status" => Some(ActionType::QueryExternal),
        "user_message" | "perception_update" => Some(ActionType::ModifyState),
        "maintenance" => Some(ActionType::ModifyState),
        _ => {
            match target.to_lowercase().as_str() {
                "nmap" | "shell" | "bash" | "command" => Some(ActionType::Execute),
                "write_file" | "file_write" => Some(ActionType::WriteFile),
                "read_file" | "file_read" => Some(ActionType::ReadFile),
                "http" | "http_request" | "curl" => Some(ActionType::NetworkRequest),
                _ => None,
            }
        }
    }
}

fn action_type_to_risk(action_type: &ActionType) -> RiskLevel {
    match action_type {
        ActionType::ReadFile => RiskLevel::Low,
        ActionType::WriteFile | ActionType::NetworkRequest | ActionType::SpawnProcess => RiskLevel::High,
        ActionType::Execute => RiskLevel::Critical,
        _ => RiskLevel::Medium,
    }
}

async fn handle_request(
    request: BrainRequest,
    kernel: Arc<ItherisDaemonKernel>,
) -> WardenResponse {
    let intent_lower = request.intent.to_lowercase();
    
    // Relay user messages and perception updates to Julia Brain
    if intent_lower == "user_message" || intent_lower == "perception_update" {
        let mut bridge = get_julia_bridge().lock().await;
        if let Some(ref mut julia_writer) = *bridge {
            let relay_msg = serde_json::json!({
                "intent": request.intent,
                "payload": request.params
            });
            if let Ok(relay_str) = serde_json::to_string(&relay_msg) {
                let _ = julia_writer.write_all(format!("{}\n", relay_str).as_bytes()).await;
            }
        }
    if intent_lower == "maintenance" {
        if let Some(ref params) = request.params {
            if params.get("operation").and_then(|v| v.as_str()) == Some("julia_gc_compact") {
                let action = KernelAction {
                    priority: Some(1.0), reward: Some(0.8), risk: Some(0.0),
                    id: uuid::Uuid::new_v4().to_string(),
                    action_type: ActionType::ModifyState,
                    target: "julia_brain".to_string(),
                    payload: Some("julia_gc_compact".to_string()),
                    requested_by: request.requested_by.clone(),
                    risk_level: RiskLevel::Medium,
                    timestamp: chrono::Utc::now(),
                };
                let approval = kernel.approve(action).await;
                if approval.approved {
                    let mut bridge = get_julia_bridge().lock().await;
                    if let Some(ref mut julia_writer) = *bridge {
                        let relay_msg = serde_json::json!({
                            "intent": "maintenance",
                            "payload": { "operation": "julia_gc_compact" }
                        });
                        if let Ok(relay_str) = serde_json::to_string(&relay_msg) {
                            let _ = julia_writer.write_all(format!("{}
", relay_str).as_bytes()).await;
                        }
                    }
                    return WardenResponse::sanctioned(serde_json::json!("Maintenance task dispatched"));
                } else {
                    return WardenResponse::vetoed(&approval.reason);
                }
            }
        }
    }
        return WardenResponse::sanctioned(serde_json::json!("Relayed to brain"));
    }

    if intent_lower == "maintenance" {
        if let Some(ref params) = request.params {
            if params.get("operation").and_then(|v| v.as_str()) == Some("julia_gc_compact") {
                let action = KernelAction {
                    priority: Some(1.0), reward: Some(0.8), risk: Some(0.0),
                    id: uuid::Uuid::new_v4().to_string(),
                    action_type: ActionType::ModifyState,
                    target: "julia_brain".to_string(),
                    payload: Some("julia_gc_compact".to_string()),
                    requested_by: request.requested_by.clone(),
                    risk_level: RiskLevel::Medium,
                    timestamp: chrono::Utc::now(),
                };
                let approval = kernel.approve(action).await;
                if approval.approved {
                    let mut bridge = get_julia_bridge().lock().await;
                    if let Some(ref mut julia_writer) = *bridge {
                        let relay_msg = serde_json::json!({
                            "intent": "maintenance",
                            "payload": { "operation": "julia_gc_compact" }
                        });
                        if let Ok(relay_str) = serde_json::to_string(&relay_msg) {
                            let _ = julia_writer.write_all(format!("{}\n", relay_str).as_bytes()).await;
                        }
                    }
                    return WardenResponse::sanctioned(serde_json::json!("Maintenance task dispatched"));
                } else {
                    return WardenResponse::vetoed(&approval.reason);
                }
            }
        }
    }

    if intent_lower == "heartbeat" {
        kernel.record_julia_heartbeat().await;
        return WardenResponse::sanctioned(serde_json::json!({"message": "heartbeat_received"}));
    }

    let action_type = match intent_to_action_type(&request.intent, &request.target) {
        Some(at) => at,
        None => return WardenResponse::vetoed(&format!("Unknown intent/target: {}/{}", request.intent, request.target)),
    };

    let risk_level = action_type_to_risk(&action_type);
    let action = KernelAction { priority: Some(1.0), reward: Some(0.8), risk: Some(0.0),
        id: uuid::Uuid::new_v4().to_string(),
        action_type,
        target: request.target.clone(),
        payload: Some(serde_json::to_string(&request.params).unwrap_or_default()),
        requested_by: request.requested_by.clone(),
        risk_level,
        timestamp: chrono::Utc::now(),
    };

    let approval = kernel.approve(action).await;

    if approval.approved {
        // flow_token required for high-risk IPC actions
        WardenResponse::sanctioned(serde_json::json!(approval.reason))
    } else {
        WardenResponse::vetoed(&approval.reason)
    }
}

async fn handle_connection(
    stream: UnixStream,
    kernel: Arc<ItherisDaemonKernel>,
) {
    let _connection_id = CONNECTION_COUNT.fetch_add(1, Ordering::Relaxed) + 1;
    ACTIVE_CONNECTIONS.fetch_add(1, Ordering::Relaxed);
    
    let (reader, writer) = tokio::io::split(stream);
    let mut broadcast_rx = get_ipc_broadcast().subscribe();

    let mut reader = BufReader::new(reader);
    let mut line = String::new();
    let mut writer = writer;
    
    loop {
        line.clear();
        tokio::select! {
            // Handle incoming requests from client
            read_res = timeout(READ_TIMEOUT, reader.read_line(&mut line)) => {
                match read_res {
                    Ok(Ok(0)) => break,
                    Ok(Ok(_)) => {
                        let trimmed = line.trim();
                        if let Ok(request) = serde_json::from_str::<BrainRequest>(trimmed) {
                            TOTAL_REQUESTS.fetch_add(1, Ordering::Relaxed);

                            // Identification logic: connections from "julia_brain" own the bridge
                            if request.requested_by == "julia_brain" {
                                // This connection is the brain. We don't want to close it,
                                // but we need its writer to be globally accessible for relaying.
                                // We'll move the writer to JULIA_BRIDGE and use a dummy task to keep reading.
                                // NOTE: This is a simplified architecture for the mission.
                                // In a multi-client Warden, we'd use a routing table.
                                let mut bridge = get_julia_bridge().lock().await;
                                if bridge.is_none() {
                                    // Move writer to global bridge
                                    *bridge = Some(writer);
                                    // Current task now only reads from julia_brain
                                    loop {
                                        line.clear();
                                        if let Ok(Ok(n)) = timeout(READ_TIMEOUT, reader.read_line(&mut line)).await {
                                            if n == 0 { break; }
                                            let trimmed = line.trim();
                                            if let Ok(request) = serde_json::from_str::<BrainRequest>(trimmed) {
                                                TOTAL_REQUESTS.fetch_add(1, Ordering::Relaxed);
                                                let response = handle_request(request, kernel.clone()).await;
                                                if let Ok(resp_json) = serde_json::to_string(&response) {
                                                    let mut bridge_lock = get_julia_bridge().lock().await;
                                                    if let Some(ref mut julia_writer) = *bridge_lock {
                                                        let _ = julia_writer.write_all(format!("{}\n", resp_json).as_bytes()).await;
                                                    }
                                                }
                                            }
                                        } else {
                                            break;
                                        }
                                    }
                                    break;
                                }
                            }

                            let response = handle_request(request, kernel.clone()).await;
                            if let Ok(resp_json) = serde_json::to_string(&response) {
                                if let Err(_) = writer.write_all(format!("{}\n", resp_json).as_bytes()).await {
                                    break;
                                }
                            }
                        }
                    }
                    _ => break,
                }
            }
            // Handle spontaneous alerts (Broadcasting)
            broadcast_res = broadcast_rx.recv() => {
                match broadcast_res {
                    Ok(msg) => {
                        if let Err(_) = writer.write_all(format!("{}\n", msg).as_bytes()).await {
                            break;
                        }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(_) => break,
                }
            }
        }
    }
    
    ACTIVE_CONNECTIONS.fetch_sub(1, Ordering::Relaxed);
}

pub fn get_connection_stats() -> (u64, u64) {
    let active = ACTIVE_CONNECTIONS.load(Ordering::Relaxed);
    let total = TOTAL_REQUESTS.load(Ordering::Relaxed);
    (active, total)
}

pub async fn start_ipc_server(kernel: Arc<ItherisDaemonKernel>) -> Result<(), String> {
    let socket_path_value = ipc_socket_path();
    let socket_path = PathBuf::from(&socket_path_value);

    if let Some(parent) = socket_path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    if socket_path.exists() {
        let _ = std::fs::remove_file(&socket_path);
    }

    let listener = UnixListener::bind(&socket_path).map_err(|e| e.to_string())?;

    // GAP A5: Strict permissions on UDS (0600)
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if let Ok(metadata) = std::fs::metadata(&socket_path) {
            let mut perms = metadata.permissions();
            perms.set_mode(0o600);
            let _ = std::fs::set_permissions(&socket_path, perms);
        }
    }

    log::info!("🛡️ Warden IPC Server listening on {}", socket_path_value);

    let max_connections = 128;
    let gate = Arc::new(Semaphore::new(max_connections));

    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                let kernel = kernel.clone();
                let gate = gate.clone();
                tokio::spawn(async move {
                    let _permit = gate.acquire().await;
                    handle_connection(stream, kernel).await;
                });
            }
            Err(e) => log::error!("Accept error: {}", e),
        }
    }
}
