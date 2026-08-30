//! # Graceful Shutdown System
//!
//! Handles SIGTERM/SIGINT signals for clean process termination:
//! - Drains in-flight requests
//! - Saves brain state
//! - Closes sockets cleanly
//! - Standardized exit codes
//!
//! ## Usage
//!
//! ```rust,ignore
//! use itheris::shutdown::{ShutdownManager, ShutdownSignal};
//!
//! #[tokio::main]
//! async fn main() {
//!     let shutdown = ShutdownManager::new();
//!     let shutdown_clone = shutdown.clone();
//!     tokio::spawn(async move {
//!         shutdown_clone.handle_signals().await;
//!     });
//!
//!     // Wait for shutdown signal
//!     shutdown.wait_for_signal().await;
//!     // Perform cleanup...
//! }
//! ```

use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use tokio::signal::unix::{signal, SignalKind};
use tokio::sync::{broadcast, RwLock};

/// Shutdown exit codes
#[derive(Debug, Clone, Copy)]
pub enum ExitCode {
    /// Normal exit (0)
    Success = 0,
    /// Error during operation (1)
    Error = 1,
    /// Invalid configuration (2)
    InvalidConfig = 2,
    /// Kernel initialization failure (3)
    KernelInitFailed = 3,
    /// Emergency halt triggered (4)
    EmergencyHalt = 4,
    /// Signal termination (130 = 128 + SIGINT(2))
    Sigint = 130,
    /// SIGTERM termination (143 = 128 + SIGTERM(15))
    Sigterm = 143,
}

impl ExitCode {
    pub fn as_i32(&self) -> i32 {
        *self as i32
    }
}

/// Shutdown signals
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ShutdownSignal {
    /// SIGINT received (Ctrl+C)
    Sigint,
    /// SIGTERM received
    Sigterm,
    /// SIGHUP received (reload request)
    Sighup,
    /// Internal shutdown request
    Internal,
    /// Emergency halt triggered
    Emergency,
}

impl ShutdownSignal {
    pub fn exit_code(&self) -> ExitCode {
        match self {
            ShutdownSignal::Sigint => ExitCode::Sigint,
            ShutdownSignal::Sigterm => ExitCode::Sigterm,
            ShutdownSignal::Sighup => ExitCode::Success,
            ShutdownSignal::Internal => ExitCode::Success,
            ShutdownSignal::Emergency => ExitCode::EmergencyHalt,
        }
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            ShutdownSignal::Sigint => "SIGINT",
            ShutdownSignal::Sigterm => "SIGTERM",
            ShutdownSignal::Sighup => "SIGHUP",
            ShutdownSignal::Internal => "INTERNAL",
            ShutdownSignal::Emergency => "EMERGENCY",
        }
    }
}

// Safety: All members are wrapped in Arc and either use atomic operations or RwLock for synchronization.
// The callbacks in pre_hooks, post_hooks, and socket_cleanup are also required to be Send.

/// Shutdown state
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ShutdownState {
    /// Normal operation
    Running,
    /// Shutdown in progress
    ShuttingDown,
    /// Shutdown complete
    Complete,
}

/// Callback for shutdown hooks
pub type ShutdownHook = Box<dyn FnOnce() -> Pin<Box<dyn Future<Output = ()> + Send>> + Send>;

/// Shutdown manager for graceful termination
pub struct ShutdownManager {
    /// Current shutdown state
    state: Arc<RwLock<ShutdownState>>,
    /// Shutdown signal received
    signal: Arc<RwLock<Option<ShutdownSignal>>>,
    /// Flag indicating shutdown requested
    shutdown_requested: Arc<AtomicBool>,
    /// In-flight request counter
    in_flight: Arc<AtomicU64>,
    /// Shutdown notification channel
    notify_tx: broadcast::Sender<ShutdownSignal>,
    /// Pre-shutdown hooks
    pre_hooks: Arc<RwLock<Vec<ShutdownHook>>>,
    /// Post-shutdown hooks
    post_hooks: Arc<RwLock<Vec<ShutdownHook>>>,
    /// Socket cleanup callback
    socket_cleanup: Arc<RwLock<Option<Box<dyn Fn() + Send + Sync>>>>,
}

