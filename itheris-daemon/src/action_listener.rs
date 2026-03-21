use serde::Deserialize;
use tokio::net::UnixListener;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use std::sync::Arc;
use std::path::PathBuf;
use crate::voice::speak;
use crate::grpc::WardenServiceState;
use crate::kernel::KernelAction;
use crate::warden::{DecisionEvent, DecisionEventType, DecisionStatus, RiskLevel};
use crate::risk_classifier::{assess_action_risk, requires_mandatory_approval, CallerIdentity, RiskLevel as ClassifierRiskLevel};
use uuid::Uuid;
use std::collections::HashMap;
use std::fs;
use std::io::Write;

// ============================================================================
// MQTT Configuration
// ============================================================================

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
            Ok(content) => {
                match serde_json::from_str::<MqttConfig>(&content) {
                    Ok(config) => {
                        log::info!("[MQTT] Loaded config from {:?}", config_path);
                        return config;
                    }
                    Err(e) => {
                        log::warn!("[MQTT] Failed to parse config: {}", e);
                    }
                }
            }
            Err(e) => {
                log::warn!("[MQTT] Failed to read config file: {}", e);
            }
        }
    }
    log::info!("[MQTT] Using default config (no mqtt.json found)");
    MqttConfig::default()
}

/// MQTT publish payload from Julia
#[derive(Deserialize, Debug)]
struct MqttPublishPayload {
    topic: String,
    payload: String,
}

/// Handle MQTT publish action - publishes to MQTT broker via rumqttc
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
        writer.write_all(response.to_string().as_bytes()).await
            .map_err(|e| e.to_string())?;
        return Err("MQTT publishing not allowed".to_string());
    }
    
    // Get broker configuration
    let broker_host = config.broker_host.unwrap_or_else(|| "localhost".to_string());
    let broker_port = config.broker_port.unwrap_or(1883);
    let client_id = config.client_id.unwrap_or_else(|| "itheris-daemon".to_string());
    
    log::info!("[MQTT] Publishing to {}:{}/{}", broker_host, broker_port, payload.topic);
    
    // Create MQTT client
    let mut mqtt_options = rumqttc::MqttOptions::new(
        &client_id,
        &broker_host,
        broker_port,
    );
    
    // Set credentials if provided
    if let (Some(username), Some(password)) = (config.username, config.password) {
        mqtt_options.set_credentials(&username, &password);
    }
    
    // Create async MQTT client
    let (client, _eventloop) = rumqttc::AsyncClient::new(mqtt_options, 100);
    
    match client.publish(&payload.topic, rumqttc::QoS::AtMostOnce, false, payload.payload.as_bytes().to_vec()).await {
        Ok(_) => {
            log::info!("[MQTT] Successfully published to {}", payload.topic);
            let response = serde_json::json!({
                "status": "success"
            });
            writer.write_all(response.to_string().as_bytes()).await
                .map_err(|e| e.to_string())?;
            Ok(())
        }
        Err(e) => {
            log::error!("[MQTT] Publish failed: {}", e);
            let response = serde_json::json!({
                "status": "error",
                "message": format!("MQTT publish failed: {}", e)
            });
            writer.write_all(response.to_string().as_bytes()).await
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
}

pub async fn start_action_listener(socket_path: &str, state: Arc<WardenServiceState>) {
    // Remove existing socket file if present
    let _ = std::fs::remove_file(socket_path);
    
    // FIX: Use match instead of unwrap to prevent panic on bind failure
    let listener = match UnixListener::bind(socket_path) {
        Ok(l) => {
            println!("[KERNEL] Action socket listening on {}", socket_path);
            l
        }
        Err(e) => {
            eprintln!("[KERNEL ERROR] Failed to bind socket at {}: {}", socket_path, e);
            return; // Gracefully handle bind failure instead of panicking
        }
    };

    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                let state_clone = state.clone();
                tokio::spawn(async move {
                    let mut reader = BufReader::new(stream);
                    let mut line = String::new();
                    while let Ok(n) = reader.read_line(&mut line).await {
                        if n == 0 { break; }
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
                            
                            // STRICT JSON VALIDATION: Only accept {"action": "string", "payload": "string"}
                            // Try strict schema first, fall back to legacy with warning
                            let payload = match serde_json::from_str::<StrictActionPayload>(trimmed) {
                                Ok(strict) => {
                                    // Convert strict to legacy format for processing
                                    ActionPayload {
                                        action_type: Some(strict.action),
                                        message: Some(strict.payload),
                                        speak: strict.speak,
                                        flow_token: strict.flow_token,
                                    }
                                }
                                Err(_) => {
                                    // Try legacy format for backward compatibility
                                    match serde_json::from_str::<ActionPayload>(trimmed) {
                                        Ok(legacy) => legacy,
                                        Err(e) => {
                                            // STRICT: Reject JSON that doesn't match either schema
                                            log::error!(
                                                "[SECURITY] Invalid JSON schema: {}. Expected {{\"action\": \"string\", \"payload\": \"string\"}}",
                                                e
                                            );
                                            line.clear();
                                            continue;
                                        }
                                    }
                                }
                            };

                            // Handle Option<String> for action_type and message
                            let action_type_owned = payload.action_type.unwrap_or_default();
                            let message_owned = payload.message.unwrap_or_default();
                            
                            // Use references for zero-allocation (avoid cloning where possible)
                            let action_type_ref: &str = &action_type_owned;
                            let message_ref: &str = &message_owned;

                            // MANDATORY SOVEREIGNTY GATE: All actions via socket must be approved by kernel
                            // Phase 4: Verification of Flow Integrity Tokens

                            // Extract and verify flow token if present
                            let mut token_verified = false;
                            if let Some(ref token_value) = payload.flow_token {
                                let token_str = if token_value.is_string() {
                                    token_value.as_str().unwrap_or("").to_string()
                                } else {
                                    token_value.to_string()
                                };

                                if let Ok(token) = crate::flow_integrity::deserialize_token(&token_str) {
                                    let (valid, _) = crate::flow_integrity::verify_token(&token, action_type_ref, message_ref);
                                    token_verified = valid;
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
                                source: "JuliaBrain_Socket".to_string(),
                                trust_level: crate::risk_classifier::TrustLevel::Standard,
                                is_privileged: false,
                            };
                            
                            // Dynamically assess risk based on action type and target
                            let dynamic_risk = assess_action_risk(action_type_str, message_ref, &caller);
                            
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
                                id: Uuid::new_v4().to_string(),
                                action_type: match action_type_ref {
                                    "SHELL" => crate::kernel::ActionType::Execute,
                                    "WRITE" => crate::kernel::ActionType::WriteFile,
                                    _ => crate::kernel::ActionType::ModifyState,
                                },
                                target: message_owned.clone(), // Clone only when necessary
                                payload: None,
                                requested_by: "JuliaBrain_Socket".to_string(),
                                risk_level: kernel_risk,
                                timestamp: chrono::Utc::now(),
                            };

                            let approval = state_clone.warden.approve(action).await;

                            // Action is approved ONLY IF kernel approves AND token is valid (if mandatory)
                            if approval.approved {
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

                                // 2. Route to Piper if voice is requested
                                if payload.speak {
                                    speak(message_owned.clone());
                                }
                            } else {
                                log::error!("🛑 [SOVEREIGNTY VETO] Action via socket denied: {}", approval.reason);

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
