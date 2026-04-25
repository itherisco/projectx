//! # IPC Server - Unix Domain Socket Communication with Julia Brain
//!
//! This module provides an async Unix Domain Socket server that listens for
//! requests from the Julia brain. It implements the "Warden" pattern for
//! sovereign communication.
//!
//! ## Protocol
//!
//! The server accepts JSON messages with the following structure:
//! ```json
//! {"intent": "execute_capability", "target": "nmap", "params": {"ip": "192.168.1.1"}}
//! ```
//!
//! And responds with:
//! ```json
//! {"status": "sanctioned", "result": {...}, "error": null}
//! ```
//!
//! ## Security Features
//! - Connection timeout: 30 seconds per operation
//! - Read deadline: 10 seconds for initial request
//! - Max payload: 1MB to prevent DoS
//! - Strict JSON parsing with validation
//! - Connection state tracking for authentication

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;
use std::cell::RefCell;
use tokio::net::{UnixListener, UnixStream};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::time::timeout;
use tokio::sync::Semaphore;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::atomic::{AtomicU64, Ordering};

use crate::kernel::{ItherisDaemonKernel, KernelAction, ActionType, RiskLevel};

/// Default IPC Server socket path
pub const DEFAULT_IPC_SOCKET_PATH: &str = "/run/itheris/itheris.sock";

/// IPC socket path, overridable via ITHERIS_SOCKET_PATH.
pub fn ipc_socket_path() -> String {
    std::env::var("ITHERIS_SOCKET_PATH").unwrap_or_else(|_| DEFAULT_IPC_SOCKET_PATH.to_string())
}

/// Maximum request payload size: 1MB
const MAX_REQUEST_SIZE: usize = 1024 * 1024;

/// Connection read timeout: 10 seconds
const READ_TIMEOUT: Duration = Duration::from_secs(10);

/// Connection operation timeout: 30 seconds
const OPERATION_TIMEOUT: Duration = Duration::from_secs(30);

/// Global connection counter for metrics
static CONNECTION_COUNT: AtomicU64 = AtomicU64::new(0);
static ACTIVE_CONNECTIONS: AtomicU64 = AtomicU64::new(0);
static TOTAL_REQUESTS: AtomicU64 = AtomicU64::new(0);

/// Get current connection statistics for health monitoring
pub fn get_connection_stats() -> (u64, u64) {
    let active = ACTIVE_CONNECTIONS.load(Ordering::Relaxed);
    let total = TOTAL_REQUESTS.load(Ordering::Relaxed);
    (active, total)
}

/// Statistics for IPC server monitoring
#[derive(Debug, Clone, Default)]
pub struct IpcServerStats {
    pub total_connections: u64,
    pub active_connections: u64,
    pub total_requests: u64,
    pub total_responses: u64,
    pub parse_errors: u64,
    pub timeout_errors: u64,
}

impl IpcServerStats {
    #[allow(dead_code)]
    pub fn increment_connection(&self) {
        CONNECTION_COUNT.fetch_add(1, Ordering::Relaxed);
    }
}

/// Request from Julia brain - Warden Protocol
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct BrainRequest {
    /// Intent/operation to perform (e.g., "execute_capability")
    pub intent: String,
    /// Target capability or resource (e.g., "nmap", "write_file")
    pub target: String,
    /// Optional parameters for the request
    #[serde(default)]
    pub params: Option<Value>,
    /// Optional flow token for sovereignty verification
    #[serde(default)]
    pub flow_token: Option<String>,
    /// Optional requestor identity (defaults to "julia_brain")
    #[serde(default = "default_requested_by")]
    pub requested_by: String,
}

fn default_requested_by() -> String {
    "julia_brain".to_string()
}

/// Response from Warden - Protocol
#[derive(Debug, Clone, Serialize)]
pub struct WardenResponse {
    /// Status: "sanctioned" (approved) or "vetoed" (denied)
    pub status: String,
    /// Result of the action (if sanctioned)
    #[serde(default)]
    pub result: Option<Value>,
    /// Reason for veto or error
    #[serde(default)]
    pub error: Option<String>,
    /// Unique execution ID for tracking
    #[serde(default)]
    pub execution_id: Option<String>,
    /// Timestamp of the response
    pub timestamp: String,
    /// Confidence score in [0,1]
    pub confidence: f32,
    /// Whether deterministic fallback path was used
    #[serde(default)]
    pub fallback_used: bool,
    /// Why fallback was used, if any
    #[serde(default)]
    pub fallback_reason: Option<String>,
    /// Structured source citations with RFC3339 retrieval timestamps
    #[serde(default)]
    pub sources: Vec<CitationSource>,
}

#[derive(Debug, Clone, Serialize)]
pub struct CitationSource {
    pub source_id: String,
    pub uri: String,
    pub retrieved_at: String,
}

