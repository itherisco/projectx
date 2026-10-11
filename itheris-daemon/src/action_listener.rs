use crate::grpc::WardenServiceState;
use crate::ipc_server::broadcast_alert;
use crate::kernel::KernelAction;
use crate::risk_classifier::{
    assess_action_risk, requires_mandatory_approval, CallerIdentity,
    RiskLevel as ClassifierRiskLevel,
};
use crate::safe_shell;
use crate::voice::speak;
use crate::warden::{DecisionEvent, DecisionEventType, DecisionStatus, RiskLevel};
use serde::Deserialize;
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;
use std::sync::Arc;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixListener;
use tokio::sync::mpsc;
use uuid::Uuid;

// ============================================================================
// MQTT Configuration
// ============================================================================

/// Warden decision for telemetry stream
#[derive(Debug, Clone)]
pub struct WardenDecision {
    pub timestamp: i64,
    pub action_id: String,
    pub status: String, // "Approved" or "Rejected"
    pub risk_level: String,
    pub target: String,
}

/// MQTT configuration from legos/mqtt.json
#[derive(Deserialize, Debug, Clone)]
pub struct MqttConfig {
    pub allow_network: bool,
    pub broker_host: Option<String>,
    pub broker_port: Option<u16>,
    pub client_id: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
    #[serde(default)]
    pub topics: Vec<MqttTopicConfig>,
}

#[derive(Deserialize, Debug, Clone)]
pub struct MqttTopicConfig {
    pub name: String,
    #[serde(default)]
    pub qos: i32,
}

impl Default for MqttConfig {
    fn default() -> Self {
        MqttConfig {
            allow_network: false,
            broker_host: Some("localhost".to_string()),
            broker_port: Some(1883),
            client_id: Some("itheris-daemon".to_string()),
            username: None,
            password: None,
            topics: vec![],
        }
    }
}

/// Load MQTT config from legos/mqtt.json
fn load_mqtt_config() -> MqttConfig {
    let config_path = PathBuf::from("legos/mqtt.json");
    if config_path.exists() {
        match fs::read_to_string(&config_path) {
            Ok(content) => match serde_json::from_str::<MqttConfig>(&content) {
                Ok(config) => {
                    log::info!("[MQTT] Loaded config from {:?}", config_path);
                    return config;
                }
                Err(e) => {
                    log::warn!("[MQTT] Failed to parse config: {}", e);
                }
            },
            Err(e) => {
                log::warn!("[MQTT] Failed to read config file: {}", e);
            }
        }
    }
    log::info!("[MQTT] Using default config (no mqtt.json found)");
    MqttConfig::default()
}

/// MQTT publish payload from Julia
#[allow(dead_code)]
#[derive(Deserialize, Debug)]
struct MqttPublishPayload {
    topic: String,
    payload: String,
}

// ============================================================================
// JSON-RPC Structures for execute_command
// ============================================================================

/// JSON-RPC request structure
#[derive(Deserialize, Debug)]
struct JsonRpcRequest {
    jsonrpc: String,
    id: Option<serde_json::Value>,
    method: String,
    params: Option<serde_json::Value>,
}

/// JSON-RPC response structure
#[derive(serde::Serialize, Debug)]
struct JsonRpcResponse {
    jsonrpc: String,
    id: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    result: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<JsonRpcError>,
}

/// JSON-RPC error structure
#[derive(serde::Serialize, Debug)]
struct JsonRpcError {
    code: i32,
    message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<serde_json::Value>,
}

/// Parameters for tools/call method
#[derive(Deserialize, Debug)]
struct ToolCallParams {
    name: String,
    arguments: serde_json::Value,
}

/// Arguments for execute_command
#[derive(Deserialize, Debug)]
struct ExecuteCommandArgs {
    command: String,
    #[allow(dead_code)]
    #[serde(default)]
    timeout: Option<u64>,
}

