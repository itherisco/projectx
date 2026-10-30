//! # SSE Server - Server-Sent Events streaming for browser clients
//!
//! Provides real-time consciousness metrics streaming via HTTP SSE protocol.
//! Connects to the ZMQ metrics bridge and forwards consciousness metrics to browsers.

use std::thread;
use std::time::Duration;
use tokio::time::interval;

/// Consciousness metrics structure for SSE streaming
#[derive(Debug, Clone, serde::Serialize)]
pub struct ConsciousnessMetrics {
    pub timestamp: String,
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

/// Read ZMQ port from environment with default
fn get_zmq_metrics_port() -> u16 {
    std::env::var("ITHERIS_ZMQ_METRICS_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(5556)
}

/// ZMQ subscriber to receive consciousness metrics from Julia kernel
/// Subscribes to tcp://127.0.0.1:5556 (Julia's metrics publisher)
/// and forwards to the sensor broadcast channel for SSE streaming
pub fn start_zmq_metrics_subscriber() {
    let port = get_zmq_metrics_port();
    log::info!(
        "🔌 SSE ZMQ subscriber starting - connecting to tcp://127.0.0.1:{}",
        port
    );

    thread::spawn(move || {
        let ctx = zmq::Context::new();
        let socket = match ctx.socket(zmq::SUB) {
            Ok(s) => s,
            Err(e) => {
                log::error!("Failed to create ZMQ SUB socket: {}", e);
                return;
            }
        };

        // Set subscription to all messages (empty filter)
        if socket
            .connect(&format!("tcp://127.0.0.1:{}", port))
            .is_err()
        {
            log::error!(
                "Failed to connect to ZMQ metrics publisher at port {}",
                port
            );
            return;
        }

        // Subscribe to all messages
        if socket.set_subscribe(b"").is_err() {
            log::error!("Failed to set ZMQ subscription");
            return;
        }

        log::info!(
            "📡 SSE ZMQ subscriber connected to tcp://127.0.0.1:{}",
            port
        );

        loop {
            // Optimization: Use recv_bytes with zero-copy UTF-8 validation to avoid
            // allocating dynamic String objects on every ZMQ telemetry packet.
            match socket.recv_bytes(0) {
                Ok(bytes) => {
                    if let Ok(msg) = std::str::from_utf8(&bytes) {
                        crate::sensor_server::send_sensor_telemetry(msg);
                    } else {
                        crate::sensor_server::send_sensor_telemetry(&String::from_utf8_lossy(&bytes));
                    }
                }
                Err(e) => {
                    log::error!("ZMQ metrics subscriber error: {}", e);
                    thread::sleep(Duration::from_secs(1));
                }
            }
        }
    });
}

/// Broadcast consciousness metrics to sensor broadcast (for SSE streaming)
pub fn broadcast_consciousness_metrics(
    phi: f64,
    gws: f64,
    wmc: f64,
    bci: f64,
    mcai: f64,
    tcs: f64,
    cycle_count: u64,
) {
    crate::sensor_server::broadcast_consciousness_metrics(
        phi,
        gws,
        wmc,
        bci,
        mcai,
        tcs,
        cycle_count,
    );
}

/// Simulated consciousness metrics provider (fallback when ZMQ unavailable)
pub async fn start_metrics_provider() {
    let mut ticker = interval(Duration::from_secs(2));

    loop {
        ticker.tick().await;

        broadcast_consciousness_metrics(
            0.5 + (rand::random::<f64>() * 0.3),
            0.7 + (rand::random::<f64>() * 0.2),
            0.8 + (rand::random::<f64>() * 0.15),
            0.65 + (rand::random::<f64>() * 0.2),
            0.6 + (rand::random::<f64>() * 0.25),
            0.75 + (rand::random::<f64>() * 0.18),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_secs())
                .unwrap_or(0),
        );
    }
}
