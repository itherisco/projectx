//! # Itheris Warden - Rust Security Layer
//!
//! This module exports all the security-critical modules migrated from Julia:
//!
//! - **Secrets Management** (`secrets.rs`): TPM 2.0 + AES-256-GCM
//! - **JWT Authentication** (`jwt_auth.rs`): Secure token handling
//! - **Flow Integrity** (`flow_integrity.rs`): Cryptographic sovereignty verification
//! - **Risk Classification** (`risk_classifier.rs`): LEP veto equation
//! - **Secure Confirmation** (`secure_confirmation.rs`): Sovereign veto gate
//! - **Task Orchestration** (`task_orchestrator.rs`): Authenticated scheduling
//! - **Safe Shell** (`safe_shell.rs`): Jailed command execution
//! - **Safe HTTP** (`safe_http.rs`): Async HTTP with rate limiting
//!
//! ## Fail-Closed Security Architecture
//!
//! The Itheris Warden implements a fail-closed (fail-secure) architecture:
//!
//! 1. **kernel_init()**: Returns -3 (FATAL) if initialization fails
//! 2. **emergency_halt()**: Commands Julia to immediately stop all operations
//! 3. **emergency_seal()**: Permanently locks the kernel (Phase 6)
//! 4. **Panic handlers**: Prevent unsafe continued operation
//!
//! Julia is strictly advisory - it can PROPOSE but never EXECUTE without
//! Rust kernel approval.
//!
//! ## Migration Status
//!
//! | Module | Julia Source | Rust Target | Status |
//! |--------|--------------|-------------|--------|
//! | SecretsManager | jarvis/src/config/SecretsManager.jl | secrets.rs | ✅ Complete |
//! | JWTAuth | jarvis/src/auth/JWTAuth.jl | jwt_auth.rs | ✅ Complete |
//! | FlowIntegrity | adaptive-kernel/kernel/trust/FlowIntegrity.jl | flow_integrity.rs | ✅ Complete |
//! | RiskClassifier | adaptive-kernel/kernel/trust/RiskClassifier.jl | risk_classifier.rs | ✅ Complete |
//! | SecureConfirmationGate | adaptive-kernel/kernel/trust/SecureConfirmationGate.jl | secure_confirmation.rs | ✅ Complete |
//! | TaskOrchestrator | jarvis/src/orchestration/TaskOrchestrator.jl | task_orchestrator.rs | ✅ Complete |
//! | safe_shell | adaptive-kernel/capabilities/safe_shell.jl | safe_shell.rs | ✅ Complete |
//! | safe_http_request | adaptive-kernel/capabilities/safe_http_request.jl | safe_http.rs | ✅ Complete |

// Public exports
pub mod action_listener;
pub mod ambient_sensor; // Ambient environmental sensing for autonomy
pub mod bridge_protocol; // Itheris Bridge Protocol - Unix socket at /run/itheris/itheris.sock
pub mod capabilities;
pub mod chat_session; // Chat session management and conversation history
pub mod chronos;
pub mod config; // Legacy configuration
pub mod config_manager; // Unified ConfigManager with fail-fast validation
pub mod config_validate; // Configuration validation at startup
pub mod emergency; // Emergency halt and seal mechanism (Phase 6)
pub mod ffi; // FFI bridge for Julia interop
pub mod file_reader; // File reading utility through kernel approval system
pub mod flow_integrity;
#[cfg(feature = "token_cache")]
pub mod token_cache;
pub mod grpc;
pub mod hardware;
pub mod health; // Health check system for production observability
pub mod ipc_server; // Unix Domain Socket server for Julia brain communication
pub mod isolation;
pub mod jwt_auth;
pub mod kernel;
pub mod lego_discovery; // Lego device discovery (Phase 3A - Gap C1, C4)
pub mod llm_client; // LLM client for chat responses (Groq API)
pub mod nano_llm_client; // NanoLLM IPC client - Unix socket to Julia brain
pub mod orchestrator; // OpenClaw dispatch engine - replaces Integrator.jl
pub mod risk_classifier;
pub mod safe_http;
pub mod safe_shell;
pub mod scheduler; // Proactive scheduler - cron and sensor events
pub mod scope; // Scope enforcement - Rules of Engagement (RoE)
pub mod secrets;
pub mod secure_boot;
pub mod secure_confirmation;
pub mod secure_session; // Enhanced session management with concurrency and security
pub mod sensor_ingestion;
pub mod sensor_server; // Sensor broadcast server for Julia telemetry
pub mod shared_memory; // Shared memory ring buffer for IPC
pub mod shutdown; // Graceful shutdown handling for SIGTERM/SIGINT
pub mod sse_server; // SSE streaming server for browser clients
pub mod task_orchestrator;
pub mod types;
pub mod unix_ipc; // Unix Socket IPC Server - ExecuteSandbox, LoadPlugin, Search, GetLocation, Notify
pub mod user_session; // User session lifecycle management with JWT
pub mod user_store; // User database with SQLite backend
pub mod voice;
pub mod voice_service; // STT/TTS voice integration service
pub mod warden;
pub mod zmq_server; // ZeroMQ server for GUI communication // Capability modules (subprocess_manager, recon)

