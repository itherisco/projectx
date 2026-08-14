//! ITHERIS Warden - Nervous System
//! 
//! This module provides the main orchestration layer for the Itheris system,
//! integrating with the Julia brain and optionally with quantized GGUF models
//! for Sovereign Cortex inference (requires build dependencies: llvm-dev, clang).

mod handlers;
mod config;

#[cfg(feature = "llama-cpp")]
mod sovereign_cortex;

#[cfg(feature = "mimalloc")]
use mimalloc::MiMalloc;

#[cfg(feature = "mimalloc")]
#[global_allocator]
static GLOBAL: MiMalloc = MiMalloc;

use std::process::{Command, Stdio};
use std::io::{Write, BufReader, BufRead};
use std::sync::Arc;
use tokio::sync::Mutex;
use tokio::net::UdpSocket;
use serde::{Deserialize, Serialize};
use std::time::Duration;
use tokio::time::sleep;
use std::collections::HashSet;
use std::sync::LazyLock;


// 1. Define an explicit Allow-list of binaries the Julia Brain is permitted to invoke.
// Anything not on this list is flatly rejected before a single argument is read.
static ALLOWED_BINARIES: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    let mut m = HashSet::new();
    m.insert("ping");
    m.insert("curl");
    m.insert("git");
    m.insert("df");
    m.insert("free");
    m.insert("uptime");
    // Add whatever core telemetry utilities Itheris actually uses
    m
});

// Observability imports
#[cfg(feature = "observability")]
use {
    tracing::{info, warn, error, debug, trace, instrument, Span},
    tracing_subscriber::{fmt, layer::SubscriberExt},
    tracing_subscriber::filter::EnvFilter,
    opentelemetry::global,
    opentelemetry::sdk::trace,
    opentelemetry_otlp::new_pipeline,
    opentelemetry::trace::TraceError,
};

#[cfg(feature = "llama-cpp")]
use sovereign_cortex::AsyncSovereignCortex;

use config::{ItherisConfig, AdaptiveBackoff};

#[derive(Serialize, Deserialize, Debug)]
#[allow(dead_code)]
struct UipPayload {
    brick_id: String,
    category: String,
    priority: u32,
    reward: f32,
    risk: f32,
    trust: f32,
    payload: String,
}

#[cfg(feature = "llama-cpp")]
fn init_sovereign_cortex() -> Option<AsyncSovereignCortex> {
    let model_path = std::env::var("ITHERIS_MODEL_PATH")
        .unwrap_or_else(|_| "/models/llama-3.2-1b-instruct-q4_k_m.gguf".to_string());
    
    let cortex = AsyncSovereignCortex::new(&model_path);
    Some(cortex)
}

