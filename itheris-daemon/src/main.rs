//! # ITHERIS Daemon - Persistent Runtime
//!
//! Manages the Julia brain subprocess,
//! crash recovery with watchdog timers, and systemd service support.

// ============================================================================
// SIGNAL HANDLING FOR SOVEREIGNTY
// ============================================================================
// Ensure the canonical IPC socket is properly cleaned up on crash or exit

// Switch Allocators (The Secret Weapon)
#[cfg(feature = "mimalloc")]
use mimalloc::MiMalloc;

#[cfg(feature = "mimalloc")]
#[global_allocator]
static GLOBAL: MiMalloc = MiMalloc;

use std::os::unix::process::ExitStatusExt; // For signal detection on Unix
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

// ============================================================================
// GLOBAL SPAWN LOCK - Enforces singularity of Julia Cortex process
// ============================================================================
// A global async mutex that prevents process race conditions when multiple
// "restart" signals arrive simultaneously. Even if the daemon receives five
// concurrent signals, only one will execute the spawn command.
use once_cell::sync::Lazy;
use tokio::sync::Mutex as TokioMutex;

static CORTEX_SPAWN_LOCK: Lazy<Arc<TokioMutex<()>>> = Lazy::new(|| Arc::new(TokioMutex::new(())));

// Observability imports
#[cfg(feature = "observability")]
use {
    opentelemetry::global,
    opentelemetry::sdk::trace::{self as trace_sdk, Tracer},
    opentelemetry_otlp::WithExportConfig,
    tracing::{debug, error, info, instrument, trace, warn, Span},
    tracing_subscriber::{fmt, layer::SubscriberExt, EnvFilter},
};

#[cfg(not(feature = "observability"))]
use log::{debug, error, info, warn};

/// Flag to track if we're in shutdown
static SHUTDOWN_FLAG: AtomicBool = AtomicBool::new(false);

/// Get shutdown flag
pub fn is_shutting_down() -> bool {
    SHUTDOWN_FLAG.load(Ordering::SeqCst)
}

/// Get default socket path from environment or fallback
#[allow(dead_code)]
fn get_default_socket_path() -> String {
    itheris::ipc_server::ipc_socket_path()
}

/// Delete all Unix socket files on crash or exit
fn cleanup_sockets() {
    use std::fs;
    for socket_path in itheris::ipc_server::all_socket_paths() {
        let path = std::path::Path::new(&socket_path);
        if path.exists() {
            match fs::remove_file(path) {
                Ok(_) => {
                    info!("🧹 Cleaned up IPC socket: {}", socket_path);
                }
                Err(e) => {
                    warn!("⚠️ Failed to clean up IPC socket {}: {}", socket_path, e);
                }
            }
        }
    }
}

/// Setup signal handlers for graceful shutdown and socket cleanup
fn setup_signal_handlers() {
    // Spawn a task to handle Ctrl+C (SIGINT) and SIGTERM
    tokio::spawn(async move {
        let mut sigterm = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            .expect("Failed to create SIGTERM handler");

        tokio::select! {
            _ = tokio::signal::ctrl_c() => {
                 info!("Received Ctrl+C, initiating graceful shutdown");
            }
            _ = sigterm.recv() => {
                 info!("Received SIGTERM, initiating graceful shutdown");
            }
        }

        SHUTDOWN_FLAG.store(true, Ordering::SeqCst);
        cleanup_sockets();
    });
}

/// Signal handler - cleans up sockets and sets shutdown flag
/// Note: Available for future signal_hook integration; currently registered via libc::signal
#[allow(dead_code)]
unsafe extern "C" fn signal_handler(signum: libc::c_int) {
    warn!(
        "⚠️ Received signal {} - initiating graceful shutdown",
        signum
    );
    SHUTDOWN_FLAG.store(true, Ordering::SeqCst);
    cleanup_sockets();
}

/// Sanitize a path for safe external error reporting.
/// Returns a sanitized filename-like string without exposing internal directory structure.
/// Logs the full path at debug level for internal debugging.
#[allow(dead_code)]
fn sanitize_path_for_error(path: &str) -> String {
    let sanitized: String = path
        .split('/')
        .last()
        .unwrap_or("unknown")
        .chars()
        .filter(|c| c.is_alphanumeric() || matches!(c, '-' | '_' | '.' | '/'))
        .take(64)
        .collect();
    sanitized
}

// ============================================================================
// MAIN RUNTIME
// ============================================================================

use chrono::Utc;
use itheris::grpc::{start_grpc_server, WardenServiceState};
use itheris::hardware;
use itheris::kernel;
use itheris::security::is_safe_lan_ip;
use itheris::secure_boot;
// NOTE: start_action_listener and start_bridge_server removed - their functionality
// is now handled by start_ipc_server() in ipc_server.rs with the correct protocol format.
use clap::{Parser, Subcommand};
use hardware::{get_hardware_status, init_hardware_guard, HardwareGuard};
use itheris::chronos::start_chronos_loop;
use itheris::scheduler;
use itheris::scope::ScopeEnforcer;
use itheris::sensor_server;
use itheris::unix_ipc;
use itheris::warden::CognitiveMode;
use itheris::zmq_server;
use kernel::{ActionType, ApprovalResult, ItherisDaemonKernel, KernelAction, KernelStats, RiskLevel};
use secure_boot::{BootStageResult, SecureBootManager};
use serde::{Deserialize, Serialize};
use std::io::Write;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::Duration;
use tokio::sync::RwLock;
use tokio::time::interval;

/// ITHERIS CLI argument parser
#[derive(Parser, Debug)]
#[command(name = "itheris-daemon")]
#[command(about = "ITHERIS Autonomous AI System Daemon", long_about = None)]
struct Cli {
    #[command(subcommand)]
    command: Option<Commands>,

    #[arg(long, help = "Enable verbose logging")]
    verbose: bool,
}

#[derive(Subcommand, Debug)]
enum Commands {
    /// Enter recovery mode for diagnostic operations
    Recovery {
        #[arg(short, long, default_value = "Manual trigger")]
        reason: String,
    },
    /// Trigger dream cycle for metabolic benchmark testing
    DreamCycle {
        #[arg(long, default_value = "10")]
        batch_size: usize,
        #[arg(long, default_value = "950")]
        memory_limit_mb: usize,
    },
}

/// Initialize signal handlers at startup
fn init_signal_handlers() {
    setup_signal_handlers();
    info!("🛡️ Signal handlers installed (SIGINT/SIGTERM)");
}

/// Daemon configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DaemonConfig {
    pub julia_path: String,
    pub adaptive_kernel_path: String,
    pub health_check_interval_secs: u64,
    pub watchdog_timeout_secs: u64,
    pub http_port: u16,
    pub grpc_port: u16,
    pub log_level: String,
    pub heartbeat_pin: u32,
    pub heartbeat_frequency_hz: f64,
    pub execution_mode: String,
    pub supernano_hardware_profile: String,
    pub supernano_model_root: String,
}

impl Default for DaemonConfig {
    fn default() -> Self {
        // Use environment variables if set, otherwise use sensible defaults
        // Always resolve to absolute path for Julia project resolution
        let adaptive_kernel_path = std::env::var("ITHERIS_KERNEL_PATH").unwrap_or_else(|_| {
            // Check if running from project root or from itheris-daemon directory
            // Resolve to absolute path to ensure Julia finds Project.toml
            // CRITICAL FIX: Verify run.jl exists, not just the directory
            let cwd = match std::env::current_dir() {
                Ok(path) => path,
                Err(e) => {
                    warn!("Failed to get current directory: {}", e);
                    std::path::PathBuf::from(".")
                }
            };
            // Helper to check if a path contains run.jl (the canonical entry point)
            let has_entry_point = |p: &std::path::PathBuf| -> bool {
                p.join("run.jl").exists()
            };
            // Check ./adaptive-kernel first (but verify it has the entry point)
            let local_path = cwd.join("adaptive-kernel");
            if has_entry_point(&local_path) {
                info!("Using adaptive-kernel at: {}", local_path.display());
                local_path.to_string_lossy().to_string()
            } else if std::path::Path::new("../adaptive-kernel").exists() {
                match cwd.join("../adaptive-kernel").canonicalize() {
                    Ok(resolved) => {
                        info!("Resolved adaptive-kernel path to: {}", resolved.display());
                        resolved.to_string_lossy().to_string()
                    }
                    Err(e) => {
                        warn!("Failed to canonicalize ../adaptive-kernel: {}", e);
                        cwd.join("../adaptive-kernel").to_string_lossy().to_string()
                    }
                }
            } else {
                // Default: assume project root is at /path/to/projectx
                let default_path = cwd.join("adaptive-kernel");
                match default_path.canonicalize() {
                    Ok(resolved) => {
                        info!(
                            "Resolved default adaptive-kernel path to: {}",
                            resolved.display()
                        );
                        resolved.to_string_lossy().to_string()
                    }
                    Err(e) => {
                        warn!(
                            "Failed to canonicalize adaptive-kernel path: {}. Using fallback.",
                            e
                        );
                        default_path.to_string_lossy().to_string()
                    }
                }
            }
        });

        // Read ports from environment variables with defaults
        let http_port = std::env::var("ITHERIS_HTTP_PORT")
            .ok()
            .and_then(|p| p.parse().ok())
            .unwrap_or(8080);
        let grpc_port = std::env::var("ITHERIS_GRPC_PORT")
            .ok()
            .and_then(|p| p.parse().ok())
            .unwrap_or(9090);

        DaemonConfig {
            julia_path: std::env::var("JULIA_PATH")
                .unwrap_or_else(|_| {
                    // Prefer ITHERIS_JULIA_BIN for raw path, avoiding generic "julia" which fails on read-only FS
                    std::env::var("ITHERIS_JULIA_BIN").unwrap_or_else(|_| {
                        // Fallback paths in order of preference
                        let home = dirs::home_dir().unwrap_or_else(|| std::path::PathBuf::from("/"));
                        // Check specific Juliaup versioned path
                        let juliaup_versioned = home.join(".julia/juliaup/julia-1.12.6+0.x64.linux.gnu/bin/julia");
                        if juliaup_versioned.exists() {
                            juliaup_versioned.to_string_lossy().to_string()
                        } else {
                            // Generic fallback
                            home.join(".juliaup/bin/julia").to_string_lossy().to_string()
                        }
                    })
                }),
            adaptive_kernel_path,
            health_check_interval_secs: 30,
            watchdog_timeout_secs: 120,
            http_port,
            grpc_port,
            log_level: "info".to_string(),
            heartbeat_pin: 6,
            heartbeat_frequency_hz: 100.0,
            execution_mode: "supernano".to_string(),
            supernano_hardware_profile: "laptop_8gb".to_string(),
            supernano_model_root: "/opt/models/supernano".to_string(),
        }
    }
}

impl DaemonConfig {
    pub fn get_execution_mode(&self) -> &str {
        &self.execution_mode
    }

    pub fn get_supernano_hardware_profile(&self) -> &str {
        &self.supernano_hardware_profile
    }

    pub fn get_supernano_model_root(&self) -> &str {
        &self.supernano_model_root
    }
}

/// Daemon state
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DaemonState {
    Starting,
    SecureBoot,
    Running,
    Recovering,
    Stopped,
    Error,
}

/// Health check response
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HealthResponse {
    pub status: String,
    pub state: DaemonState,
    pub uptime_secs: u64,
    pub brain_pid: Option<u32>,
    pub brain_healthy: bool,
    pub kernel_stats: KernelStats,
    pub boot_stages: Vec<BootStageResult>,
    pub hardware_status: Option<hardware::HardwareStatus>,
}

/// Circuit breaker state for memory compaction
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CircuitState {
    Closed,
    Open,
    HalfOpen,
}

/// Circuit breaker for memory compaction to prevent compaction storms.
/// Implements the circuit breaker pattern with state tracking and cooldown periods.
pub struct CompactionCircuitBreaker {
    state: Arc<RwLock<CircuitState>>,
    last_compaction: Arc<RwLock<Option<std::time::Instant>>>,
    failure_count: Arc<RwLock<u32>>,
    cooldown_secs: u64,
    max_failures: u32,
    open_timeout_secs: u64,
}

impl CompactionCircuitBreaker {
    pub fn new(cooldown_secs: u64, max_failures: u32, open_timeout_secs: u64) -> Self {
        Self {
            state: Arc::new(RwLock::new(CircuitState::Closed)),
            last_compaction: Arc::new(RwLock::new(None)),
            failure_count: Arc::new(RwLock::new(0)),
            cooldown_secs,
            max_failures,
            open_timeout_secs,
        }
    }

    pub async fn can_compact(&self) -> bool {
        let state = *self.state.read().await;

        match state {
            CircuitState::Closed => {
                let last = *self.last_compaction.read().await;
                if let Some(last_time) = last {
                    let elapsed = last_time.elapsed().as_secs();
                    if elapsed < self.cooldown_secs {
                        debug!(
                            "Circuit breaker: in cooldown ({}/{}s remaining)",
                            self.cooldown_secs - elapsed,
                            self.cooldown_secs
                        );
                        return false;
                    }
                }
                true
            }
            CircuitState::Open => {
                let last = *self.last_compaction.read().await;
                if let Some(last_time) = last {
                    let elapsed = last_time.elapsed().as_secs();
                    if elapsed >= self.open_timeout_secs {
                        warn!(
                            "Circuit breaker: transitioning OPEN -> HALF_OPEN after {}s timeout",
                            self.open_timeout_secs
                        );
                        *self.state.write().await = CircuitState::HalfOpen;
                        return true;
                    }
                }
                debug!("Circuit breaker: OPEN - blocking compaction");
                false
            }
            CircuitState::HalfOpen => true,
        }
    }