impl ShutdownManager {
    /// Create new shutdown manager
    #[allow(clippy::arc_with_non_send_sync)]
    pub fn new() -> Self {
        let (notify_tx, _) = broadcast::channel(16);
        Self {
            state: Arc::new(RwLock::new(ShutdownState::Running)),
            signal: Arc::new(RwLock::new(None)),
            shutdown_requested: Arc::new(AtomicBool::new(false)),
            in_flight: Arc::new(AtomicU64::new(0)),
            notify_tx,
            pre_hooks: Arc::new(RwLock::new(Vec::new())),
            post_hooks: Arc::new(RwLock::new(Vec::new())),
            socket_cleanup: Arc::new(RwLock::new(None)),
        }
    }

    /// Register a pre-shutdown hook (runs before draining)
    pub async fn register_pre_hook<F, Fut>(&self, hook: F)
    where
        F: FnOnce() -> Fut + Send + 'static,
        Fut: Future<Output = ()> + Send + 'static,
    {
        let boxed: ShutdownHook = Box::new(move || Box::pin(hook()));
        self.pre_hooks.write().await.push(boxed);
    }

    /// Register a post-shutdown hook (runs after draining)
    pub async fn register_post_hook<F, Fut>(&self, hook: F)
    where
        F: FnOnce() -> Fut + Send + 'static,
        Fut: Future<Output = ()> + Send + 'static,
    {
        let boxed: ShutdownHook = Box::new(move || Box::pin(hook()));
        self.post_hooks.write().await.push(boxed);
    }

    /// Register socket cleanup callback
    pub async fn register_socket_cleanup<F>(&self, cleanup: F)
    where
        F: Fn() + Send + Sync + 'static,
    {
        *self.socket_cleanup.write().await = Some(Box::new(cleanup));
    }

    /// Start tracking an in-flight request
    pub fn start_request(&self) -> RequestGuard {
        self.in_flight.fetch_add(1, Ordering::SeqCst);
        RequestGuard {
            in_flight: Arc::clone(&self.in_flight),
        }
    }

    /// Get number of in-flight requests
    pub fn in_flight_count(&self) -> u64 {
        self.in_flight.load(Ordering::SeqCst)
    }

    /// Check if shutdown has been requested
    pub fn is_shutting_down(&self) -> bool {
        self.shutdown_requested.load(Ordering::SeqCst)
    }

    /// Get current shutdown state
    pub async fn state(&self) -> ShutdownState {
        *self.state.read().await
    }

    /// Get shutdown signal that was received
    pub async fn signal(&self) -> Option<ShutdownSignal> {
        *self.signal.read().await
    }

    /// Subscribe to shutdown notifications
    pub fn subscribe(&self) -> broadcast::Receiver<ShutdownSignal> {
        self.notify_tx.subscribe()
    }

    /// Initiate shutdown with a specific signal
    pub async fn initiate_shutdown(&self, signal: ShutdownSignal) {
        log::info!("🛑 Shutdown initiated: {}", signal.as_str());

        // Update state
        {
            let mut state = self.state.write().await;
            *state = ShutdownState::ShuttingDown;
        }

        // Store signal
        {
            let mut sig = self.signal.write().await;
            *sig = Some(signal);
        }

        // Set flag
        self.shutdown_requested.store(true, Ordering::SeqCst);

        // Notify subscribers
        let _ = self.notify_tx.send(signal);

        // Run pre-shutdown hooks
        let pre_hooks = {
            let mut hooks = self.pre_hooks.write().await;
            std::mem::take(&mut *hooks)
        };

        for hook in pre_hooks {
            hook().await;
        }

        // Run socket cleanup
        if let Some(cleanup) = self.socket_cleanup.read().await.as_ref() {
            cleanup();
        }

        // Wait for in-flight requests to complete (with timeout)
        let mut attempts = 0;
        while self.in_flight.load(Ordering::SeqCst) > 0 && attempts < 30 {
            log::info!(
                "⏳ Waiting for {} in-flight requests...",
                self.in_flight.load(Ordering::SeqCst)
            );
            tokio::time::sleep(tokio::time::Duration::from_millis(100)).await;
            attempts += 1;
        }

        if self.in_flight.load(Ordering::SeqCst) > 0 {
            log::warn!(
                "⚠️ {} requests still in-flight after timeout",
                self.in_flight.load(Ordering::SeqCst)
            );
        }

        // Run post-shutdown hooks
        let post_hooks = {
            let mut hooks = self.post_hooks.write().await;
            std::mem::take(&mut *hooks)
        };

        for hook in post_hooks {
            hook().await;
        }

        // Mark complete
        {
            let mut state = self.state.write().await;
            *state = ShutdownState::Complete;
        }

        log::info!("✅ Shutdown complete");
    }

