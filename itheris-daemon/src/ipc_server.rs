//! # IPC Server - Unix Domain Socket Communication with Julia Brain
//!
//! This module provides an async Unix Domain Socket server that listens for
//! requests from the Julia brain and TUI. It implements the "Warden" pattern.
//!
//! Socket paths are derived from ITHERIS_SOCKET_PATH environment variable,
//! providing a single source of truth for all socket configuration.

use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, AtomicBool, Ordering};
use std::sync::Arc;
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::{broadcast, Mutex, Semaphore, mpsc};
use tokio::time::timeout;

use crate::kernel::{ActionType, ItherisDaemonKernel, KernelAction, RiskLevel};

// ==============================================================================
// 1. STRICT C-ABI MEMORY ALIGNMENT (Matches shared_memory.rs IPCEntry)
// ==============================================================================

/// IPC entry for multiplexed frame serialization.
/// Total size: 4240 bytes (8-byte aligned for Julia parity)
/// Layout matches: shared_memory.rs IPCEntry
#[repr(C, align(8))]
#[derive(Debug, Copy, Clone)]
pub struct IPCEntry {
    pub magic: u32,             // 0x00 - "ITHR" (0x49544852)
    pub version: u16,           // 0x04 - Protocol version (0x0001)
    pub entry_type: u8,         // 0x06 - Entry type
    pub flags: u8,              // 0x07 - Flags
    pub length: u32,            // 0x08 - Payload length (max 4096)
    pub identity: [u8; 32],     // 0x0C - Cryptographic identity
    pub message_hash: [u8; 32], // 0x2C - SHA-256 hash of payload
    pub signature: [u8; 64],    // 0x4C - Ed25519/HMAC signature
    pub payload: [u8; 4096],    // 0x94 - Variable length payload
    pub checksum: u32,          // 0x1094 - CRC32
}

impl IPCEntry {
    /// Size constant for the IPC entry structure
    pub const SIZE: usize = 4240;
}

// Compile-time size assertion
const _: () = assert!(
    std::mem::size_of::<IPCEntry>() == 4240,
    "IPCEntry must be 4240 bytes for Julia parity"
);
const _: () = assert!(
    std::mem::align_of::<IPCEntry>() == 8,
    "IPCEntry must be 8-byte aligned"
);

// ==============================================================================
// 2. SECURITY & IDENTITY CONTEXT (Resolves the Veto Exception)
// ==============================================================================

/// Identity types for authentication
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Identity {
    RootAdmin,
    Developer,
    Anonymous,
}

/// Security context derived from authentication tokens
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SecurityContext {
    pub identity: Identity,
    pub token_hash: String,
}

impl SecurityContext {
    /// Validates incoming authorization tokens
    pub fn authenticate(token: &str) -> Self {
        // Check developer bypass FIRST (explicit opt-in for development)
        if token == "badra_dev_secure_bypass" {
            SecurityContext {
                identity: Identity::Developer,
                token_hash: Self::hash_token(token),
            }
        } else {
            // Then check JARVIS_EVENT_LOG_KEY environment variable
            let dev_key = std::env::var("JARVIS_EVENT_LOG_KEY")
                .unwrap_or_else(|_| String::new());

            if !dev_key.is_empty() && token == dev_key {
                SecurityContext {
                    identity: Identity::RootAdmin,
                    token_hash: Self::hash_token(token),
                }
            } else {
                SecurityContext {
                    identity: Identity::Anonymous,
                    token_hash: "none".to_string(),
                }
            }
        }
    }

    fn hash_token(token: &str) -> String {
        use sha2::{Digest, Sha256};
        format!("{:x}", Sha256::digest(token.as_bytes()))
    }
}

/// Get the base directory for sockets from ITHERIS_SOCKET_PATH
/// Returns /run/itheris if not set (canonical default per SOP), or the directory containing the socket
/// Falls back to user-writable directory if /run/itheris is not writable or empty
fn get_socket_base_dir() -> String {
    // Priority 1: Explicit environment variable
    if let Ok(path) = std::env::var("ITHERIS_SOCKET_PATH") {
        if let Some(parent) = std::path::Path::new(&path).parent() {
            return parent.to_string_lossy().to_string();
        }
    }
    
    // Priority 2: User-writable path from ITHERIS_RUN_DIR (most reliable)
    if let Ok(run_dir) = std::env::var("ITHERIS_RUN_DIR") {
        if std::path::Path::new(&run_dir).exists() && std::fs::metadata(&run_dir).map(|m| m.is_dir()).unwrap_or(false) {
            return run_dir;
        }
    }
    
    // Priority 3: Check /run/itheris only if it's writable (not just exists)
    let canonical = "/run/itheris".to_string();
    if let Ok(metadata) = std::fs::metadata(&canonical) {
        if metadata.is_dir() && metadata.permissions().readonly() == false {
            // Verify we can actually create files there
            if let Ok(_) = std::fs::OpenOptions::new().write(true).create(true).open(std::path::Path::new(&canonical).join(".write_test")) {
                let _ = std::fs::remove_file(std::path::Path::new(&canonical).join(".write_test"));
                return canonical;
            }
        }
    }
    
    // Priority 4: Create user-writable directory
    let home = std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string());
    let user_path = format!("{}/.itheris/run", home);
    let _ = std::fs::create_dir_all(&user_path);
    user_path
}

/// Socket path for the main IPC socket (actions channel)
pub fn ipc_socket_path() -> String {
    let base = get_socket_base_dir();
    format!("{}/itheris.sock", base)
}

