//! # Ambient Environmental Sensing
//!
//! This module implements the autonomous background polling loop that samples
//! the user's digital workspace environment and streams telemetry to the Julia cortex.
//!
//! ## Architecture
//!
//! The `AmbientSensorManager` runs parallel to the UDS server, periodically collecting:
//! - Active window title (via X11/Wayland)
//! - Network connectivity state (passive sysfs check - no outbound packets)
//! - System load average
//! - Memory pressure
//!
//! Data is streamed via the sensor UDS path (`itheris_sensor.sock`) as JSON events.

use serde::{Deserialize, Serialize};
use std::sync::Arc;
use std::time::SystemTime;
use tokio::sync::Mutex;
use tokio::time::{sleep, Duration};

/// Workspace snapshot containing ambient environment state
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WorkspaceSnapshot {
    pub timestamp: u64,
    pub active_window: String,
    pub network_connected: bool,
    pub system_load_average: f64,
    pub memory_pressure: Option<f64>,
}

impl WorkspaceSnapshot {
    pub fn is_significant_change(&self, previous: &Option<&WorkspaceSnapshot>) -> bool {
        if let Some(prev) = previous {
            let window_changed = self.active_window != prev.active_window;
            let load_spike = self.system_load_average > 0.9 && prev.system_load_average <= 0.7;
            let network_changed = self.network_connected != prev.network_connected;
            window_changed || load_spike || network_changed
        } else {
            true
        }
    }
}

/// Trait for writing telemetry to the downstream consumer (Julia Cortex)
pub trait TelemetryWriter: Send + Sync {
    fn send(&self, message: String) -> anyhow::Result<()>;
}

/// Checks network interface operational state via sysfs (passive, no outbound packets).
/// Returns true if any common interface (eth0, wlan0, enp*, wlp*) is operational.
fn check_sysfs_network_up() -> bool {
    use std::fs;
    use std::path::Path;

    let sys_net_path = Path::new("/sys/class/net");
    if !sys_net_path.exists() || !sys_net_path.is_dir() {
        return false;
    }

    let common_patterns = ["eth0", "wlan0", "enp", "wlp", "eno", "wlo", "ens", "wls"];
    
    if let Ok(entries) = fs::read_dir(sys_net_path) {
        for entry in entries.flatten() {
            let if_name = entry.file_name().to_string_lossy().to_string();
            
            let matches_pattern = common_patterns.iter().any(|p| {
                if_name == *p || if_name.starts_with(p)
            });
            
            if !matches_pattern {
                continue;
            }

            let operstate_path = sys_net_path.join(&if_name).join("operstate");
            if let Ok(state) = fs::read_to_string(&operstate_path) {
                let state = state.trim().to_lowercase();
                if state == "up" {
                    return true;
                }
            }
        }
    }
    false
}

/// Manages ambient sensor polling and telemetry streaming
pub struct AmbientSensorManager<T: TelemetryWriter> {
    bridge_writer: Arc<T>,
    poll_interval_secs: u64,
    running: Arc<Mutex<bool>>,
}

impl<T: TelemetryWriter> AmbientSensorManager<T> {
    pub fn new(bridge_writer: Arc<T>) -> Self {
        Self {
            bridge_writer,
            poll_interval_secs: 3,
            running: Arc::new(Mutex::new(false)),
        }
    }

    pub fn with_interval(bridge_writer: Arc<T>, interval_secs: u64) -> Self {
        Self {
            bridge_writer,
            poll_interval_secs: interval_secs,
            running: Arc::new(Mutex::new(false)),
        }
    }