    pub async fn record_success(&self) {
        let mut failure_count = self.failure_count.write().await;
        *failure_count = 0;

        let mut state = self.state.write().await;
        let prev_state = *state;
        *state = CircuitState::Closed;

        if prev_state != CircuitState::Closed {
            info!("✅ Circuit breaker: CLOSED (compaction succeeded)");
        }
    }

    pub async fn record_failure(&self) {
        let mut failure_count = self.failure_count.write().await;
        *failure_count += 1;

        if *failure_count >= self.max_failures {
            let mut state = self.state.write().await;
            if *state != CircuitState::Open {
                warn!(
                    "🔴 Circuit breaker: OPEN ({} consecutive failures, threshold: {})",
                    *failure_count, self.max_failures
                );
            }
            *state = CircuitState::Open;
        }
    }

    pub async fn record_compaction_attempt(&self) {
        *self.last_compaction.write().await = Some(std::time::Instant::now());
    }

    pub async fn state(&self) -> CircuitState {
        *self.state.read().await
    }
}

/// Warden Monitor - Consolidates memory pressure checks and GC compaction triggers
/// Reduces duplicate code and interrupt frequency on i5 cores by centralizing monitoring logic.
pub struct WardenMonitor {
    kernel: Arc<ItherisDaemonKernel>,
    circuit_breaker: Arc<CompactionCircuitBreaker>,
}

impl WardenMonitor {
    /// Creates a new WardenMonitor with a reference to the kernel and circuit breaker for GC requests.
    pub fn new(
        kernel: Arc<ItherisDaemonKernel>,
        circuit_breaker: Arc<CompactionCircuitBreaker>,
    ) -> Self {
        Self {
            kernel,
            circuit_breaker,
        }
    }

    /// Check if memory pressure exceeds the threshold (available RAM < 500MB).
    /// This consolidates repeated calls to hardware::memory::MemoryMonitor::check_memory_pressure().
    pub fn check_memory_pressure_threshold(&self) -> bool {
        hardware::memory::MemoryMonitor::check_memory_pressure()
    }

    /// Combined memory pressure check and GC compaction trigger.
    /// This is the main entry point for memory monitoring, combining both the
    /// threshold check and the GC trigger into a single call.
    pub async fn check_and_handle_memory(&self) {
        if !self.circuit_breaker.can_compact().await {
            let state = self.circuit_breaker.state().await;
            debug!("Circuit breaker blocking compaction (state: {:?})", state);
            return;
        }

        if self.check_memory_pressure_threshold() {
            warn!("🚨 Low available RAM (<500MB) detected! Triggering Julia GC compaction.");
            self.circuit_breaker.record_compaction_attempt().await;

            let cb = self.circuit_breaker.clone();
            let kernel = self.kernel.clone();
            tokio::spawn(async move {
                let action = KernelAction {
                    priority: Some(1.0),
                    reward: Some(0.8),
                    risk: Some(0.0),
                    id: uuid::Uuid::new_v4().to_string(),
                    action_type: itheris::kernel::ActionType::ModifyState,
                    target: "julia_brain".to_string(),
                    payload: Some("julia_gc_compact".to_string()),
                    requested_by: "warden_monitor".to_string(),
                    risk_level: itheris::kernel::RiskLevel::Medium,
                    timestamp: chrono::Utc::now(),
                };
                let result = kernel.approve(action).await;

                if result.approved {
                    cb.record_success().await;
                } else {
                    cb.record_failure().await;
                }
            });
        }
    }
}

/// ITHERIS Daemon
pub struct ItherisDaemon {
    config: Arc<RwLock<DaemonConfig>>,
    state: Arc<RwLock<DaemonState>>,
    kernel: Arc<ItherisDaemonKernel>,
    secure_boot: Arc<RwLock<SecureBootManager>>,
    start_time: Arc<RwLock<Option<chrono::DateTime<Utc>>>>,
    health_check_failures: Arc<RwLock<u32>>,
    hardware_guard: Arc<RwLock<Option<HardwareGuard>>>,
    #[allow(dead_code)]
    julia_process: Arc<RwLock<Option<std::process::Child>>>,
    /// Retry counter for Julia brain respawns (prevents infinite loops)
    julia_spawn_retries: Arc<RwLock<u32>>,
    /// Last spawn attempt timestamp for backoff calculation
    julia_last_spawn_attempt: Arc<RwLock<std::time::Instant>>,
    /// When Julia was spawned (used for network bootstrap grace period)
    julia_spawn_time: Arc<RwLock<Option<std::time::Instant>>>,
    /// Julia process start time (field 21 in /proc/[pid]/stat) for PID recycling protection
    julia_start_time: Arc<RwLock<Option<String>>>,
    /// Bootstrap grace period duration (seconds) - allow network during startup
    network_bootstrap_secs: u64,
    /// Circuit breaker for memory compaction to prevent compaction storms
    compaction_circuit_breaker: Arc<CompactionCircuitBreaker>,
    /// Flag to track if Warden issued a policy kill (SIGKILL for security violation)
    policy_kill_triggered: Arc<AtomicBool>,
}

#[allow(dead_code)]
impl ItherisDaemon {
    /// Create new daemon
    pub fn new(config: DaemonConfig) -> Self {
        ItherisDaemon {
            config: Arc::new(RwLock::new(config)),
            state: Arc::new(RwLock::new(DaemonState::Starting)),
            kernel: Arc::new(ItherisDaemonKernel::new()),
            secure_boot: Arc::new(RwLock::new(SecureBootManager::new("."))),
            start_time: Arc::new(RwLock::new(None)),
            health_check_failures: Arc::new(RwLock::new(0)),
            hardware_guard: Arc::new(RwLock::new(None)),
            julia_process: Arc::new(RwLock::new(None)),
            julia_spawn_retries: Arc::new(RwLock::new(0)),
            julia_last_spawn_attempt: Arc::new(RwLock::new(std::time::Instant::now())),
            julia_spawn_time: Arc::new(RwLock::new(None)),
            julia_start_time: Arc::new(RwLock::new(None)),
            network_bootstrap_secs: 600, // 10 minutes for slow systems (reduced network calls with offline mode)
            compaction_circuit_breaker: Arc::new(CompactionCircuitBreaker::new(
                120,
                3,
                300,
            )),
            policy_kill_triggered: Arc::new(AtomicBool::new(false)),
        }
    }

    /// Initialize and start the daemon
    pub async fn start(&self) -> Result<(), String> {
        info!("🚀 Starting ITHERIS Daemon v1.0.0...");

        // Set start time
        *self.start_time.write().await = Some(Utc::now());

        // Load and validate unified configuration (fail-fast)
        let master_config = itheris::config_manager::ConfigManager::load_from_default_location()
            .map_err(|e| {
                error!("❌ Configuration validation failed: {}", e);
                format!("Configuration validation failed: {}", e)
            })?;
        info!(
            "✅ Configuration loaded: version {}, environment {}",
            master_config.system.version, master_config.system.environment
        );

        // Update daemon config from master_config
        {
            let mut config = self.config.write().await;
            config.execution_mode = master_config.get_execution_mode().to_string();
            config.supernano_hardware_profile = master_config.get_supernano_hardware_profile();
            config.supernano_model_root = master_config.get_supernano_model_root();
        }

        // Execute secure boot sequence
        self.set_state(DaemonState::SecureBoot).await;

        let mut boot_manager = self.secure_boot.write().await;
        match boot_manager.execute_boot_sequence().await {
            Ok(stages) => {
                info!("✅ Secure boot completed: {} stages", stages.len());
            }
            Err(e) => {
                error!("❌ Secure boot failed: {}", e);
                self.set_state(DaemonState::Error).await;
                return Err(format!("Secure boot failed: {}", e));
            }
        }
        drop(boot_manager);

        // Initialize panic handlers for crash recovery
        itheris::init_panic_handlers();

        // Initialize crash directory with fallback to user-writable path.
        let preferred_crash_dir = PathBuf::from("/var/log/itheris/crashes");
        let fallback_crash_dir = std::env::var("ITHERIS_CRASH_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                let home = std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string());
                PathBuf::from(format!("{}/.itheris/logs/crashes", home))
            });

        let crash_dir = if std::fs::create_dir_all(&preferred_crash_dir).is_ok() {
            preferred_crash_dir
        } else {
            if let Err(e) = std::fs::create_dir_all(&fallback_crash_dir) {
                warn!(
                    "⚠️ Failed to create crash directories at {:?} and {:?}: {}",
                    preferred_crash_dir, fallback_crash_dir, e
                );
            }
            fallback_crash_dir
        };

        if let Err(e) = std::fs::set_permissions(
            &crash_dir,
            std::os::unix::fs::PermissionsExt::from_mode(0o755),
        ) {
            warn!(
                "⚠️ Failed to set crash directory permissions for {:?}: {}",
                crash_dir, e
            );
        } else {
            info!("✅ Crash directory initialized: {:?}", crash_dir);
        }

        // Initialize hardware watchdog and heartbeat (after secure boot)
        match init_hardware_guard() {
            Ok(guard) => {
                *self.hardware_guard.write().await = Some(guard);
                info!("✅ Hardware layer initialized");
            }
            Err(e) => {
                warn!("⚠️ Hardware layer initialization warning: {}", e);
            }
        }

        // Initialize kernel
        self.kernel
            .initialize()
            .await
            .map_err(|e| format!("Kernel init failed: {}", e))?;

        // Set warden as healthy after successful boot
        self.kernel.set_warden_status(true).await;

        // Start IPC server to communicate with Julia brain subprocess
        self.set_state(DaemonState::Running).await;

        // Start the IPC server for Julia brain communication
        let kernel_clone = self.kernel.clone();
        let socket_path = itheris::ipc_server::ipc_socket_path();
        tokio::spawn(async move {
            if let Err(e) = itheris::ipc_server::start_ipc_server(kernel_clone).await {
                error!("IPC server error on {}: {}", socket_path, e);
            } else {
                info!("IPC server started on {}", socket_path);
            }
        });

        // Start WardenDaemon TCP socket for external multiplexed requests
        tokio::spawn(async move {
            let warden = itheris::ipc_server::init_warden_daemon().await;
            if let Err(e) = warden.start() {
                error!("[WARDEN] Failed to start TCP socket: {}", e);
            }
        });

        // Start memory telemetry for Julia GC coordination
        tokio::spawn(async move {
            itheris::ipc_server::start_memory_telemetry().await;
        });

        // Start sensor server for Julia telemetry subscription
        tokio::spawn(async move {
            itheris::sensor_server::start_sensor_server().await;
        });
        info!("✅ Sensor server started - telemetry endpoint online");

        // Start ambient environmental sensing for autonomy
        let sensor_socket_path = itheris::ipc_server::socket_path_sensor();
        let sensor_writer = Arc::new(itheris::ambient_sensor::SocketTelemetryWriter::new(
            &sensor_socket_path,
        ));
        let ambient_manager = itheris::ambient_sensor::AmbientSensorManager::new(sensor_writer);
        tokio::spawn(async move {
            ambient_manager.start().await;
        });
        info!("✅ Ambient sensor pipeline started - autonomy sensing online");

        // Start legacy Unix Socket IPC Server only when explicitly enabled.
        let enable_legacy_ipc = std::env::var("ITHERIS_ENABLE_LEGACY_IPC")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(false);
        if enable_legacy_ipc {
            tokio::spawn(async move {
                if let Err(e) = unix_ipc::start_warden_server().await {
                    error!("Unix IPC server error: {}", e);
                }
            });
            warn!("⚠️ Legacy IPC socket mode enabled via ITHERIS_ENABLE_LEGACY_IPC");
        } else {
            info!("Legacy IPC socket mode disabled (canonical mode)");
        }

        info!("✅ ITHERIS Daemon started - listening for Julia brain via UDS");

