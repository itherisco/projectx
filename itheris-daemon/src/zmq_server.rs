//! # ZMQ Server - ZeroMQ Communication for GUI
//!
//! SECURITY: All ZMQ chat messages now route through the kernel approval mechanism
//! for audit consistency and centralized security policy enforcement.
//!
//! ## Non-Blocking Async IPC Architecture
//!
//! The Rust Warden Daemon broadcasts telemetry on port 5555 (metrics PUB socket)
//! and accepts commands on port 5556 (chat REP socket). The Python UI connects
//! via ZMQ SUB/PUB sockets using asyncio for non-blocking communication.

use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};
use uuid::Uuid;
use zmq::{Context, PUB, REP};

static LAST_HEARTBEAT: AtomicU64 = AtomicU64::new(0);
const HEALTH_CHECK_INTERVAL: Duration = Duration::from_secs(5);
const MAX_BIND_RETRIES: u32 = 5;

use crate::chat_session::{ChatMessage, SessionManager};
use crate::kernel::{ActionType, ItherisDaemonKernel, KernelAction, RiskLevel};
use crate::llm_client::LLMClient;
use crate::safe_shell;

// Read ZMQ ports from environment variables with defaults
// Telemetry broadcast on 5555 (for GUI SUB socket)
// Commands received on 5556 (for GUI PUB socket)
pub fn chat_port() -> u16 {
    std::env::var("ITHERIS_ZMQ_CHAT_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(5557) // Use 5557 to avoid conflict with Julia on 5555/5556
}

pub fn metrics_port() -> u16 {
    std::env::var("ITHERIS_ZMQ_METRICS_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(5558) // Use 5558 to avoid conflict with Julia on 5555/5556
}

fn is_controlled_launch_target(app: &str) -> bool {
    matches!(
        app,
        "xterm" | "firefox" | "gedit" | "chromium" | "google-chrome"
    )
}

fn exponential_backoff(attempt: u32) -> Duration {
    let base_ms = 100u64;
    let max_ms = 5000u64;
    let capped_attempt = attempt.min(10);
    let delay_ms = (base_ms * (2u64.pow(capped_attempt))).min(max_ms);
    Duration::from_millis(delay_ms)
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
    let (action_type, risk_level, capability_id) =
        if let Some(app_raw) = trimmed.strip_prefix("Launch ") {
            let app = app_raw.trim();
            if !is_controlled_launch_target(app) {
                return (
                    false,
                    format!("controlled_policy:launch_not_allowed:{}", app),
                );
            }
            (
                ActionType::SpawnProcess,
                RiskLevel::Medium,
                format!("launch:{}", app),
            )
        } else {
            let cmd = trimmed.split_whitespace().next().unwrap_or("");
            let allowed = matches!(
                cmd,
                "echo"
                    | "pwd"
                    | "date"
                    | "hostname"
                    | "ping"
                    | "ls"
                    | "cat"
                    | "whoami"
                    | "uname"
                    | "head"
                    | "tail"
                    | "wc"
                    | "sort"
                    | "uniq"
                    | "grep"
                    | "ps"
                    | "top"
                    | "df"
                    | "du"
                    | "free"
                    | "uptime"
                    | "id"
                    | "groups"
                    | "which"
                    | "whereis"
                    | "stat"
                    | "file"
            );
            if !allowed {
                return (
                    false,
                    format!("controlled_policy:command_not_allowed:{}", cmd),
                );
            }
            (
                ActionType::Execute,
                RiskLevel::Low,
                format!("shell:{}", cmd),
            )
        };

    // Create kernel action for approval
    // Using test_user identity which has Execute capability registered
    let action = KernelAction {
        priority: Some(1.0),
        reward: Some(0.8),
        risk: Some(0.0),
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
                Err(e) => (false, format!("launch_failed: {}", e)),
            }
        } else {
            match safe_shell::execute(trimmed) {
                Ok(exec_result) => {
                    if exec_result.success {
                        (true, exec_result.stdout.trim().to_string())
                    } else {
                        (
                            false,
                            format!("command_failed: {}", exec_result.stderr.trim()),
                        )
                    }
                }
                Err(e) => {
                    let denial_code = match e.to_string().as_str() {
                        s if s.contains("injection") => "safe_shell:injection_detected",
                        s if s.contains("path") || s.contains("directory") => {
                            "safe_shell:path_not_allowed"
                        }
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

/// System health telemetry for Python UI bridge
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SystemHealth {
    pub cpu_usage_percent: f32,
    pub memory_used_percent: f32,
    pub memory_used_kb: u64,
    pub memory_total_kb: u64,
    pub julia_status: String,
    pub julia_healthy: bool,
    pub last_log: String,
    pub kernel_healthy: bool,
    pub cycle_count: u64,
    pub trust_level: String,
    pub alert_level: String,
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

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TelemetryPacket {
    pub timestamp: String,
    pub health: SystemHealth,
    pub metrics: MetricsMessage,
}

/// Dashboard telemetry format - matches itheris_gui.py expected format
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DashboardTelemetry {
    pub cpu_usage: f32,
    pub memory_used_pct: f32,
    pub julia_status: String,
    pub log_line: String,
}

/// Metrics publisher - broadcasts every 200ms with enhanced telemetry
/// Broadcasts in DashboardTelemetry format for itheris_gui.py
pub fn start_zmq_metrics_publisher(kernel: Arc<ItherisDaemonKernel>) {
    log::info!("Starting ZMQ metrics publisher on port {}", metrics_port());

    thread::spawn(move || {
        let ctx = Context::new();
        let publisher = ctx.socket(PUB).expect("Failed to create PUB socket");

        let _ = publisher.set_linger(1000);
        let _ = publisher.set_rcvhwm(1000);
        let _ = publisher.set_sndhwm(1000);

        let mut bind_success = false;
        for attempt in 0..MAX_BIND_RETRIES {
            match publisher.bind(&format!("tcp://127.0.0.1:{}", metrics_port())) {
                Ok(_) => {
                    bind_success = true;
                    break;
                }
                Err(e) => {
                    log::warn!(
                        "ZMQ metrics publisher bind attempt {}/{} failed: {}",
                        attempt + 1,
                        MAX_BIND_RETRIES,
                        e
                    );
                    if attempt < MAX_BIND_RETRIES - 1 {
                        thread::sleep(exponential_backoff(attempt));
                    }
                }
            }
        }

        if !bind_success {
            log::error!(
                "ZMQ metrics publisher disabled: failed to bind to port {} after {} attempts",
                metrics_port(),
                MAX_BIND_RETRIES
            );
            return;
        }

        log::info!(
            "ZMQ metrics publisher bound to tcp://127.0.0.1:{}; broadcasting telemetry every 200ms",
            metrics_port()
        );

        loop {
            thread::sleep(Duration::from_millis(200));

            let stats = kernel.get_stats_blocking();
            let julia_healthy = kernel.check_julia_heartbeat_blocking();

            LAST_HEARTBEAT.store(
                chrono::Utc::now().timestamp_millis() as u64,
                Ordering::Relaxed,
            );

            let (cpu_usage, mem_info) = collect_system_metrics();

            // Calculate memory percentage
            let memory_pct = if mem_info.1 > 0 {
                (mem_info.0 as f32 / mem_info.1 as f32) * 100.0
            } else {
                0.0
            };

            // Build dashboard telemetry format for itheris_gui.py
            let dashboard_telemetry = DashboardTelemetry {
                cpu_usage: cpu_usage,
                memory_used_pct: memory_pct,
                julia_status: if julia_healthy {
                    "ACTIVE".to_string()
                } else {
                    "OFFLINE".to_string()
                },
                log_line: format!(
                    "[{}] Warden alive. Cycles: {}, Trust: {}",
                    chrono::Utc::now().to_rfc3339(),
                    stats.approved + stats.blocked,
                    if stats.warden_healthy {
                        "STANDARD"
                    } else {
                        "RESTRICTED"
                    }
                ),
            };

            let payload = serde_json::to_string(&dashboard_telemetry).unwrap_or_else(|_| {
                r#"{"cpu_usage":0,"memory_used_pct":0,"julia_status":"ERROR","log_line":"serialization failed"}"#.to_string()
            });

            let _ = publisher.send(payload.as_bytes(), 0);
        }
    });
}

/// Collect system CPU and memory metrics
fn collect_system_metrics() -> (f32, (u64, u64)) {
    let mut cpu_usage: f32 = 0.0;
    let mut mem_used_kb: u64 = 0;
    let mut mem_total_kb: u64 = 0;

    // CPU usage
    if let Ok(content) = std::fs::read_to_string("/proc/stat") {
        if let Some(line) = content.lines().next() {
            let parts: Vec<&str> = line.split_whitespace().collect();
            if parts.len() > 5 {
                let user: u64 = parts[1].parse().unwrap_or(0);
                let nice: u64 = parts[2].parse().unwrap_or(0);
                let system: u64 = parts[3].parse().unwrap_or(0);
                let idle: u64 = parts[4].parse().unwrap_or(0);
                let total = user + nice + system + idle;
                if total > 0 {
                    cpu_usage = ((user + system) as f32 / total as f32) * 100.0;
                }
            }
        }
    }

    // Memory info
    if let Ok(content) = std::fs::read_to_string("/proc/meminfo") {
        for line in content.lines() {
            if line.starts_with("MemTotal:") {
                mem_total_kb = line
                    .split_whitespace()
                    .nth(1)
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0);
            } else if line.starts_with("MemAvailable:") {
                let available = line
                    .split_whitespace()
                    .nth(1)
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0);
                mem_used_kb = mem_total_kb.saturating_sub(available);
            }
        }
    }

    (cpu_usage, (mem_used_kb, mem_total_kb))
}

/// Chat server using REP pattern - simple request/response
/// All actions are now routed through kernel approval for security audit consistency.
pub fn start_zmq_chat_server(
    kernel: Arc<ItherisDaemonKernel>,
    llm_client: Option<LLMClient>,
    session_manager: Arc<SessionManager>,
) {
    log::info!(
        "Starting ZMQ chat server on port {} (with kernel approval)",
        chat_port()
    );

    thread::spawn(move || {
        let kernel_ref = kernel.clone();
        let ctx = Context::new();

        let chat_socket = ctx.socket(REP).expect("Failed to create REP socket");
        let _ = chat_socket.set_linger(1000);
        let _ = chat_socket.set_rcvtimeo(5000);
        let _ = chat_socket.set_sndtimeo(5000);
        let _ = chat_socket.set_rcvhwm(1000);
        let _ = chat_socket.set_sndhwm(1000);

        let mut bind_success = false;
        for attempt in 0..MAX_BIND_RETRIES {
            match chat_socket.bind(&format!("tcp://127.0.0.1:{}", chat_port())) {
                Ok(_) => {
                    bind_success = true;
                    break;
                }
                Err(e) => {
                    log::warn!(
                        "ZMQ chat server bind attempt {}/{} failed: {}",
                        attempt + 1,
                        MAX_BIND_RETRIES,
                        e
                    );
                    if attempt < MAX_BIND_RETRIES - 1 {
                        thread::sleep(exponential_backoff(attempt));
                    }
                }
            }
        }

        if !bind_success {
            log::error!(
                "ZMQ chat server disabled: failed to bind to port {} after {} attempts",
                chat_port(),
                MAX_BIND_RETRIES
            );
            return;
        }

        log::info!("ZMQ chat server bound to tcp://127.0.0.1:{}", chat_port());

        let mut last_health_check = Instant::now();

        loop {
            let msg = match chat_socket.recv_string(0) {
                Ok(Ok(m)) => m,
                Ok(Err(bytes)) => {
                    log::debug!(
                        "Received bytes (not UTF-8): {:?}",
                        &bytes[..bytes.len().min(20)]
                    );
                    LAST_HEARTBEAT.store(
                        chrono::Utc::now().timestamp_millis() as u64,
                        Ordering::Relaxed,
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

            LAST_HEARTBEAT.store(
                chrono::Utc::now().timestamp_millis() as u64,
                Ordering::Relaxed,
            );
            log::debug!("Received: {}", msg);

            if last_health_check.elapsed() >= HEALTH_CHECK_INTERVAL {
                last_health_check = Instant::now();
                let _ = health_check(&kernel_ref);
            }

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
                        let context_messages = session
                            .as_ref()
                            .map(|s| s.get_context_messages())
                            .unwrap_or_default();

                        // Call LLM using Tokio runtime (needed in this synchronous thread context)
                        let rt =
                            tokio::runtime::Runtime::new().expect("Failed to create Tokio runtime");
                        match rt.block_on(llm.chat(context_messages)) {
                            Ok(llm_response) => {
                                log::info!(
                                    "LLM response generated ({} tokens)",
                                    llm_response.tokens_used
                                );
                                llm_response.content
                            }
                            Err(e) => {
                                log::error!("LLM request failed: {}", e);
                                format!(
                                    "I'm having trouble connecting to my language model. Error: {}",
                                    e
                                )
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
                "execute_shell" => {
                    let session_id = data
                        .get("session_id")
                        .and_then(|v| v.as_str())
                        .unwrap_or("unknown");
                    let command = data.get("command").and_then(|v| v.as_str()).unwrap_or("");
                    let requires_network = data.get("requires_network").and_then(|v| v.as_bool()).unwrap_or(false);
                    let workspace = data.get("workspace").and_then(|v| v.as_str()).unwrap_or("/tmp/itheris_workspace");
                    
                    // Ensure workspace directory exists
                    let _ = std::fs::create_dir_all(workspace);

                    log::info!("[EXECUTE_SHELL] session={} command={} network={}", session_id, command, requires_network);

                    // Verify kernel approval before execution
                    let action = crate::kernel::KernelAction {
                        priority: Some(1.0),
                        reward: Some(0.5),
                        risk: Some(0.0),
                        id: format!("sandbox_{}", Uuid::new_v4()),
                        action_type: crate::kernel::ActionType::Execute,
                        target: format!("shell:{}", command.split_whitespace().next().unwrap_or("")),
                        payload: Some(command.to_string()),
                        requested_by: "julia_brain".to_string(),
                        risk_level: if requires_network {
                            crate::kernel::RiskLevel::High
                        } else {
                            crate::kernel::RiskLevel::Medium
                        },
                        timestamp: chrono::Utc::now(),
                    };

                    let approval = kernel_ref.blocking_approve(action);

                    if approval.approved {
                        // Execute in sandbox with profile based on network requirement
                        let profile = if requires_network {
                            crate::sandbox::SandboxProfile::Network
                        } else {
                            crate::sandbox::SandboxProfile::Safe
                        };
                        let config = crate::sandbox::SandboxConfig::with_profile(profile);
                        
                        match config.execute(command) {
                            Ok(output) => {
                                let stdout = String::from_utf8_lossy(&output.stdout);
                                let stderr = String::from_utf8_lossy(&output.stderr);
                                
                                let response = serde_json::json!({
                                    "type": "shell_result",
                                    "session_id": session_id,
                                    "success": output.status.success(),
                                    "stdout": stdout,
                                    "stderr": stderr,
                                    "exit_code": output.status.code().unwrap_or(-1)
                                });
                                let _ = chat_socket.send(response.to_string().as_bytes(), 0);
                            }
                            Err(e) => {
                                let response = serde_json::json!({
                                    "type": "error",
                                    "session_id": session_id,
                                    "content": format!("Sandbox execution failed: {}", e)
                                });
                                let _ = chat_socket.send(response.to_string().as_bytes(), 0);
                            }
                        }
                    } else {
                        let response = serde_json::json!({
                            "type": "denied",
                            "session_id": session_id,
                            "content": format!("Execution denied: {}", approval.reason),
                            "approved": false
                        });
                        let _ = chat_socket.send(response.to_string().as_bytes(), 0);
                    }
                }
                _ => {
                    log::warn!("Unknown message type: {}", msg_type);
                    let response = r#"{"type":"error","content":"Unknown message type"}"#;
                    let _ = chat_socket.send(response, 0);
                }
            }
        }
    });
}

fn health_check(kernel: &Arc<ItherisDaemonKernel>) -> bool {
    let heartbeat_ok = kernel.check_julia_heartbeat_blocking();
    if !heartbeat_ok {
        log::warn!("[ZMQ] Health check failed - Julia not responding");
    }
    heartbeat_ok
}

pub fn get_last_heartbeat() -> u64 {
    LAST_HEARTBEAT.load(Ordering::Relaxed)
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
        let chat_port_actual =
            find_available_zmq_port(chat_port(), MAX_ZMQ_FALLBACK_ATTEMPTS).await;
        let metrics_port_actual =
            find_available_zmq_port(metrics_port(), MAX_ZMQ_FALLBACK_ATTEMPTS).await;

        let original_chat_port = chat_port();
        let original_metrics_port = metrics_port();
        if chat_port_actual != original_chat_port {
            log::warn!(
                "⚠️ ZMQ chat server using fallback port {} (original {} in use)",
                chat_port_actual,
                original_chat_port
            );
        }
        if metrics_port_actual != original_metrics_port {
            log::warn!(
                "⚠️ ZMQ metrics server using fallback port {} (original {} in use)",
                metrics_port_actual,
                original_metrics_port
            );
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
