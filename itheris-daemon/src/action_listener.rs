use serde::Deserialize;
use tokio::net::UnixListener;
use tokio::io::{AsyncBufReadExt, BufReader};
use std::sync::Arc;
use crate::voice::speak;
use crate::grpc::WardenServiceState;
use crate::kernel::KernelAction;
use crate::warden::{DecisionEvent, DecisionEventType, DecisionStatus, RiskLevel};
use crate::risk_classifier::{assess_action_risk, requires_mandatory_approval, CallerIdentity, RiskLevel as ClassifierRiskLevel};
use uuid::Uuid;
use std::collections::HashMap;

#[derive(Deserialize, Debug)]
struct ActionPayload {
    action_type: String,
    message: String,
    speak: bool,
    #[serde(default)]
    flow_token: Option<serde_json::Value>,
}

pub async fn start_action_listener(socket_path: &str, state: Arc<WardenServiceState>) {
    let _ = std::fs::remove_file(socket_path);
    let listener = UnixListener::bind(socket_path).unwrap();
    println!("[KERNEL] Action socket listening on {}", socket_path);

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
                            if let Ok(payload) = serde_json::from_str::<ActionPayload>(trimmed) {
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
                                        let (valid, _) = crate::flow_integrity::verify_token(&token, &payload.action_type, &payload.message);
                                        token_verified = valid;
                                    }
                                }

                                // DYNAMIC RISK ASSESSMENT - Phase 1B Gap A2 Fix
                                // Replace hardcoded Medium with dynamic assessment based on action type and target
                                let action_type_str = match payload.action_type.as_str() {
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
                                let dynamic_risk = assess_action_risk(action_type_str, &payload.message, &caller);
                                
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
                                        payload.action_type,
                                        crate::risk_classifier::get_approval_requirement(dynamic_risk)
                                    );
                                }
                                
                                let action = KernelAction {
                                    id: Uuid::new_v4().to_string(),
                                    action_type: match payload.action_type.as_str() {
                                        "SHELL" => crate::kernel::ActionType::Execute,
                                        "WRITE" => crate::kernel::ActionType::WriteFile,
                                        _ => crate::kernel::ActionType::ModifyState,
                                    },
                                    target: payload.message.clone(),
                                    payload: None, // In production, this would contain the serialized token
                                    requested_by: "JuliaBrain_Socket".to_string(),
                                    risk_level: kernel_risk,
                                    timestamp: chrono::Utc::now(),
                                };

                                let approval = state_clone.warden.approve(action).await;

                                // Action is approved ONLY IF kernel approves AND token is valid (if mandatory)
                                // For now, we allow kernel approval to pass but log token status
                                if approval.approved {
                                    if !token_verified && payload.action_type != "LOG" {
                                        log::warn!("⚠️ Action approved by kernel but FlowToken verification FAILED or MISSING");
                                        // In strict mode, we would deny here
                                    }
                                    // 1. Route to the gRPC TUI for visual display
                                    let log_msg = format!("[{}] {}", payload.action_type, payload.message);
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
                                        speak(payload.message);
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
                                        decision: format!("[DENIED] {}", payload.message),
                                        status: DecisionStatus::Rejected as i32,
                                        confidence: 0.0,
                                        risk_level: RiskLevel::High as i32,
                                        metadata: HashMap::new(),
                                    };
                                    state_clone.broadcast_decision(event).await;
                                }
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