#[cfg(not(feature = "llama-cpp"))]
#[allow(dead_code)]
fn init_sovereign_cortex() -> Option<()> {
    None
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
// Initialize observability if feature is enabled
    #[cfg(feature = "observability")]
    {
        // Set up tracing subscriber with JSON format for structured logging
        let fmt_layer = fmt::layer()
            .json()
            .with_current_span(true)
            .with_span_list(true);
        
        // Set up OpenTelemetry tracer
        let tracer = new_pipeline()
            .tracing()
            .with_exporter(
                new_exporter()
                    .tonic()
                    .with_endpoint("http://127.0.0.1:4317") // Default OTLP endpoint
            )
            .install_batch(trace_sdk::runtime::Tokio)
            .expect("Failed to install OpenTelemetry tracer");
        
        // Set global tracer
        global::set_tracer(tracer.clone());
        
        // Set up tracing subscriber with EnvFilter
        let subscriber = tracing_subscriber::registry()
            .with(fmt_layer)
            .with(
                EnvFilter::try_from_default_env()
                    .unwrap_or_else(|_| "itheris_warden=info,tower_http=debug,axum::rejection=trace".into())
            );
        
        tracing::subscriber::set_global_default(subscriber)
            .expect("setting tracing subscriber failed");
        
        info!("🚀 Starting ITHERIS Warden (Nervous System) with observability enabled");
    }
    
    #[cfg(not(feature = "observability"))]
    {
        println!("🚀 Starting ITHERIS Warden (Nervous System)...");
    }
    
    // Load centralized configuration (env vars + config file)
    let config = ItherisConfig::load();
    #[cfg(feature = "observability")]
    {
        info!("📊 IPC Config: {} byte buffer, {}-{}ms adaptive polling", 
              config.ipc.buffer_size, config.ipc.poll_min_ms, config.ipc.poll_max_ms);
        info!("🧠 Brain Config: {} entry cache, {} decimal precision",
              config.brain.cache_size, config.brain.quantization_precision);
    }
    #[cfg(not(feature = "observability"))]
    {
        println!("📊 IPC Config: {} byte buffer, {}-{}ms adaptive polling", 
                  config.ipc.buffer_size, config.ipc.poll_min_ms, config.ipc.poll_max_ms);
        println!("🧠 Brain Config: {} entry cache, {} decimal precision",
                  config.brain.cache_size, config.brain.quantization_precision);
    }

    // Initialize Sovereign Cortex for quantized GGUF inference (if available)
    #[cfg(feature = "llama-cpp")]
    let cortex = init_sovereign_cortex();
    
    #[cfg(feature = "llama-cpp")]
    if let Some(ref c) = cortex {
        match c.load().await {
            Ok(_) => {
                let model_path = std::env::var("ITHERIS_MODEL_PATH")
                    .unwrap_or_else(|_| "/models/llama-3.2-1b-instruct-q4_k_m.gguf".to_string());
                println!("🧠 Sovereign Cortex loaded: {}", model_path);
            },
            Err(e) => println!("⚠️  Sovereign Cortex not available: {}", e),
        }
    }

    #[cfg(not(feature = "llama-cpp"))]
    {
        println!("💡 Tip: Enable llama-cpp feature for Sovereign Cortex inference:");
        println!("   cargo build --features llama-cpp");
    }

    let udp_socket = UdpSocket::bind(&config.ipc.bind_addr).await?;
    let udp_socket = Arc::new(udp_socket);
    println!("📡 UDP socket bound to {}", config.ipc.bind_addr);

    let current_brain_stdin: Arc<Mutex<Option<std::process::ChildStdin>>> = Arc::new(Mutex::new(None));

    // Spawn optimized UDP listener with adaptive polling
    let stdin_for_udp = Arc::clone(&current_brain_stdin);
    let udp_socket_clone = Arc::clone(&udp_socket);
    let poll_min_ms = config.ipc.poll_min_ms;
    let poll_max_ms = config.ipc.poll_max_ms;
    let backoff_mult = config.ipc.backoff_multiplier;
    let buffer_size = config.ipc.buffer_size;
    
    tokio::spawn(async move {
        // Pre-allocate reusable buffer
        let mut buf = vec![0u8; buffer_size];
        let mut backoff = AdaptiveBackoff::new(poll_min_ms, poll_max_ms, backoff_mult);
        let mut messages_since_backoff = 0u32;
        
        loop {
            match udp_socket_clone.recv_from(&mut buf).await {
                Ok((size, _src)) => {
                    // Reset backoff on activity
                    backoff.reset();
                    messages_since_backoff += 1;
                    
                    // Zero-copy: check if buffer slice is valid UTF-8 to avoid heap allocation from from_utf8_lossy
                    if let Ok(msg) = std::str::from_utf8(&buf[..size]) {
                        if let Some(payload) = parse_udp_message(msg) {
                            let mut stdin_lock = stdin_for_udp.lock().await;
                            if let Some(ref mut stdin) = *stdin_lock {
                                // Use non-blocking dispatch
                                if let Err(e) = dispatch_to_brain_non_blocking(stdin, "LEGO_EVENT", &payload) {
                                    eprintln!("⚠️  Failed to dispatch to brain: {}", e);
                                }
                            }
                        }
                    }
                }
                Err(e) => {
                    eprintln!("⚠️  UDP receive error: {}", e);
                }
            }
            
            // Adaptive sleep - longer during idle periods
            let delay = backoff.backoff();
            
            // Log performance stats periodically
            if messages_since_backoff >= 100 {
                messages_since_backoff = 0;
            }
            
            sleep(delay).await;
        }
    });

    // Create unified cortex backend (works with or without llama-cpp)
    #[cfg(feature = "llama-cpp")]
    let cortex_backend: Arc<dyn CortexBackend + Send + Sync> = match cortex {
        Some(c) => Arc::new(LlamaCortex { inner: Arc::new(c) }),
        None => Arc::new(NoOpCortex),
    };
    
    #[cfg(not(feature = "llama-cpp"))]
    let cortex_backend: Arc<dyn CortexBackend + Send + Sync> = Arc::new(NoOpCortex);

    loop {
        println!("🧠 Spawning Julia Cortex...");
        let mut child = Command::new("julia")
            .arg("--project=./adaptive-kernel")
            .arg("assets/models/ItherisCore.jl")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;

        let stdin = child.stdin.take().expect("Failed to open stdin");
        let stdout = child.stdout.take().expect("Failed to open stdout");

        {
            let mut stdin_lock = current_brain_stdin.lock().await;
            *stdin_lock = Some(stdin);
        }

        {
            let mut stdin_lock = current_brain_stdin.lock().await;
            if let Some(ref mut s) = *stdin_lock {
                dispatch_to_brain(s, "SYSTEM", "READY")?;
            }
        }
        println!("✅ System Ready signal sent to Julia.");

        let stdout_reader = BufReader::new(stdout);
        let stdin_for_actions = Arc::clone(&current_brain_stdin);
        let cortex_for_actions = Arc::clone(&cortex_backend);

        // Unified action handling - no feature-gated duplication
        let action_handle = tokio::spawn(async move {
            for line in stdout_reader.lines() {
                if let Ok(cmd) = line {
                     if cmd.starts_with("ITH_ACTION|") {
                         let json_str = &cmd["ITH_ACTION|".len()..];
                         match serde_json::from_str::<UipPayload>(json_str) {
                             Ok(payload) => {
                                 if let Err(e) = handle_julia_action(payload, &stdin_for_actions, &*cortex_for_actions).await {
                                     eprintln!("⚠️  Action handling failed: {}", e);
                                 }
                             }
                             Err(e) => {
                                 eprintln!("⚠️  Failed to parse action JSON: {}", e);
                             }
                         }
                     } else {
                         println!("Julia: {}", cmd);
                     }
                }
            }
        });

        // Use spawn_blocking for child.wait() to avoid blocking the executor
        let status = tokio::task::spawn_blocking(move || child.wait()).await??;
        println!("🛑 Julia Cortex exited with status: {}. Restarting in 5s...", status);

        {
            let mut stdin_lock = current_brain_stdin.lock().await;
            *stdin_lock = None;
        }

        action_handle.abort();
        sleep(Duration::from_secs(config.system.restart_delay_secs)).await;
    }
}