/// Handle JSON-RPC tools/call method
fn handle_jsonrpc_tools_call(request: &JsonRpcRequest) -> JsonRpcResponse {
    let params: ToolCallParams = match request
        .params
        .as_ref()
        .and_then(|p| serde_json::from_value(p.clone()).ok())
    {
        Some(p) => p,
        None => {
            return JsonRpcResponse {
                jsonrpc: "2.0".to_string(),
                id: request.id.clone(),
                result: None,
                error: Some(JsonRpcError {
                    code: -32602,
                    message: "Invalid params".to_string(),
                    data: None,
                }),
            };
        }
    };

    match params.name.as_str() {
        "execute_command" => {
            let args: ExecuteCommandArgs = match serde_json::from_value(params.arguments) {
                Ok(a) => a,
                Err(e) => {
                    return JsonRpcResponse {
                        jsonrpc: "2.0".to_string(),
                        id: request.id.clone(),
                        result: None,
                        error: Some(JsonRpcError {
                            code: -32602,
                            message: "Invalid arguments".to_string(),
                            data: Some(serde_json::json!({"details": e.to_string()})),
                        }),
                    };
                }
            };

            let strict_confirm = std::env::var("ITHERIS_STRICT_CONFIRMATION")
                .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
                .unwrap_or(true);
            if strict_confirm {
                return JsonRpcResponse {
                    jsonrpc: "2.0".to_string(),
                    id: request.id.clone(),
                    result: Some(serde_json::json!({
                        "content": vec![serde_json::json!({
                            "type": "text",
                            "text": "execute_command denied: strict confirmation required via kernel/bridge path"
                        })],
                        "isError": true
                    })),
                    error: None,
                };
            }

            // Execute the command using safe_shell
            match safe_shell::execute(&args.command) {
                Ok(result) => {
                    let content = vec![serde_json::json!({
                        "type": "text",
                        "text": result.stdout
                    })];

                    JsonRpcResponse {
                        jsonrpc: "2.0".to_string(),
                        id: request.id.clone(),
                        result: Some(serde_json::json!({
                            "content": content,
                            "isError": !result.success
                        })),
                        error: None,
                    }
                }
                Err(e) => {
                    let error_msg = format!("Command execution failed: {}", e);
                    JsonRpcResponse {
                        jsonrpc: "2.0".to_string(),
                        id: request.id.clone(),
                        result: Some(serde_json::json!({
                            "content": vec![serde_json::json!({
                                "type": "text",
                                "text": error_msg
                            })],
                            "isError": true
                        })),
                        error: None,
                    }
                }
            }
        }
        _ => JsonRpcResponse {
            jsonrpc: "2.0".to_string(),
            id: request.id.clone(),
            result: None,
            error: Some(JsonRpcError {
                code: -32601,
                message: "Method not found".to_string(),
                data: Some(serde_json::json!({"method": params.name})),
            }),
        },
    }
}