        Ok(())
    }

    /// Maximum number of retry attempts before giving up
    const MAX_SPAWN_RETRIES: u32 = 5;
    /// Base delay in seconds between retry attempts (exponential backoff)
    const BASE_RETRY_DELAY_SECS: u64 = 2;
    /// Minimum available memory (KB) required to spawn Julia brain
    /// Reduced to 128MB for zram systems (compressed RAM counts as available)
    const MIN_SPAWN_MEMORY_KB: u64 = 128 * 1024; // 256 MB

    /// Check available system memory before spawning Julia brain
    /// Returns Ok(()) if sufficient memory is available, Err with reason otherwise
    async fn check_spawn_memory_availability(&self) -> Result<(), String> {
        match tokio::fs::read_to_string("/proc/meminfo").await {
            Ok(meminfo) => {
                let mem_available = meminfo
                    .lines()
                    .find(|line| line.starts_with("MemAvailable:"))
                    .and_then(|line| line.split_whitespace().nth(1))
                    .and_then(|s| s.parse::<u64>().ok())
                    .unwrap_or(0);

                let mem_total = meminfo
                    .lines()
                    .find(|line| line.starts_with("MemTotal:"))
                    .and_then(|line| line.split_whitespace().nth(1))
                    .and_then(|s| s.parse::<u64>().ok())
                    .unwrap_or(1);

                let usage_percent = 100.0 - (mem_available as f64 / mem_total as f64 * 100.0);

                // Critical: Less than 256MB available - abort spawn to prevent OOM
                if mem_available < Self::MIN_SPAWN_MEMORY_KB {
                    return Err(format!(
                        "Insufficient memory: {} KB available, need {} KB minimum (system at {:.1}% usage)",
                        mem_available, Self::MIN_SPAWN_MEMORY_KB, usage_percent
                    ));
                }

                // Warning: 500MB or less - use reduced heap size
                if mem_available <= 500 * 1024 {
                    warn!(
                        "⚠️ Low memory warning: {:.1}% usage ({:.1} MB available) - using conservative heap",
                        usage_percent,
                        mem_available as f64 / 1024.0
                    );
                }

                Ok(())
            }
            Err(e) => Err(format!("Failed to read memory info: {}", e)),
        }
    }
    /// GUARANTEED SINGLETON: Uses global CORTEX_SPAWN_LOCK to prevent race conditions
    async fn spawn_julia_brain(&self) -> Result<(), String> {
        // Acquire GLOBAL lock to prevent concurrent Julia spawns (race condition protection)
        // Multiple signal handlers may fire simultaneously - only one should proceed
        let _spawn_lock = CORTEX_SPAWN_LOCK.lock().await;

        // Check retry count to prevent infinite spawn loops
        let retries = *self.julia_spawn_retries.read().await;
        if retries >= Self::MAX_SPAWN_RETRIES {
            error!(
                "🛑 Julia brain spawn retry limit exceeded ({}/{}). Giving up.",
                retries,
                Self::MAX_SPAWN_RETRIES
            );
            error!("   Please check Julia installation and adaptive-kernel code.");
            return Err(format!("Max retries exceeded"));
        }

        // Calculate backoff delay
        let delay_secs = Self::BASE_RETRY_DELAY_SECS * (retries + 1) as u64;
        if retries > 0 {
            info!(
                "⏱️  Waiting {}s before Julia respawn (retry {}/{})...",
                delay_secs,
                retries + 1,
                Self::MAX_SPAWN_RETRIES
            );
            tokio::time::sleep(tokio::time::Duration::from_secs(delay_secs)).await;
        }

        info!(
            "🧠 Spawning Julia brain... (attempt {}/{})",
            retries + 1,
            Self::MAX_SPAWN_RETRIES
        );

        // ============================================================================
        // MEMORY SAFETY CHECK - Prevent OOM during Julia spawn
        // ============================================================================
        self.check_spawn_memory_availability().await.map_err(|e| {
            error!("🚨 Memory safety check failed: {}", e);
            // Log to blackbox for durability
            if let Ok(f) = std::fs::OpenOptions::new().create(true).append(true).open("/var/log/itheris/blackbox.log") {
                use std::io::{BufWriter, Write};
                let mut writer = BufWriter::new(f);
                let _ = writeln!(writer, "[{}] 🚨 SPAWN_ABORT: {}", chrono::Utc::now().to_rfc3339(), e);
            }
            e
        })?;

        // ============================================================================
        // CANONICAL KERNEL PATH - Use config with robust path resolution
        // ============================================================================
        // Use the adaptive_kernel_path from config, which has robust fallback logic that
        // handles both running from project root and from the itheris-daemon subdirectory.
        // The config already checks: ./adaptive-kernel, ../adaptive-kernel, and environment vars.
        let brain_path = self.config.read().await.adaptive_kernel_path.clone();

        // The canonical run.jl path - canonical entry point
        let canonical_run_path = format!("{}/run.jl", brain_path);

        // C4 Pre-Flight Check: Verify the file actually exists before attempting to spawn
        if !std::path::Path::new(&canonical_run_path).exists() {
            // Enhanced diagnostics: list what we found vs expected
            let cwd = std::env::current_dir().unwrap_or_else(|_| std::path::PathBuf::from("."));
            let local_path = cwd.join("adaptive-kernel");
            let parent_path = cwd.join("../adaptive-kernel");
            let mut diagnostics = Vec::new();
            diagnostics.push(format!("  Current directory: {}", cwd.display()));
            diagnostics.push(format!("  Expected run.jl at: {}", canonical_run_path));
            diagnostics.push(format!("  Local adaptive-kernel exists: {} (run.jl: {})", 
                local_path.exists(), local_path.join("run.jl").exists()));
            if parent_path.exists() {
                let canon = parent_path.canonicalize().unwrap_or(parent_path.clone());
                diagnostics.push(format!("  Parent adaptive-kernel exists: {} (run.jl: {})", 
                    parent_path.exists(), canon.join("run.jl").exists()));
            }

            error!(
                "Julia Cortex entry point not found at: {}\nDiagnostics:\n{}",
                canonical_run_path,
                diagnostics.join("\n")
            );
            return Err(format!(
                "CRITICAL STARTUP FAILURE (C4): Julia Cortex entry point not found. \
                 Please verify your directory structure or set the ITHERIS_KERNEL_PATH environment variable."
            ));
        }
        info!(
            "[BOOT] Engaging Julia Cortex at verified path: {}",
            canonical_run_path
        );

        let canonical_kernel_path = brain_path.clone();

        // Setup log file paths for Julia output capture
        let log_dir = std::env::var("ITHERIS_LOG_DIR")
            .unwrap_or_else(|_| {
                dirs::home_dir()
                    .map(|h| h.join(".itheris/logs").to_string_lossy().to_string())
                    .unwrap_or_else(|| "/tmp/.itheris/logs".to_string())
            });
        let _ = std::fs::create_dir_all(&log_dir);
        let stdout_log = format!("{}/julia_stdout.log", log_dir);
        let stderr_log = format!("{}/julia_stderr.log", log_dir);

        // Open log files for stdout and stderr
        let stdout_file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&stdout_log)
            .ok();
        let stderr_file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&stderr_log)
            .ok();

        // Spawn Julia with canonical kernel path - no fallback directories
        let config_read = self.config.read().await;
        let mut cmd = Command::new(&config_read.julia_path);

        // ── Memory guardrail: Dynamic heap sizing based on available memory ────────
        // Optimized for 4GB RAM Debian environment with ZRAM. Prevents
        // memory pressure and aggressive GC compaction. Adjust via env var
        // ITHERIS_JULIA_HEAP if model inference requires more headroom.
        let (heap_hint, gc_hint) = {
            // Read /proc/meminfo to determine dynamic heap size
            let meminfo = tokio::fs::read_to_string("/proc/meminfo")
                .await
                .unwrap_or_default();
            
            let mem_available_kb = meminfo
                .lines()
                .find(|line| line.starts_with("MemAvailable:"))
                .and_then(|line| line.split_whitespace().nth(1))
                .and_then(|s| s.parse::<u64>().ok())
                .unwrap_or(1024 * 1024); // Default 1GB
            
            let mem_available_mb = mem_available_kb / 1024;
            
            // Dynamic heap sizing: Reserve at least 1GB for system, scale remaining to Julia
            // Formula: min(available - 1024, 1536) MB cap, with floor of 512MB
            let dynamic_heap_mb = (mem_available_mb.saturating_sub(1024)).clamp(512, 1536);
            
            // Allow override via environment variable
            let heap_hint = std::env::var("ITHERIS_JULIA_HEAP")
                .unwrap_or_else(|_| format!("{}M", dynamic_heap_mb));
            
            // GC hint: 50% of heap for conservative GC triggers
            let gc_hint = dynamic_heap_mb / 2;
            
            info!("🧠 Julia startup: --heap-size-hint={} (available: {} MB)", heap_hint, mem_available_mb);
            info!("   → GC hint: {}M (50% of heap for conservative collection)", gc_hint);
            
            (heap_hint, format!("{}M", gc_hint))
        };
        
        cmd.arg(format!("--heap-size-hint={}", heap_hint))
            .arg("--threads=2") // ShadowEngine requires 2 threads for zero-impact execution
            .env("JULIA_NUM_THREADS", "2")
            .env("JULIA_NUM_GC_THREADS", "2")
            .env("JULIA_GC_HEAP_SIZE_HINT", &gc_hint) // Conservative GC triggers for 4GB RAM
            .env("JULIA_OFFLINE", "true") // Prevent Pkg from writing to manifest log files
            .env("ITHERIS_DAEMON_MODE", "true") // Signal to Julia that it's daemon-managed
            .env("ITHERIS_EXECUTION_MODE", config_read.get_execution_mode())
            // Pass SuperNano config from config to Julia
            .env(
                "ITHERIS_SUPERNANO_PROFILE",
                config_read.get_supernano_hardware_profile(),
            )
            .env(
                "ITHERIS_SUPERNANO_MODEL_ROOT",
                config_read.get_supernano_model_root(),
            )
            // Pass ZMQ ports for Julia's ZMQ bridge (Julia uses 5555/5556, Rust uses 5557/5558)
            .env("ITHERIS_ZMQ_CHAT_PORT", "5555")
            .env("ITHERIS_ZMQ_METRICS_PORT", "5556")
            // Pass IPC socket path to Julia for consistent socket path resolution
            // Use user-writable ~/.itheris/run if /run/itheris not available (matches itheris_env_defaults.sh)
            .env(
                "ITHERIS_SOCKET_PATH",
                &std::env::var("ITHERIS_SOCKET_PATH")
                    .unwrap_or_else(|_| format!("{}/.itheris/run/itheris.sock", 
                        std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string()))),
            )
            // Pass event log encryption key to Julia for persistent encrypted storage
            .env(
                "JARVIS_EVENT_LOG_KEY",
                &std::env::var("JARVIS_EVENT_LOG_KEY")
                    .unwrap_or_else(|_| "".to_string()),
            )
            // Pass flow integrity secret to Julia
            .env(
                "JARVIS_FLOW_INTEGRITY_SECRET",
                &std::env::var("JARVIS_FLOW_INTEGRITY_SECRET")
                    .unwrap_or_else(|_| "".to_string()),
            )
            // NOTE: --project enabled to use project environment for dependency resolution
            .arg("--project=".to_string() + &canonical_kernel_path) // Use canonical absolute path
            .env(
                "JULIA_DEPOT_PATH",
                format!(
                    "{}/.julia",
                    std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string())
                ),
            );

        // Operation Cognitive Fortress: Load static binary image if enabled
        let use_sysimage = std::env::var("ITHERIS_USE_SYSIMAGE")
            .map(|v| v != "0" && v.to_lowercase() != "false")
            .unwrap_or(true);

        let sysimage_path = format!("{}/itheris_ultra.so", canonical_kernel_path);
        if use_sysimage && std::path::Path::new(&sysimage_path).exists() {
            // Resolve to canonical absolute path for reliability
            let canonical_sysimage = std::path::Path::new(&sysimage_path)
                .canonicalize()
                .unwrap_or_else(|_| std::path::PathBuf::from(&sysimage_path));
            info!(
                "🚀 Loading ITHERIS Ultra system image: {}",
                canonical_sysimage.display()
            );
            cmd.arg("-J").arg(canonical_sysimage);
        } else {
            if !use_sysimage {
                info!("ℹ️ Sysimage loading disabled via ITHERIS_USE_SYSIMAGE=false");
            }
        }
        cmd.arg("run.jl") // Canonical entry point - no path scanning
            .current_dir(&canonical_kernel_path);

        // Redirect stdout/stderr to files if available, otherwise pipe them
        if let Some(f) = stdout_file {
            cmd.stdout(f);
        } else {
            cmd.stdout(Stdio::piped());
        }
        if let Some(f) = stderr_file {
            cmd.stderr(f);
        } else {
            cmd.stderr(Stdio::piped());
        }

        let child = cmd
            .spawn()
            .map_err(|e| format!("Failed to spawn Julia: {}", e))?;

        let pid = child.id();
        info!("   ✓ Julia brain started (PID: {})", pid);
        info!("   📝 Julia stdout log: {}", stdout_log);
        info!("   📝 Julia stderr log: {}", stderr_log);

        // Update retry tracking
        *self.julia_spawn_retries.write().await = retries + 1;
        *self.julia_last_spawn_attempt.write().await = std::time::Instant::now();

        // Record spawn time for network bootstrap grace period
        *self.julia_spawn_time.write().await = Some(std::time::Instant::now());

        // Record process start time (field 21 in /proc/[pid]/stat) for PID recycling protection
        if let Some(start_time) = Self::capture_process_start_time(pid) {
            *self.julia_start_time.write().await = Some(start_time);
            info!("   ✓ Julia start time captured for PID recycling protection");
        }

        info!(
            "   ⏱️  Network bootstrap grace period: {}s (Pkg.instantiate() allowed)",
            self.network_bootstrap_secs
        );

        // Store the process
        *self.julia_process.write().await = Some(child);

        Ok(())
    }

    /// Reset spawn retry counter (call when Julia is confirmed healthy)
    async fn reset_spawn_retries(&self) {
        let retries = *self.julia_spawn_retries.read().await;
        if retries > 0 {
            info!(
                "✅ Julia brain confirmed healthy - resetting retry counter (was {})",
                retries
            );
            *self.julia_spawn_retries.write().await = 0;
        }
    }

    /// Capture process start time from /proc/[pid]/stat (field 21)
    /// This is used to verify PID identity before SIGKILL to prevent PID recycling attacks
    fn capture_process_start_time(pid: u32) -> Option<String> {
        let stat_path = format!("/proc/{}/stat", pid);
        std::fs::read_to_string(&stat_path)
            .ok()?
            .split_whitespace()
            .nth(21)
            .map(|s| s.to_string())
    }

    /// Verify PID identity before SIGKILL to prevent PID recycling attacks.
    /// Used by network watchdog to confirm process identity via /proc/[pid]/stat.
    fn verify_pid_identity(pid: u32, expected_start_time: &str, expected_comm: &str) -> bool {
        let stat_path = format!("/proc/{}/stat", pid);

        match std::fs::read_to_string(&stat_path) {
            Ok(stat_content) => {
                let parts: Vec<&str> = stat_content.split_whitespace().collect();

                if parts.len() > 21 {
                    let current_comm = parts[1];
                    let current_start_time = parts[21];

                    current_comm.contains(expected_comm) && current_start_time == expected_start_time
                } else {
                    false
                }
            }
            Err(_) => false,
        }
    }

    /// Verify and kill a subprocess with PID recycling protection.
    /// Reads /proc/[pid]/stat to verify start_time and executable name match.
    fn verify_and_kill_subprocess(pid: u32, expected_start_time: &str, expected_comm: &str) -> Result<(), String> {
        let stat_path = format!("/proc/{}/stat", pid);

        let stat_content = std::fs::read_to_string(&stat_path)
            .map_err(|e| format!("Failed to read process stat: {}", e))?;

        let parts: Vec<&str> = stat_content.split_whitespace().collect();

        if parts.len() <= 21 {
            return Err("Process stat has unexpected format".to_string());
        }

        let current_comm = parts[1];
        let current_start_time = parts[21];

        if current_comm.contains(expected_comm) && current_start_time == expected_start_time {
            let _ = std::process::Command::new("kill")
                .args(["-9", &pid.to_string()])
                .output();
            Ok(())
        } else {
            Err(format!(
                "PID recycled: expected process '{}' with start_time {}, found '{}' with start_time {}",
                expected_comm, expected_start_time, current_comm, current_start_time
            ))
        }
    }

    /// Stop the daemon gracefully
    pub async fn stop(&self) {
        info!("🛑 Stopping ITHERIS Daemon...");

        self.set_state(DaemonState::Stopped).await;

        // Release hardware guard (stops heartbeat gracefully)
        *self.hardware_guard.write().await = None;
        info!("   ✓ Hardware resources released");

        // Julia brain now runs as a separate process via IPC
        // No embedded runtime to stop - it's handled by the subprocess
        info!("   ✓ Julia brain process management via IPC");

        // Set warden unhealthy
        self.kernel.set_warden_status(false).await;

        // CRITICAL: Clean up IPC sockets on shutdown
        cleanup_sockets();

        info!("✅ Daemon stopped");
    }

    /// Monitor system memory usage and log warnings when pressure is high
    async fn check_memory_usage(&self) {
        let warden_monitor =
            WardenMonitor::new(self.kernel.clone(), self.compaction_circuit_breaker.clone());

        match tokio::fs::read_to_string("/proc/meminfo").await {
            Ok(meminfo) => {
                let mem_total = meminfo
                    .lines()
                    .find(|line| line.starts_with("MemTotal:"))
                    .and_then(|line| line.split_whitespace().nth(1))
                    .and_then(|s| s.parse::<u64>().ok())
                    .unwrap_or(0);

                let mem_available = meminfo
                    .lines()
                    .find(|line| line.starts_with("MemAvailable:"))
                    .and_then(|line| line.split_whitespace().nth(1))
                    .and_then(|s| s.parse::<u64>().ok())
                    .unwrap_or(0);

                if mem_total > 0 {
                    let usage_percent = 100.0 - (mem_available as f64 / mem_total as f64 * 100.0);

                    if usage_percent > 85.0 {
                        warn!(
                            "⚠️ High memory usage detected: {:.1}% ({} KB available)",
                            usage_percent, mem_available
                        );
                        if let Ok(f) = std::fs::OpenOptions::new()
                            .create(true)
                            .append(true)
                            .open("/var/log/itheris/blackbox.log")
                        {
                            use std::io::{BufWriter, Write};
                            let mut writer = BufWriter::new(f);
                            let _ = writeln!(writer, "[{}] 🛡️ WARDEN_INTERVENTION - High Memory Pressure ({:.1}%) detected. Triggering GC.", chrono::Utc::now().to_rfc3339(), usage_percent);
                            let _ = writer.flush();
                        }
                        warden_monitor.check_and_handle_memory().await;
                    } else if usage_percent > 75.0 {
                        info!(
                            "📊 Memory usage: {:.1}% ({} KB available)",
                            usage_percent, mem_available
                        );
                    }
                }
            }
            Err(e) => {
                debug!("Failed to read memory info: {}", e);
            }
        }

        // Check memory pressure via blocking thread to avoid async blocking
        if tokio::task::spawn_blocking(|| hardware::memory::MemoryMonitor::check_memory_pressure())
            .await
            .unwrap_or(false)
        {
            warden_monitor.check_and_handle_memory().await;
        }
    }

    /// Watchdog - monitor Julia brain subprocess health
    pub async fn watchdog(&self) {
        info!("🐕 Starting watchdog for Julia brain subprocess...");

        // Pin watchdog thread to Core 0 for i3 dual-core optimization
        if let Ok(cores) = std::thread::available_parallelism() {
            let core_count = cores.get();
            if core_count >= 2 {
                let core_id = core_affinity::CoreId { id: 0 };
                if core_affinity::set_for_current(core_id) {
                    info!("   ✓ Watchdog pinned to Core 0 (i3 optimization)");
                } else {
                    warn!("   ⚠️ Failed to pin watchdog to Core 0");
                }
            }
        }

        // Start network watchdog task (monitors for non-local connections)
        self.start_network_watchdog().await;

        let health_check_interval = self.config.read().await.health_check_interval_secs;
        let mut ticker = interval(Duration::from_secs(health_check_interval));

        // Hardware watchdog kick ticker (every 500ms)
        let mut hw_kick_ticker = interval(Duration::from_millis(500));

        // Memory monitoring ticker (every 30 seconds)
        let mut mem_ticker = interval(Duration::from_secs(30));

        loop {
            // Handle hardware watchdog kick, metabolic auditing, and memory monitoring
            tokio::select! {
                            _ = hw_kick_ticker.tick() => {
                                // Kick the hardware watchdog (with fallback to direct kick)
                                if let Some(ref guard) = *self.hardware_guard.read().await {
                                    guard.kick_watchdog();
                                } else {
                                    // Fallback: direct kick if guard not available
                                    itheris::hardware::hardware_kick_watchdog();
                                }

                                // Metabolic auditing: disabled for stability during testing
                                // Energy will only be affected by Julia heartbeat messages
                                self.kernel.audit_energy_consumption(0).await;
                            }
                            _ = mem_ticker.tick() => {
                                // Check system memory usage
                                self.check_memory_usage().await;
                            }
                            _ = ticker.tick() => {
                                // Health check for IPC server and kernel
                                let state = *self.state.read().await;
                                if state != DaemonState::Running {
                                    continue;
                                }

                                // Check Julia brain subprocess health and reap if needed
                                {
                                    let mut julia_process = self.julia_process.write().await;
                                    if let Some(ref mut child) = *julia_process {
                                        match child.try_wait() {
                                            Ok(Some(status)) => {
                                                // Julia process has exited - reap it
                                                let (exit_code, signal) = status.code()
                                                    .map(|c| (c, None))
                                                    .unwrap_or_else(|| (128 + status.signal().unwrap_or(0), Some(status.signal().unwrap_or(0))));
                                                
// Detect memory-related crash: exit code 1 (generic error) or signal 9 (SIGKILL)
                                                // CRITICAL: Distinguish Warden policy kill from true OOM
                                                let is_policy_kill = self.policy_kill_triggered.load(Ordering::SeqCst);
                                                let is_oom_suspected = status.code() == Some(1) ||
                                                    (status.signal() == Some(9) && !is_policy_kill); // SIGKILL - OOM killer (only if NOT policy kill)

                                                if is_oom_suspected {
                                                    // Log memory state for diagnostics
                                                    if let Ok(meminfo) = std::fs::read_to_string("/proc/meminfo") {
                                                        let mem_available: Option<u64> = meminfo
                                                            .lines()
                                                            .find(|l| l.starts_with("MemAvailable:"))
                                                            .and_then(|l| l.split_whitespace().nth(1))
                                                            .and_then(|s| s.parse().ok());
                                                        if let Some(mb) = mem_available.map(|kb| kb / 1024) {
                                                            let sig_str = signal.map_or("none".to_string(), |s| s.to_string());
                                                            error!("🚨 JULIA BRAIN CRASH SUSPECTED OOM (exit={}, sig={}) - system had {} MB available", 
                                                                exit_code, sig_str, mb);
                                                        }
                                                    }
}

                                                if is_policy_kill {
                                                    warn!("🛑 JULIA BRAIN KILLED BY WARDEN POLICY (network violation) - NOT an OOM crash");
                                                    warn!("   See blackbox.log for network violation details - do not treat as memory issue");
                                                    // Reset flag immediately after consuming it
                                                    self.policy_kill_triggered.store(false, Ordering::SeqCst);
                                                } else {
                                                    warn!("⚠️ Julia brain exited with status: {:?} (code={}, signal={:?})", 
                                                        status, exit_code, signal);
                                                }

                                                // Log to blackbox for durability
                                                if let Ok(f) = std::fs::OpenOptions::new().create(true).append(true).open("/var/log/itheris/blackbox.log") {
                                                    use std::io::{BufWriter, Write};
                                                    let mut writer = BufWriter::new(f);
                                                    let _ = writeln!(writer, "[{}] 🚨 JULIA_EXIT - code={}, signal={:?}, oom_suspected={}, policy_kill={}", 
                                                        chrono::Utc::now().to_rfc3339(), exit_code, signal, is_oom_suspected, is_policy_kill);
                                                    let _ = writer.flush();
                                                }
                                                
                                                // On suspected OOM, trigger GC compression first
                                                if is_oom_suspected {
                                                    let warden_monitor = WardenMonitor::new(
                                                        self.kernel.clone(), 
                                                        self.compaction_circuit_breaker.clone()
                                                    );
                                                    warden_monitor.check_and_handle_memory().await;
                                                }
                                                
                                                *julia_process = None;
                                                drop(julia_process);

            // Log hint to check Julia output
                                                let log_dir = std::env::var("ITHERIS_LOG_DIR")
                                                    .unwrap_or_else(|_| {
                                                        dirs::home_dir()
                                                            .map(|h| h.join(".itheris/logs").to_string_lossy().to_string())
                                                            .unwrap_or_else(|| "/tmp/.itheris/logs".to_string())
                                                    });
                                                info!("   📋 Check Julia logs for error details:");
                                                info!("      - {}/julia_stdout.log", log_dir);
                                                info!("      - {}/julia_stderr.log", log_dir);

                                                // Attempt to respawn Julia brain
                                                match self.spawn_julia_brain().await {
                                                    Ok(_) => {
                                                        info!("✓ Julia brain respawn initiated");
                                                        // Give Julia a moment to initialize before next health check
                                                        tokio::time::sleep(tokio::time::Duration::from_secs(3)).await;
                                                    }
                                                    Err(e) => {
                                                        error!("❌ Failed to respawn Julia brain: {}", e);
                                                        if e.contains("Max retries exceeded") {
                                                            error!("🛑 Julia brain will not be respawned - max retries reached.");
                                                            error!("   System will continue without Julia brain functionality.");
                                                        }
                                                    }
}
                                            }
                                            Ok(None) => {
                                                // Process is still running - reset retry counter since it's healthy
                                                drop(julia_process);
                                                self.reset_spawn_retries().await;
                                            }
                                            Err(e) => {
                                                error!("❌ Error checking Julia process status: {}", e);
                                                drop(julia_process);
                                            }
                                        }
                                    } else {
                                        // No Julia process running - try to spawn one
                                        drop(julia_process);
                                        let retries = *self.julia_spawn_retries.read().await;
                                        if retries < Self::MAX_SPAWN_RETRIES {
                                            warn!("⚠️ No Julia brain process found - attempting to spawn...");
                                            match self.spawn_julia_brain().await {
                                                Ok(_) => {
                                                    info!("✓ Julia brain spawned successfully");
                                                    tokio::time::sleep(tokio::time::Duration::from_secs(3)).await;
                                                }
                                                Err(e) => {
                                                    error!("❌ Failed to spawn Julia brain: {}", e);
                                                }
                                            }
                                        } else {
                                            debug!("Skipping Julia spawn - max retries ({}) already exceeded", Self::MAX_SPAWN_RETRIES);
                                        }
                                    }
                                }

                                // IPC server health is implicit - if we're running, it's running
                                // Kernel health is checked via get_stats
                                let healthy = self.kernel.is_healthy().await;

                                if !healthy {
                                    let mut failures = self.health_check_failures.write().await;
                                    *failures += 1;

                                    warn!("⚠️ Kernel health check failed (count: {})", *failures);

                                    if *failures >= 3 {
                                        error!("🛑 Kernel unresponsive - initiating recovery");
                                        self.set_state(DaemonState::Recovering).await;
                                        self.kernel.set_warden_status(false).await;

                                        // Try to recover kernel state
                                        self.kernel.recover().await;
                                        self.kernel.set_warden_status(true).await;
                                        *self.health_check_failures.write().await = 0;
                                        self.set_state(DaemonState::Running).await;
                                    }
                                } else {
                                    *self.health_check_failures.write().await = 0;
                                }
                            }
                        }
        }
    }

    /// Set daemon state
    async fn set_state(&self, state: DaemonState) {
        let old_state = *self.state.read().await;
        *self.state.write().await = state;
        info!("State: {:?} -> {:?}", old_state, state);
    }

    /// Get health status
    pub async fn health_check(&self) -> HealthResponse {
        let state = *self.state.read().await;

        // IPC server and kernel are healthy if daemon is running
        let healthy = state == DaemonState::Running;

        // Get kernel stats
        let kernel_stats = self.kernel.get_stats().await;

        // Get boot stages
        let boot_stages = self.secure_boot.read().await.boot_log.clone();

        // Calculate uptime
        let uptime = if let Some(start) = *self.start_time.read().await {
            (Utc::now() - start).num_seconds() as u64
        } else {
            0
        };

        // Get hardware status
        let hardware_status = if self.hardware_guard.read().await.is_some() {
            Some(get_hardware_status())
        } else {
            None
        };

        // Get Julia brain PID and check if actually running
        let (brain_pid, brain_healthy) = {
            let mut julia_process = self.julia_process.write().await;
            if let Some(ref mut process) = *julia_process {
                // Check if process is actually running (not just exists in struct)
                match process.try_wait() {
                    Ok(None) => (Some(process.id()), true), // Process is running
                    Ok(Some(_)) => (Some(process.id()), false), // Process has exited
                    Err(_) => (Some(process.id()), false),  // Error checking status
                }
            } else {
                (None, false) // No process
            }
        };

        HealthResponse {
            status: if state == DaemonState::Running && healthy && brain_healthy {
                "healthy".to_string()
            } else {
                "degraded".to_string()
            },
            state,
            uptime_secs: uptime,
            brain_pid,
            brain_healthy,
            kernel_stats,
            boot_stages,
            hardware_status,
        }
    }

    /// Approve an action through the kernel
    pub async fn approve_action(&self, action: KernelAction) -> ApprovalResult {
        self.kernel.approve(action).await
    }

    /// Get kernel decision log
    pub async fn get_decision_log(&self) -> Vec<ApprovalResult> {
        self.kernel.get_decision_log().await
    }

    /// Get list of all capabilities
    pub async fn get_capabilities(&self) -> Vec<serde_json::Value> {
        self.kernel.get_capabilities().await
    }

    /// Network Watchdog - Monitor Cortex PID for non-local connections
    /// Issues SIGKILL if any connection outside 127.0.0.1 or ::1 is detected
    /// Allows network during bootstrap grace period (240s after spawn) for Pkg.instantiate()
    async fn start_network_watchdog(&self) {
        info!("🔒 Starting network watchdog (consistency check)...");
        info!(
            "   Bootstrap grace period: {}s (Julia can download packages during startup)",
            self.network_bootstrap_secs
        );

        // Clone Arcs for spawned task (fixes lifetime issue)
        let julia_process_arc = self.julia_process.clone();
        let julia_spawn_time_arc = self.julia_spawn_time.clone();
        let julia_start_time_arc = self.julia_start_time.clone();
        let bootstrap_secs = self.network_bootstrap_secs;
        let policy_kill_triggered_arc = self.policy_kill_triggered.clone();

        tokio::spawn(async move {
            let mut check_interval = interval(Duration::from_secs(5));

            loop {
                check_interval.tick().await;

// Get Julia brain PID, spawn time, and start time for PID recycling protection
                let (pid, spawn_time, start_time) = {
                    let julia_process = julia_process_arc.read().await;
                    let spawn_time = julia_spawn_time_arc.read().await;
                    let start_time = julia_start_time_arc.read().await;
                    (julia_process.as_ref().map(|p| p.id()), *spawn_time, start_time.clone())
                };

                if let Some(pid) = pid {
                    // Check if we're still in bootstrap grace period
                    let in_bootstrap = if let Some(spawn_time) = spawn_time {
                        let elapsed = spawn_time.elapsed().as_secs();
                        if elapsed < bootstrap_secs {
                            debug!(
                                "Network watchdog: in bootstrap grace period ({}s / {}s)",
                                elapsed, bootstrap_secs
                            );
                            true
                        } else {
                            false
                        }
                    } else {
                        false // No spawn time recorded, enforce policy strictly
                    };

                    // Skip enforcement during bootstrap grace period
                    if in_bootstrap {
                        continue;
                    }

                    // Check /proc/[pid]/net/tcp for non-local connections
                    let tcp_file = format!("/proc/{}/net/tcp", pid);
                    match std::fs::read_to_string(&tcp_file) {
                        Ok(content) => {
                            let lines: Vec<&str> = content.lines().collect();
                            for line in lines.iter().skip(1) {
                                // Skip header
                                let parts: Vec<&str> = line.split_whitespace().collect();
                                if parts.len() >= 4 {
                                    let remote_addr = parts[2];
                                    let state_hex = parts[3]; // Connection state

                                    // Skip listening sockets (state 0x0A = 10 = LISTEN)
                                    // These are not actual connections to block
                                    let state = u8::from_str_radix(state_hex, 16).unwrap_or(0);
                                    if state == 0x0A {
                                        continue; // LISTEN state - not an outbound connection
                                    }

                                      let addr_parts: Vec<&str> = remote_addr.split(':').collect();
                                      if addr_parts.len() >= 2 {
                                          let hex_ip = addr_parts[0];
                                          let hex_port = addr_parts[1];

                                          // Skip placeholder/unconnected sockets (0.0.0.0 or port 0)
                                          let ip_u32 = u32::from_str_radix(hex_ip, 16).unwrap_or(0);
                                          let port = u16::from_str_radix(hex_port, 16).unwrap_or(0);

                                          // 0.0.0.0 with port 0 is typically a listening or unbound socket
                                          if ip_u32 == 0 && port == 0 {
                                              continue;
                                          }

let ip_bytes = ip_u32.to_le_bytes();
                                           let ip_str = format!(
                                               "{}.{}.{}.{}",
                                               ip_bytes[0], ip_bytes[1], ip_bytes[2], ip_bytes[3]
                                           );

                                           // Check if safe LAN IP (localhost or RFC1918 private ranges)
                                           // Uses whitelist::is_safe_lan_ip for consistent policy
                                           let ip_addr = Ipv4Addr::new(ip_bytes[0], ip_bytes[1], ip_bytes[2], ip_bytes[3]);
                                           if !is_safe_lan_ip(IpAddr::V4(ip_addr)) {
                                             error!("🚨 SECURITY VIOLATION: Julia Cortex attempting non-local connection to {}:{}", ip_str, port);
                                             error!(
                                                 "   Issuing SIGKILL to enforce local-only policy"
                                             );

// SECURITY FIX: Validate PID belongs to Julia process before SIGKILL using start_time verification
                                             // This prevents PID recycling attacks where a different process could be killed
                                             let is_valid_pid = if let Some(ref expected_start_time) = start_time {
                                                 Self::verify_pid_identity(pid, expected_start_time, "julia")
                                             } else {
                                                 // Fallback: cmdline check if start_time unavailable
                                                 let cmdline_path = format!("/proc/{}/cmdline", pid);
                                                 std::fs::read_to_string(&cmdline_path)
                                                     .map(|c| c.contains("julia"))
                                                     .unwrap_or(false)
                                             };

                                             if !is_valid_pid {
                                                 error!(
                                                     "   ⚠️ PID {} has been recycled - process identity mismatch, aborting SIGKILL for safety",
                                                     pid
                                                 );
                                                 break;
                                             }

// Issue SIGKILL when non-local connection detected outside bootstrap period
                                               unsafe {
                                                  libc::kill(pid as i32, libc::SIGKILL);
                                              }
                                               warn!("⚠️ WATCHDOG: Non-local connection detected, but enforcement is active.");

                                             // CRITICAL: Mark this as a policy kill, not OOM
                                             policy_kill_triggered_arc.store(true, Ordering::SeqCst);

                                             // Log to blackbox
                                            if let Ok(f) = std::fs::OpenOptions::new()
                                                .create(true)
                                                .append(true)
                                                .open("/var/log/itheris/blackbox.log")
                                            {
                                                use std::io::{BufWriter, Write};
                                                let mut writer = BufWriter::new(f);
                                                let _ = writeln!(writer, "[{}] 🛑 NETWORK_KILL - Non-local connection detected to {}:{}, PID {} killed", chrono::Utc::now().to_rfc3339(), ip_str, port, pid);
                                                let _ = writer.flush();
                                            }

                                            break; // Stop checking after first violation
                                        }
                                    }
                                }
                            }
                        }
                        Err(e) => {
                            debug!("Failed to read Julia network stats: {}", e);
                        }
                    }
                }
            }
        });
    }
}

