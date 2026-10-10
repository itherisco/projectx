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
                        // ZERO-ALLOCATION FRAMING: Stream message bytes and newline delimiter directly to socket
                        if writer.write_all(msg.as_bytes()).await.is_err() {
                            break;
                        }
                        if writer.write_all(b"\n").await.is_err() {
                            break;
                        }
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

/// Create socket directory if needed and bind listener with retry logic
async fn create_sensor_listener(socket_path: &str) -> std::io::Result<UnixListener> {
    let path = PathBuf::from(socket_path);

    let parent = match path.parent() {
        Some(p) => p.to_path_buf(),
        None => {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "Invalid socket path (no parent directory)",
            ));
        }
    };

    // Retry directory creation with exponential backoff
    let mut retries = 0;
    let max_retries = 5;
    while !parent.exists() && retries < max_retries {
        log::warn!(
            "Waiting for sensor directory {} (attempt {}/{})...",
            parent.display(),
            retries + 1,
            max_retries
        );
        std::thread::sleep(std::time::Duration::from_millis(100 * (1 << retries)));
        let _ = std::fs::create_dir_all(&parent);
        retries += 1;
    }

    // Remove stale socket if it exists - check file type for better diagnostics
    if path.exists() {
        let metadata = std::fs::metadata(&path);
        if let Ok(m) = metadata {
            #[cfg(unix)]
            {
                use std::os::unix::fs::FileTypeExt;
                if m.file_type().is_file() {
                    log::warn!("⚠️ Removed stale regular file blocking sensor socket: {}", socket_path);
                } else if m.file_type().is_socket() {
                    log::info!("🧹 Cleaned up existing sensor socket: {}", socket_path);
                }
            }
            #[cfg(not(unix))]
            {
                log::warn!("⚠️ Removed existing file at sensor socket path: {}", socket_path);
            }
        }
        let _ = std::fs::remove_file(&path);
    }

    // Force retry bind with backoff for transient EADDRINUSE conditions
    let mut bind_retries = 0;
    let mut listener = None;
    while bind_retries < 5 && listener.is_none() {
        match UnixListener::bind(&path) {
            Ok(l) => { listener = Some(l); }
            Err(e) => {
                bind_retries += 1;
                if bind_retries < 5 {
                    log::warn!("Sensor socket bind attempt {}/5 failed for {}: {} - retrying...", 
                                 bind_retries, socket_path, e);
                    tokio::time::sleep(tokio::time::Duration::from_millis(100 * bind_retries as u64)).await;
                } else {
                    return Err(e);
                }
            }
        }
    }

    listener.ok_or_else(|| {
        std::io::Error::new(std::io::ErrorKind::AddrInUse, "Failed to bind after retries")
    })
}

/// Start the sensor server that Julia connects to
pub async fn start_sensor_server() {
    let socket_path = crate::ipc_server::socket_path_sensor();

    let listener = match create_sensor_listener(&socket_path).await {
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

#[derive(serde::Serialize)]
struct ConsciousnessMetricsPayload {
    #[serde(rename = "type")]
    msg_type: &'static str,
    timestamp: String,
    phi: f64,
    gws: f64,
    wmc: f64,
    bci: f64,
    mcai: f64,
    tcs: f64,
    cycle_count: u64,
    trust_level: &'static str,
    alert_level: &'static str,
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
    // ZERO-ALLOCATION TELEMETRY: Strongly typed struct avoids dynamic serde_json::Value AST map allocation
    let payload_struct = ConsciousnessMetricsPayload {
        msg_type: "consciousness_metrics",
        timestamp: chrono::Utc::now().to_rfc3339(),
        phi,
        gws,
        wmc,
        bci,
        mcai,
        tcs,
        cycle_count,
        trust_level: "STANDARD",
        alert_level: "GREEN",
    };

    if let Ok(payload) = serde_json::to_string(&payload_struct) {
        send_sensor_telemetry(&payload);
    }
}

#[derive(serde::Serialize)]
struct ClusterMutationPayload<'a> {
    event_type: &'a str,
    agent_id: &'a str,
    mutation: &'a str,
    timestamp: String,
}

/// Handle CLUSTER_MUTATION events from the Warden
/// These are broadcast to connected Julia clients for failover processing
pub fn handle_cluster_mutation(event_type: &str, agent_id: &str, mutation: &str) {
    // ZERO-ALLOCATION TELEMETRY: Strongly typed struct avoids dynamic serde_json::Value AST map allocation
    let payload_struct = ClusterMutationPayload {
        event_type,
        agent_id,
        mutation,
        timestamp: chrono::Utc::now().to_rfc3339(),
    };

    if let Ok(payload) = serde_json::to_string(&payload_struct) {
        send_sensor_telemetry(&payload);
        log::info!("[SENSOR] Clustered mutation event sent: {} for agent {}", mutation, agent_id);
    }
}