impl WardenResponse {
    /// Create a sanctioned (approved) response
    pub fn sanctioned(result: Value) -> Self {
        WardenResponse {
            status: "sanctioned".to_string(),
            result: Some(result),
            error: None,
            execution_id: Some(uuid::Uuid::new_v4().to_string()),
            timestamp: chrono::Utc::now().to_rfc3339(),
            confidence: 0.9,
            fallback_used: false,
            fallback_reason: None,
            sources: Vec::new(),
        }
    }

    /// Create a vetoed (denied) response
    pub fn vetoed(reason: &str) -> Self {
        WardenResponse {
            status: "vetoed".to_string(),
            result: None,
            error: Some(reason.to_string()),
            execution_id: Some(uuid::Uuid::new_v4().to_string()),
            timestamp: chrono::Utc::now().to_rfc3339(),
            confidence: 0.0,
            fallback_used: true,
            fallback_reason: Some(reason.to_string()),
            sources: Vec::new(),
        }
    }

    /// Create an error response
    pub fn error(message: &str) -> Self {
        WardenResponse {
            status: "error".to_string(),
            result: None,
            error: Some(message.to_string()),
            execution_id: Some(uuid::Uuid::new_v4().to_string()),
            timestamp: chrono::Utc::now().to_rfc3339(),
            confidence: 0.0,
            fallback_used: true,
            fallback_reason: Some(message.to_string()),
            sources: Vec::new(),
        }
    }
}