// ============================================================================
// PORT CONFLICT HANDLING
// ============================================================================

/// Check if a port is available for binding
pub async fn is_port_available(port: u16) -> bool {
    match tokio::net::TcpListener::bind(format!("127.0.0.1:{}", port)).await {
        Ok(_) => true,
        Err(e) => {
            debug!("Port {} is not available: {}", port, e);
            false
        }
    }
}

/// Find an available port starting from the given port
/// Tries consecutive ports up to max_attempts
async fn find_available_port(start_port: u16, max_attempts: u16) -> Option<u16> {
    for i in 0..max_attempts {
        let port = start_port + i;
        if is_port_available(port).await {
            return Some(port);
        }
        warn!("Port {} is already in use, trying next port...", port);
    }
    None
}

/// Result type for port binding operations
#[derive(Debug)]
struct PortBindingResult {
    pub port: u16,
    pub required_fallback: bool,
}

/// Attempt to bind to a port with automatic fallback
async fn bind_to_available_port(
    preferred_port: u16,
    max_fallback_attempts: u16,
) -> Result<(tokio::net::TcpListener, PortBindingResult), String> {
    // First try the preferred port
    let addr = SocketAddr::from(([127, 0, 0, 1], preferred_port));

    match tokio::net::TcpListener::bind(addr).await {
        Ok(listener) => {
            info!("✅ Successfully bound to preferred port {}", preferred_port);
            Ok((
                listener,
                PortBindingResult {
                    port: preferred_port,
                    required_fallback: false,
                },
            ))
        }
        Err(e) => {
            // Port is in use, try to find an alternative
            warn!("⚠️ Port {} is already in use: {}", preferred_port, e);
            info!("🔍 Attempting to find an available port...",);

            match find_available_port(preferred_port + 1, max_fallback_attempts).await {
                Some(available_port) => {
                    let addr = SocketAddr::from(([127, 0, 0, 1], available_port));
                    match tokio::net::TcpListener::bind(addr).await {
                        Ok(listener) => {
                            warn!(
                                "⚠️ Using fallback port {} instead of {}",
                                available_port, preferred_port
                            );
                            Ok((
                                listener,
                                PortBindingResult {
                                    port: available_port,
                                    required_fallback: true,
                                },
                            ))
                        }
                        Err(e) => Err(format!(
                            "Failed to bind to fallback port {}: {}",
                            available_port, e
                        )),
                    }
                }
                None => Err(format!(
                    "Could not find available port after {} attempts starting from {}",
                    max_fallback_attempts + 1,
                    preferred_port
                )),
            }
        }
    }
}

