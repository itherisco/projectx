//! # Sensor Server - Broadcasts ambient telemetry to Julia client
//!
//! Runs a Unix socket server that Julia connects to as a client.
//! Ambient sensor pushes telemetry via broadcast channel.
//!
//! ## Socket Architecture
//!   - Server binds to itheris_sensor.sock
//!   - Julia Brain connects as a client to receive telemetry
//!   - Telemetry is broadcast to all connected Julia clients via channel

use std::path::PathBuf;
use tokio::io::AsyncWriteExt;
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::broadcast;

/// Global broadcast sender for sensor telemetry
pub static SENSOR_BROADCAST: std::sync::OnceLock<broadcast::Sender<String>> =
    std::sync::OnceLock::new();

/// Get or initialize the sensor broadcast channel
pub fn get_sensor_broadcast() -> &'static broadcast::Sender<String> {
    SENSOR_BROADCAST.get_or_init(|| {
        let (tx, _) = broadcast::channel(128);
        tx
    })
}

/// Send telemetry to all connected Julia clients
pub fn send_sensor_telemetry(message: &str) {
    if let Some(tx) = SENSOR_BROADCAST.get() {
        let _ = tx.send(message.to_string());
    }
}

/// Handle a client connection - broadcast telemetry to all clients
async fn handle_sensor_client(stream: UnixStream) {
    let (_reader, mut writer) = tokio::io::split(stream);
    let mut broadcast_rx = get_sensor_broadcast().subscribe();

    // Initial connection message - telemetry format (outbound to Julia client)
    let _ = writer.write_all(b"{\"type\":\"handshake\",\"status\":\"connected\"}\n").await;

    loop {
        // Only wait for broadcast messages - readers can be handled separately if needed
        tokio::select! {
            // Receive telemetry from broadcast channel
            result = broadcast_rx.recv() => {
                match result {
                    Ok(msg) => {
                        let _ = writer.write_all(format!("{}\n", msg).as_bytes()).await;
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(_) => break,
                }
            }
// Timeout to prevent hanging forever
            _ = tokio::time::sleep(std::time::Duration::from_secs(30)) => {
                // Send keepalive ping - telemetry format (outbound to Julia client)
                let _ = writer.write_all(b"{\"type\":\"keepalive\",\"status\":\"ping\"}\n").await;
            }
        }
    }
}

/// Create socket directory if needed and bind listener
fn create_sensor_listener(socket_path: &str) -> std::io::Result<UnixListener> {
    let path = PathBuf::from(socket_path);

    if let Some(parent) = path.parent() {
        // Try to create the directory, but don't fail if we can't
        // (e.g., for /run/itheris when running as non-root)
        if std::fs::create_dir_all(parent).is_err() {
            log::warn!(
                "Could not create sensor directory {} - may need root or directory exists",
                parent.display()
            );
        }
    }

    // Remove stale socket if it exists - ignore errors since the socket may have already been cleaned up
    if path.exists() {
        let _ = std::fs::remove_file(&path);
    }

    UnixListener::bind(&path)
}

/// Start the sensor server that Julia connects to
pub async fn start_sensor_server() {
    let socket_path = crate::ipc_server::socket_path_sensor();

    let listener = match create_sensor_listener(&socket_path) {
        Ok(l) => l,
        Err(e) => {
            log::error!("Failed to create sensor listener: {}", e);
            return;
        }
    };
    log::info!("📡 Sensor server listening on {}", socket_path);

    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                tokio::spawn(async move {
                    handle_sensor_client(stream).await;
                });
            }
            Err(e) => {
                log::error!("Sensor server accept error: {}", e);
            }
        }
    }
}

/// Broadcast consciousness metrics for SSE streaming to browser
/// Metrics: Φ (phi), GWS, WMC, BCI, MCAI, TCS
pub fn broadcast_consciousness_metrics(
    phi: f64,
    gws: f64,
    wmc: f64,
    bci: f64,
    mcai: f64,
    tcs: f64,
    cycle_count: u64,
) {
    let payload = serde_json::json!({
        "type": "consciousness_metrics",
        "timestamp": chrono::Utc::now().to_rfc3339(),
        "phi": phi,
        "gws": gws,
        "wmc": wmc,
        "bci": bci,
        "mcai": mcai,
        "tcs": tcs,
        "cycle_count": cycle_count,
        "trust_level": "STANDARD",
        "alert_level": "GREEN"
    })
    .to_string();

    send_sensor_telemetry(&payload);
}

/// Handle CLUSTER_MUTATION events from the Warden
/// These are broadcast to connected Julia clients for failover processing
pub fn handle_cluster_mutation(event_type: &str, agent_id: &str, mutation: &str) {
    let payload = serde_json::json!({
        "event_type": event_type,
        "agent_id": agent_id,
        "mutation": mutation,
        "timestamp": chrono::Utc::now().to_rfc3339(),
    }).to_string();
    
    // Send directly via broadcast channel
    send_sensor_telemetry(&payload);
    log::info!("[SENSOR] Clustered mutation event sent: {} for agent {}", mutation, agent_id);
}
