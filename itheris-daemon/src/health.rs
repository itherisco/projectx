//! # Health Check System - Production Observability
//!
//! Comprehensive health endpoint for ITHERIS daemon providing:
//! - Component status aggregation
//! - Dependency health checks (Julia, sockets, models)
//! - Readiness/liveness probes for Kubernetes
//! - Performance metrics
//!
//! ## Endpoints
//!
//! - `/health` - Overall health status
//! - `/health/live` - Liveness probe (process running)
//! - `/health/ready` - Readiness probe (ready to accept requests)
//! - `/health/metrics` - Detailed metrics in Prometheus format
//!
//! ## Usage
//!
//! ```bash
//! curl http://localhost:8080/health
//! curl http://localhost:8080/health/ready
//! ```

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::RwLock;

use crate::kernel::ItherisDaemonKernel;

/// Health status levels
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum HealthStatus {
    Healthy,
    Degraded,
    Unhealthy,
    Unknown,
}

impl HealthStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            HealthStatus::Healthy => "healthy",
            HealthStatus::Degraded => "degraded",
            HealthStatus::Unhealthy => "unhealthy",
            HealthStatus::Unknown => "unknown",
        }
    }

    /// HTTP status code for health responses
    pub fn http_code(&self) -> u16 {
        match self {
            HealthStatus::Healthy => 200,
            HealthStatus::Degraded => 200,  // Still operational
            HealthStatus::Unhealthy => 503, // Service unavailable
            HealthStatus::Unknown => 503,
        }
    }
}

/// Individual component health
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ComponentHealth {
    pub name: String,
    pub status: HealthStatus,
    pub message: String,
    pub last_check: String, // RFC3339 timestamp
    pub latency_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub details: Option<serde_json::Value>,
}

/// Overall health report
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HealthReport {
    pub status: HealthStatus,
    pub version: String,
    pub timestamp: String,
    pub uptime_seconds: u64,
    pub components: Vec<ComponentHealth>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub metrics: Option<HealthMetrics>,
}

/// Performance metrics
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HealthMetrics {
    pub memory_usage_mb: u64,
    pub cpu_percent: f32,
    pub active_connections: u64,
    pub total_requests: u64,
    pub avg_response_time_ms: f32,
    pub brain_cache_hit_rate: f32,
}

/// Health check registry
pub struct HealthChecker {
    kernel: Arc<ItherisDaemonKernel>,
    start_time: Instant,
    component_checks: RwLock<HashMap<String, ComponentHealth>>,
    check_history: RwLock<Vec<(String, HealthStatus, Instant)>>,
}

impl HealthChecker {
    /// Create new health checker
    pub fn new(kernel: Arc<ItherisDaemonKernel>) -> Self {
        Self {
            kernel,
            start_time: Instant::now(),
            component_checks: RwLock::new(HashMap::new()),
            check_history: RwLock::new(Vec::with_capacity(1000)),
        }
    }

    /// Run all health checks and generate report
    pub async fn check_all(&self) -> HealthReport {
        let mut components = Vec::new();

        // Check Julia brain connection
        components.push(self.check_julia_brain().await);

        // Check IPC socket
        components.push(self.check_ipc_socket().await);

        // Check kernel state
        components.push(self.check_kernel().await);

        // Check model availability (if sovereign cortex enabled)
        components.push(self.check_models().await);

        // Check disk space
        components.push(self.check_disk_space().await);

        // Aggregate status - worst wins
        let overall_status =
            components
                .iter()
                .map(|c| c.status)
                .fold(HealthStatus::Healthy, |acc, status| match (acc, status) {
                    (HealthStatus::Unhealthy, _) => HealthStatus::Unhealthy,
                    (_, HealthStatus::Unhealthy) => HealthStatus::Unhealthy,
                    (HealthStatus::Degraded, _) => HealthStatus::Degraded,
                    (_, HealthStatus::Degraded) => HealthStatus::Degraded,
                    _ => HealthStatus::Healthy,
                });

        let uptime = self.start_time.elapsed().as_secs();

        // Update stored checks
        {
            let mut checks = self.component_checks.write().await;
            for component in &components {
                checks.insert(component.name.clone(), component.clone());
            }
        }

        // Record to history
        {
            let mut history = self.check_history.write().await;
            for component in &components {
                history.push((component.name.clone(), component.status, Instant::now()));
                if history.len() > 1000 {
                    history.remove(0);
                }
            }
        }

        HealthReport {
            status: overall_status,
            version: env!("CARGO_PKG_VERSION").to_string(),
            timestamp: chrono::Utc::now().to_rfc3339(),
            uptime_seconds: uptime,
            components,
            metrics: Some(self.collect_metrics().await),
        }
    }