/// Handle MQTT publish action - publishes to MQTT broker via rumqttc
#[allow(dead_code)]
async fn handle_mqtt_publish(
    payload: &MqttPublishPayload,
    writer: &mut tokio::io::WriteHalf<tokio::net::UnixStream>,
) -> Result<(), String> {
    // Load MQTT config
    let config = load_mqtt_config();

    // Check if network is allowed
    if !config.allow_network {
        let response = serde_json::json!({
            "status": "error",
            "message": "MQTT publishing disabled - allow_network is false in legos/mqtt.json"
        });
        writer
            .write_all(response.to_string().as_bytes())
            .await
            .map_err(|e| e.to_string())?;
        return Err("MQTT publishing not allowed".to_string());
    }

    // Get broker configuration
    let broker_host = config
        .broker_host
        .unwrap_or_else(|| "localhost".to_string());
    let broker_port = config.broker_port.unwrap_or(1883);
    let client_id = config
        .client_id
        .unwrap_or_else(|| "itheris-daemon".to_string());

    log::info!(
        "[MQTT] Publishing to {}:{}/{}",
        broker_host,
        broker_port,
        payload.topic
    );

    // Create MQTT client
    let mut mqtt_options = rumqttc::MqttOptions::new(&client_id, &broker_host, broker_port);

    // Set credentials if provided
    if let (Some(username), Some(password)) = (config.username, config.password) {
        mqtt_options.set_credentials(&username, &password);
    }

    // Create async MQTT client
    let (client, _eventloop) = rumqttc::AsyncClient::new(mqtt_options, 100);

    match client
        .publish(
            &payload.topic,
            rumqttc::QoS::AtMostOnce,
            false,
            payload.payload.as_bytes().to_vec(),
        )
        .await
    {
        Ok(_) => {
            log::info!("[MQTT] Successfully published to {}", payload.topic);
            let response = serde_json::json!({
                "status": "success"
            });
            writer
                .write_all(response.to_string().as_bytes())
                .await
                .map_err(|e| e.to_string())?;
            Ok(())
        }
        Err(e) => {
            log::error!("[MQTT] Publish failed: {}", e);
            let response = serde_json::json!({
                "status": "error",
                "message": format!("MQTT publish failed: {}", e)
            });
            writer
                .write_all(response.to_string().as_bytes())
                .await
                .map_err(|e| e.to_string())?;
            Err(format!("MQTT publish failed: {}", e))
        }
    }
}

// ============================================================================
// SOVEREIGNTY HARDENING: Payload Limits & Schema Validation
// ============================================================================

/// Maximum payload size: 64KB (protects i3 4GB RAM from exhaustion)
const MAX_PAYLOAD_SIZE: usize = 64 * 1024;

/// Strict schema: Must have "action" and "payload" as strings
/// This replaces the previous loose schema that accepted any JSON
#[derive(Deserialize, Debug)]
#[serde(deny_unknown_fields)]
struct StrictActionPayload {
    /// Action type (e.g., "SHELL", "WRITE", "HTTP")
    action: String,
    /// Action payload/target
    payload: String,
    /// Whether to speak the action
    #[serde(default)]
    speak: bool,
    /// Optional flow token for verification
    #[serde(default)]
    flow_token: Option<serde_json::Value>,
    /// Identity requesting the action
    #[serde(default = "default_requested_by")]
    requested_by: String,
}

fn default_requested_by() -> String {
    "unknown".to_string()
}

/// Legacy payload for backward compatibility
#[derive(Deserialize, Debug)]
struct ActionPayload {
    #[serde(alias = "action_type")]
    action_type: Option<String>,
    #[serde(alias = "message")]
    message: Option<String>,
    #[serde(default)]
    speak: bool,
    #[serde(default)]
    flow_token: Option<serde_json::Value>,
    #[serde(default = "default_requested_by")]
    requested_by: String,
}

