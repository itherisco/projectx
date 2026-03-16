//! Action Listener
//!
//! Listens for JSON actions from the Julia brain via a Unix socket.
//! Routes actions to gRPC and Voice modules.

use std::sync::Arc;
use tokio::io::AsyncBufReadExt;
use serde::{Deserialize, Serialize};
use crate::grpc::{push_event, EventBus};
use crate::voice;

/// Payload received from the Julia brain
#[derive(Debug, Serialize, Deserialize)]
pub struct ActionPayload {
    pub action_type: String,
    pub message: String,
    pub speak: bool,
}

/// Start the action listener on a Unix domain socket
pub async fn start_action_listener(socket_path: &str, bus: Arc<EventBus>) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let _ = std::fs::remove_file(socket_path);
    let listener = tokio::net::UnixListener::bind(socket_path)?;

    log::info!("🔌 Action listener listening on Unix socket: {}", socket_path);

    loop {
        match listener.accept().await {
            Ok((mut stream, _)) => {
                let bus_clone = bus.clone();
                tokio::spawn(async move {
                    let (reader, _) = stream.split();
                    let mut lines = tokio::io::BufReader::new(reader).lines();

                    while let Ok(Some(line)) = lines.next_line().await {
                        if let Ok(payload) = serde_json::from_str::<ActionPayload>(&line) {
                            log::info!("[ACTION] Received: {} - {}", payload.action_type, payload.message);

                            // 1. Send to gRPC TUI
                            push_event(&bus_clone, payload.action_type.clone(), payload.message.clone());

                            // 2. Trigger Voice if needed
                            if payload.speak {
                                voice::speak(payload.message);
                            }
                        } else {
                            log::error!("[ACTION ERROR] Failed to parse payload: {}", line);
                        }
                    }
                });
            }
            Err(e) => {
                log::error!("[ACTION ERROR] Failed to accept connection: {}", e);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::AsyncWriteExt;
    use tokio::sync::broadcast;

    #[tokio::test]
    async fn test_action_listener_routing() {
        let socket_path = "/tmp/test_itheris_actions.sock";
        let (bus_tx, mut bus_rx) = broadcast::channel(100);
        let event_bus = Arc::new(EventBus { tx: bus_tx });

        let bus_clone = event_bus.clone();
        tokio::spawn(async move {
            let _ = start_action_listener(socket_path, bus_clone).await;
        });

        // Wait for socket to be created
        tokio::time::sleep(tokio::time::Duration::from_millis(100)).await;

        let mut stream = tokio::net::UnixStream::connect(socket_path).await.unwrap();
        let payload = ActionPayload {
            action_type: "TEST_ACTION".to_string(),
            message: "Hello from test".to_string(),
            speak: true,
        };
        let json = serde_json::to_string(&payload).unwrap() + "\n";
        stream.write_all(json.as_bytes()).await.unwrap();

        // Check if event reached the bus
        let event = bus_rx.recv().await.unwrap();
        assert_eq!(event.action_type, "TEST_ACTION");
        assert_eq!(event.message, "Hello from test");

        let _ = std::fs::remove_file(socket_path);
    }
}