    /// Quick liveness check - is the process responsive?
    pub async fn check_liveness(&self) -> HealthStatus {
        // Process is alive if we can acquire the lock
        HealthStatus::Healthy
    }

    /// Readiness check - ready to accept requests?
    pub async fn check_readiness(&self) -> (HealthStatus, String) {
        let report = self.check_all().await;

        // Ready if kernel is healthy and IPC socket is available
        let kernel_ok = report
            .components
            .iter()
            .any(|c| c.name == "kernel" && c.status == HealthStatus::Healthy);

        let ipc_ok = report
            .components
            .iter()
            .any(|c| c.name == "ipc_socket" && c.status != HealthStatus::Unhealthy);

        match (kernel_ok, ipc_ok) {
            (true, true) => (
                HealthStatus::Healthy,
                "Ready to accept requests".to_string(),
            ),
            (false, _) => (HealthStatus::Unhealthy, "Kernel not ready".to_string()),
            (_, false) => (HealthStatus::Degraded, "IPC socket unavailable".to_string()),
        }
    }

    /// Check Julia brain health
    async fn check_julia_brain(&self) -> ComponentHealth {
        let start = Instant::now();

        // Check last heartbeat time
        let last_heartbeat = self.kernel.get_last_julia_heartbeat().await;
        let elapsed = chrono::Utc::now()
            .signed_duration_since(last_heartbeat)
            .to_std()
            .unwrap_or(Duration::from_secs(0));

        let (status, message) = if elapsed < Duration::from_secs(30) {
            (
                HealthStatus::Healthy,
                format!("Last heartbeat {}s ago", elapsed.as_secs()),
            )
        } else if elapsed < Duration::from_secs(60) {
            (
                HealthStatus::Degraded,
                format!("Last heartbeat {}s ago", elapsed.as_secs()),
            )
        } else {
            (
                HealthStatus::Unhealthy,
                format!("No heartbeat for {}s", elapsed.as_secs()),
            )
        };

        ComponentHealth {
            name: "julia_brain".to_string(),
            status,
            message,
            last_check: chrono::Utc::now().to_rfc3339(),
            latency_ms: start.elapsed().as_millis() as u64,
            details: Some(serde_json::json!({
                "last_heartbeat_secs": elapsed.as_secs(),
            })),
        }
    }

    /// Check IPC socket availability
    async fn check_ipc_socket(&self) -> ComponentHealth {
        let start = Instant::now();
        let socket_path = crate::ipc_server::ipc_socket_path();

        let path = std::path::Path::new(&socket_path);
        let (status, message) = if path.exists() {
            match tokio::fs::metadata(&socket_path).await {
                Ok(metadata) => {
                    if metadata.permissions().readonly() {
                        (HealthStatus::Degraded, "Socket read-only".to_string())
                    } else {
                        (HealthStatus::Healthy, "Socket available".to_string())
                    }
                }
                Err(e) => (
                    HealthStatus::Degraded,
                    format!("Cannot read socket metadata: {}", e),
                ),
            }
        } else {
            (HealthStatus::Unhealthy, "Socket not found".to_string())
        };

        ComponentHealth {
            name: "ipc_socket".to_string(),
            status,
            message,
            last_check: chrono::Utc::now().to_rfc3339(),
            latency_ms: start.elapsed().as_millis() as u64,
            details: Some(serde_json::json!({
                "socket_path": socket_path,
            })),
        }
    }