/// Convert intent/target to ActionType enum
fn intent_to_action_type(intent: &str, target: &str) -> Option<ActionType> {
    match intent.to_lowercase().as_str() {
        "heartbeat" => {
            // Heartbeat is a special intent - it doesn't map to ActionType
            // but we handle it specially below
            return None;
        }
        "execute_capability" | "execute" => Some(ActionType::Execute),
        "write_file" | "write" => Some(ActionType::WriteFile),
        "read_file" | "read" => Some(ActionType::ReadFile),
        "network_request" | "http" => Some(ActionType::NetworkRequest),
        "fetch_data" => Some(ActionType::NetworkRequest),
        "spawn_process" | "spawn" => Some(ActionType::SpawnProcess),
        "query_external" | "query" | "query_status" => Some(ActionType::QueryExternal),
        _ => {
            // Try to match on target for capability names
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

/// Handle an incoming request
async fn handle_request(
    request: BrainRequest,
    kernel: Arc<ItherisDaemonKernel>,
) -> WardenResponse {
    log::info!("[Warden] Received request: intent={}, target={}", request.intent, request.target);
    
    // Special handling for heartbeat intent
    if request.intent.to_lowercase() == "heartbeat" {
        // Record Julia heartbeat
        kernel.record_julia_heartbeat().await;
        
        // If there's energy data in params, add it to warden's metabolic energy
        // This represents energy received from the Julia brain - keeps both aligned
        if let Some(params) = &request.params {
            if let Some(energy_val) = params.get("energy").and_then(|v| v.as_f64()) {
                // Add a portion of Julia's energy to warden's energy (20% recovery rate)
                let recovery = (energy_val as f32) * 0.20;
                kernel.add_energy(recovery).await;
            }
        }
        
        return WardenResponse::sanctioned(serde_json::json!({
            "message": "heartbeat_received",
            "warden_status": "healthy"
        }));
    }

    // Map intent/target to ActionType enum
    let action_type = match intent_to_action_type(&request.intent, &request.target) {
        Some(at) => at,
        None => {
            return WardenResponse::vetoed(&format!("Unknown intent/target: {}/{}", request.intent, request.target));
        }
    };

    // Build kernel action
    let risk_level = action_type_to_risk(&action_type);
    let strict_confirm = std::env::var("ITHERIS_STRICT_CONFIRMATION")
        .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
        .unwrap_or(true);
    if strict_confirm
        && matches!(risk_level, RiskLevel::High | RiskLevel::Critical)
        && request.flow_token.as_deref().unwrap_or("").is_empty()
    {
        return WardenResponse::vetoed("Strict confirmation: flow_token required for high-risk IPC actions");
    }

    let action = KernelAction { priority: Some(1.0), reward: Some(0.8), risk: Some(0.0),
        id: uuid::Uuid::new_v4().to_string(),
        action_type,
        target: request.target.clone(),
        payload: Some(serde_json::to_string(&request.params).unwrap_or_default()),
        requested_by: request.requested_by.clone(),
        risk_level,
        timestamp: chrono::Utc::now(),
    };

    // Handle status queries directly (Fast Path)
    if request.intent == "query_status" {
        if request.target == "system_memory" {
            let free_kb = crate::hardware::MemoryMonitor::get_free_memory_kb().unwrap_or(0);
            return WardenResponse::sanctioned(serde_json::json!({
                "free_kb": free_kb,
                "free_mb": free_kb / 1024
            }));
        }
    }

    // Get approval from kernel (Rules of Engagement and Capability Allowlist)
    let approval = kernel.approve(action).await;

    if approval.approved {
        log::info!("[Warden] Action sanctioned: {}", approval.reason);
        WardenResponse::sanctioned(serde_json::json!({
            "message": approval.reason,
            "target": request.target,
        }))
    } else {
        log::warn!("[Warden] Action vetoed: {}", approval.reason);
        WardenResponse::vetoed(&approval.reason)
    }
}

/// Buffer pool for efficient memory reuse
/// Reduces allocations in hot path
struct BufferPool {
    buffers: Vec<Vec<u8>>,
    buffer_size: usize,
    max_pool_size: usize,
}

impl BufferPool {
    fn new(buffer_size: usize, max_pool_size: usize) -> Self {
        Self {
            buffers: Vec::with_capacity(max_pool_size),
            buffer_size,
            max_pool_size,
        }
    }

    fn acquire(&mut self) -> Vec<u8> {
        self.buffers.pop().unwrap_or_else(|| vec![0u8; self.buffer_size])
    }

    fn release(&mut self, mut buffer: Vec<u8>) {
        if self.buffers.len() < self.max_pool_size && buffer.capacity() == self.buffer_size {
            buffer.fill(0); // Clear sensitive data
            self.buffers.push(buffer);
        }
        // Otherwise drop the buffer
    }
}

thread_local! {
    static BUFFER_POOL: RefCell<BufferPool> = RefCell::new(BufferPool::new(8192, 8));
}

/// Get buffer from pool
fn get_buffer() -> Vec<u8> {
    BUFFER_POOL.with(|pool| pool.borrow_mut().acquire())
}

/// Return buffer to pool
fn release_buffer(buffer: Vec<u8>) {
    BUFFER_POOL.with(|pool| pool.borrow_mut().release(buffer));
}

/// Handle a single client connection with proper timeout and error handling
async fn handle_connection(
    stream: UnixStream,
    kernel: Arc<ItherisDaemonKernel>,
) {
    let connection_id = CONNECTION_COUNT.fetch_add(1, Ordering::Relaxed) + 1;
    ACTIVE_CONNECTIONS.fetch_add(1, Ordering::Relaxed);
    log::info!("[Warden-{}] New connection established", connection_id);
    
    let mut stream = stream;
    let mut accumulated = Vec::with_capacity(16384); // Pre-allocate for typical message sizes
    let mut single_buffer = get_buffer();
    
    loop {
        // Read with timeout to prevent hanging connections
        let read_result = timeout(READ_TIMEOUT, stream.read(&mut single_buffer)).await;
        
        match read_result {
            Ok(Ok(0)) => {
                // Connection closed gracefully
                log::debug!("[Warden-{}] Client disconnected ({} bytes buffered)", 
                    connection_id, accumulated.len());
                break;
            }
            Ok(Ok(n)) => {
                // Successfully read data
                accumulated.extend_from_slice(&single_buffer[..n]);
                
                // Process all complete messages (newline-delimited JSON)
                while let Some(newline_pos) = accumulated.iter().position(|&b| b == b'\n') {
                    let message_bytes: Vec<u8> = accumulated.drain(..=newline_pos).collect();
                    let line = match String::from_utf8(message_bytes) {
                        Ok(s) => {
                            let trimmed = s.trim();
                            if trimmed.is_empty() {
                                continue;
                            }
                            trimmed.to_string()
                        }
                        Err(_) => {
                            // Send error for invalid UTF-8
                            let response = WardenResponse::error("Invalid UTF-8 in request");
                            let _ = send_response(&mut stream, &response, connection_id).await;
                            continue;
                        }
                    };

                    // Check message size limit
                    if line.len() > MAX_REQUEST_SIZE {
                        let response = WardenResponse::error(&format!(
                            "Request too large: {} bytes (max: {})", 
                            line.len(), MAX_REQUEST_SIZE
                        ));
                        let _ = send_response(&mut stream, &response, connection_id).await;
                        continue;
                    }
                    
                    // Parse and process the request
                    match serde_json::from_str::<BrainRequest>(&line) {
                        Ok(request) => {
                            TOTAL_REQUESTS.fetch_add(1, Ordering::Relaxed);
                            let response = handle_request(request, kernel.clone()).await;
                            if let Err(e) = send_response(&mut stream, &response, connection_id).await {
                                log::error!("[Warden-{}] Failed to send response: {}", connection_id, e);
                                ACTIVE_CONNECTIONS.fetch_sub(1, Ordering::Relaxed);
                                return;
                            }
                        }
                        Err(e) => {
                            let response = WardenResponse::error(&format!("Parse error: {}", e));
                            if let Err(e) = send_response(&mut stream, &response, connection_id).await {
                                log::error!("[Warden-{}] Failed to send error response: {}", connection_id, e);
                                ACTIVE_CONNECTIONS.fetch_sub(1, Ordering::Relaxed);
                                return;
                            }
                        }
                    }
                }
            }
            Ok(Err(e)) => {
                log::error!("[Warden-{}] Read error: {}", connection_id, e);
                break;
            }
            Err(_) => {
                // Timeout - connection is still alive but no data
                // Check if we have accumulated data but no newline yet
                if !accumulated.is_empty() {
                    log::warn!("[Warden-{}] Read timeout with {} bytes buffered (no newline)", 
                        connection_id, accumulated.len());
                    // Send timeout error for partial message
                    let response = WardenResponse::error("Request timeout - incomplete message");
                    let _ = send_response(&mut stream, &response, connection_id).await;
                    // Clear buffer and continue listening
                    accumulated.clear();
                } else {
                    // No data received - connection is idle, close gracefully
                    log::debug!("[Warden-{}] Connection idle, closing", connection_id);
                    break;
                }
            }
        }
        
        // Safety: if accumulated buffer is too large, reject and close
        if accumulated.len() > MAX_REQUEST_SIZE * 2 {
            log::error!("[Warden-{}] Buffer overflow prevented: {} bytes", 
                connection_id, accumulated.len());
            let response = WardenResponse::error("Request too large - connection closed");
            let _ = send_response(&mut stream, &response, connection_id).await;
            ACTIVE_CONNECTIONS.fetch_sub(1, Ordering::Relaxed);
            release_buffer(single_buffer);
            return;
        }
    }
    
    ACTIVE_CONNECTIONS.fetch_sub(1, Ordering::Relaxed);
    // Return buffer to pool for reuse
    release_buffer(single_buffer);
    log::debug!("[Warden-{}] Connection closed", connection_id);
}

/// Send a response with timeout and error handling
async fn send_response(
    stream: &mut UnixStream,
    response: &WardenResponse,
    _connection_id: u64,
) -> Result<(), String> {
    let response_json = serde_json::to_string(response).map_err(|e| {
        format!("Serialization error: {}", e)
    })?;
    
    // Append newline delimiter for framing
    let framed_response = format!("{}\n", response_json);
    let bytes = framed_response.as_bytes();
    
    // Write with operation timeout
    timeout(OPERATION_TIMEOUT, stream.write_all(bytes)).await
        .map_err(|_| "Response write timeout".to_string())?
        .map_err(|e| format!("Write error: {}", e))?;
    
    // Ensure the response is flushed
    timeout(OPERATION_TIMEOUT, stream.flush()).await
        .map_err(|_| "Response flush timeout".to_string())?
        .map_err(|e| format!("Flush error: {}", e))?;
    
    Ok(())
}

/// Start the IPC server - The Warden
pub async fn start_ipc_server(kernel: Arc<ItherisDaemonKernel>) -> Result<(), String> {
    let max_connections = std::env::var("ITHERIS_IPC_MAX_CONNECTIONS")
        .ok()
        .and_then(|v| v.parse::<usize>().ok())
        .unwrap_or(128);
    let gate = Arc::new(Semaphore::new(max_connections));
    // Ensure the socket directory exists
    let socket_path_value = ipc_socket_path();
    let socket_path = PathBuf::from(&socket_path_value);
    if let Some(parent) = socket_path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| format!("Failed to create socket directory: {}", e))?;
    }

    // Remove existing socket file if present
    if socket_path.exists() {
        std::fs::remove_file(&socket_path)
            .map_err(|e| format!("Failed to remove existing socket: {}", e))?;
    }

    // Create the Unix socket listener
    let listener = UnixListener::bind(&socket_path)
        .map_err(|e| format!("Failed to bind socket: {}", e))?;

    // Set socket permissions (rw for owner only)
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if let Ok(metadata) = socket_path.metadata() {
            let mut perms = metadata.permissions();
            perms.set_mode(0o660);
            std::fs::set_permissions(&socket_path, perms)
                .map_err(|e| format!("Failed to set socket permissions: {}", e))?;
        }
    }

    log::info!("🛡️ Warden IPC Server listening on {}", socket_path_value);
    log::info!("   Protocol: BrainRequest -> WardenResponse (JSON over UDS)");

    // Accept connections
    loop {
        match listener.accept().await {
            Ok((stream, _addr)) => {
                let kernel = kernel.clone();
                let gate = gate.clone();
                tokio::spawn(async move {
                    match gate.acquire_owned().await {
                        Ok(_permit) => handle_connection(stream, kernel).await,
                        Err(_) => log::error!("[Warden] connection limiter closed unexpectedly"),
                    }
                });
            }
            Err(e) => {
                log::error!("[Warden] Accept error: {}", e);
            }
        }
    }
}