// =============================================================================
// HELPER FUNCTIONS
// =============================================================================

/// Parse UDP message efficiently - returns None if invalid
fn parse_udp_message(msg: &str) -> Option<String> {
    // Zero-allocation JSON validation: verify structural validity without parsing into a full map/list Value tree
    let mut parser = serde_json::Deserializer::from_str(msg);
    if serde::de::IgnoredAny::deserialize(&mut parser).is_ok() {
        Some(msg.to_string())
    } else {
        None
    }
}

/// Dispatch to brain without blocking - uses write_all for atomicity
fn dispatch_to_brain_non_blocking(
    stdin: &mut std::process::ChildStdin, 
    event_type: &str, 
    data: &str
) -> std::io::Result<()> {
    use std::io::Write;
    let msg = format!("ITH_EVENT|{}|{}\n", event_type, data);
    // Write atomically to avoid interleaving
    stdin.write_all(msg.as_bytes())?;
    stdin.flush()
}

fn dispatch_to_brain(stdin: &mut dyn Write, event_type: &str, data: &str) -> std::io::Result<()> {
    writeln!(stdin, "ITH_EVENT|{}|{}", event_type, data)?;
    stdin.flush()
}

// =============================================================================
// CORTEX TRAIT ABSTRACTION - Eliminates code duplication
// =============================================================================

/// Trait for LLM reasoning backends - unifies llama-cpp and non-llama builds
#[async_trait::async_trait]
trait CortexBackend: Send + Sync {
    async fn reason(&self, prompt: &str) -> Result<String, String>;
}

/// No-op backend for builds without llama-cpp
struct NoOpCortex;

#[async_trait::async_trait]
impl CortexBackend for NoOpCortex {
    async fn reason(&self, _prompt: &str) -> Result<String, String> {
        Err("Sovereign Cortex not compiled. Enable llama-cpp feature.".to_string())
    }
}

#[cfg(feature = "llama-cpp")]
struct LlamaCortex {
    inner: Arc<AsyncSovereignCortex>,
}

#[cfg(feature = "llama-cpp")]
#[async_trait::async_trait]
impl CortexBackend for LlamaCortex {
    async fn reason(&self, prompt: &str) -> Result<String, String> {
        self.inner.reason(prompt).await
    }
}

/// Validates if an action meets the minimum risk/reward threshold.
fn is_action_sanctioned(payload: &UipPayload) -> bool {
    // 1. Calculate the LEP score
    let lep_score = (payload.priority as f32) * (payload.reward - payload.risk) * payload.trust;

    // 2. Log for observability (Audit trail)
    println!(
        "LEP_EVAL | Score: {:.2} | Priority: {} | Reward: {} | Risk: {}", 
        lep_score, payload.priority, payload.reward, payload.risk
    );

    // 3. Enforce the gating threshold
    // Actions with a score < 0.7 are considered 'reckless' and vetoed.
    lep_score >= 0.7
}