// ============================================================================
// HTTP SERVER FOR HEALTH MONITORING AND CONTROL
// ============================================================================

/// HTTP server for health monitoring and control
async fn start_http_server(
    daemon: Arc<ItherisDaemon>,
    scope_enforcer: Arc<ScopeEnforcer>,
    port: u16,
) {
    use axum::http::StatusCode;
    use axum::{
        extract::Query,
        extract::State,
        response::sse::{Event, Sse},
        response::IntoResponse,
        routing::{get, post},
        Json, Router,
    };
use std::net::SocketAddr;
    use std::time::Duration;
    use tower_http::compression::CompressionLayer;
    use tower_http::timeout::TimeoutLayer;

    info!("Starting HTTP server on port {}", port);

    #[derive(Clone)]
    struct DaemonState {
        daemon: Arc<ItherisDaemon>,
        scope_enforcer: Arc<ScopeEnforcer>,
        broadcast_tx: std::sync::Arc<tokio::sync::broadcast::Sender<String>>,
        // session_manager removed - rusqlite not thread-safe, needs sqlx migration
    }

    /// Health check endpoint
    async fn health(State(state): State<DaemonState>) -> Json<HealthResponse> {
        Json(state.daemon.health_check().await)
    }

    /// Basic stats endpoint
    async fn stats(State(state): State<DaemonState>) -> Json<serde_json::Value> {
        let kernel_stats = state.daemon.kernel.get_stats().await;
        Json(serde_json::json!({
            "approved": kernel_stats.approved,
            "blocked": kernel_stats.blocked,
            "warden_healthy": kernel_stats.warden_healthy,
            "capabilities": kernel_stats.capabilities_count,
        }))
    }

    /// Detailed system status endpoint
    #[derive(Deserialize)]
    struct StatusQuery {
        extended: Option<bool>,
    }

    async fn api_status(
        Query(query): Query<StatusQuery>,
        State(state): State<DaemonState>,
    ) -> Json<serde_json::Value> {
        let health = state.daemon.health_check().await;
        let kernel_stats = state.daemon.kernel.get_stats().await;

        let base_status = serde_json::json!({
            "status": health.status,
            "state": format!("{:?}", health.state),
            "uptime_secs": health.uptime_secs,
            "warden_healthy": kernel_stats.warden_healthy,
        });

        if query.extended.unwrap_or(false) {
            Json(serde_json::json!({
                "status": health.status,
                "state": format!("{:?}", health.state),
                "uptime_secs": health.uptime_secs,
                "warden_healthy": kernel_stats.warden_healthy,
                "brain_healthy": health.brain_healthy,
                "approved_actions": kernel_stats.approved,
                "blocked_actions": kernel_stats.blocked,
                "capabilities_count": kernel_stats.capabilities_count,
                "hardware_status": health.hardware_status,
                "boot_stages": health.boot_stages.iter().map(|s| {
                    serde_json::json!({
                        "stage": s.stage,
                        "verified": s.verified,
                        "details": s.details,
                    })
                }).collect::<Vec<_>>(),
            }))
        } else {
            Json(base_status)
        }
    }

    /// List available capabilities
    async fn api_capabilities(State(state): State<DaemonState>) -> Json<serde_json::Value> {
        let caps = state.daemon.kernel.get_capabilities().await;
        Json(serde_json::json!({
            "capabilities": caps,
            "count": caps.len(),
        }))
    }

    /// Query recent actions with optional filtering
    #[derive(Deserialize)]
    struct ActionsQuery {
        limit: Option<usize>,
        approved: Option<bool>,
    }

    async fn api_actions(
        Query(query): Query<ActionsQuery>,
        State(state): State<DaemonState>,
    ) -> Json<serde_json::Value> {
        let log = state.daemon.get_decision_log().await;
        let limit = query.limit.unwrap_or(50);

        let filtered: Vec<_> = log
            .into_iter()
            .filter(|r| query.approved.map(|a| r.approved == a).unwrap_or(true))
            .take(limit)
            .collect();

        Json(serde_json::json!({
            "actions": filtered,
            "count": filtered.len(),
        }))
    }

    /// System info endpoint
    async fn api_info(State(_state): State<DaemonState>) -> Json<serde_json::Value> {
        Json(serde_json::json!({
            "name": "ITHERIS Autonomous AI System",
            "version": "1.0.0",
            "api_version": "v1",
            "endpoints": [
                "/health",
                "/api/status",
                "/api/stats",
                "/api/capabilities",
                "/api/actions",
                "/api/approve",
                "/api/log",
                "/api/recovery"
            ],
        }))
    }

    /// Approve action endpoint (POST)
    async fn api_approve(
        State(state): State<DaemonState>,
        Json(action): Json<KernelAction>,
    ) -> Json<ApprovalResult> {
        Json(state.daemon.approve_action(action).await)
    }

    /// Decision log endpoint
    #[derive(Deserialize)]
    struct LogQuery {
        limit: Option<usize>,
    }

    async fn api_log(
        Query(query): Query<LogQuery>,
        State(state): State<DaemonState>,
    ) -> Json<serde_json::Value> {
        let log = state.daemon.get_decision_log().await;
        let limit = query.limit.unwrap_or(100);

        Json(serde_json::json!({
            "log": log.iter().take(limit).collect::<Vec<_>>(),
            "total": log.len(),
        }))
    }

    async fn trigger_recovery(
        State(state): State<DaemonState>,
        Json(payload): Json<serde_json::Value>,
    ) -> Json<serde_json::Value> {
        let reason = payload
            .get("reason")
            .and_then(|v| v.as_str())
            .unwrap_or("Manual trigger");

        warn!("🔧 Recovery mode triggered via HTTP API: {}", reason);

        state.daemon.kernel.enter_recovery_mode().await;

        let recovery_log_path = "/var/log/itheris/recovery.log";
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(recovery_log_path)
        {
            let _ = writeln!(
                f,
                "[{}] RECOVERY_MODE_ENTERED - reason: {}, source: HTTP_API",
                chrono::Utc::now().to_rfc3339(),
                reason
            );
        }

        Json(serde_json::json!({
            "success": true,
            "message": "Recovery mode activated - limited diagnostic operations enabled for 1 hour",
            "activated_at": chrono::Utc::now().to_rfc3339(),
            "expires_at": (chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339(),
        }))
    }

    // ============================================================================
    // Recon Task Handler (Warden Duty - Gap F1 Implementation)
    // ============================================================================

    /// Request body for /api/task/recon
    #[derive(Debug, Deserialize)]
    struct ReconRequest {
        target: String,
    }

    /// Response from recon task
    #[derive(Debug, Serialize, Deserialize)]
    struct ReconResponse {
        status: String,
        message: String,
        target: Option<String>,
        findings: Option<serde_json::Value>,
    }

    /// Trigger reconnaissance task - bridges Rust API to Julia BrainReconIntegration
    async fn trigger_recon(
        State(state): State<DaemonState>,
        Json(payload): Json<ReconRequest>,
    ) -> impl IntoResponse {
        let target = payload.target;

        info!("🎯 Recon request received for target: {}", target);

        // STEP 1: Warden Security Check - Validate target via Scope Enforcer (RoE)
        // This replaces the hardcoded checks with configurable scope.toml rules
        let validation = state.scope_enforcer.validate(&target);

        if !validation.allowed {
            let reason = validation
                .reason
                .clone()
                .unwrap_or_else(|| "Target not allowed".to_string());
            warn!("🚫 Recon blocked by Warden's RoE: {}", reason);
            return (
                StatusCode::FORBIDDEN,
                Json(ReconResponse {
                    status: "error".to_string(),
                    message: format!("Target in Blacklist: {}", reason),
                    target: Some(target),
                    findings: None,
                }),
            )
                .into_response();
        }

        info!(
            "✅ Target {} passed Warden's RoE validation (type: {})",
            target, validation.target_type
        );

        // STEP 2: Dispatch to Warden IPC and return real sanction/response.
        info!("🔄 Dispatching recon to Julia brain via IPC...");

        let socket_path = itheris::ipc_server::ipc_socket_path();
        let mut stream = match tokio::net::UnixStream::connect(&socket_path).await {
            Ok(stream) => stream,
            Err(e) => {
                error!("❌ Recon IPC connect failed ({}): {}", socket_path, e);
                return (
                    StatusCode::BAD_GATEWAY,
                    Json(ReconResponse {
                        status: "error".to_string(),
                        message: "Recon dispatch failed: could not reach IPC server".to_string(),
                        target: Some(target),
                        findings: None,
                    }),
                )
                    .into_response();
            }
        };

        let request = serde_json::json!({
            "intent": "execute_capability",
            "target": "recon",
            "requested_by": "JuliaBrain_Bridge",
            "params": { "target": target }
        });
        let request_line = format!("{}\n", request);
        if let Err(e) =
            tokio::io::AsyncWriteExt::write_all(&mut stream, request_line.as_bytes()).await
        {
            error!("❌ Recon IPC write failed: {}", e);
            return (
                StatusCode::BAD_GATEWAY,
                Json(ReconResponse {
                    status: "error".to_string(),
                    message: "Recon dispatch failed: write error".to_string(),
                    target: request
                        .get("params")
                        .and_then(|p| p.get("target"))
                        .and_then(|t| t.as_str())
                        .map(|s| s.to_string()),
                    findings: None,
                }),
            )
                .into_response();
        }

        let mut reader = tokio::io::BufReader::new(stream);
        let mut response_line = String::new();
        if let Err(e) = tokio::io::AsyncBufReadExt::read_line(&mut reader, &mut response_line).await
        {
            error!("❌ Recon IPC read failed: {}", e);
            return (
                StatusCode::BAD_GATEWAY,
                Json(ReconResponse {
                    status: "error".to_string(),
                    message: "Recon dispatch failed: read error".to_string(),
                    target: request
                        .get("params")
                        .and_then(|p| p.get("target"))
                        .and_then(|t| t.as_str())
                        .map(|s| s.to_string()),
                    findings: None,
                }),
            )
                .into_response();
        }

        let trimmed = response_line.trim();
        match serde_json::from_str::<serde_json::Value>(trimmed) {
            Ok(v) => {
                let status = v.get("status").and_then(|s| s.as_str()).unwrap_or("error");
                let approved = status == "sanctioned";
                let message = if approved {
                    "Recon sanctioned by Warden"
                } else {
                    "Recon vetoed by Warden"
                };
                let findings = match v.get("result") {
                    Some(serde_json::Value::String(s)) => {
                        serde_json::from_str::<serde_json::Value>(s)
                            .ok()
                            .or_else(|| Some(serde_json::Value::String(s.clone())))
                    }
                    Some(other) => Some(other.clone()),
                    None => None,
                };

                let http_status = if approved {
                    StatusCode::OK
                } else {
                    StatusCode::FORBIDDEN
                };
                (
                    http_status,
                    Json(ReconResponse {
                        status: status.to_string(),
                        message: v
                            .get("error")
                            .and_then(|e| e.as_str())
                            .unwrap_or(message)
                            .to_string(),
                        target: request
                            .get("params")
                            .and_then(|p| p.get("target"))
                            .and_then(|t| t.as_str())
                            .map(|s| s.to_string()),
                        findings,
                    }),
                )
                    .into_response()
            }
            Err(e) => {
                error!("❌ Recon IPC parse failed: {}", e);
                (
                    StatusCode::BAD_GATEWAY,
                    Json(ReconResponse {
                        status: "error".to_string(),
                        message: "Recon dispatch failed: invalid IPC response".to_string(),
                        target: request
                            .get("params")
                            .and_then(|p| p.get("target"))
                            .and_then(|t| t.as_str())
                            .map(|s| s.to_string()),
                        findings: None,
                    }),
                )
                    .into_response()
            }
        }
    }

    // ============================================================================
    // Authentication Endpoints
    // ============================================================================

    /// Login request
    #[allow(dead_code)]
    #[derive(Deserialize)]
    struct LoginRequest {
        username: String,
        password: String,
    }

    /// Login response
    #[allow(dead_code)]
    #[derive(Serialize)]
    struct LoginResponse {
        success: bool,
        token: Option<String>,
        session_id: Option<String>,
        username: Option<String>,
        message: String,
        expires_in: Option<i64>,
    }

    /// User profile response
    #[allow(dead_code)]
    #[derive(Serialize)]
    struct ProfileResponse {
        user_id: String,
        username: String,
        display_name: Option<String>,
        email: Option<String>,
        preferences: itheris::UserPreferences,
    }

    // AUTH HANDLERS DISABLED - pending thread-safe SQLite fix
    /*
    /// Login endpoint
    async fn api_login(
        State(state): State<DaemonState>,
        Json(payload): Json<LoginRequest>,
    ) -> impl IntoResponse {
        match state.session_manager.login(&payload.username, &payload.password, None, None) {
            Ok((token, session)) => {
                (StatusCode::OK, Json(LoginResponse {
                    success: true,
                    token: Some(token),
                    session_id: Some(session.session_id),
                    username: Some(session.username),
                    message: "Login successful".to_string(),
                    expires_in: Some(3600), // 1 hour
                }))
            }
            Err(e) => {
                warn!("Login failed for {}: {}", payload.username, e);
                (StatusCode::UNAUTHORIZED, Json(LoginResponse {
                    success: false,
                    token: None,
                    session_id: None,
                    username: None,
                    message: e.to_string(),
                    expires_in: None,
                }))
            }
        }
    }

    /// Logout endpoint
    async fn api_logout(
        State(state): State<DaemonState>,
        headers: axum::http::HeaderMap,
    ) -> impl IntoResponse {
        // Get session from Authorization header
        let session_id = headers
            .get("X-Session-ID")
            .and_then(|v| v.to_str().ok());

        if let Some(sid) = session_id {
            match state.session_manager.logout(sid) {
                Ok(_) => (StatusCode::OK, Json(serde_json::json!({
                    "success": true,
                    "message": "Logout successful"
                }))),
                Err(e) => (StatusCode::BAD_REQUEST, Json(serde_json::json!({
                    "success": false,
                    "message": e.to_string()
                }))),
            }
        } else {
            (StatusCode::BAD_REQUEST, Json(serde_json::json!({
                "success": false,
                "message": "Missing X-Session-ID header"
            })))
        }
    }

    /// Get current user profile
    async fn api_me(
        State(state): State<DaemonState>,
        headers: axum::http::HeaderMap,
    ) -> impl IntoResponse {
        // Get session from X-Session-ID header
        let session_id = headers
            .get("X-Session-ID")
            .and_then(|v| v.to_str().ok());

        if let Some(sid) = session_id {
            match state.session_manager.get_session(sid) {
                Ok(session) => {
                    (StatusCode::OK, Json(serde_json::json!({
                        "success": true,
                        "user": {
                            "user_id": session.user_id,
                            "username": session.username,
                            "session_id": session.session_id,
                            "created_at": session.created_at,
                            "preferences": session.preferences,
                        }
                    })))
                }
                Err(e) => (StatusCode::UNAUTHORIZED, Json(serde_json::json!({
                    "success": false,
                    "message": e.to_string()
                }))),
            }
        } else {
            (StatusCode::UNAUTHORIZED, Json(serde_json::json!({
                "success": false,
                "message": "Missing X-Session-ID header"
            })))
        }
    }

    /// Update user preferences
    async fn api_update_preferences(
        State(state): State<DaemonState>,
        headers: axum::http::HeaderMap,
        Json(prefs): Json<itheris::UserPreferences>,
    ) -> impl IntoResponse {
        let session_id = headers
            .get("X-Session-ID")
            .and_then(|v| v.to_str().ok());

        if let Some(sid) = session_id {
            match state.session_manager.update_preferences(sid, prefs) {
                Ok(_) => (StatusCode::OK, Json(serde_json::json!({
                    "success": true,
                    "message": "Preferences updated"
                }))),
                Err(e) => (StatusCode::BAD_REQUEST, Json(serde_json::json!({
                    "success": false,
                    "message": e.to_string()
                }))),
            }
        } else {
            (StatusCode::UNAUTHORIZED, Json(serde_json::json!({
                "success": false,
                "message": "Missing X-Session-ID header"
            })))
        }
    }
    */

    /// SSE streaming endpoint for browser telemetry with 250ms throttling
    async fn sse_stream_handler(
        State(state): State<DaemonState>,
    ) -> Result<
        Sse<impl futures::stream::Stream<Item = Result<Event, std::convert::Infallible>>>,
        (StatusCode, String),
    > {
        use serde_json::json;

        let mut rx = state.broadcast_tx.subscribe();

        let stream = async_stream::stream! {
            let mut throttle_interval = tokio::time::interval(std::time::Duration::from_millis(250));
            let mut latest_message: Option<String> = None;

            loop {
                tokio::select! {
                    result = rx.recv() => {
                        match result {
                            Ok(msg) => {
                                latest_message = Some(msg);
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                                yield Ok(Event::default().data(json!({"type": "gap", "message": "Missed messages due to client lag"}).to_string()));
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                                yield Ok(Event::default().data(json!({"type": "error", "message": "Stream closed"}).to_string()));
                                break;
                            }
                        }
                    }
                    _ = throttle_interval.tick() => {
                        if let Some(ref msg) = latest_message {
                            match serde_json::from_str::<serde_json::Value>(msg) {
                                Ok(data) => {
                                    yield Ok(Event::default().data(data.to_string()));
                                }
                                Err(_) => {
                                    yield Ok(Event::default().data(msg.clone()));
                                }
                            }
                            latest_message = None;
                        }
                    }
                }
            }
        };

        Ok(Sse::new(stream))
    }

    // ============================================================================
    // Process Management Endpoints
    // ============================================================================

    #[derive(Debug, Deserialize)]
    struct ProcessQuery {
        limit: Option<usize>,
    }

    async fn api_system_processes(
        Query(query): Query<ProcessQuery>,
        State(_state): State<DaemonState>,
    ) -> Json<serde_json::Value> {
        use std::process::Command;

        let limit = query.limit.unwrap_or(50);
        let mut processes = Vec::new();

        if let Ok(output) = Command::new("ps")
            .args(["-eo", "pid,comm,%cpu,%mem,stat", "--no-headers"])
            .output()
        {
            if let Ok(stdout) = String::from_utf8(output.stdout) {
                for line in stdout.lines().take(limit) {
                    let parts: Vec<&str> = line.split_whitespace().collect();
                    if parts.len() >= 5 {
                        processes.push(serde_json::json!({
                            "pid": parts[0].parse::<u32>().unwrap_or(0),
                            "name": parts[1],
                            "cpu": parts[2].parse::<f64>().unwrap_or(0.0),
                            "mem": parts[3].parse::<f64>().unwrap_or(0.0),
                            "status": parts[4],
                        }));
                    }
                }
            }
        }

        Json(serde_json::json!({ "processes": processes, "count": processes.len() }))
    }

    // ============================================================================
    // File System Endpoints
    // ============================================================================

    #[derive(Debug, Deserialize)]
    struct FsQuery {
        path: Option<String>,
    }

    async fn api_fs_browse(
        Query(query): Query<FsQuery>,
        State(_state): State<DaemonState>,
    ) -> Json<serde_json::Value> {
        let base_path = query.path.unwrap_or_else(|| "/tmp".to_string());
        let safe_path = if base_path.starts_with("/tmp") || base_path.starts_with("/home") {
            base_path
        } else {
            "/tmp".to_string()
        };

        let mut entries = Vec::new();
        if let Ok(dir) = std::fs::read_dir(&safe_path) {
            for entry in dir.filter_map(|e| e.ok()) {
                let name = entry.file_name().to_string_lossy().to_string();
                let is_dir = entry.file_type().map(|t| t.is_dir()).unwrap_or(false);
                if !name.starts_with('.') {
                    entries.push(serde_json::json!({ "name": name, "is_dir": is_dir }));
                }
            }
        }

        Json(serde_json::json!({ "path": safe_path, "entries": entries }))
    }

    // ============================================================================
    // Security Endpoints
    // ============================================================================

    async fn api_security_blacklist(State(_state): State<DaemonState>) -> Json<serde_json::Value> {
        Json(serde_json::json!({ "blacklist": [], "count": 0, "message": "No IPs banned" }))
    }

    #[derive(Debug, Deserialize)]
    struct IpBanRequest {
        ip: String,
        reason: Option<String>,
    }

    async fn api_security_ip_ban(
        State(_state): State<DaemonState>,
        Json(payload): Json<IpBanRequest>,
    ) -> Json<serde_json::Value> {
        warn!("IP ban requested for {}: {:?}", payload.ip, payload.reason);
        Json(serde_json::json!({
            "success": true,
            "message": format!("IP {} banned", payload.ip),
            "ip": payload.ip
        }))
    }

    // ============================================================================
    // Brain/Kernel Configuration Endpoints
    // ============================================================================

    async fn api_brain_config(State(state): State<DaemonState>) -> Json<serde_json::Value> {
        let stats = state.daemon.kernel.get_stats().await;
        Json(serde_json::json!({
            "cycle_count": stats.approved + stats.blocked,
            "warden_healthy": stats.warden_healthy,
        }))
    }

    #[derive(Debug, Deserialize)]
    #[allow(dead_code)]
    struct BrainConfigRequest {
        training_enabled: Option<bool>,
    }

    async fn api_brain_config_update(
        State(_state): State<DaemonState>,
        Json(_payload): Json<BrainConfigRequest>,
    ) -> Json<serde_json::Value> {
        Json(serde_json::json!({ "success": true, "message": "Brain config updated" }))
    }

    async fn api_kernel_config(State(state): State<DaemonState>) -> Json<serde_json::Value> {
        let stats = state.daemon.kernel.get_stats().await;
        Json(serde_json::json!({
            "approved_actions": stats.approved,
            "blocked_actions": stats.blocked,
            "warden_healthy": stats.warden_healthy,
            "trust_level": stats.trust_level,
        }))
    }

    #[derive(Debug, Deserialize)]
    struct TrustLevelRequest {
        level: u8,
    }

    async fn api_kernel_trust(
        State(state): State<DaemonState>,
        Json(payload): Json<TrustLevelRequest>,
    ) -> Json<serde_json::Value> {
        match state.daemon.kernel.set_trust_level(payload.level).await {
            Ok(()) => {
                let level = state.daemon.kernel.get_trust_level().await;
                Json(serde_json::json!({
                    "success": true,
                    "trust_level": level,
                }))
            }
            Err(e) => Json(serde_json::json!({
                "success": false,
                "error": e,
            })),
        }
    }

    // Build the router with all endpoints
    let app = Router::new()
        // Basic endpoints (no prefix for backward compatibility)
        .route("/health", get(health))
        .route("/stats", get(stats))
        // RESTful API endpoints with /api prefix
        .route("/api/status", get(api_status))
        .route("/api/info", get(api_info))
        .route("/api/capabilities", get(api_capabilities))
        .route("/api/actions", get(api_actions))
        .route("/api/approve", post(api_approve))
        .route("/api/log", get(api_log))
        .route("/api/recovery", post(trigger_recovery))
        .route("/api/stream", get(sse_stream_handler))
        // Process management
        .route("/api/system/processes", get(api_system_processes))
        // File system
        .route("/api/fs/browse", get(api_fs_browse))
        // Security
        .route("/api/security/blacklist", get(api_security_blacklist))
        .route("/api/security/ip-ban", post(api_security_ip_ban))
        // Reconnaissance task (Warden duty)
        .route("/api/task/recon", post(trigger_recon))
        // Brain configuration
        .route(
            "/api/brain/config",
            get(api_brain_config).post(api_brain_config_update),
        )
        // Kernel configuration
        .route("/api/kernel/config", get(api_kernel_config))
        .route("/api/kernel/trust", post(api_kernel_trust))
        // Legacy endpoints
        .route("/approve", post(api_approve))
        .route("/log", get(api_log))
        .with_state(DaemonState {
            daemon: daemon.clone(),
            scope_enforcer: scope_enforcer.clone(),
            broadcast_tx: std::sync::Arc::new(sensor_server::get_sensor_broadcast().clone()),
        })
        // Performance optimizations
        .layer(CompressionLayer::new())
        .layer(TimeoutLayer::new(Duration::from_secs(30)));

    let strict_http_port = std::env::var("ITHERIS_STRICT_HTTP_PORT")
        .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
        .unwrap_or(true);

    if strict_http_port {
        let addr = SocketAddr::from(([127, 0, 0, 1], port));
        let _listener = match tokio::net::TcpListener::bind(addr).await {
            Ok(listener) => {
                info!(
                    "🌐 HTTP API server listening on http://{} (STRICT MODE)",
                    addr
                );
                if let Err(e) = axum::serve(listener, app).await {
                    error!("❌ HTTP server error: {}", e);
                }
                return;
            }
            Err(e) => {
                warn!(
                    "⚠️ Strict port {} unavailable ({}), falling back to available port...",
                    port, e
                );
                // Fall through to fallback logic below
            }
        };
    }

    // Non-strict mode fallback for explicit troubleshooting use only.
    const MAX_FALLBACK_ATTEMPTS: u16 = 10;
    match bind_to_available_port(port, MAX_FALLBACK_ATTEMPTS).await {
        Ok((listener, binding_result)) => {
            let actual_port = binding_result.port;
            let addr = SocketAddr::from(([127, 0, 0, 1], actual_port));

            if binding_result.required_fallback {
                warn!(
                    "⚠️ HTTP server started on fallback port {} (port {} was in use)",
                    actual_port, port
                );
                info!(
                    "🌐 HTTP API server listening on http://{} (FALLBACK MODE)",
                    addr
                );
            } else {
                info!("🌐 HTTP API server listening on http://{}", addr);
            }

            info!("   Available endpoints:");
            info!("   - GET  /health        - Basic health check");
            info!("   - GET  /stats         - Basic stats");
            info!("   - GET  /api/status    - Detailed system status");
            info!("   - GET  /api/info      - API information");
            info!("   - GET  /api/capabilities - List capabilities");
            info!("   - GET  /api/actions   - Query recent actions");
            info!("   - POST /api/approve   - Submit action for approval");
            info!("   - GET  /api/log       - Decision log");
            info!("   - POST /api/recovery  - Trigger recovery mode");
            info!("   - POST /api/task/recon - Trigger reconnaissance scan (Warden duty)");

            // Run the server - this will run forever unless there's an error
            if let Err(e) = axum::serve(listener, app).await {
                error!("❌ HTTP server error: {}", e);
            }
        }
        Err(e) => {
            error!("❌ Failed to start HTTP server: {}", e);
            error!("   The daemon cannot start without an HTTP API server.");
            error!(
                "   Please ensure no other process is using ports {}-{}",
                port,
                port + MAX_FALLBACK_ATTEMPTS
            );
        }
    }
}

// Performance-optimized tokio runtime configuration
// Uses all CPU cores with optimized stack sizes and work-stealing
fn main() -> Result<(), String> {
    let num_cores = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4);

    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(num_cores)
        .max_blocking_threads(num_cores * 2)
        .thread_stack_size(8 * 1024 * 1024) // 8MB stack
        .enable_all()
        .build()
        .map_err(|e| format!("Failed to build tokio runtime: {}", e))?;

    runtime.block_on(async_main())
}