pub async fn start_action_listener(socket_path: &str, state: Arc<WardenServiceState>) {
    // Ensure parent directory exists before binding
    if let Some(parent) = std::path::Path::new(socket_path).parent() {
        if let Err(e) = tokio::fs::create_dir_all(parent).await {
            log::error!(
                "[KERNEL ERROR] Failed to create socket directory {:?}: {}",
                parent,
                e
            );
        }
    }

    // Remove existing socket file if present
    let _ = tokio::fs::remove_file(socket_path).await;

    // FIX: Use match instead of unwrap to prevent panic on bind failure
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
                log::info!("[KERNEL] Action socket listening on {}", socket_path);
                break l;
            }
            Err(e) => {
                log::error!(
                    "[KERNEL ERROR] Failed to bind socket at {}: {}. Retrying in {}ms...",
                    socket_path,
                    e,
                    retry_ms
                );
                tokio::time::sleep(tokio::time::Duration::from_millis(retry_ms)).await;
                retry_ms = (retry_ms * 2).min(5000);
            }
        }
    };

    // Load MQTT config for telemetry stream
    let mqtt_config = load_mqtt_config();
    let mqtt_enabled = mqtt_config.allow_network;

    // Create channel for Warden decisions (for MQTT telemetry)
    let (decision_tx, decision_rx) = tokio::sync::mpsc::channel::<WardenDecision>(100);
    let decision_tx_inner = decision_tx.clone();

    // Spawn MQTT telemetry stream if enabled
    if mqtt_enabled {
        let mqtt_cfg = mqtt_config.clone();
        tokio::spawn(async move {
            start_telemetry_stream(mqtt_cfg, decision_rx).await;
        });
    } else {
        log::info!("[MQTT] Telemetry disabled - enable allow_network in legos/mqtt.json");
    }

    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                let state_clone = state.clone();
                let tx_clone = decision_tx_inner.clone();
                tokio::spawn(async move {
                    let mut stream = stream;
                    let (reader, mut writer) = stream.split();
                    let mut line = String::new();
                    let mut reader = BufReader::new(reader);
                    while let Ok(n) = reader.read_line(&mut line).await {
                        if n == 0 {
                            break;
                        }
                        let trimmed = line.trim();
                        if !trimmed.is_empty() {
                            // SECURITY FIX: 64KB payload limit to protect i3 4GB RAM
                            if trimmed.len() > MAX_PAYLOAD_SIZE {
                                log::error!(
                                    "[SECURITY] Rejected oversized payload: {} bytes (max: {})",
                                    trimmed.len(),
                                    MAX_PAYLOAD_SIZE
                                );
                                line.clear();
                                continue;
                            }

                            // Check for JSON-RPC first
                            if let Ok(jsonrpc_req) = serde_json::from_str::<JsonRpcRequest>(trimmed)
                            {
                                if jsonrpc_req.jsonrpc == "2.0"
                                    && jsonrpc_req.method == "tools/call"
                                {
                                    // Handle JSON-RPC tools/call
                                    let response = handle_jsonrpc_tools_call(&jsonrpc_req);
                                    let response_json = match serde_json::to_string(&response) {
                                        Ok(json) => json,
                                        Err(e) => format!("{{\"error\":\"{}\"}}", e),
                                    };
                                    if let Err(e) = writer.write_all(response_json.as_bytes()).await
                                    {
                                        log::error!("[JSON-RPC] Failed to write response: {}", e);
                                    }
                                    if let Err(e) = writer.write_all(b"\n").await {
                                        log::error!("[JSON-RPC] Failed to write newline: {}", e);
                                    }
                                    line.clear();
                                    continue;
                                }
                            }

                            // STRICT JSON VALIDATION: Only accept {"action": "string", "payload": "string"}
                            // Try strict schema first, fall back to legacy with warning
                            let payload = match serde_json::from_str::<StrictActionPayload>(trimmed)
                            {
                                Ok(strict) => {
                                    // Convert strict to legacy format for processing
                                    ActionPayload {
                                        action_type: Some(strict.action),
                                        message: Some(strict.payload),
                                        speak: strict.speak,
                                        flow_token: strict.flow_token,
                                        requested_by: strict.requested_by,
                                    }
                                }
                                Err(_) => {
                                    // Try legacy format for backward compatibility
                                    match serde_json::from_str::<ActionPayload>(trimmed) {
                                        Ok(legacy) => legacy,
                                        Err(e) => {
                                            // STRICT: Reject JSON that doesn't match either schema
                                            log::error!(
                                                "[SECURITY] Invalid JSON schema: {}. Expected {{\"action\": \"string\", \"payload\": \"string\"}} or JSON-RPC",
                                                e
                                            );
                                            line.clear();
                                            continue;
                                        }
                                    }
                                }
                            };

                            // Handle Option<String> for action_type, message, and requested_by
                            let action_type_owned = payload.action_type.unwrap_or_default();
                            let message_owned = payload.message.unwrap_or_default();
                            let requested_by_owned = payload.requested_by;

                            // Use references for zero-allocation (avoid cloning where possible)
                            let action_type_ref: &str = &action_type_owned;
                            let message_ref: &str = &message_owned;
                            let requested_by_ref: &str = &requested_by_owned;

                            // MANDATORY SOVEREIGNTY GATE: All actions via socket must be approved by kernel
                            // Phase 4: Verification of Flow Integrity Tokens

                            // Extract and verify flow token if present
                            let mut token_verified = false;
                            
                            // Try LEP token format first (Julia autonomy), then standard FlowToken
                            if let Some(ref token_value) = payload.flow_token {
                                let token_str = if token_value.is_string() {
                                    token_value.as_str().unwrap_or("").to_string()
                                } else {
                                    token_value.to_string()
                                };

                                // Try LEP token deserialization first (has expires_at field for 30s TTL)
                                if let Ok(lep_token) = serde_json::from_str::<serde_json::Value>(&token_str) {
                                    if lep_token.get("expires_at").is_some() && lep_token.get("risk_level").is_some() {
                                        // This looks like an LEP token - verify HMAC and expiration
                                        let params_json = serde_json::json!({});
                                        let (valid, _) = crate::flow_integrity::verify_token_from_json(
                                            &lep_token,
                                            action_type_ref,
                                            params_json,
                                        );
                                        token_verified = valid;
                                        if !valid {
                                            log::warn!("[SECURITY] LEP token verification failed for action: {}", action_type_ref);
                                        }
                                    } else {
                                        // Standard FlowToken format
                                        if let Ok(token) =
                                            crate::flow_integrity::deserialize_token(&token_str)
                                        {
                                            let (valid, _) = crate::flow_integrity::verify_token(
                                                &token,
                                                action_type_ref,
                                                message_ref,
                                            );
                                            token_verified = valid;
                                        }
                                    }
                                }
                            }

                            // DYNAMIC RISK ASSESSMENT - Phase 1B Gap A2 Fix
                            // Replace hardcoded Medium with dynamic assessment based on action type and target
                            let action_type_str = match action_type_ref {
                                "SHELL" => "SHELL",
                                "WRITE" => "WRITE",
                                _ => "MODIFY",
                            };

                            // Create caller identity for risk assessment
                            let caller = CallerIdentity {
                                source: requested_by_ref.to_string(),
                                trust_level: crate::risk_classifier::TrustLevel::Standard,
                                is_privileged: false,
                            };

                            // Dynamically assess risk based on action type and target
                            let dynamic_risk =
                                assess_action_risk(action_type_str, message_ref, &caller);
                            let strict_confirm = std::env::var("ITHERIS_STRICT_CONFIRMATION")
                                .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
                                .unwrap_or(true);

                            // Convert ClassifierRiskLevel to KernelRiskLevel
                            let kernel_risk = match dynamic_risk {
                                ClassifierRiskLevel::Critical => crate::kernel::RiskLevel::Critical,
                                ClassifierRiskLevel::High => crate::kernel::RiskLevel::High,
                                ClassifierRiskLevel::Medium => crate::kernel::RiskLevel::Medium,
                                ClassifierRiskLevel::Low => crate::kernel::RiskLevel::Low,
                                ClassifierRiskLevel::ReadOnly => crate::kernel::RiskLevel::Low,
                            };

                            // HIGH/CRITICAL CHECK GATE: Log mandatory approval requirements
                            if requires_mandatory_approval(dynamic_risk) {
                                log::warn!(
                                    "🔒 [RISK GATE] High/Critical action detected: {} - {}",
                                    action_type_ref,
                                    crate::risk_classifier::get_approval_requirement(dynamic_risk)
                                );
                            }

                            let action = KernelAction {
                                priority: Some(1.0),
                                reward: Some(0.8),
                                risk: Some(0.0),
                                id: Uuid::new_v4().to_string(),
                                action_type: match action_type_ref {
                                    "SHELL" => crate::kernel::ActionType::Execute,
                                    "WRITE" => crate::kernel::ActionType::WriteFile,
                                    _ => crate::kernel::ActionType::ModifyState,
                                },
                                target: message_owned.clone(), // Clone only when necessary
                                payload: None,
                                requested_by: requested_by_ref.to_string(),
                                risk_level: kernel_risk,
                                timestamp: chrono::Utc::now(),
                            };

                            // Clone needed fields before move
                            let action_id = action.id.clone();
                            let action_risk = action.risk_level;
                            let action_target = action.target.clone();

                            let approval = state_clone.warden.approve(action).await;

                            // Send to MQTT telemetry stream
                            let decision = WardenDecision {
                                timestamp: chrono::Utc::now().timestamp_millis(),
                                action_id,
                                status: if approval.approved {
                                    "Approved".to_string()
                                } else {
                                    "Rejected".to_string()
                                },
                                risk_level: format!("{:?}", action_risk),
                                target: action_target,
                            };
                            let _ = tx_clone.send(decision).await;

                            // Action is approved ONLY IF kernel approves AND token is valid (if mandatory)
                            let response = if approval.approved {
                                if strict_confirm
                                    && requires_mandatory_approval(dynamic_risk)
                                    && !token_verified
                                {
                                    serde_json::json!({
                                        "status": "denied",
                                        "result": "",
                                        "reason": "Strict confirmation: High/Critical action requires a valid flow token",
                                        "execution_id": Uuid::new_v4().to_string(),
                                        "timestamp": chrono::Utc::now().to_rfc3339()
                                    })
                                } else {
                                    if !token_verified && action_type_ref != "LOG" {
                                        log::warn!("⚠️ Action approved by kernel but FlowToken verification FAILED or MISSING");
                                    }
                                    // 1. Route to the gRPC TUI for visual display
                                    let log_msg = format!("[{}] {}", action_type_ref, message_ref);
                                    println!("{}", log_msg);

                                    let event = DecisionEvent {
                                        event_id: Uuid::new_v4().to_string(),
                                        timestamp: chrono::Utc::now().timestamp_millis(),
                                        event_type: DecisionEventType::KernelStateChange as i32,
                                        proposal_id: String::new(),
                                        agent_id: "JuliaBrain".to_string(),
                                        decision: log_msg,
                                        status: DecisionStatus::Approved as i32,
                                        confidence: 1.0,
                                        risk_level: RiskLevel::Low as i32,
                                        metadata: HashMap::new(),
                                    };
                                    state_clone.broadcast_decision(event).await;

                                    // 2. Route to Piper if voice is requested or critical alert
                                    if payload.speak
                                        || action_risk == crate::kernel::RiskLevel::Critical
                                    {
                                        speak(message_owned.clone());
                                    }

                                    // 3. Broadcast to TUI
                                    broadcast_alert(action_type_ref, message_ref);

                                    // Send approval response
                                    serde_json::json!({
                                        "status": "approved",
                                        "result": format!("[{}] {}", action_type_ref, message_ref),
                                        "reason": "Action approved by Warden kernel",
                                        "execution_id": Uuid::new_v4().to_string(),
                                        "timestamp": chrono::Utc::now().to_rfc3339()
                                    })
                                }
                            } else {
                                log::error!(
                                    "🛑 [SOVEREIGNTY VETO] Action via socket denied: {}",
                                    approval.reason
                                );

                                // Broadcast rejection
                                let event = DecisionEvent {
                                    event_id: Uuid::new_v4().to_string(),
                                    timestamp: chrono::Utc::now().timestamp_millis(),
                                    event_type: DecisionEventType::DecisionMade as i32,
                                    proposal_id: String::new(),
                                    agent_id: "JuliaBrain".to_string(),
                                    decision: format!("[DENIED] {}", message_ref),
                                    status: DecisionStatus::Rejected as i32,
                                    confidence: 0.0,
                                    risk_level: RiskLevel::High as i32,
                                    metadata: HashMap::new(),
                                };
                                state_clone.broadcast_decision(event).await;

                                // Send denial response
                                serde_json::json!({
                                    "status": "denied",
                                    "result": "",
                                    "reason": approval.reason,
                                    "execution_id": Uuid::new_v4().to_string(),
                                    "timestamp": chrono::Utc::now().to_rfc3339()
                                })
                            };

                            // Write response to client
                            if let Err(e) = writer.write_all(response.to_string().as_bytes()).await
                            {
                                log::error!("[ACTION] Failed to write response: {}", e);
                            }
                        }
                        line.clear();
                    }
                });
            }
            Err(err) => eprintln!("[KERNEL ERROR] Failed to accept connection: {}", err),
        }
    }
}