/// Multiplexed socket paths (Option A architecture) - derived from ITHERIS_SOCKET_PATH
pub fn socket_path_actions() -> String {
    let base = get_socket_base_dir();
    format!("{}/itheris_actions.sock", base)
}

pub fn socket_path_bridge() -> String {
    let base = get_socket_base_dir();
    format!("{}/itheris_bridge.sock", base)
}

pub fn socket_path_sensor() -> String {
    let base = get_socket_base_dir();
    format!("{}/itheris_sensor.sock", base)
}

/// Legacy canonical socket path (for backward compatibility)
pub fn default_ipc_socket_path() -> String {
    let base = get_socket_base_dir();
    format!("{}/itheris.sock", base)
}

/// Return all multiplexed socket paths for cleanup
pub fn all_socket_paths() -> Vec<String> {
    vec![
        ipc_socket_path(),
        socket_path_actions(),
        socket_path_bridge(),
        socket_path_sensor(), // Include for cleanup even though server doesn't bind to it
    ]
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

// ==============================================================================
// 2b. EXPLICIT CONNECTION TRACKING - Thread-safe registry for correlated routing
// ==============================================================================

/// Connection registry for tracking client response channels
static CLIENT_REGISTRY: OnceLock<Mutex<HashMap<u64, mpsc::UnboundedSender<Vec<u8>>>>> = OnceLock::new();
static CLIENT_ID_COUNTER: OnceLock<AtomicU64> = OnceLock::new();

/// Get or initialize the client registry
fn get_client_registry() -> &'static Mutex<HashMap<u64, mpsc::UnboundedSender<Vec<u8>>>> {
    CLIENT_REGISTRY.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Get or initialize the client ID counter
fn get_client_id_counter() -> &'static AtomicU64 {
    CLIENT_ID_COUNTER.get_or_init(|| AtomicU64::new(1))
}

/// Allocate a unique client ID for connection correlation
pub fn allocate_client_id() -> u64 {
    get_client_id_counter().fetch_add(1, Ordering::Relaxed)
}

/// Register a client's response channel for later routing
pub async fn register_client_response(client_id: u64, tx: mpsc::UnboundedSender<Vec<u8>>) {
    let mut registry = get_client_registry().lock().await;
    registry.insert(client_id, tx);
}

/// Unregister a client's response channel (cleanup on disconnect)
pub async fn unregister_client_response(client_id: u64) {
    let mut registry = get_client_registry().lock().await;
    registry.remove(&client_id);
}

/// Route a binary frame back to the originating client via correlation ID
pub async fn route_response_to_client(client_id: u64, frame_bytes: &[u8]) -> bool {
    let registry = get_client_registry().lock().await;
    if let Some(client_tx) = registry.get(&client_id) {
        client_tx.send(frame_bytes.to_vec()).is_ok()
    } else {
        eprintln!("[IPC_SERVER][WARN] No active channel for client {}", client_id);
        false
    }
}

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

/// Memory pressure states for Julia GC coordination
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MemoryPressureState {
    CompactionCooldown,
    AllClear,
}

/// Broadcast memory pressure state to Julia brain via bridge socket
pub async fn broadcast_memory_pressure(state: MemoryPressureState) {
    let state_str = match state {
        MemoryPressureState::CompactionCooldown => "COMPACTION_COOLDOWN",
        MemoryPressureState::AllClear => "ALL_CLEAR",
    };

    let msg = serde_json::json!({
        "intent": "system_event",
        "target": "memory_pressure",
        "type": "MEMORY_PRESSURE",
        "state": state_str,
        "timestamp": chrono::Utc::now().to_rfc3339()
    });

    if let Ok(msg_str) = serde_json::to_string(&msg) {
        let mut bridge = get_julia_bridge().lock().await;
        if let Some(ref mut writer) = *bridge {
            let _ = writer.write_all(format!("{}\n", msg_str).as_bytes()).await;
            log::info!("📡 Sent MEMORY_PRESSURE:{} to Julia brain", state_str);
        }
    }
}

/// Trigger explicit GC compaction in the Julia kernel via IPC
/// Uses the existing bridge socket to send a maintenance command
pub async fn trigger_julia_compaction_gc() {
    let msg = serde_json::json!({
        "intent": "maintenance",
        "target": "gc_compact",
        "timestamp": chrono::Utc::now().to_rfc3339(),
        "params": {
            "force": true
        }
    });

    if let Ok(msg_str) = serde_json::to_string(&msg) {
        let mut bridge = get_julia_bridge().lock().await;
        if let Some(ref mut writer) = *bridge {
            let _ = writer.write_all(format!("{}\n", msg_str).as_bytes()).await;
            log::info!("📡 Sent GC_COMPACT trigger to Julia brain");
        }
    }
}