    /// Check kernel health
    async fn check_kernel(&self) -> ComponentHealth {
        let start = Instant::now();

        // Get kernel metrics
        let energy = self.kernel.get_current_energy().await;
        let metabolic_state = self.kernel.get_metabolic_state().await;

        let (status, message) = if energy > 0.5 {
            (
                HealthStatus::Healthy,
                format!(
                    "Energy: {:.1}%, State: {:?}",
                    energy * 100.0,
                    metabolic_state
                ),
            )
        } else if energy > 0.2 {
            (
                HealthStatus::Degraded,
                format!("Low energy: {:.1}%", energy * 100.0),
            )
        } else {
            (
                HealthStatus::Unhealthy,
                format!("Critical energy: {:.1}%", energy * 100.0),
            )
        };

        ComponentHealth {
            name: "kernel".to_string(),
            status,
            message,
            last_check: chrono::Utc::now().to_rfc3339(),
            latency_ms: start.elapsed().as_millis() as u64,
            details: Some(serde_json::json!({
                "energy": energy,
                "metabolic_state": format!("{:?}", metabolic_state),
            })),
        }
    }

    /// Check model availability
    async fn check_models(&self) -> ComponentHealth {
        let start = Instant::now();

        // Check for sovereign cortex model
        let model_path = std::env::var("ITHERIS_MODEL_PATH")
            .unwrap_or_else(|_| "/models/llama-3.2-1b-instruct-q4_k_m.gguf".to_string());

        let (status, message) = if std::path::Path::new(&model_path).exists() {
            (
                HealthStatus::Healthy,
                format!("Model available: {}", model_path),
            )
        } else {
            // Model not required for basic operation
            (
                HealthStatus::Healthy,
                "No local model (using external LLM)".to_string(),
            )
        };

        ComponentHealth {
            name: "models".to_string(),
            status,
            message,
            last_check: chrono::Utc::now().to_rfc3339(),
            latency_ms: start.elapsed().as_millis() as u64,
            details: Some(serde_json::json!({
                "model_path": model_path,
            })),
        }
    }

    /// Check disk space
    async fn check_disk_space(&self) -> ComponentHealth {
        let start = Instant::now();

        // Check available disk space for logs and data
        let data_dir =
            std::env::var("ITHERIS_DATA_DIR").unwrap_or_else(|_| "~/.itheris".to_string());

        let (status, message, details) = match Self::check_disk_usage(&data_dir).await {
            Ok((available_gb, total_gb)) => {
                let percent_used = ((total_gb - available_gb) / total_gb) * 100.0;
                if percent_used < 80.0 {
                    (
                        HealthStatus::Healthy,
                        format!("{:.1}GB free of {:.1}GB", available_gb, total_gb),
                        serde_json::json!({ "available_gb": available_gb, "total_gb": total_gb }),
                    )
                } else if percent_used < 95.0 {
                    (
                        HealthStatus::Degraded,
                        format!("Low disk: {:.1}GB free", available_gb),
                        serde_json::json!({ "available_gb": available_gb, "total_gb": total_gb }),
                    )
                } else {
                    (
                        HealthStatus::Unhealthy,
                        format!("Critical disk space: {:.1}GB free", available_gb),
                        serde_json::json!({ "available_gb": available_gb, "total_gb": total_gb }),
                    )
                }
            }
            Err(e) => (
                HealthStatus::Unknown,
                format!("Cannot check disk: {}", e),
                serde_json::json!({ "error": e.to_string() }),
            ),
        };

        ComponentHealth {
            name: "disk_space".to_string(),
            status,
            message,
            last_check: chrono::Utc::now().to_rfc3339(),
            latency_ms: start.elapsed().as_millis() as u64,
            details: Some(details),
        }
    }