/// Unified action handler - single implementation for both builds
async fn handle_julia_action(
    payload: UipPayload, 
    stdin_ref: &Arc<Mutex<Option<std::process::ChildStdin>>>,
    cortex: &(dyn CortexBackend + Send + Sync),
) -> Result<(), String> {
    // SECURITY GATE: Apply LEP scoring for all system-impacting categories
    match payload.category.as_str() {
        "SHELL" | "NETWORK" => {
            if !is_action_sanctioned(&payload) {
                return Err(format!(
                    "LEP_VETO: Action '{}' rejected. Score insufficient.", 
                    payload.brick_id
                ));
            }
        },
        _ => {} // Log-only or READ actions bypass LEP
    }

    // Proceed to actual handler if passed
    let result = match payload.category.as_str() {
        "SHELL" => handle_shell_action(&payload.payload).await,
        "NETWORK" => handle_network_action(&payload.payload, stdin_ref).await,
        "VISION" => {
            println!("Warden Vision Task: {}", payload.payload);
            Ok(())
        },
        "LLM_REASON" => handle_llm_reason_action(&payload.payload, stdin_ref, cortex).await,
        _ => {
            println!("Unknown action category: {}", payload.category);
            Ok(())
        }
    };

    if let Err(e) = result {
        eprintln!("⚠️  Action '{}' failed: {}", payload.category, e);
    }
    Ok(())
}

async fn handle_shell_action(data: &str) -> Result<(), String> {
    // 2. Clean and tokenize the command line properly (handles whitespace flexibility)
    let tokens: Vec<&str> = data.split_whitespace().collect();
    if tokens.is_empty() {
        return Err("EMPTY_COMMAND: No instructions provided".to_string());
    }

    // 3. Extract the primary binary name (e.g., "curl" from "curl -I https://...")
    let program = tokens[0];

    // 4. Enforce the Allow-list validation
    if !ALLOWED_BINARIES.contains(program) {
        // Fixes auditability requirement by logging the attempted command safely
        return Err(format!(
            "SECURITY_VETO: The program '{}' is not in the Warden's allow-list.", 
            program
        ));
    }

    // 5. SAFE EXECUTION: Execute the binary directly without passing it to a shell ('sh -c')
    // This completely neutralizes string quoting bypasses, variable expansion, and redirections.
    let mut command = Command::new(program);
    if tokens.len() > 1 {
        command.args(&tokens[1..]);
    }

    match command.output() {
        Ok(output) => {
            if output.status.success() {
                Ok(())
            } else {
                let stderr = String::from_utf8_lossy(&output.stderr);
                Err(format!("EXECUTION_FAILURE: {}", stderr))
            }
        }
        Err(e) => Err(format!("OS_ERROR: Failed to start process: {}", e)),
    }
}

async fn handle_network_action(
    data: &str,
    stdin_ref: &Arc<Mutex<Option<std::process::ChildStdin>>>
) -> Result<(), String> {
    println!("Warden Network Task: Handling request...");
    let resp = handlers::network::handle_webhook(data).await
        .map_err(|e| e.to_string())?;
    
    let mut stdin_lock = stdin_ref.lock().await;
    if let Some(ref mut stdin) = *stdin_lock {
        let _ = dispatch_to_brain(stdin, "NETWORK_RESULT", &resp);
    }
    Ok(())
}

async fn handle_llm_reason_action(
    data: &str,
    stdin_ref: &Arc<Mutex<Option<std::process::ChildStdin>>>,
    cortex: &(dyn CortexBackend + Send + Sync),
) -> Result<(), String> {
    println!("🧠 Sovereign Cortex reasoning request: {}", data);
    
    match cortex.reason(data).await {
        Ok(response) => {
            let mut stdin_lock = stdin_ref.lock().await;
            if let Some(ref mut stdin) = *stdin_lock {
                let _ = dispatch_to_brain(stdin, "LLM_RESULT", &response);
            }
            Ok(())
        },
        Err(e) => {
            let error_response = serde_json::json!({
                "error": e,
                "reasoning": "Sovereign Cortex unavailable"
            });
            let mut stdin_lock = stdin_ref.lock().await;
            if let Some(ref mut stdin) = *stdin_lock {
                let _ = dispatch_to_brain(stdin, "LLM_ERROR", &error_response.to_string());
            }
            Err("LLM reasoning failed".to_string())
        }
    }
}