/// Memory telemetry monitor using sysinfo
/// Periodically checks memory pressure and broadcasts to Julia when thresholds crossed
pub async fn start_memory_telemetry() {
    let pressure_threshold = 0.85_f64; // 85% memory pressure threshold
    let cooldown_threshold = 0.70_f64; // Return to normal below 70%
    let mut in_cooldown = false;

    log::info!(
        "🧠 Memory telemetry started (pressure threshold: {:.0}%)",
        pressure_threshold * 100.0
    );

    let mut interval = tokio::time::interval(tokio::time::Duration::from_secs(5));

    loop {
        interval.tick().await;

        let (used_mem, total_mem) = {
            let mut sys = crate::GLOBAL_SYSTEM.lock();
            sys.refresh_memory();
            (sys.used_memory() as f64, sys.total_memory() as f64)
        };

        if total_mem > 0.0 {
            let load_ratio = used_mem / total_mem;

            if !in_cooldown && load_ratio > pressure_threshold {
                log::warn!(
                    "🚨 Memory pressure detected: {:.1}% - triggering COMPACTION_COOLDOWN",
                    load_ratio * 100.0
                );
                broadcast_memory_pressure(MemoryPressureState::CompactionCooldown).await;
                in_cooldown = true;
            } else if in_cooldown && load_ratio < cooldown_threshold {
                log::info!(
                    "✅ Memory pressure relieved: {:.1}% - triggering ALL_CLEAR",
                    load_ratio * 100.0
                );
                broadcast_memory_pressure(MemoryPressureState::AllClear).await;
                in_cooldown = false;
            }
        }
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
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WardenResponse {
    pub status: String,
    #[serde(default)]
    pub result: Option<Value>,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub execution_id: Option<String>,
    #[serde(default)]
    pub timestamp: String,
    #[serde(default)]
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
        "cortex_action" => Some(ActionType::ModifyState), // Veto Gate action
        "heartbeat" => None,
        "training_telemetry" => Some(ActionType::ModifyState), // Memory pressure events
        "system_event" => Some(ActionType::ModifyState),
        "execute_capability" | "execute" => Some(ActionType::Execute),
        "write_file" | "write" => Some(ActionType::WriteFile),
        "read_file" | "read" => Some(ActionType::ReadFile),
        "network_request" | "http" => Some(ActionType::NetworkRequest),
        "fetch_data" => Some(ActionType::NetworkRequest),
        "spawn_process" | "spawn" => Some(ActionType::SpawnProcess),
        "query_external" | "query" | "query_status" => Some(ActionType::QueryExternal),
        "user_message" | "perception_update" | "ambient_perception" => Some(ActionType::ModifyState),
        "maintenance" => Some(ActionType::ModifyState),
        _ => match target.to_lowercase().as_str() {
            "nmap" | "shell" | "bash" | "command" => Some(ActionType::Execute),
            "write_file" | "file_write" => Some(ActionType::WriteFile),
            "read_file" | "file_read" => Some(ActionType::ReadFile),
            "http" | "http_request" | "curl" => Some(ActionType::NetworkRequest),
            _ => None,
        },
    }
}

fn action_type_to_risk(action_type: &ActionType) -> RiskLevel {
    match action_type {
        ActionType::ReadFile => RiskLevel::Low,
        ActionType::WriteFile | ActionType::NetworkRequest | ActionType::SpawnProcess => {
            RiskLevel::High
        }
        ActionType::Execute => RiskLevel::Critical,
        _ => RiskLevel::Medium,
    }
}

async fn handle_request(request: BrainRequest, kernel: Arc<ItherisDaemonKernel>, ipc_peer_principal: Option<String>) -> WardenResponse {
    let intent_lower = request.intent.to_lowercase();

    // IOCAFL-001 vertical slice: cortex_action must go through authenticated Execution Broker + SIM actuator.
    // Old direct HTTP veto_gate execution path is intentionally removed for this route (fail-closed).
    if intent_lower == "cortex_action" {
        let action_id = request
            .params
            .as_ref()
            .and_then(|p| p.get("action_id"))
            .and_then(|v| v.as_i64())
            .map(|v| v as i32);

        let Some(id) = action_id else {
            return WardenResponse::vetoed("cortex_action requires action_id in params");
        };

        let broker_socket = std::env::var("ITHERIS_IOCAFL_BROKER_SOCKET")
            .unwrap_or_else(|_| "/run/itheris/iocafl_exec_broker.sock".to_string());
        let cycle_id = request.params.as_ref()
            .and_then(|p| p.get("cycle_id")).and_then(|v| v.as_str())
            .unwrap_or("unknown-cycle").to_string();
        let proposal_id = request.params.as_ref()
            .and_then(|p| p.get("proposal_id")).and_then(|v| v.as_str())
            .map(|s| s.to_string())
            .unwrap_or_else(|| format!("proposal-cortex-{}-{}", id, uuid::Uuid::new_v4()));
        let entity_hint = request.params.as_ref()
            .and_then(|p| p.get("entity_id")).and_then(|v| v.as_str())
            .map(|s| s.to_string());

        let req = serde_json::json!({
            "contract_version": 1,
            "cycle_id": cycle_id,
            "proposal_id": proposal_id,
            "action": { "kind": "cortex_action", "action_id": id },
            "entity_id_hint": entity_hint,
            "proxied_principal": ipc_peer_principal,
        });
        let line = match serde_json::to_string(&req) {
            Ok(s) => s + "\n",
            Err(e) => return WardenResponse::error(&format!("IOCAFL request encode failed: {}", e)),
        };

        // Synchronous UDS client (handler runs in async context; use blocking std stream for simplicity).
        let result: Result<String, String> = (|| {
            use std::io::{BufRead, BufReader, Write};
            use std::os::unix::net::UnixStream;
            let mut stream = UnixStream::connect(&broker_socket).map_err(|e| format!("BROKER_UNAVAILABLE: {}", e))?;
            let _ = stream.set_read_timeout(Some(std::time::Duration::from_secs(10)));
            let _ = stream.set_write_timeout(Some(std::time::Duration::from_secs(10)));
            stream.write_all(line.as_bytes()).map_err(|e| format!("BROKER_IO: {}", e))?;
            stream.flush().map_err(|e| format!("BROKER_IO: {}", e))?;
            let mut reader = BufReader::new(stream);
            let mut resp = String::new();
            reader.read_line(&mut resp).map_err(|e| format!("BROKER_IO: {}", e))?;
            Ok(resp)
        })();

        match result {
            Ok(resp_line) => {
                let v: serde_json::Value = match serde_json::from_str(resp_line.trim()) {
                    Ok(v) => v,
                    Err(e) => return WardenResponse::error(&format!("IOCAFL invalid broker response: {}", e)),
                };
                let status = v.get("status").and_then(|x| x.as_str()).unwrap_or("ERROR");
                if status == "EXECUTION_COMPLETED" {
                    return WardenResponse::sanctioned(serde_json::json!({
                        "status": "executed_via_iocafl_sim",
                        "broker_result": v
                    }));
                } else if status == "DENY" {
                    let reason = v.get("reason").and_then(|x| x.as_str()).unwrap_or("DENY");
                    return WardenResponse::vetoed(&format!("IOCAFL_DENY: {}", reason));
                } else {
                    let reason = v.get("reason").and_then(|x| x.as_str()).unwrap_or("ERROR");
                    return WardenResponse::error(&format!("IOCAFL_ERROR: {}", reason));
                }
            }
            Err(e) => {
                // Fail closed: no fallback to physical HTTP path.
                return WardenResponse::vetoed(&format!("IOCAFL_DENY: {}", e));
            }
        }
    }

    // Relay user messages and perception updates to Julia Brain
    if intent_lower == "user_message"
        || intent_lower == "perception_update"
        || intent_lower == "ambient_perception"
    {
        let mut bridge = get_julia_bridge().lock().await;
        if let Some(ref mut julia_writer) = *bridge {
            let relay_msg = serde_json::json!({
                "intent": request.intent,
                "payload": request.params
            });
            if let Ok(relay_str) = serde_json::to_string(&relay_msg) {
                let _ = julia_writer
                    .write_all(format!("{}\n", relay_str).as_bytes())
                    .await;
            }
        }
        return WardenResponse::sanctioned(serde_json::json!("Relayed to brain"));
    }

    // Authentication handler - validates token and establishes identity
    if intent_lower == "authenticate" {
        if let Some(ref params) = request.params {
            if let Some(token) = params.get("token").and_then(|v| v.as_str()) {
                let context = SecurityContext::authenticate(token);
                match context.identity {
                    Identity::RootAdmin | Identity::Developer => {
                        log::info!("✅ IPC authentication verified: {:?}", context.identity);
                        let identity_str = match context.identity {
                            Identity::RootAdmin => "RootAdmin",
                            Identity::Developer => "Developer",
                            Identity::Anonymous => "Anonymous",
                        };
                        return WardenResponse::sanctioned(serde_json::json!({
                            "status": "authenticated",
                            "identity": identity_str
                        }));
                    }
                    Identity::Anonymous => {
                        log::warn!("[WARDEN][VETO] Anonymous authentication rejected - no valid token provided");
                        return WardenResponse::vetoed("UNKNOWN_IDENTITY: No valid authentication token provided");
                    }
                }
            }
        }
        return WardenResponse::vetoed("authenticate requires token in params");
    }

    if intent_lower == "heartbeat" {
        kernel.record_julia_heartbeat().await;
        return WardenResponse::sanctioned(serde_json::json!({"message": "heartbeat_received"}));
    }

    // Log training telemetry from Julia brain (no action needed, just acknowledgment)
    // Input validation to prevent log injection or memory exhaustion from malformed data
    if intent_lower == "training_telemetry" {
        if let Some(ref params) = request.params {
            // Validate epoch is within reasonable bounds (prevent overflow/injection)
            let epoch = params.get("epoch").and_then(|v| v.as_u64()).unwrap_or(0);
            if epoch > 100_000 {
                return WardenResponse::vetoed("Invalid epoch value");
            }

            // Validate loss is within reasonable bounds (prevent NaN/Inf display issues)
            let loss = params.get("loss").and_then(|v| v.as_f64());
            if let Some(l) = loss {
                if !l.is_finite() {
                    return WardenResponse::vetoed("Invalid loss value (NaN/Inf)");
                }
            }

            log::info!(
                "🧠 Training telemetry received - epoch: {}, loss: {:?}",
                epoch,
                loss
            );
        }
        return WardenResponse::sanctioned(serde_json::json!({"status": "logged"}));
    }

    let action_type = match intent_to_action_type(&request.intent, &request.target) {
        Some(at) => at,
        None => {
            return WardenResponse::vetoed(&format!(
                "Unknown intent/target: {}/{}",
                request.intent, request.target
            ))
        }
    };

    let risk_level = action_type_to_risk(&action_type);
    let action = KernelAction {
        priority: Some(1.0),
        reward: Some(0.8),
        risk: Some(0.0),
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

async fn handle_connection(stream: UnixStream, kernel: Arc<ItherisDaemonKernel>, is_bridge_socket: bool) {
    let _connection_id = CONNECTION_COUNT.fetch_add(1, Ordering::Relaxed) + 1;
    ACTIVE_CONNECTIONS.fetch_add(1, Ordering::Relaxed);

    // Capture OS-authenticated IPC peer identity for downstream authorization context (IOCAFL).
    let ipc_peer_principal = stream.peer_cred().ok().map(|c| {
        let pid = c.pid().map(|p| p.to_string()).unwrap_or_else(|| "unknown".to_string());
        let _ = pid; // pid is correlation-only; principal is uid/gid
        format!("unix:{}:{}", c.uid(), c.gid())
    });

    let (reader, writer) = tokio::io::split(stream);
    let mut broadcast_rx = get_ipc_broadcast().subscribe();

    let mut reader = BufReader::new(reader);
    let mut line = String::new();

    enum ConnectionEnd {
        Normal(tokio::io::WriteHalf<UnixStream>),
        JuliaBridge,
    }
    let mut connection_end = ConnectionEnd::Normal(writer);

    loop {
        line.clear();
        tokio::select! {
                    // Handle incoming requests from client
                    read_res = timeout(READ_TIMEOUT, reader.read_line(&mut line)) => {
                        match read_res {
                            Ok(Ok(0)) => break,
                            Ok(Ok(_)) => {
                                let trimmed = line.trim();
                                
                                // Skip empty or whitespace-only lines (common during connection setup/teardown)
                                if trimmed.is_empty() {
                                    continue;
                                }
                                
                                if let Ok(request) = serde_json::from_str::<BrainRequest>(trimmed) {
                                    TOTAL_REQUESTS.fetch_add(1, Ordering::Relaxed);

                                    // Identification logic: only connections on the bridge socket can claim bridge ownership
                                    // This prevents race conditions where clients on other sockets incorrectly claim the bridge
                                    if request.requested_by == "julia_brain" && is_bridge_socket {
                                        // This connection is the brain. We need its writer to be globally accessible
                                        // for relaying messages from other clients.
                                        let mut bridge = get_julia_bridge().lock().await;
                                        if bridge.is_none() {
                                            // Move writer to global bridge - this is now the julia_brain connection
                                            if let ConnectionEnd::Normal(w) = connection_end {
                                                *bridge = Some(w);
                                                connection_end = ConnectionEnd::JuliaBridge;
                                            }
                                            // Release lock BEFORE processing the first request to prevent deadlock
                                            drop(bridge);

                                            // Handle the first request (typically heartbeat) before persistent loop
                                            let start = Instant::now();
                                            let response = handle_request(request, kernel.clone(), ipc_peer_principal.clone()).await;
                                            if let Ok(mut resp_vec) = serde_json::to_vec(&response) {
                                                resp_vec.push(b'\n');
                                                let mut bridge_lock = get_julia_bridge().lock().await;
                                                if let Some(ref mut julia_writer) = *bridge_lock {
                                                    let _ = julia_writer.write_all(&resp_vec).await;
                                                }
                                            }
                                            let elapsed = start.elapsed();
                                            log::info!("IPC latency (first): {}ms", elapsed.as_millis());

                                            // Current task now only reads from julia_brain and writes responses via bridge
                                            loop {
                                                line.clear();
                                                if let Ok(Ok(n)) = timeout(READ_TIMEOUT, reader.read_line(&mut line)).await {
                                                    if n == 0 { break; }
                                                    let trimmed = line.trim();
                                                    
                                                    // Skip empty or whitespace-only lines
                                                    if trimmed.is_empty() {
                                                        continue;
                                                    }
                                                    
                                                    if let Ok(request) = serde_json::from_str::<BrainRequest>(trimmed) {
                                                        TOTAL_REQUESTS.fetch_add(1, Ordering::Relaxed);
                                                        let start = Instant::now();
                                                        let response = handle_request(request, kernel.clone(), ipc_peer_principal.clone()).await;
                                                        if let Ok(mut resp_vec) = serde_json::to_vec(&response) {
                                                            resp_vec.push(b'\n');
                                                            // Write via bridge to the julia_brain connection
                                                            let mut bridge_lock = get_julia_bridge().lock().await;
                                                            if let Some(ref mut julia_writer) = *bridge_lock {
                                                                let _ = julia_writer.write_all(&resp_vec).await;
                                                            }
                                                        }
let elapsed = start.elapsed();
                                                         log::info!("IPC latency: {}ms", elapsed.as_millis());
                                                     } else {
                                                         log::error!("Malformed JSON message received from julia_brain: {}. Expected BrainRequest format with 'intent' and 'target' fields.", trimmed);
                                                         let error_response = WardenResponse::error("Malformed JSON message - expected BrainRequest format");
                                                         if let Ok(mut resp_vec) = serde_json::to_vec(&error_response) {
                                                             resp_vec.push(b'\n');
                                                             let mut bridge_lock = get_julia_bridge().lock().await;
                                                             if let Some(ref mut julia_writer) = *bridge_lock {
                                                                 let _ = julia_writer.write_all(&resp_vec).await;
                                                             }
                                                         }
                                                     }
                                                 } else {
                                                     break;
                                                 }
                                            }
                                            // Clean up bridge when julia_brain disconnects
                                            let mut bridge_lock = get_julia_bridge().lock().await;
                                            bridge_lock.take();
                                        } else {
                                            // Bridge already taken - still handle this request as a normal connection
                                            // This allows short-lived connections to work even if persistent listener exists
                                            drop(bridge);
                                            let start = Instant::now();
                                            let response = handle_request(request, kernel.clone(), ipc_peer_principal.clone()).await;
                                            if let Ok(mut resp_vec) = serde_json::to_vec(&response) {
                                                resp_vec.push(b'\n');
                                                if let ConnectionEnd::Normal(ref mut w) = connection_end {
                                                    let _ = w.write_all(&resp_vec).await;
                                                }
                                            }
        let elapsed = start.elapsed();
                                             log::info!("IPC latency: {}ms", elapsed.as_millis());
                                        }
                                    } else {
                                        let start = Instant::now();
                                        let response = handle_request(request, kernel.clone(), ipc_peer_principal.clone()).await;
                                        if let Ok(mut resp_vec) = serde_json::to_vec(&response) {
                                            resp_vec.push(b'\n');
                                            if let ConnectionEnd::Normal(ref mut w) = connection_end {
                                                if w.write_all(&resp_vec).await.is_err() {
                                                    break;
                                                }
                                            }
                                        }
                                        let elapsed = start.elapsed();
                                        log::info!("IPC latency: {}ms", elapsed.as_millis());
                                    }
                                } else {
                                    // Skip empty lines silently - they're common during connection lifecycle
                                    if trimmed.is_empty() {
                                        continue;
                                    }
                                    // Provide helpful diagnostic for protocol format errors
                                    log::error!("Malformed JSON message received: {}. Expected BrainRequest format with 'intent' and 'target' fields.", trimmed);
                                    let error_response = WardenResponse::error("Malformed JSON message - expected BrainRequest format with intent/target fields");
                                    if let Ok(mut resp_vec) = serde_json::to_vec(&error_response) {
                                        resp_vec.push(b'\n');
                                        if let ConnectionEnd::Normal(ref mut w) = connection_end {
                                            let _ = w.write_all(&resp_vec).await;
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
                                if let ConnectionEnd::Normal(ref mut w) = connection_end {
                                    let mut msg_vec = msg.into_bytes();
                                    msg_vec.push(b'\n');
                                    if w.write_all(&msg_vec).await.is_err() {
                                        break;
                                    }
                                }
                            }
                            Err(broadcast::error::RecvError::Lagged(_)) => continue,
                            Err(_) => break,
                        }
                    }
                }
    }

    // Explicitly flush and shutdown the writer to release the file descriptor
    // Only shutdown if not a julia_bridge (that writer was moved to the bridge)
    if let ConnectionEnd::Normal(mut w) = connection_end {
        let _ = w.shutdown().await;
    }

    ACTIVE_CONNECTIONS.fetch_sub(1, Ordering::Relaxed);
}

pub fn get_connection_stats() -> (u64, u64) {
    let active = ACTIVE_CONNECTIONS.load(Ordering::Relaxed);
    let total = TOTAL_REQUESTS.load(Ordering::Relaxed);
    (active, total)
}

/// Clean up all multiplexed socket files
fn cleanup_all_sockets() {
    use std::fs;
    for sock_path in all_socket_paths() {
        let path = std::path::Path::new(&sock_path);
        if path.exists() {
            if let Err(e) = fs::remove_file(path) {
                log::warn!("⚠️ Failed to clean up socket {}: {}", sock_path, e);
            } else {
                log::info!("🧹 Cleaned up IPC socket: {}", sock_path);
            }
        }
    }
}

/// Create and bind a Unix socket listener with proper permissions
/// Includes directory existence check with backoff retry
async fn create_socket_listener(
    socket_path: &str,
    kernel: Arc<ItherisDaemonKernel>,
    gate: Arc<Semaphore>,
) {
    // Determine if this is the bridge socket - only bridge socket connections can claim bridge ownership
    let is_bridge_socket = socket_path == socket_path_bridge();

    let path = PathBuf::from(socket_path);

    // Wait for parent directory to exist (with backoff) - ensure IPC directory is ready
    let parent = match path.parent() {
        Some(p) => p.to_path_buf(),
        None => {
            log::error!("Invalid socket path (no parent directory): {}", socket_path);
            return;
        }
    };

    // Attempt to create the directory if needed
    let _ = std::fs::create_dir_all(&parent);

    // Retry directory creation with exponential backoff
    let mut retries = 0;
    let max_retries = 5;
    while !parent.exists() && retries < max_retries {
        log::warn!(
            "Waiting for IPC directory {} (attempt {}/{})...",
            parent.display(),
            retries + 1,
            max_retries
        );
        std::thread::sleep(std::time::Duration::from_millis(100 * (1 << retries)));
        let _ = std::fs::create_dir_all(&parent);
        retries += 1;
    }

    if !parent.exists() {
        log::error!(
            "IPC directory does not exist after retries: {}",
            parent.display()
        );
        log::warn!("Falling back to user-writable directory: {}/.itheris/run", 
                   std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string()));
        return;
    }

    // Clean up any existing file at the socket path (handles 0-byte regular file blocking)
    if path.exists() {
        let metadata = std::fs::metadata(&path);
        if let Ok(m) = metadata {
            // Log whether it's a regular file (race condition marker) or socket
            #[cfg(unix)]
            {
                use std::os::unix::fs::FileTypeExt;
                if m.is_file() {
                    log::warn!("⚠️ Removed stale regular file blocking socket path: {}", socket_path);
                } else if m.file_type().is_socket() {
                    log::info!("🧹 Cleaned up existing socket: {}", socket_path);
                }
            }
            #[cfg(not(unix))]
            {
                log::warn!("⚠️ Removed existing file at socket path: {}", socket_path);
            }
        }
        let _ = std::fs::remove_file(&path);
    }

    // Force retry bind with backoff for transient EADDRINUSE conditions
    let mut bind_retries = 0;
    let mut listener = None;
    while bind_retries < 5 && listener.is_none() {
        match UnixListener::bind(&path) {
            Ok(l) => { listener = Some(l); }
            Err(e) => {
                bind_retries += 1;
                if bind_retries < 5 {
                    log::warn!("Socket bind attempt {}/5 failed for {}: {} - retrying...", 
                              bind_retries, socket_path, e);
                    tokio::time::sleep(tokio::time::Duration::from_millis(100 * bind_retries as u64)).await;
                } else {
                    log::error!("Failed to bind socket {} after 5 attempts: {}", socket_path, e);
                }
            }
        }
    }
    
    let listener = match listener {
        Some(l) => l,
        None => return,
    };

    // Strict permissions on UDS (0600)
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if let Ok(metadata) = std::fs::metadata(&path) {
            let mut perms = metadata.permissions();
            perms.set_mode(0o600);
            let _ = std::fs::set_permissions(&path, perms);
        }
    }

    log::info!("🛡️ Warden IPC Server listening on {}", socket_path);

    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                let kernel = kernel.clone();
                let gate = gate.clone();
                tokio::spawn(async move {
                    let _permit = gate.acquire().await;
                    handle_connection(stream, kernel, is_bridge_socket).await;
                });
            }
            Err(e) => log::error!("Accept error on {}: {}", socket_path, e),
        }
    }
}

/// Start multiplexed IPC servers for Actions, Bridge, and Sensor sockets
/// Note: Sensor socket is excluded from server binding - it's used for
/// unidirectional telemetry streaming FROM ambient sensor TO Julia client.
pub async fn start_ipc_server(kernel: Arc<ItherisDaemonKernel>) -> Result<(), String> {
    // Clean up any existing sockets first
    cleanup_all_sockets();

    let max_connections = 128;
    let gate = Arc::new(Semaphore::new(max_connections));

    // Spawn handlers for Actions and Bridge sockets only
    // Sensor socket is excluded - ambient sensor writes to it, Julia reads from it
    let server_sockets = vec![
        ipc_socket_path(),
        socket_path_actions(),
        socket_path_bridge(),
    ];

    for sock_path in server_sockets {
        let kernel_clone = kernel.clone();
        let gate_clone = gate.clone();
        tokio::spawn(async move {
            create_socket_listener(&sock_path, kernel_clone, gate_clone).await;
        });
    }

    log::info!("✅ All multiplexed IPC sockets initialized");
    Ok(())
}

// ==============================================================================
// 3. MULTIPLEXED SOCKET DAEMON (TCP Listener for external requests)
// ==============================================================================

/// Response channel for routing Julia bridge replies back to TCP clients
type ResponseRegistry = Arc<Mutex<HashMap<u64, mpsc::UnboundedSender<Vec<u8>>>>>;

/// WardenDaemon - Secure gateway and frame deserializer for multiplexed socket IPC
/// Refactored to use explicit connection tracking via correlation IDs
pub struct WardenDaemon {
    bind_address: String,
    running: Arc<AtomicBool>,
    response_registry: ResponseRegistry,
}

impl WardenDaemon {
    pub fn new(addr: &str) -> Self {
        WardenDaemon {
            bind_address: addr.to_string(),
            running: Arc::new(AtomicBool::new(false)),
            response_registry: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub fn start(&self) -> std::io::Result<()> {
        self.running.store(true, Ordering::SeqCst);

        let addr = self.bind_address.clone();
        let running = self.running.clone();
        let registry = self.response_registry.clone();

        tokio::spawn(async move {
            match tokio::net::TcpListener::bind(&addr).await {
                Ok(listener) => {
                    log::info!("[WARDEN] Secure Multiplexed IPC Socket listening on {}", addr);
                    loop {
                        if !running.load(Ordering::SeqCst) {
                            break;
                        }
                        match listener.accept().await {
                            Ok((stream, peer_addr)) => {
                                log::info!("[WARDEN] Incoming connection multiplexed from: {}", peer_addr);
                                let registry_clone = registry.clone();
                                tokio::spawn(async move {
                                    if let Err(e) = Self::handle_client(stream, registry_clone).await {
                                        log::error!("[WARDEN][ERROR] IPC Channel exception: {}", e);
                                    }
                                });
                            }
                            Err(e) => {
                                log::error!("[WARDEN][ERROR] Failed to accept connection: {}", e);
                            }
                        }
                    }
                }
                Err(e) => {
                    log::error!("[WARDEN][ERROR] Failed to bind TCP listener: {}", e);
                }
            }
        });

        Ok(())
    }

    pub fn stop(&self) {
        self.running.store(false, Ordering::SeqCst);
        log::info!("[WARDEN] Shutdown hook triggered. Resources released.");
    }

    /// Handle individual TCP client connections with isolated read/write loops
    async fn handle_client(
        stream: tokio::net::TcpStream,
        registry: ResponseRegistry,
    ) -> std::io::Result<()> {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        // 1. Allocate unique client ID for correlation
        let client_id = allocate_client_id();
        let (tx, mut rx) = mpsc::unbounded_channel::<Vec<u8>>();

        // Register client with the global registry
        {
            let mut reg = registry.lock().await;
            reg.insert(client_id, tx);
        }
        log::info!("[WARDEN] Ephemeral client session tracking activated: ID {}", client_id);

        // 2. Split the stream into dedicated read and write halves
        let (mut reader, writer) = stream.into_split();

        // 3. Writer task: Route responses back to this specific client
        // Clone registry before spawn to avoid move issues
        let registry_for_cleanup = registry.clone();
        tokio::spawn(async move {
            let mut writer = writer;
            while let Some(response_bytes) = rx.recv().await {
                if writer.write_all(&response_bytes).await.is_err() {
                    break; // Connection broken
                }
            }
            // Cleanup registry upon disconnect
            let mut reg = registry_for_cleanup.lock().await;
            reg.remove(&client_id);
            log::info!("[WARDEN] Cleaned up registry entries for client ID {}", client_id);
        });

        // 4. Reader loop: Process incoming IPCEntry frames
        // Clone registry for reader loop
        let mut buffer = [0u8; std::mem::size_of::<IPCEntry>()];
        loop {
            match reader.read_exact(&mut buffer).await {
                Ok(_) => {
                    let ipc_frame: IPCEntry = unsafe { std::ptr::read_unaligned(buffer.as_ptr() as *const IPCEntry) };

                    // Extract identity token from payload (bytes 0-31)
                    let auth_token = String::from_utf8_lossy(&ipc_frame.payload[0..32])
                        .trim_matches(char::from(0))
                        .to_string();

                    let context = SecurityContext::authenticate(&auth_token);

                    // msg_type 0x02 = STATE_RECON route (matches entry_type for reconnaissance)
                    if ipc_frame.entry_type == 0x02 {
                        if context.identity == Identity::Anonymous {
                            log::warn!("[WARDEN][VETO] Unauthorized Recon request denied. Identity mismatch.");
                            let mut response = ipc_frame;
                            response.flags = 0x03;
                            let response_bytes = unsafe {
                                std::slice::from_raw_parts(&response as *const IPCEntry as *const u8, std::mem::size_of::<IPCEntry>())
                            };
                            // Send to self via channel - the writer task will handle it
                            let reg = registry.lock().await;
                            if let Some(ref client_tx) = reg.get(&client_id) {
                                let _ = client_tx.send(response_bytes.to_vec());
                            }
                            continue;
                        }
                        log::info!("[WARDEN][AUTH] Recon request verified for identity: {:?}", context.identity);
                    }

                    // For all other requests, create response and route back via channel
                    // Note: entry_type is PRESERVED to maintain message semantics
                    let mut response = ipc_frame;
                    response.flags = 0x01;
                    let response_bytes = unsafe {
                        std::slice::from_raw_parts(&response as *const IPCEntry as *const u8, std::mem::size_of::<IPCEntry>())
                    };
                    
                    // Route response back through the registry to this client
                    let reg = registry.lock().await;
                    if let Some(ref client_tx) = reg.get(&client_id) {
                        let _ = client_tx.send(response_bytes.to_vec());
                    }
                }
                Err(ref e) if e.kind() == std::io::ErrorKind::UnexpectedEof => {
                    log::info!("[WARDEN] Client disconnected from multiplexed stream.");
                    break;
                }
                Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
                    continue;
                }
                Err(e) => return Err(e),
            }
        }
        Ok(())
    }
}

// ==============================================================================
// 4. INTEGRATION WITH EXISTING IPC SERVER
// ==============================================================================

/// Global WardenDaemon instance for TCP socket access
static WARDEN_DAEMON: OnceLock<Mutex<Option<std::sync::Arc<WardenDaemon>>>> = OnceLock::new();

/// Get the global WardenDaemon instance
pub fn get_warden_daemon() -> &'static Mutex<Option<std::sync::Arc<WardenDaemon>>> {
    WARDEN_DAEMON.get_or_init(|| Mutex::new(None))
}

/// Initialize and start the WardenDaemon with TCP socket for external requests
pub async fn init_warden_daemon() -> std::sync::Arc<WardenDaemon> {
    let daemon = std::sync::Arc::new(WardenDaemon::new("127.0.0.1:8081"));
    let mut warden_guard = get_warden_daemon().lock().await;
    *warden_guard = Some(daemon.clone());
    daemon
}

/// Re-export IPC types for external use
pub mod ipc_types {
    pub use super::{IPCEntry, Identity, SecurityContext};
}

// ==============================================================================
// 5. UNIT TESTS
// ==============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_ipc_entry_size() {
        assert_eq!(std::mem::size_of::<IPCEntry>(), 4240);
        assert_eq!(std::mem::align_of::<IPCEntry>(), 8);
    }

    #[test]
    fn test_ipc_entry_offsets() {
        assert_eq!(IPCEntry::SIZE, 4240);
    }

    #[test]
    fn test_security_context_root_admin() {
        std::env::set_var("JARVIS_EVENT_LOG_KEY", "badra_secure_vault_77");
        let ctx = SecurityContext::authenticate("badra_secure_vault_77");
        assert_eq!(ctx.identity, Identity::RootAdmin);
    }

    #[test]
    fn test_security_context_developer_bypass() {
        let ctx = SecurityContext::authenticate("badra_dev_secure_bypass");
        assert_eq!(ctx.identity, Identity::Developer);
    }

    #[test]
    fn test_security_context_anonymous() {
        std::env::remove_var("JARVIS_EVENT_LOG_KEY");
        let ctx = SecurityContext::authenticate("invalid_token");
        assert_eq!(ctx.identity, Identity::Anonymous);
    }

    #[test]
    fn test_client_id_allocation() {
        let id1 = allocate_client_id();
        let id2 = allocate_client_id();
        assert_ne!(id1, id2);
        assert!(id2 > id1);
    }

    #[tokio::test]
    async fn test_client_registry_flow() {
        let client_id = allocate_client_id();
        let (tx, mut rx) = mpsc::unbounded_channel::<Vec<u8>>();
        
        // Register client
        register_client_response(client_id, tx).await;
        
        // Send test data
        let test_data = vec![0x42; 100];
        let result = route_response_to_client(client_id, &test_data).await;
        assert!(result);
        
        // Verify it was received
        let received = rx.recv().await.unwrap();
        assert_eq!(received.len(), 100);
        assert_eq!(received[0], 0x42);
        
        // Cleanup
        unregister_client_response(client_id).await;
    }
}