// ============================================================================
// MQTT Telemetry Stream - Sends Warden decisions to MQTT broker
// ============================================================================

/// Strongly-typed telemetry payload to avoid dynamic serde_json::Value/Map allocations
#[derive(serde::Serialize, Debug)]
struct WardenTelemetryPayload<'a> {
    timestamp: i64,
    action_id: &'a str,
    status: &'a str,
    risk_level: &'a str,
    target: &'a str,
}

/// Start the MQTT telemetry stream - listens for Warden decisions and publishes to MQTT
///
/// OPTIMIZATION (Bolt): Uses a persistent rumqttc::AsyncClient and background driver task
/// to avoid per-event client socket instantiations (~10KB-50KB heap allocation per message)
/// and direct serde_json::to_vec serialization into pre-allocated byte vectors.
async fn start_telemetry_stream(config: MqttConfig, mut rx: mpsc::Receiver<WardenDecision>) {
    let broker_host = config
        .broker_host
        .unwrap_or_else(|| "localhost".to_string());
    let broker_port = config.broker_port.unwrap_or(1883);
    let client_id = config
        .client_id
        .unwrap_or_else(|| "itheris-telemetry".to_string());

    log::info!(
        "[MQTT] 📡 Telemetry active: Streaming to {}:{}",
        broker_host,
        broker_port
    );

    let mut mqtt_options = rumqttc::MqttOptions::new(&client_id, &broker_host, broker_port);
    mqtt_options.set_keep_alive(std::time::Duration::from_secs(30));

    if let (Some(username), Some(password)) = (&config.username, &config.password) {
        mqtt_options.set_credentials(username, password);
    }

    let (client, mut eventloop) = rumqttc::AsyncClient::new(mqtt_options, 100);

    // Spawn background eventloop driver task to handle network events and keep connection alive
    tokio::spawn(async move {
        loop {
            if let Err(e) = eventloop.poll().await {
                log::warn!("[MQTT] Telemetry eventloop error: {}", e);
                tokio::time::sleep(tokio::time::Duration::from_secs(1)).await;
            }
        }
    });

    let topic = "itheris/warden/decisions";

    while let Some(decision) = rx.recv().await {
        // Zero-allocation JSON serialization via strongly-typed struct
        let payload_struct = WardenTelemetryPayload {
            timestamp: decision.timestamp,
            action_id: &decision.action_id,
            status: &decision.status,
            risk_level: &decision.risk_level,
            target: &decision.target,
        };

        let bytes = match serde_json::to_vec(&payload_struct) {
            Ok(b) => b,
            Err(e) => {
                log::error!("[MQTT] Failed to serialize telemetry payload: {}", e);
                continue;
            }
        };

        match client
            .publish(
                topic,
                rumqttc::QoS::AtLeastOnce,
                false,
                bytes,
            )
            .await
        {
            Ok(_) => {
                log::debug!(
                    "[MQTT] 📤 Telemetry sent: {} -> {:?}",
                    topic,
                    decision.status
                );
            }
            Err(e) => {
                log::error!("[MQTT] 📭 Telemetry drop: {}", e);
            }
        }
    }
}