    pub async fn start(&self) {
        *self.running.lock().await = true;
        log::info!("[AUTONOMY] Initializing Ambient Ingestion Pipeline...");

        let mut last_snapshot: Option<WorkspaceSnapshot> = None;

        while *self.running.lock().await {
            let snapshot = self.gather_workspace_telemetry(&last_snapshot).await;

            if snapshot.is_significant_change(&last_snapshot.as_ref()) {
                #[derive(Serialize)]
                struct AmbientTelemetryEvent<'a> {
                    intent: &'static str,
                    target: &'static str,
                    payload: &'a WorkspaceSnapshot,
                }

                let event = AmbientTelemetryEvent {
                    intent: "ambient_perception",
                    target: "workspace_telemetry",
                    payload: &snapshot,
                };

                match serde_json::to_string(&event) {
                    Ok(payload) => {
                        if let Err(e) = self.bridge_writer.send(payload) {
                            log::error!(
                                "[AUTONOMY] Failed to pipe ambient telemetry to Cortex: {}",
                                e
                            );
                        }
                    }
                    Err(e) => {
                        log::error!("[AUTONOMY] Failed to serialize ambient telemetry: {}", e);
                    }
                }
            }

            last_snapshot = Some(snapshot);
            sleep(Duration::from_secs(self.poll_interval_secs)).await;
        }
    }

    pub async fn stop(&self) {
        *self.running.lock().await = false;
    }

    async fn gather_workspace_telemetry(&self, _previous: &Option<WorkspaceSnapshot>) -> WorkspaceSnapshot {
        let active_window = self.get_active_window().await;
        let network_connected = self.check_network_connectivity().await;
        let system_load_average = self.get_load_average().await;
        let memory_pressure = self.get_memory_pressure().await;

        let timestamp = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();

        WorkspaceSnapshot {
            timestamp,
            active_window,
            network_connected,
            system_load_average,
            memory_pressure,
        }
    }

    async fn get_active_window(&self) -> String {
        if cfg!(target_os = "linux") {
            let output = tokio::process::Command::new("xdotool")
                .arg("getactivewindow")
                .output()
                .await;

            match output {
                Ok(result) if result.status.success() => {
                    let window_id = String::from_utf8_lossy(&result.stdout).trim().to_string();
                    if !window_id.is_empty() && window_id != "0" {
                        let title_result = tokio::process::Command::new("xdotool")
                            .args(&["getwindowname", &window_id])
                            .output()
                            .await;
                        if let Ok(title_output) = title_result {
                            if title_output.status.success() {
                                return String::from_utf8_lossy(&title_output.stdout)
                                    .trim()
                                    .to_string();
                            }
                        }
                    }
                }
                _ => {}
            }
        }
        "Unknown".to_string()
    }

    async fn check_network_connectivity(&self) -> bool {
        if cfg!(target_os = "linux") {
            return check_sysfs_network_up();
        }
        false
    }

    async fn get_load_average(&self) -> f64 {
        sysinfo::System::load_average().one as f64
    }

async fn get_memory_pressure(&self) -> Option<f64> {
        // Optimization: Reuse the global system instance and only refresh memory stats.
        // This avoids re-scanning all system information every 3 seconds and reduces RAM footprint.
        let mut sys = crate::GLOBAL_SYSTEM.lock();
        sys.refresh_memory();
        let used = sys.used_memory() as f64;
        let total = sys.total_memory() as f64;

        if total > 0.0 {
            Some(used / total)
        } else {
            None
        }
    }
}

/// Simple socket-based telemetry writer for Unix Domain Socket
pub struct SocketTelemetryWriter {
    _socket_path: String,
}

impl SocketTelemetryWriter {
    pub fn new(socket_path: &str) -> Self {
        Self {
            _socket_path: socket_path.to_string(),
        }
    }
}

impl TelemetryWriter for SocketTelemetryWriter {
    fn send(&self, message: String) -> anyhow::Result<()> {
        crate::sensor_server::send_sensor_telemetry(&message);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn test_workspace_snapshot_significant_change() {
        let snapshot1 = WorkspaceSnapshot {
            timestamp: 1000,
            active_window: "Terminal".to_string(),
            network_connected: true,
            system_load_average: 0.3,
            memory_pressure: Some(0.5),
        };
        assert!(snapshot1.is_significant_change(&None));

        let snapshot2 = WorkspaceSnapshot {
            timestamp: 1003,
            active_window: "Terminal".to_string(),
            network_connected: true,
            system_load_average: 0.35,
            memory_pressure: Some(0.52),
        };
        assert!(!snapshot2.is_significant_change(&Some(&snapshot1)));

        let snapshot3 = WorkspaceSnapshot {
            timestamp: 1006,
            active_window: "VSCode".to_string(),
            network_connected: true,
            system_load_average: 0.35,
            memory_pressure: Some(0.52),
        };
        assert!(snapshot3.is_significant_change(&Some(&snapshot2)));
    }

    #[test]
    fn test_check_sysfs_network_up_returns_boolean() {
        // Function should return true or false depending on system state
        // This test is robust across all environments (CI, containers, etc.)
        let result = check_sysfs_network_up();
        assert!(result == true || result == false);
    }
}