// Re-export orchestrator types
pub use bridge_protocol::{BridgeAction, BridgeResult, LegoManifest};
pub use orchestrator::{
    ClawManifest, ClawRegistry, ClawResult, FlowToken as ClawFlowToken, Orchestrator,
    TaskRequest as ClawTaskRequest,
};

// Re-export commonly used types
pub use emergency::{
    can_proceed, emergency_seal, init_panic_handlers, is_halt_active, is_sealed,
    trigger_emergency_halt, EmergencyError, EmergencyStatus,
};
pub use flow_integrity::{
    current_timestamp,
    generate_nonce,
    validate_timestamp,
    FlowIntegrityError,
    FlowIntegrityGate,
    FlowToken,
    RiskLevel as FlowRiskLevel,
    // Request/Response Signing (Phase 4A)
    SignedRequest,
    SignedResponse,
    SigningError,
};
#[cfg(feature = "token_cache")]
pub use token_cache::{get_token_cache, init_token_cache, PersistentTokenCache};
pub use jwt_auth::{AuthConfig, AuthError, Claims, JWTAuth, Role};
pub use risk_classifier::{Classification, RiskClassifier, RiskError, RiskLevel};
pub use safe_http::{HttpError, HttpRequest, HttpResponse, SafeHttp};
pub use safe_shell::{SafeShell, SafeShellError, ShellResult};
pub use secrets::{SecretsError, SecretsManager};
pub use secure_confirmation::{
    ConfirmationError, ConfirmationRequest, ConfirmationResult, SecureConfirmationGate,
};
pub use task_orchestrator::{
    Task, TaskError, TaskOrchestrator, TaskRequest as CoreTaskRequest, TaskResult,
};

// Re-export sensor ingestion types
pub use sensor_ingestion::{
    create_sensor_socket, parse_sensor_data, sensor_socket_path, to_sensor_event, SensorData,
    SensorEvent, SensorIngestion, SensorIngestionError, SensorType, SensorValidationError,
    ValidatedSensorData,
};

// Re-export FFI functions for Julia interop
pub use ffi::*;

// Re-export scope enforcement types
pub use scope::{ScopeConfig, ScopeEnforcer, ScopeError, ScopeValidationResult};

// Re-export violation tracking for TUI polling
pub use isolation::{ViolationLogger, LAST_VIOLATION};

// Re-export health check types
pub use health::{start_health_server, ComponentHealth, HealthChecker, HealthReport, HealthStatus};

// Re-export shutdown types
pub use shutdown::{shutdown_signal, ExitCode, ShutdownManager, ShutdownSignal, ShutdownState};

// Re-export config validation types
pub use config_validate::{
    validate_or_exit, ConfigValidator, ValidationIssue, ValidationResult, ValidationSeverity,
};

// Re-export user store types
pub use user_store::{User, UserPreferences, UserProfile, UserStore, UserStoreError};

// Re-export user session types
pub use user_session::{SessionError, UserSession, UserSessionManager};

// Re-export secure session types
pub use secure_session::{
    SecureSession, SecureSessionError, SecureSessionManager, SessionDataContext, SessionState,
};

// Re-export voice service types
pub use voice_service::{start_voice_service, VoiceConfig, VoiceService};

// Re-export ZMQ server types for IPC bridge
pub use zmq_server::{MetricsMessage, SystemHealth, TelemetryPacket};

// Utility functions
pub async fn is_port_available(port: u16) -> bool {
    match tokio::net::TcpListener::bind(format!("127.0.0.1:{}", port)).await {
        Ok(_) => true,
        Err(_) => false,
    }
}
