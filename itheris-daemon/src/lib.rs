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
pub mod config; // Legacy configuration
pub mod config_manager; // Unified ConfigManager with fail-fast validation
pub mod secrets;
pub mod jwt_auth;
pub mod flow_integrity;
pub mod risk_classifier;
pub mod secure_confirmation;
pub mod task_orchestrator;
pub mod safe_shell;
pub mod safe_http;
pub mod ffi; // FFI bridge for Julia interop
pub mod shared_memory; // Shared memory ring buffer for IPC
pub mod emergency; // Emergency halt and seal mechanism (Phase 6)
pub mod zmq_server; // ZeroMQ server for GUI communication
pub mod lego_discovery; // Lego device discovery (Phase 3A - Gap C1, C4)
pub mod kernel;
pub mod secure_boot;
pub mod types;
pub mod isolation;
pub mod warden;
pub mod hardware;
pub mod grpc;
pub mod voice;
pub mod action_listener;
pub mod bridge_protocol; // Itheris Bridge Protocol - Unix socket at /run/itheris/itheris.sock
pub mod chronos;
pub mod sensor_ingestion;
pub mod scope; // Scope enforcement - Rules of Engagement (RoE)
pub mod ipc_server; // Unix Domain Socket server for Julia brain communication
pub mod orchestrator; // OpenClaw dispatch engine - replaces Integrator.jl
pub mod scheduler; // Proactive scheduler - cron and sensor events
pub mod nano_llm_client; // NanoLLM IPC client - Unix socket to Julia brain
pub mod unix_ipc; // Unix Socket IPC Server - ExecuteSandbox, LoadPlugin, Search, GetLocation, Notify
pub mod file_reader; // File reading utility through kernel approval system
pub mod health; // Health check system for production observability
pub mod shutdown; // Graceful shutdown handling for SIGTERM/SIGINT
pub mod config_validate; // Configuration validation at startup
pub mod ambient_sensor; // Ambient environmental sensing for autonomy
pub mod sensor_server; // Sensor broadcast server for Julia telemetry
pub mod sse_server; // SSE streaming server for browser clients
pub mod llm_client; // LLM client for chat responses (Groq API)
pub mod chat_session; // Chat session management and conversation history
pub mod user_store; // User database with SQLite backend
pub mod user_session; // User session lifecycle management with JWT
pub mod secure_session; // Enhanced session management with concurrency and security
pub mod voice_service; // STT/TTS voice integration service
pub mod capabilities; // Capability modules (subprocess_manager, recon)

// Re-export orchestrator types
pub use orchestrator::{
    Orchestrator, 
    ClawRegistry, 
    ClawManifest, 
    ClawResult, 
    TaskRequest as ClawTaskRequest, 
    FlowToken as ClawFlowToken,
};
pub use bridge_protocol::{LegoManifest, BridgeAction, BridgeResult};

// Re-export commonly used types
pub use secrets::{SecretsManager, SecretsError};
pub use jwt_auth::{JWTAuth, AuthError, Claims, Role, AuthConfig};
pub use flow_integrity::{
    FlowIntegrityGate, 
    FlowIntegrityError, 
    FlowToken, 
    RiskLevel as FlowRiskLevel,
    // Request/Response Signing (Phase 4A)
    SignedRequest,
    SignedResponse,
    SigningError,
    generate_nonce,
    current_timestamp,
    validate_timestamp,
};
pub use risk_classifier::{RiskClassifier, RiskError, RiskLevel, Classification};
pub use secure_confirmation::{SecureConfirmationGate, ConfirmationError, ConfirmationRequest, ConfirmationResult};
pub use task_orchestrator::{TaskOrchestrator, TaskError, Task, TaskRequest as CoreTaskRequest, TaskResult};
pub use safe_shell::{SafeShell, SafeShellError, ShellResult};
pub use safe_http::{SafeHttp, HttpError, HttpRequest, HttpResponse};
pub use emergency::{
    trigger_emergency_halt, 
    emergency_seal, 
    init_panic_handlers, 
    can_proceed, 
    is_sealed, 
    is_halt_active,
    EmergencyStatus,
    EmergencyError,
};

// Re-export sensor ingestion types
pub use sensor_ingestion::{
    SensorIngestion, 
    SensorData, 
    SensorType, 
    SensorEvent,
    ValidatedSensorData,
    SensorValidationError,
    SensorIngestionError,
    sensor_socket_path,
    create_sensor_socket,
    parse_sensor_data,
    to_sensor_event,
};

// Re-export FFI functions for Julia interop
pub use ffi::*;

// Re-export scope enforcement types
pub use scope::{ScopeEnforcer, ScopeError, ScopeValidationResult, ScopeConfig};

// Re-export violation tracking for TUI polling
pub use isolation::{ViolationLogger, LAST_VIOLATION};

// Re-export health check types
pub use health::{HealthChecker, HealthReport, HealthStatus, ComponentHealth, start_health_server};

// Re-export shutdown types
pub use shutdown::{ShutdownManager, ShutdownSignal, ShutdownState, ExitCode, shutdown_signal};

// Re-export config validation types
pub use config_validate::{ConfigValidator, ValidationResult, ValidationIssue, ValidationSeverity, validate_or_exit};

// Re-export user store types
pub use user_store::{UserStore, User, UserProfile, UserPreferences, UserStoreError};

// Re-export user session types
pub use user_session::{UserSessionManager, UserSession, SessionError};

// Re-export secure session types
pub use secure_session::{SecureSessionManager, SecureSession, SecureSessionError, SessionState, SessionDataContext};

// Re-export voice service types
pub use voice_service::{VoiceService, VoiceConfig, start_voice_service};

// Re-export ZMQ server types for IPC bridge
pub use zmq_server::{TelemetryPacket, SystemHealth, MetricsMessage};

// Utility functions
pub async fn is_port_available(port: u16) -> bool {
    match tokio::net::TcpListener::bind(format!("0.0.0.0:{}", port)).await {
        Ok(_) => true,
        Err(_) => false,
    }
}