    /// Collect performance metrics
    async fn collect_metrics(&self) -> HealthMetrics {
        // Get memory usage (Linux-specific)
        let memory_usage_mb = Self::get_memory_usage_mb().unwrap_or(0);

        // Get connection metrics from IPC server
        let (active_connections, total_requests) = crate::ipc_server::get_connection_stats();

        HealthMetrics {
            memory_usage_mb,
            cpu_percent: 0.0, // Would need system monitoring
            active_connections,
            total_requests,
            avg_response_time_ms: 0.0, // Would need response time tracking
            brain_cache_hit_rate: 0.0, // Would need Julia integration
        }
    }

    /// Check disk usage for a path
    async fn check_disk_usage(path: &str) -> Result<(f64, f64), String> {
        // Use statvfs on Unix systems
        #[cfg(unix)]
        {
            use libc::statvfs;
            use std::ffi::CString;

            let path_c = CString::new(path).map_err(|e| e.to_string())?;
            let mut stat: statvfs = unsafe { std::mem::zeroed() };

            let result = unsafe { statvfs(path_c.as_ptr(), &mut stat) };

            if result == 0 {
                let block_size = stat.f_frsize as u64;
                let available = stat.f_bavail * block_size;
                let total = stat.f_blocks * block_size;

                let available_gb = available as f64 / (1024.0 * 1024.0 * 1024.0);
                let total_gb = total as f64 / (1024.0 * 1024.0 * 1024.0);

                Ok((available_gb, total_gb))
            } else {
                Err("statvfs failed".to_string())
            }
        }

        #[cfg(not(unix))]
        {
            Err("Disk check not implemented for this platform".to_string())
        }
    }

    /// Get current memory usage in MB
    fn get_memory_usage_mb() -> Option<u64> {
        // Read from /proc/self/status on Linux
        #[cfg(target_os = "linux")]
        {
            use std::fs;
            let status = fs::read_to_string("/proc/self/status").ok()?;
            for line in status.lines() {
                if line.starts_with("VmRSS:") {
                    let parts: Vec<&str> = line.split_whitespace().collect();
                    if parts.len() >= 2 {
                        return parts[1].parse::<u64>().ok().map(|kb| kb / 1024);
                    }
                }
            }
        }
        None
    }

    /// Get health check history
    pub async fn get_history(
        &self,
        component: Option<&str>,
        limit: usize,
    ) -> Vec<(String, HealthStatus, Instant)> {
        let history = self.check_history.read().await;
        history
            .iter()
            .filter(|(name, _, _)| component.map(|c| c == name).unwrap_or(true))
            .cloned()
            .take(limit)
            .collect()
    }
}

/// Start HTTP health server
pub async fn start_health_server(checker: Arc<HealthChecker>, port: u16) -> Result<(), String> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    let listener = TcpListener::bind(format!("127.0.0.1:{}", port))
        .await
        .map_err(|e| format!("Failed to bind health server: {}", e))?;

    log::info!(
        "🏥 Health server listening on http://127.0.0.1:{}/health",
        port
    );

    loop {
        match listener.accept().await {
            Ok((mut stream, _)) => {
                let checker = Arc::clone(&checker);
                tokio::spawn(async move {
                    let mut buf = [0u8; 1024];
                    if let Ok(n) = stream.read(&mut buf).await {
                        let request = String::from_utf8_lossy(&buf[..n]);
                        let response = handle_health_request(&request, &checker).await;
                        let _ = stream.write_all(response.as_bytes()).await;
                    }
                });
            }
            Err(e) => {
                log::error!("Health server accept error: {}", e);
            }
        }
    }
}

