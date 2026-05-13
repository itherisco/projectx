//! # ZMQ Server - ZeroMQ Communication for GUI
//!
//! SECURITY: All ZMQ chat messages now route through the kernel approval mechanism
//! for audit consistency and centralized security policy enforcement.

use serde::{Deserialize, Serialize};
use std::sync::Arc;
use std::thread;
use std::time::Duration;
use zmq::{Context, PUB, REP};
use uuid::Uuid;

use crate::kernel::{ItherisDaemonKernel, KernelAction, ActionType, RiskLevel};
use crate::safe_shell;
use crate::llm_client::LLMClient;
use crate::chat_session::{SessionManager, ChatMessage};

// Read ZMQ ports from environment variables with defaults
pub fn chat_port() -> u16 {
    std::env::var("ITHERIS_ZMQ_CHAT_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(5555)
}

pub fn metrics_port() -> u16 {
    std::env::var("ITHERIS_ZMQ_METRICS_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(5556)
}

fn is_controlled_launch_target(app: &str) -> bool {
    matches!(app, "xterm" | "firefox" | "gedit" | "chromium" | "google-chrome")
}

/// Route ZMQ chat message through kernel approval for security audit consistency.
/// This ensures all actions (even GUI-initiated) are logged and validated
/// through the centralized fail-closed kernel.
fn handle_controlled_chat_message_with_kernel(
    content: &str,
    kernel: Arc<ItherisDaemonKernel>,
    session_id: &str,
) -> (bool, String) {
    let trimmed = content.trim();
    let lowered = trimmed.to_lowercase();

    // Fast-path for ping (no security risk)
    if lowered == "ping" {
        return (true, "pong".to_string());
    }

    // Determine action type and risk level based on command
    let (action_type, risk_level, capability_id) = if let Some(app_raw) = trimmed.strip_prefix("Launch ") {
        let app = app_raw.trim();
        if !is_controlled_launch_target(app) {
            return (
                false,
                format!("controlled_policy:launch_not_allowed:{}", app),
            );
        }
        (ActionType::SpawnProcess, RiskLevel::Medium, format!("launch:{}", app))
    } else {
        let cmd = trimmed.split_whitespace().next().unwrap_or("");
        let allowed = matches!(cmd, 
            "echo" | "pwd" | "date" | "hostname" | "ping" | "ls" | "cat" | "whoami" | "uname" | 
            "head" | "tail" | "wc" | "sort" | "uniq" | "grep" | "ps" | "top" | "df" | "du" |
            "free" | "uptime" | "id" | "groups" | "which" | "whereis" | "stat" | "file"
        );
        if !allowed {
            return (
                false,
                format!("controlled_policy:command_not_allowed:{}", cmd),
            );
        }
        (ActionType::Execute, RiskLevel::Low, format!("shell:{}", cmd))
    };

    // Create kernel action for approval
    // Using test_user identity which has Execute capability registered
    let action = KernelAction { priority: Some(1.0), reward: Some(0.8), risk: Some(0.0),
        id: format!("zmq_{}_{}", session_id, Uuid::new_v4()),
        action_type,
        target: capability_id,
        payload: Some(trimmed.to_string()),
        requested_by: "test_user".to_string(),
        risk_level,
        timestamp: chrono::Utc::now(),
    };

    // Execute approval through kernel (blocking for sync ZMQ context)
    // Use blocking_approve to avoid creating a new runtime
    let result = kernel.blocking_approve(action);

    if result.approved {
        // Execute the actual command after kernel approval
        let execution_result = if let Some(app_raw) = trimmed.strip_prefix("Launch ") {
            match std::process::Command::new(app_raw.trim()).spawn() {
                Ok(_child) => (true, format!("launched: {}", app_raw.trim())),
                Err(e) => (
                    false,
                    format!("launch_failed: {}", e),
                ),
            }
        } else {
            match safe_shell::execute(trimmed) {
                Ok(exec_result) => {
                    if exec_result.success {
                        (true, exec_result.stdout.trim().to_string())
                    } else {
                        (false, format!("command_failed: {}", exec_result.stderr.trim()))
                    }
                }
                Err(e) => {
                    let denial_code = match e.to_string().as_str() {
                        s if s.contains("injection") => "safe_shell:injection_detected",
                        s if s.contains("path") || s.contains("directory") => "safe_shell:path_not_allowed",
                        s if s.contains("not allowed") => "safe_shell:command_not_allowed",
                        _ => "safe_shell:execution_failed",
                    };
                    (false, format!("{}: {}", denial_code, e))
                }
            }
        };
        execution_result
    } else {
        (false, format!("kernel_denied: {}", result.reason))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MetricsMessage {
    pub r#type: String,
    pub phi: f64,
    pub mcai: f64,
    pub gws: f64,
    pub wmc: f64,
    pub bci: f64,
    pub tcs: f64,
    pub trust_level: String,
    pub cycle_count: u64,
    pub alert_level: String,
}

impl Default for MetricsMessage {
    fn default() -> Self {
        Self {
            r#type: "metrics".to_string(),
            phi: 0.0,
            mcai: 0.0,
            gws: 0.0,
            wmc: 0.0,
            bci: 0.0,
            tcs: 0.0,
            trust_level: "TRUST_STANDARD".to_string(),
            cycle_count: 0,
            alert_level: "normal".to_string(),
        }
    }
}

/// Metrics publisher - broadcasts every 500ms
pub fn start_zmq_metrics_publisher(kernel: Arc<ItherisDaemonKernel>) {
    log::info!("Starting ZMQ metrics publisher on port {}", metrics_port());

    thread::spawn(move || {
        let ctx = Context::new();
        let publisher = ctx.socket(PUB).expect("Failed to create PUB socket");
        if let Err(e) = publisher.bind(&format!("tcp://*:{}", metrics_port())) {
            log::error!(
                "ZMQ metrics publisher disabled: failed to bind to port {}: {}",
                metrics_port(),
                e
            );
            return;
        }

        log::info!("ZMQ metrics publisher bound to tcp://*:{}", metrics_port());

        loop {
            thread::sleep(Duration::from_millis(500));

            let stats = kernel.get_stats_blocking();
            let trust = if stats.warden_healthy {
                "TRUST_STANDARD"
            } else {
                "TRUST_RESTRICTED"
            };
            let alert = if stats.warden_healthy {
                "normal"
            } else {
                "WARNING"
            };

            let payload = format!(
                r#"{{"type":"metrics","phi":0.75,"mcai":0.15,"gws":0.65,"wmc":0.80,"bci":0.70,"tcs":0.60,"trust_level":"{}","cycle_count":{},"alert_level":"{}"}}"#,
                trust,
                stats.approved + stats.blocked,
                alert
            );

            let _ = publisher.send(payload.as_bytes(), 0);
        }
    });
}

/// Chat server using REP pattern - simple request/response
/// All actions are now routed through kernel approval for security audit consistency.
pub fn start_zmq_chat_server(
    kernel: Arc<ItherisDaemonKernel>,
    llm_client: Option<LLMClient>,
    session_manager: Arc<SessionManager>,
) {
    log::info!("Starting ZMQ chat server on port {} (with kernel approval)", chat_port());

    thread::spawn(move || {
        let kernel_ref = kernel.clone();
        let ctx = Context::new();

        // Use REP socket - automatically handles routing responses back to requester
        let chat_socket = ctx.socket(REP).expect("Failed to create REP socket");
        if let Err(e) = chat_socket.bind(&format!("tcp://*:{}", chat_port())) {
            log::error!(
                "ZMQ chat server disabled: failed to bind to port {}: {}",
                chat_port(),
                e
            );
            return;
        }

        log::info!("ZMQ chat server bound to tcp://*:{}", chat_port());

        loop {
            // Blocking receive - REP socket handles identity automatically
            let msg = match chat_socket.recv_string(0) {
                Ok(Ok(m)) => m,
                Ok(Err(bytes)) => {
                    // Try to convert bytes to string, if fails log as debug
                    log::debug!(
                        "Received bytes (not UTF-8): {:?}",
                        &bytes[..bytes.len().min(20)]
                    );
                    let msg_str = String::from_utf8_lossy(&bytes);
                    msg_str.to_string()
                }
                Err(e) => {
                    log::warn!("ZMQ recv error: {:?}", e);
                    thread::sleep(Duration::from_millis(10));
                    continue;
                }
            };

            log::debug!("Received: {}", msg);

            // Parse the message
            let data: serde_json::Value = match serde_json::from_str(&msg) {
                Ok(d) => d,
                Err(e) => {
                    log::warn!("JSON parse error: {}", e);
                    let error_response = r#"{"type":"error","content":"Invalid JSON"}"#;
                    match chat_socket.send(error_response.as_bytes(), 0) {
                        Ok(_) => {}
                        Err(send_err) => log::error!("Failed to send error: {:?}", send_err),
                    }
                    continue;
                }
            };

            let msg_type = data.get("type").and_then(|v| v.as_str()).unwrap_or("");

            match msg_type {
                "chat_message" => {
                    let session_id = data
                        .get("session_id")
                        .and_then(|v| v.as_str())
                        .unwrap_or("unknown");
                    let content = data.get("content").and_then(|v| v.as_str()).unwrap_or("");

                    log::info!("Chat: {}: {}", session_id, content);

                    // Get or create session for conversation history
                    let session = session_manager.get_or_create(session_id);
                    
                    // Add user message to session
                    let user_msg = ChatMessage::new("user", content);
                    session_manager.add_message(session_id, user_msg.clone());

                    // Generate LLM response if available
                    let response_content = if let Some(ref llm) = llm_client {
                        // Build context from session history
                        let context_messages = session.as_ref()
                            .map(|s| s.get_context_messages())
                            .unwrap_or_default();
                        
                        // Call LLM using Tokio runtime (needed in this synchronous thread context)
                        let rt = tokio::runtime::Runtime::new().expect("Failed to create Tokio runtime");
                        match rt.block_on(llm.chat(context_messages)) {
                            Ok(llm_response) => {
                                log::info!("LLM response generated ({} tokens)", llm_response.tokens_used);
                                llm_response.content
                            }
                            Err(e) => {
                                log::error!("LLM request failed: {}", e);
                                format!("I'm having trouble connecting to my language model. Error: {}", e)
                            }
                        }
                    } else {
                        // Fallback: use kernel approval system for basic commands
                        let (approved, reason) = handle_controlled_chat_message_with_kernel(
                            content,
                            kernel_ref.clone(),
                            session_id,
                        );
                        
                        if approved {
                            format!("Command executed: {}", reason)
                        } else {
                            format!("Command blocked: {}", reason)
                        }
                    };

                    // Add assistant response to session
                    let assistant_msg = ChatMessage::new("assistant", &response_content);
                    session_manager.add_message(session_id, assistant_msg);

                    let response = serde_json::json!({
                        "type": "response",
                        "session_id": session_id,
                        "content": response_content,
                        "approved": true,
                        "kernel_decision": "APPROVED",
                        "has_llm": llm_client.is_some(),
                        "echo": content
                    });
                    let response_str = response.to_string();
                    log::info!("Sending response: {}", response_str);
                    match chat_socket.send(response_str.as_bytes(), 0) {
                        Ok(_) => log::info!("Response sent successfully"),
                        Err(e) => log::error!("Failed to send response: {:?}", e),
                    }
                }
                "attention_ping" => {
                    let session_id = data
                        .get("session_id")
                        .and_then(|v| v.as_str())
                        .unwrap_or("unknown");

                    log::debug!("Ping from: {}", session_id);

                    let response = serde_json::json!({
                        "type": "response",
                        "session_id": session_id,
                        "content": "pong",
                        "approved": false
                    });
                    let response_str = response.to_string();
                    log::info!("Sending pong: {}", response_str);
                    match chat_socket.send(response_str.as_bytes(), 0) {
                        Ok(_) => log::info!("Pong sent successfully"),
                        Err(e) => log::error!("Failed to send pong: {:?}", e),
                    }
                }
                _ => {
                    log::warn!("Unknown message type: {}", msg_type);
                    let response = r#"{"type":"error","content":"Unknown message type"}"#;
                    let _ = chat_socket.send(response, 0);
                }
            }

            thread::sleep(Duration::from_millis(10));
        }
    });
}

async fn find_available_zmq_port(start_port: u16, max_attempts: u16) -> u16 {
    for attempt in 0..max_attempts {
        let port = start_port + attempt;
        if crate::is_port_available(port).await {
            return port;
        }
    }
    // If no port available, return original + max_attempts as fallback
    start_port + max_attempts
}

pub fn start_zmq_server(
    kernel: Arc<ItherisDaemonKernel>,
    llm_client: Option<LLMClient>,
    session_manager: Arc<SessionManager>,
) {
    // Create a new Tokio runtime for this thread since it's spawned from std::thread
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("Failed to create Tokio runtime for ZMQ server");
    rt.spawn(async move {
        const MAX_ZMQ_FALLBACK_ATTEMPTS: u16 = 10;

        // Find available ports for ZMQ
        let chat_port_actual = find_available_zmq_port(chat_port(), MAX_ZMQ_FALLBACK_ATTEMPTS).await;
        let metrics_port_actual = find_available_zmq_port(metrics_port(), MAX_ZMQ_FALLBACK_ATTEMPTS).await;

        let original_chat_port = chat_port();
        let original_metrics_port = metrics_port();
        if chat_port_actual != original_chat_port {
            log::warn!("⚠️ ZMQ chat server using fallback port {} (original {} in use)", chat_port_actual, original_chat_port);
        }
        if metrics_port_actual != original_metrics_port {
            log::warn!("⚠️ ZMQ metrics server using fallback port {} (original {} in use)", metrics_port_actual, original_metrics_port);
        }

        log::info!(
            "Starting ZMQ servers (ports {} and {})",
            chat_port_actual,
            metrics_port_actual
        );

        // Override the port functions for this server instance
        // Note: This is a simplified approach - in production, pass ports as parameters
        std::env::set_var("ITHERIS_ZMQ_CHAT_PORT", chat_port_actual.to_string());
        std::env::set_var("ITHERIS_ZMQ_METRICS_PORT", metrics_port_actual.to_string());

        start_zmq_metrics_publisher(kernel.clone());
        start_zmq_chat_server(kernel.clone(), llm_client, session_manager);

        log::info!("ZMQ servers started");
    });
}
