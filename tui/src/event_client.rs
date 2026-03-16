//! TUI Event Subscriber
//!
//! Subscribes to the gRPC event stream and updates the TUI state.

use std::sync::Arc;
use tokio::sync::Mutex;
use tonic::Request;
use tracing::{error, info};
use itheris::warden::{warden_service_client::WardenServiceClient, Empty, EventUpdate};

/// Start the event subscriber task
pub async fn start_event_subscriber(
    mut client: WardenServiceClient<tonic::transport::Channel>,
    events: Arc<Mutex<Vec<EventUpdate>>>,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    info!("[TUI] Subscribing to Warden event stream...");

    // Open the stream
    let mut stream = match client.stream_events(Request::new(Empty {})).await {
        Ok(response) => response.into_inner(),
        Err(e) => {
            error!("[TUI ERROR] Failed to open event stream: {}", e);
            return Err(e.into());
        }
    };

    info!("[TUI] Connected to Warden Event Stream.");

    // Process incoming events
    while let Ok(Some(event)) = stream.message().await {
        info!(
            "[LIVE EVENT] [{}] {} - {}",
            event.timestamp,
            event.action_type,
            event.message
        );

        let mut guard = events.lock().await;
        guard.push(event);

        // Keep only the last 100 events
        if guard.len() > 100 {
            guard.remove(0);
        }
    }

    error!("[TUI ERROR] Event stream closed by server.");
    Ok(())
}
