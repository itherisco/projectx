use serde::Deserialize;
use tokio::net::UnixListener;
use tokio::io::{AsyncBufReadExt, BufReader};
use std::sync::Arc;
use crate::voice::speak;
use crate::grpc::WardenServiceState;
use crate::warden::{DecisionEvent, DecisionEventType, DecisionStatus, RiskLevel};
use uuid::Uuid;
use std::collections::HashMap;

#[derive(Deserialize, Debug)]
struct ActionPayload {
    action_type: String,
    message: String,
    speak: bool,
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