    /// Handle Unix signals (SIGTERM, SIGINT, SIGHUP)
    pub async fn handle_signals(&self) {
        let mut sigterm = match signal(SignalKind::terminate()) {
            Ok(s) => s,
            Err(e) => {
                log::error!("Failed to install SIGTERM handler: {}", e);
                return;
            }
        };

        let mut sigint = match signal(SignalKind::interrupt()) {
            Ok(s) => s,
            Err(e) => {
                log::error!("Failed to install SIGINT handler: {}", e);
                return;
            }
        };

        let mut sighup = match signal(SignalKind::hangup()) {
            Ok(s) => s,
            Err(e) => {
                log::error!("Failed to install SIGHUP handler: {}", e);
                return;
            }
        };

        tokio::select! {
            _ = sigterm.recv() => {
                log::info!("📡 Received SIGTERM");
                self.initiate_shutdown(ShutdownSignal::Sigterm).await;
            }
            _ = sigint.recv() => {
                log::info!("📡 Received SIGINT");
                self.initiate_shutdown(ShutdownSignal::Sigint).await;
            }
            _ = sighup.recv() => {
                log::info!("📡 Received SIGHUP - reloading configuration");
                // SIGHUP typically triggers config reload, not shutdown
                // But we'll treat it as a graceful shutdown request for now
                self.initiate_shutdown(ShutdownSignal::Sighup).await;
            }
        }
    }

    /// Wait for shutdown signal
    pub async fn wait_for_signal(&self) -> ShutdownSignal {
        let mut rx = self.subscribe();
        rx.recv().await.unwrap_or(ShutdownSignal::Internal)
    }

    /// Exit the process with appropriate code
    pub async fn exit(&self) -> ! {
        let signal = self.signal().await.unwrap_or(ShutdownSignal::Internal);
        let code = signal.exit_code().as_i32();
        std::process::exit(code)
    }
}

impl Default for ShutdownManager {
    fn default() -> Self {
        Self::new()
    }
}

impl Clone for ShutdownManager {
    fn clone(&self) -> Self {
        Self {
            state: Arc::clone(&self.state),
            signal: Arc::clone(&self.signal),
            shutdown_requested: Arc::clone(&self.shutdown_requested),
            in_flight: Arc::clone(&self.in_flight),
            notify_tx: self.notify_tx.clone(),
            pre_hooks: Arc::clone(&self.pre_hooks),
            post_hooks: Arc::clone(&self.post_hooks),
            socket_cleanup: Arc::clone(&self.socket_cleanup),
        }
    }
}

/// RAII guard for in-flight request tracking
pub struct RequestGuard {
    in_flight: Arc<AtomicU64>,
}

impl Drop for RequestGuard {
    fn drop(&mut self) {
        self.in_flight.fetch_sub(1, Ordering::SeqCst);
    }
}

/// Create a shutdown future from the manager - returns a boxed future
pub fn shutdown_signal(manager: &ShutdownManager) -> impl Future<Output = ShutdownSignal> {
    let mut rx = manager.subscribe();
    async move { rx.recv().await.unwrap_or(ShutdownSignal::Internal) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::time::{sleep, Duration};

    #[tokio::test]
    async fn test_shutdown_manager() {
        let manager = ShutdownManager::new();

        // Test initial state
        assert!(!manager.is_shutting_down());
        assert_eq!(manager.in_flight_count(), 0);

        // Test request tracking
        let guard = manager.start_request();
        assert_eq!(manager.in_flight_count(), 1);
        drop(guard);
        assert_eq!(manager.in_flight_count(), 0);
    }

    #[tokio::test]
    async fn test_shutdown_signal_exit_codes() {
        assert_eq!(ShutdownSignal::Sigint.exit_code().as_i32(), 130);
        assert_eq!(ShutdownSignal::Sigterm.exit_code().as_i32(), 143);
        assert_eq!(ShutdownSignal::Internal.exit_code().as_i32(), 0);
        assert_eq!(ShutdownSignal::Emergency.exit_code().as_i32(), 4);
    }

    #[tokio::test]
    async fn test_shutdown_hooks() {
        let manager = ShutdownManager::new();
        let called = Arc::new(AtomicBool::new(false));

        let called_clone = Arc::clone(&called);
        manager
            .register_pre_hook(move || {
                let called = Arc::clone(&called_clone);
                async move {
                    called.store(true, Ordering::SeqCst);
                }
            })
            .await;

        manager.initiate_shutdown(ShutdownSignal::Internal).await;

        assert!(called.load(Ordering::SeqCst));
    }
}