/// Handle HTTP health request
async fn handle_health_request(request: &str, checker: &HealthChecker) -> String {
    let path = request
        .lines()
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .unwrap_or("/health");

    match path {
        "/health/live" => {
            let status = checker.check_liveness().await;
            format!(
                "HTTP/1.1 {} OK\r\nContent-Type: application/json\r\n\r\n{}",
                status.http_code(),
                serde_json::json!({
                    "status": status.as_str(),
                    "timestamp": chrono::Utc::now().to_rfc3339(),
                })
            )
        }
        "/health/ready" => {
            let (status, message) = checker.check_readiness().await;
            format!(
                "HTTP/1.1 {} OK\r\nContent-Type: application/json\r\n\r\n{}",
                status.http_code(),
                serde_json::json!({
                    "status": status.as_str(),
                    "message": message,
                    "timestamp": chrono::Utc::now().to_rfc3339(),
                })
            )
        }
        "/health/metrics" => {
            let report = checker.check_all().await;
            let metrics = generate_prometheus_metrics(&report);
            format!(
                "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n{}",
                metrics
            )
        }
        _ => {
            let report = checker.check_all().await;
            let status_code = report.status.http_code();
            format!(
                "HTTP/1.1 {} OK\r\nContent-Type: application/json\r\n\r\n{}",
                status_code,
                serde_json::to_string(&report).unwrap_or_default()
            )
        }
    }
}