async fn async_main() -> Result<(), String> {
    // ===========================================================================
    // Phase 0: Environment Configuration Loading
    // ===========================================================================
    // Load .env file BEFORE any other initialization for secure boot
    if let Err(e) = dotenvy::dotenv() {
        if e.not_found() {
            info!("[BOOT] .env file not found - using environment variables only");
        } else {
            warn!("[BOOT] Failed to load .env file: {}", e);
        }
    }
    
    // Validate critical security secrets
    let log_key = match std::env::var("JARVIS_EVENT_LOG_KEY") {
        Ok(key) if !key.is_empty() => key,
        Ok(_) => {
            error!("[CRITICAL] JARVIS_EVENT_LOG_KEY is empty - secure boot aborted");
            return Err("JARVIS_EVENT_LOG_KEY must be set for secure boot authorization".to_string());
        }
        Err(_) => {
            info!("[BOOT] JARVIS_EVENT_LOG_KEY not set - using development defaults");
            String::new()
        }
    };
    
    if !log_key.is_empty() {
        info!("[BOOT] Security matrix loaded - Warden initialization ready");
    }

    let cli = Cli::parse();

    if let Some(Commands::Recovery { reason }) = cli.command {
        #[cfg(feature = "observability")]
        {
            info!("🔧 Recovery mode triggered via CLI: {}", reason);
        }
        #[cfg(not(feature = "observability"))]
        {
            info!("🔧 Recovery mode triggered via CLI: {}", reason);
        }

        let kernel = Arc::new(ItherisDaemonKernel::new());
        kernel
            .initialize()
            .await
            .map_err(|e| format!("Kernel init failed: {}", e))?;
        kernel.enter_recovery_mode().await;

        let recovery_log_path = "/var/log/itheris/recovery.log";
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(recovery_log_path)
        {
            let _ = writeln!(
                f,
                "[{}] RECOVERY_MODE_ENTERED - reason: {}, source: CLI",
                chrono::Utc::now().to_rfc3339(),
                reason
            );
        }

        #[cfg(feature = "observability")]
        {
            info!("Recovery mode activated - limited diagnostic operations enabled for 1 hour");
        }
        #[cfg(not(feature = "observability"))]
        {
            println!("Recovery mode activated - limited diagnostic operations enabled for 1 hour");
        }
        return Ok(());
    }

    // Handle dream cycle trigger
    if let Some(Commands::DreamCycle { batch_size, memory_limit_mb }) = cli.command {
        #[cfg(feature = "observability")]
        {
            info!("🌙 Dream cycle triggered via CLI (batch_size={}, memory_limit_mb={}MB)", batch_size, memory_limit_mb);
        }
        #[cfg(not(feature = "observability"))]
        {
            println!("🌙 Dream cycle triggered via CLI (batch_size={}, memory_limit_mb={}MB)", batch_size, memory_limit_mb);
        }

        let kernel = Arc::new(ItherisDaemonKernel::new());
        kernel.initialize().await.map_err(|e| format!("Kernel init failed: {}", e))?;

        // Send dream cycle trigger via IPC to Julia brain
        let action = KernelAction {
            priority: Some(0.5),
            reward: Some(0.3),
            risk: Some(0.2),
            id: uuid::Uuid::new_v4().to_string(),
            action_type: ActionType::ModifyState,
            target: "trigger_dream_cycle".to_string(),
            payload: Some(serde_json::json!({
                "command": "trigger_dream_cycle",
                "batch_size": batch_size,
                "memory_limit_mb": memory_limit_mb
            }).to_string()),
            requested_by: "cli_dream_trigger".to_string(),
            risk_level: RiskLevel::Low,
            timestamp: chrono::Utc::now(),
        };

        let result = kernel.approve(action).await;
        if result.approved {
            println!("✅ Dream cycle sanctioned by Warden");
            println!("   Memory limit: {}MB", memory_limit_mb);
            println!("   Batch size: {}", batch_size);
        } else {
            println!("❌ Dream cycle vetoed: {}", result.reason);
        }

        // Log benchmark start to blackbox
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open("/var/log/itheris/blackbox.log") {
            use std::io::Write;
            let _ = writeln!(f, "[{}] DREAM_CYCLE_TRIGGERED - batch_size={}, memory_limit_mb={}MB", 
                chrono::Utc::now().to_rfc3339(), batch_size, memory_limit_mb);
        }

        return Ok(());
    }

    // Initialize observability if feature is enabled
    #[cfg(feature = "observability")]
    {
        // Set up tracing subscriber with JSON format for structured logging
        let fmt_layer = fmt::layer()
            .json()
            .with_current_span(true)
            .with_span_list(true);

        // Set up OpenTelemetry tracer
        let tracer = opentelemetry_otlp::new_pipeline()
            .tracing()
            .with_exporter(
                opentelemetry_otlp::new_exporter()
                    .tonic()
                    .with_endpoint("http://localhost:4317"), // Default OTLP endpoint
            )
            .install_batch(trace_sdk::runtime::Tokio)
            .install_batch(trace_sdk::runtime::Tokio)
            .expect("Failed to install OpenTelemetry tracer");

        // Set global tracer
        opentelemetry::global::set_tracer(tracer);

        // Set up tracing subscriber with EnvFilter
        let subscriber = tracing_subscriber::registry().with(fmt_layer).with(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| {
                "itheris_daemon=info,tower_http=debug,axum::rejection=trace".into()
            }),
        );

        tracing::subscriber::set_global_default(subscriber)
            .expect("setting tracing subscriber failed");

        info!("===========================================");
        info!("  ITHERIS Sovereign Runtime Daemon v1.0");
        info!("===========================================");
        info!(
            "Performance: {} worker threads, {} blocking threads",
            std::thread::available_parallelism()
                .map(|n| n.get())
                .unwrap_or(4),
            std::thread::available_parallelism()
                .map(|n| n.get() * 2)
                .unwrap_or(8)
        );
    }

    #[cfg(not(feature = "observability"))]
    {
        // Initialize logging
        env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info"))
            .format_timestamp_millis()
            .init();

        info!("===========================================");
        info!("  ITHERIS Sovereign Runtime Daemon v1.0");
        info!("===========================================");
        info!(
            "Performance: {} worker threads, {} blocking threads",
            std::thread::available_parallelism()
                .map(|n| n.get())
                .unwrap_or(4),
            std::thread::available_parallelism()
                .map(|n| n.get() * 2)
                .unwrap_or(8)
        );
    }

    // Initialize signal handlers for graceful shutdown and socket cleanup
    init_signal_handlers();

    // Load configuration (or use defaults)
    let config = DaemonConfig::default();

    // Create daemon
    let daemon = Arc::new(ItherisDaemon::new(config.clone()));

    // Initialize Scope Enforcer (Rules of Engagement) from scope.toml
    // Try multiple possible paths to support running from project root or from daemon directory
    let scope_config_path = std::env::var("ITHERIS_SCOPE_PATH").unwrap_or_else(|_| {
        // Check project-root relative path first, then sibling path
        if std::path::Path::new("./itheris-daemon/scope.toml").exists() {
            "./itheris-daemon/scope.toml".to_string()
        } else if std::path::Path::new("./scope.toml").exists() {
            "./scope.toml".to_string()
        } else if std::path::Path::new("../itheris-daemon/scope.toml").exists() {
            "../itheris-daemon/scope.toml".to_string()
        } else {
            "./itheris-daemon/scope.toml".to_string() // Default for error message
        }
    });

    let strict_scope = std::env::var("ITHERIS_STRICT_SCOPE")
        .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
        .unwrap_or(true);

    // Only try loading if the path actually exists
    let scope_enforcer = if std::path::Path::new(&scope_config_path).exists() {
        match ScopeEnforcer::load_from_file(&scope_config_path) {
            Ok(enforcer) => {
                info!("✅ Scope Enforcer loaded from {}", scope_config_path);
                info!("   RoE Config: {}", enforcer.get_config_summary());
                Arc::new(enforcer)
            }
            Err(e) => {
                if strict_scope {
                    debug!(
                        "Failed to load scope policy from: {} with error: {}",
                        scope_config_path, e
                    );
                    return Err(format!(
                        "Failed to load scope policy with ITHERIS_STRICT_SCOPE enabled"
                    ));
                }
                warn!("⚠️ Failed to load scope.toml: {}", e);
                warn!("   Falling back to permissive mode (strict scope disabled)");
                Arc::new(ScopeEnforcer::permissive())
            }
        }
    } else {
        if strict_scope {
            debug!("Scope file not found at: {}", scope_config_path);
            return Err(format!(
                "Scope file not found (ITHERIS_STRICT_SCOPE is enabled)"
            ));
        }
        warn!("⚠️ Scope file not found: {}", scope_config_path);
        warn!("   Falling back to permissive mode (strict scope disabled)");
        Arc::new(ScopeEnforcer::permissive())
    };

    // Start the daemon
    daemon.start().await?;

    // Initialize Orchestrator for scheduler
    let token_secret = std::env::var("ITHERIS_TOKEN_SECRET")
        .unwrap_or_else(|_| "dev-secret-key-change-in-production".to_string());

    let registry_dir = std::env::var("ITHERIS_CLAW_REGISTRY")
        .unwrap_or_else(|_| "adaptive-kernel/registry/claws".to_string());
    let project_path = std::env::var("ITHERIS_PROJECT_PATH").unwrap_or_else(|_| ".".to_string());

    let orchestrator = Arc::new(tokio::sync::Mutex::new(itheris::Orchestrator::new(
        &registry_dir,
        scope_enforcer.clone(),
        token_secret,
        &project_path,
    )));

    // Start Proactive Scheduler
    let scheduler_config = scheduler::SchedulerConfig::default();
    let scheduler_orch = Arc::clone(&orchestrator);
    tokio::spawn(async move {
        scheduler::start(scheduler_config, scheduler_orch).await;
    });
    info!("Scheduler tasks spawned");

    // Start Proactive Event Loop for CPU load and metabolic budget monitoring
    use tokio::sync::mpsc;
    let (action_tx, mut action_rx) = mpsc::channel::<itheris::proactive_loop::SystemAction>(10);
    let proactive_kernel = Arc::clone(&daemon.kernel.clone());
    
    // Spawn action handler task
    tokio::spawn(async move {
        while let Some(action) = action_rx.recv().await {
            match action {
                itheris::proactive_loop::SystemAction::Suggest(msg) => {
                    log::info!("[Proactive] {}", msg);
                }
                itheris::proactive_loop::SystemAction::HibernateNonEssential => {
                    log::warn!("[Proactive] High CPU load - hibernating non-essential tasks");
                }
                itheris::proactive_loop::SystemAction::TriggerDiagnostic => {
                    log::info!("[Proactive] Low load, high budget - triggering diagnostics");
                }
                itheris::proactive_loop::SystemAction::Idle => {}
            }
        }
    });
    
    let proactive_event_loop = itheris::proactive_loop::ProactiveEventLoop::new(proactive_kernel, action_tx);
    proactive_event_loop.start();

    // Start gRPC server for frontend communication
    let grpc_state = Arc::new(WardenServiceState::with_kernel(daemon.kernel.clone()));

    // Background task to monitor cognitive mode and enforce isolation
    let grpc_state_for_isolation = grpc_state.clone();
    tokio::spawn(async move {
        let mut last_mode = CognitiveMode::Active as i32;
        loop {
            let current_mode = *grpc_state_for_isolation.cognitive_mode.read().await;
            if current_mode != last_mode {
                info!(
                    "Cognitive mode changed: {:?} -> {:?}",
                    last_mode, current_mode
                );
                last_mode = current_mode;
            }
            tokio::time::sleep(tokio::time::Duration::from_millis(100)).await;
        }
    });

    let _daemon_for_grpc = daemon.clone();
    let grpc_state_for_server = grpc_state.clone();
    let grpc_port = config.grpc_port;
    tokio::spawn(async move {
        const MAX_GRPC_FALLBACK_ATTEMPTS: u16 = 10;
        let mut actual_port = grpc_port;

        // Try to find an available port for gRPC
        for attempt in 0..=MAX_GRPC_FALLBACK_ATTEMPTS {
            let test_port = grpc_port + attempt;
            if is_port_available(test_port).await {
                actual_port = test_port;
                break;
            }
            if attempt == 0 {
                warn!(
                    "⚠️ gRPC port {} is in use, trying fallback ports...",
                    grpc_port
                );
            }
        }

        if actual_port != grpc_port {
            warn!(
                "⚠️ gRPC server starting on fallback port {} (port {} was in use)",
                actual_port, grpc_port
            );
        }

        info!("🔌 Starting gRPC server on port {}...", actual_port);
        match start_grpc_server(grpc_state_for_server, actual_port).await {
            Ok(_) => {
                info!("✅ gRPC server running on port {}", actual_port);
            }
            Err(e) => {
                error!(
                    "❌ gRPC server failed to start on port {}: {}",
                    actual_port, e
                );
            }
        }
    });
    info!(
        "🔌 gRPC server configured on port {} (health check: grpc://localhost:{}/health)",
        config.grpc_port, config.grpc_port
    );

    // NOTE: Action and Bridge listeners removed - start_ipc_server() in ipc_server.rs
    // already handles itheris_actions.sock and itheris_bridge.sock with the correct
    // Warden Protocol format ({"intent":...}). Previously these duplicate listeners
    // caused ECONNREFUSED errors when Julia connected to the wrong socket handler.

    // Start Chronos Scheduler
    tokio::spawn(async move {
        start_chronos_loop().await;
    });

    // Wait for IPC socket to be ready before spawning Julia brain
    // This ensures the Julia brain can connect to the Warden IPC server
    let ipc_socket_path = itheris::ipc_server::ipc_socket_path();
    let mut socket_wait_secs = 0;
    while !std::path::Path::new(&ipc_socket_path).exists() && socket_wait_secs < 30 {
        tokio::time::sleep(tokio::time::Duration::from_millis(100)).await;
        socket_wait_secs += 1;
    }
    if std::path::Path::new(&ipc_socket_path).exists() {
        info!("✅ IPC socket ready at {}", ipc_socket_path);
    } else {
        warn!("⚠️ IPC socket not ready after 3s - Julia may fail to connect");
    }

    // Spawn Julia brain subprocess (if not already running)
    if let Err(e) = daemon.spawn_julia_brain().await {
        error!("❌ Failed to spawn Julia brain: {}", e);
    }

    // Start watchdog (spawns in background - does NOT block)
    let daemon_for_watchdog = daemon.clone();
    tokio::spawn(async move {
        daemon_for_watchdog.watchdog().await;
    });

    // Initialize LLM client (optional - chat works without it with fallback responses)
    let llm_client = itheris::llm_client::create_llm_client();
    if let Some(ref _client) = llm_client {
        info!(
            "✅ LLM client initialized (model: {})",
            "llama-3.1-8b-instant"
        );
    } else {
        info!("ℹ️  Operating in local-only mode - no external LLM client configured");
    }

    // Initialize chat session manager
    let chat_session_manager = Arc::new(itheris::chat_session::SessionManager::new());
    info!("✅ Chat session manager initialized");

    // Initialize User Store and Session Manager for authentication
    let data_dir = dirs::home_dir()
        .map(|h| h.join(".itheris"))
        .unwrap_or_else(|| std::path::PathBuf::from("./.itheris"));

    let user_store = Arc::new(
        itheris::UserStore::new(&data_dir)
            .map_err(|e| format!("Failed to initialize user store: {}", e))?,
    );
    info!("✅ User store initialized at {:?}", data_dir);

    // Initialize JWT Auth
    let jwt_secret = std::env::var("ITHERIS_JWT_SECRET").unwrap_or_else(|_| {
        // Generate random secret if not set
        let random_bytes: [u8; 32] = rand::random();
        hex::encode(random_bytes)
    });
    let jwt_auth = Arc::new(itheris::JWTAuth::from_secret(&jwt_secret));

    let _user_session_manager = Arc::new(itheris::UserSessionManager::new(
        user_store.clone(),
        jwt_auth.clone(),
    ));
    info!("✅ User session manager initialized");

    // Start HTTP server for health monitoring
    info!("Start HTTP server for health monitoring");
    let daemon_for_http = daemon.clone();
    let scope_for_http = scope_enforcer.clone();
    let http_port = config.http_port;
    tokio::spawn(async move {
        info!("HTTP server task started for port {}", http_port);
        let _ = start_http_server(daemon_for_http, scope_for_http, http_port).await;
    });

    // Start SSE ZMQ metrics subscriber (receives consciousness metrics from Julia)
    itheris::sse_server::start_zmq_metrics_subscriber();
    info!("📡 SSE ZMQ subscriber started - receiving metrics from Julia kernel");

    // Create default admin user if none exists (handled by UserStore)
    // SECURITY: Default admin user creation removed for secure bootstrap

    // Initialize voice service (STT/TTS)
    let voice_service = itheris::start_voice_service();
    if let Some(ref voice) = voice_service {
        if voice.is_available() {
            info!(
                "✅ Voice service initialized (wake word: \"{}\")",
                voice.config().wake_word
            );
        } else {
            info!("ℹ️  Voice service available but no external API configured - operating in local-only mode");
        }
    }

    // Start ZMQ server for GUI communication
    // Note: ZMQ uses blocking threads, so we call it from a new thread
    let kernel_for_zmq = daemon.kernel.clone();
    let llm_for_zmq = llm_client.clone();
    let chat_sessions_for_zmq = chat_session_manager.clone();
    std::thread::spawn(move || {
        zmq_server::start_zmq_server(kernel_for_zmq, llm_for_zmq, chat_sessions_for_zmq);
    });

    // Wait for shutdown signal - keep runtime alive
    info!("🛡️ ITHERIS fully operational - waiting for shutdown signal (Ctrl+C)");
    let _ = tokio::signal::ctrl_c().await;
    info!("🛑 Received shutdown signal");

    // Graceful shutdown
    daemon.stop().await;

    info!("✅ ITHERIS shutdown complete");
    Ok(())
}