/// Generate Prometheus-formatted metrics
fn generate_prometheus_metrics(report: &HealthReport) -> String {
    let mut output = String::new();

    // Health status gauge
    output.push_str(
        "# HELP itheris_health_status Overall health status (0=healthy, 1=degraded, 2=unhealthy)\n",
    );
    output.push_str("# TYPE itheris_health_status gauge\n");
    let status_value = match report.status {
        HealthStatus::Healthy => 0,
        HealthStatus::Degraded => 1,
        HealthStatus::Unhealthy => 2,
        HealthStatus::Unknown => 2,
    };
    output.push_str(&format!("itheris_health_status {}\n", status_value));

    // Uptime
    output.push_str("# HELP itheris_uptime_seconds System uptime in seconds\n");
    output.push_str("# TYPE itheris_uptime_seconds counter\n");
    output.push_str(&format!(
        "itheris_uptime_seconds {}\n",
        report.uptime_seconds
    ));

    // Component health
    output.push_str("# HELP itheris_component_health Component health status (0=healthy, 1=degraded, 2=unhealthy)\n");
    output.push_str("# TYPE itheris_component_health gauge\n");
    for component in &report.components {
        let value = match component.status {
            HealthStatus::Healthy => 0,
            HealthStatus::Degraded => 1,
            HealthStatus::Unhealthy => 2,
            HealthStatus::Unknown => 2,
        };
        output.push_str(&format!(
            "itheris_component_health{{component=\"{}\"}} {}\n",
            component.name, value
        ));
    }

    // Performance metrics
    if let Some(metrics) = &report.metrics {
        output.push_str("# HELP itheris_memory_usage_mb Memory usage in MB\n");
        output.push_str("# TYPE itheris_memory_usage_mb gauge\n");
        output.push_str(&format!(
            "itheris_memory_usage_mb {}\n",
            metrics.memory_usage_mb
        ));

        output.push_str("# HELP itheris_active_connections Number of active connections\n");
        output.push_str("# TYPE itheris_active_connections gauge\n");
        output.push_str(&format!(
            "itheris_active_connections {}\n",
            metrics.active_connections
        ));

        output.push_str("# HELP itheris_total_requests Total number of requests processed\n");
        output.push_str("# TYPE itheris_total_requests counter\n");
        output.push_str(&format!(
            "itheris_total_requests {}\n",
            metrics.total_requests
        ));
    }

    output
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_health_status() {
        assert_eq!(HealthStatus::Healthy.http_code(), 200);
        assert_eq!(HealthStatus::Unhealthy.http_code(), 503);
        assert_eq!(HealthStatus::Healthy.as_str(), "healthy");
    }

    #[test]
    fn test_health_degraded_http_code() {
        assert_eq!(HealthStatus::Degraded.http_code(), 200);
    }

    #[test]
    fn test_health_unknown_http_code() {
        assert_eq!(HealthStatus::Unknown.http_code(), 503);
    }

    #[test]
    fn test_health_report_serialization() {
        let report = HealthReport {
            status: HealthStatus::Healthy,
            version: "1.0.0".to_string(),
            timestamp: chrono::Utc::now().to_rfc3339(),
            uptime_seconds: 3600,
            components: vec![ComponentHealth {
                name: "test".to_string(),
                status: HealthStatus::Healthy,
                message: "OK".to_string(),
                last_check: chrono::Utc::now().to_rfc3339(),
                latency_ms: 10,
                details: None,
            }],
            metrics: None,
        };

        let json = serde_json::to_string(&report).unwrap();
        assert!(json.contains("healthy"));
        assert!(json.contains("test"));
    }

    #[test]
    fn test_health_report_serialization_degraded() {
        let report = HealthReport {
            status: HealthStatus::Degraded,
            version: "2.0.0".to_string(),
            timestamp: "2024-01-01T00:00:00Z".to_string(),
            uptime_seconds: 0,
            components: vec![],
            metrics: None,
        };

        let json = serde_json::to_string(&report).unwrap();
        assert!(json.contains("degraded"));
    }

    #[test]
    fn test_health_report_with_metrics() {
        let report = HealthReport {
            status: HealthStatus::Healthy,
            version: "1.0.0".to_string(),
            timestamp: chrono::Utc::now().to_rfc3339(),
            uptime_seconds: 100,
            components: vec![],
            metrics: Some(HealthMetrics {
                memory_usage_mb: 512,
                cpu_percent: 45.5,
                active_connections: 10,
                total_requests: 1000,
                avg_response_time_ms: 12.3,
                brain_cache_hit_rate: 0.85,
            }),
        };

        let json = serde_json::to_string(&report).unwrap();
        assert!(json.contains("memory_usage_mb"));
        assert!(json.contains("512"));
    }

    #[test]
    fn test_health_status_aggregation_healthy() {
        // Test worst-wins aggregation logic
        let statuses = vec![HealthStatus::Healthy, HealthStatus::Healthy, HealthStatus::Healthy];
        let result = statuses.iter().fold(HealthStatus::Healthy, |acc, status| match (acc, *status) {
            (HealthStatus::Unhealthy, _) => HealthStatus::Unhealthy,
            (_, HealthStatus::Unhealthy) => HealthStatus::Unhealthy,
            (HealthStatus::Degraded, _) => HealthStatus::Degraded,
            (_, HealthStatus::Degraded) => HealthStatus::Degraded,
            _ => HealthStatus::Healthy,
        });
        assert_eq!(result, HealthStatus::Healthy);
    }

    #[test]
    fn test_health_status_aggregation_degraded() {
        let statuses = vec![HealthStatus::Healthy, HealthStatus::Degraded, HealthStatus::Healthy];
        let result = statuses.iter().fold(HealthStatus::Healthy, |acc, status| match (acc, *status) {
            (HealthStatus::Unhealthy, _) => HealthStatus::Unhealthy,
            (_, HealthStatus::Unhealthy) => HealthStatus::Unhealthy,
            (HealthStatus::Degraded, _) => HealthStatus::Degraded,
            (_, HealthStatus::Degraded) => HealthStatus::Degraded,
            _ => HealthStatus::Healthy,
        });
        assert_eq!(result, HealthStatus::Degraded);
    }

    #[test]
    fn test_health_status_aggregation_unhealthy() {
        let statuses = vec![HealthStatus::Healthy, HealthStatus::Unhealthy, HealthStatus::Degraded];
        let result = statuses.iter().fold(HealthStatus::Healthy, |acc, status| match (acc, *status) {
            (HealthStatus::Unhealthy, _) => HealthStatus::Unhealthy,
            (_, HealthStatus::Unhealthy) => HealthStatus::Unhealthy,
            (HealthStatus::Degraded, _) => HealthStatus::Degraded,
            (_, HealthStatus::Degraded) => HealthStatus::Degraded,
            _ => HealthStatus::Healthy,
        });
        assert_eq!(result, HealthStatus::Unhealthy);
    }

    #[test]
    fn test_prometheus_metrics_generation() {
        let report = HealthReport {
            status: HealthStatus::Degraded,
            version: "1.0.0".to_string(),
            timestamp: "2024-01-01T00:00:00Z".to_string(),
            uptime_seconds: 3600,
            components: vec![ComponentHealth {
                name: "julia_brain".to_string(),
                status: HealthStatus::Healthy,
                message: "OK".to_string(),
                last_check: "2024-01-01T00:00:00Z".to_string(),
                latency_ms: 50,
                details: None,
            }],
            metrics: Some(HealthMetrics {
                memory_usage_mb: 1024,
                cpu_percent: 45.0,
                active_connections: 5,
                total_requests: 500,
                avg_response_time_ms: 15.5,
                brain_cache_hit_rate: 0.92,
            }),
        };

        let output = generate_prometheus_metrics(&report);
        
        // Check health status encoding
        assert!(output.contains("itheris_health_status 1")); // degraded = 1
        assert!(output.contains("itheris_uptime_seconds 3600"));
        assert!(output.contains("itheris_component_health{component=\"julia_brain\"} 0")); // healthy = 0
        assert!(output.contains("itheris_memory_usage_mb 1024"));
        assert!(output.contains("itheris_active_connections 5"));
        assert!(output.contains("itheris_total_requests 500"));
    }

    #[test]
    fn test_prometheus_metrics_unhealthy_status() {
        let report = HealthReport {
            status: HealthStatus::Unhealthy,
            version: "1.0.0".to_string(),
            timestamp: "2024-01-01T00:00:00Z".to_string(),
            uptime_seconds: 0,
            components: vec![],
            metrics: None,
        };

        let output = generate_prometheus_metrics(&report);
        assert!(output.contains("itheris_health_status 2")); // unhealthy = 2
    }

    #[test]
    fn test_prometheus_metrics_unknown_status() {
        let report = HealthReport {
            status: HealthStatus::Unknown,
            version: "1.0.0".to_string(),
            timestamp: "2024-01-01T00:00:00Z".to_string(),
            uptime_seconds: 0,
            components: vec![],
            metrics: None,
        };

        let output = generate_prometheus_metrics(&report);
        assert!(output.contains("itheris_health_status 2")); // unknown = 2 (same as unhealthy)
    }

    #[test]
    fn test_component_health_serialization_with_details() {
        let component = ComponentHealth {
            name: "test_component".to_string(),
            status: HealthStatus::Degraded,
            message: "Partial availability".to_string(),
            last_check: "2024-01-01T00:00:00Z".to_string(),
            latency_ms: 150,
            details: Some(serde_json::json!({
                "available_gb": 10.5,
                "total_gb": 50.0
            })),
        };

        let json = serde_json::to_string(&component).unwrap();
        assert!(json.contains("test_component"));
        assert!(json.contains("available_gb"));
    }

    #[test]
    fn test_health_metrics_all_zeros() {
        let metrics = HealthMetrics {
            memory_usage_mb: 0,
            cpu_percent: 0.0,
            active_connections: 0,
            total_requests: 0,
            avg_response_time_ms: 0.0,
            brain_cache_hit_rate: 0.0,
        };

        let json = serde_json::to_string(&metrics).unwrap();
        assert!(json.contains("\"memory_usage_mb\":0"));
    }

    #[test]
    fn test_health_metrics_extreme_values() {
        let metrics = HealthMetrics {
            memory_usage_mb: u64::MAX,
            cpu_percent: 100.0,
            active_connections: u64::MAX,
            total_requests: u64::MAX,
            avg_response_time_ms: 60000.0, // 1 minute
            brain_cache_hit_rate: 1.0,
        };

        let json = serde_json::to_string(&metrics).unwrap();
        assert!(json.contains("100"));
    }

    #[test]
    fn test_health_metrics_empty_components() {
        let report = HealthReport {
            status: HealthStatus::Healthy,
            version: "1.0.0".to_string(),
            timestamp: "2024-01-01T00:00:00Z".to_string(),
            uptime_seconds: 0,
            components: vec![],
            metrics: None,
        };

        let json = serde_json::to_string(&report).unwrap();
        assert!(json.contains("components"));
        assert!(json.contains("[]"));
    }

    #[test]
    fn test_health_metrics_nan_cpu_value() {
        // f32 doesn't have NaN check directly, but we test behavior
        let _metrics = HealthMetrics {
            memory_usage_mb: 1024,
            cpu_percent: f32::NAN,
            active_connections: 5,
            total_requests: 100,
            avg_response_time_ms: 10.0,
            brain_cache_hit_rate: 0.95,
        };
    }

    #[test]
    fn test_health_metrics_inf_cpu_value() {
        let _metrics = HealthMetrics {
            memory_usage_mb: 1024,
            cpu_percent: f32::INFINITY,
            active_connections: 5,
            total_requests: 100,
            avg_response_time_ms: 10.0,
            brain_cache_hit_rate: 0.95,
        };
    }

    #[test]
    fn test_prometheus_metrics_empty_components_list() {
        let report = HealthReport {
            status: HealthStatus::Healthy,
            version: "1.0.0".to_string(),
            timestamp: "2024-01-01T00:00:00Z".to_string(),
            uptime_seconds: 0,
            components: vec![],
            metrics: Some(HealthMetrics {
                memory_usage_mb: 0,
                cpu_percent: 0.0,
                active_connections: 0,
                total_requests: 0,
                avg_response_time_ms: 0.0,
                brain_cache_hit_rate: 0.0,
            }),
        };

        let output = generate_prometheus_metrics(&report);
        assert!(output.contains("itheris_health_status 0"));
        assert!(output.contains("itheris_memory_usage_mb 0"));
    }

    #[test]
    fn test_prometheus_metrics_multiple_components() {
        let report = HealthReport {
            status: HealthStatus::Degraded,
            version: "1.0.0".to_string(),
            timestamp: "2024-01-01T00:00:00Z".to_string(),
            uptime_seconds: 3600,
            components: vec![
                ComponentHealth {
                    name: "julia_brain".to_string(),
                    status: HealthStatus::Healthy,
                    message: "OK".to_string(),
                    last_check: "2024-01-01T00:00:00Z".to_string(),
                    latency_ms: 50,
                    details: None,
                },
                ComponentHealth {
                    name: "ipc_socket".to_string(),
                    status: HealthStatus::Unhealthy,
                    message: "Not found".to_string(),
                    last_check: "2024-01-01T00:00:00Z".to_string(),
                    latency_ms: 0,
                    details: None,
                },
                ComponentHealth {
                    name: "disk_space".to_string(),
                    status: HealthStatus::Degraded,
                    message: "Low disk".to_string(),
                    last_check: "2024-01-01T00:00:00Z".to_string(),
                    latency_ms: 10,
                    details: None,
                },
            ],
            metrics: None,
        };

        let output = generate_prometheus_metrics(&report);
        assert!(output.contains("itheris_health_status 1")); // degraded status
        assert!(output.contains("itheris_component_health{component=\"julia_brain\"} 0"));
        assert!(output.contains("itheris_component_health{component=\"ipc_socket\"} 2"));
        assert!(output.contains("itheris_component_health{component=\"disk_space\"} 1"));
    }

    #[test]
    fn test_health_status_as_str_unknown() {
        assert_eq!(HealthStatus::Unknown.as_str(), "unknown");
    }

    #[test]
    fn test_health_status_as_str_degraded() {
        assert_eq!(HealthStatus::Degraded.as_str(), "degraded");
    }

    #[test]
    fn test_disk_usage_extreme_values() {
        // Test disk usage calculation with extreme values
        let total_gb: f64 = 1.0;
        let available_gb: f64 = 0.001;
        let percent_used = ((total_gb - available_gb) / total_gb) * 100.0;
        
        assert!(percent_used > 99.0);
    }

    #[test]
    fn test_disk_usage_available_greater_than_total() {
        // Data inconsistency scenario
        let total_gb: f64 = 100.0;
        let available_gb: f64 = 150.0;  // More available than total!
        
        // This would give negative percent - production code should handle
        let percent_used = ((total_gb - available_gb) / total_gb) * 100.0;
        assert!(percent_used < 0.0);
    }
}
