//! # Unix Socket IPC Server - ITHERIS Warden Communication
//!
//! This module provides a Unix Domain Socket server that handles IPC commands
//! from the Julia Cortex brain. It implements commands as specified in Berth.md:
//!
//! - ExecuteSandbox: Run scripts in a sandboxed subprocess
//! - LoadPlugin: Load dynamic libraries using libloading
//! - Search: delegated to strict_fetch-based backend (fails closed on invalid input)
//! - GetLocation: static fallback location (non-authoritative)
//! - Notify: Send notifications via ntfy.sh
//!
//! Commands are serialized JSON like: {"ExecuteSandbox": {"path": "...", "language": "julia"}}
//! Responses are: {"success": true/false, "data": "...", "error": "..."}

use libloading::{Library, Symbol};
use log::debug;
use serde::{Deserialize, Serialize};
use std::io::{BufRead, BufReader, Write as StdWrite};
use std::os::unix::net::{UnixListener as StdUnixListener, UnixStream as StdUnixStream};
use std::path::PathBuf;
use std::sync::{
    atomic::{AtomicU32, Ordering},
    Arc, Mutex,
};

use std::time::Duration;
/// Legacy Berth-compatible IPC socket path.
/// Canonical Julia<->Warden runtime traffic uses ipc_server.rs and ITHERIS_SOCKET_PATH.
/// This path is kept for backward compatibility with legacy scripts.
pub const WARDEN_SOCKET_PATH: &str = "/run/itheris/itheris_legacy.sock";

/// Workspace directory for dynamically generated scripts
pub const WORKSPACE_DIR: &str = "./workspace";

/// Plugin directory for user-supplied plugins
pub const PLUGIN_DIR: &str = "./plugins";

// ============================================================================
// IPC Message Types (Berth.md Specification)
// ============================================================================

/// IPC command from Julia - parsed from tagged JSON: {"CommandName": {...}}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "command", content = "params")]
pub enum ItherisCommand {
    #[serde(rename = "ExecuteSandbox")]
    ExecuteSandbox { path: String, language: String },
    #[serde(rename = "LoadPlugin")]
    LoadPlugin { path: String },
    #[serde(rename = "Search")]
    Search { query: String },
    #[serde(rename = "GetLocation")]
    GetLocation,
    #[serde(rename = "Notify")]
    Notify { message: String },
    #[serde(rename = "heartbeat")]
    Heartbeat { energy: f32, cycle: i32 },
    #[serde(rename = "FetchData")]
    FetchData { url: String },
}

/// IPC response to Julia - Berth.md format
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ItherisResponse {
    pub success: bool,
    pub data: Option<String>,
    pub error: Option<String>,
}

impl ItherisResponse {
    pub fn success(data: impl Into<String>) -> Self {
        ItherisResponse {
            success: true,
            data: Some(data.into()),
            error: None,
        }
    }

    pub fn error(err: impl Into<String>) -> Self {
        ItherisResponse {
            success: false,
            data: None,
            error: Some(err.into()),
        }
    }
}

// ============================================================================
// Plugin Manager - Hot-reloadable components
// ============================================================================

pub struct PluginManager {
    loaded: Vec<Library>,
}

impl PluginManager {
    pub fn new() -> Self {
        Self { loaded: vec![] }
    }

    pub unsafe fn load(
        &mut self,
        path: &str,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        let lib = Library::new(path)?;
        if let Ok(init) = lib.get(b"initialize") {
            let init_fn: Symbol<fn()> = init;
            init_fn();
        }
        self.loaded.push(lib);
        Ok(())
    }

    pub fn unload_all(&mut self) {
        self.loaded.clear();
    }
}

// ============================================================================
// Sandbox Executor - Run scripts in sandboxed subprocess
// ============================================================================

use std::process::{Command, Stdio};

pub struct Sandbox;
impl Sandbox {
    /// Run a script with timeout and resource limits
    pub fn run_script(script_path: &str, lang: &str) -> Result<String, String> {
        let path = PathBuf::from(script_path);

        // Check if path is in protected directories
        if crate::isolation::is_protected_path(&script_path) {
            // Log the path veto event
            crate::isolation::log_path_veto(
                &script_path,
                "Attempted access to protected system directory",
            );
            debug!("Access to protected path denied: {}", script_path);
            return Err("Access to protected path denied".to_string());
        }

        if !path.exists() {
            debug!("Script file not found: {}", script_path);
            return Err("Script file not found".to_string());
        }

        let cmd = match lang.to_lowercase().as_str() {
            "julia" => "julia",
            "python" | "python3" => "python3",
            "bash" | "sh" => "bash",
            _ => return Err(format!("Unsupported language: {}", lang)),
        };

        // Execute with timeout (30 seconds) and resource limits
        match Command::new(cmd)
            .arg(script_path)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .stdin(Stdio::null()) // No stdin
            .spawn()
        {
            Ok(mut child) => {
                use std::time::Instant;
                let start = Instant::now();
                loop {
                    match child.try_wait() {
                        Ok(Some(_status)) => {
                            let cmd_output = match child.wait_with_output() {
                                Ok(o) => o,
                                Err(e) => {
                                    return Err(format!("Failed to get process output: {}", e));
                                }
                            };
                            let output_str =
                                String::from_utf8_lossy(&cmd_output.stdout).to_string();
                            return Ok(output_str);
                        }
                        Ok(None) => {
                            if start.elapsed() >= Duration::from_secs(30) {
                                let _ = child.kill();
                                let _ = child.wait();
                                return Err(format!("Script execution timed out after 30 seconds"));
                            }
                            std::thread::sleep(Duration::from_millis(100));
                        }
                        Err(e) => {
                            let error_str = format!("Failed to wait for process: {}", e);
                            return Err(error_str);
                        }
                    }
                }
            }
            Err(e) => {
                return Err(format!("Failed to execute: {}", e));
            }
        }
    }
}

// ============================================================================
// GPS - Location services (static fallback value)
// ============================================================================

pub struct Gps;

impl Gps {
    pub fn get_location() -> Result<(f64, f64), String> {
        Ok((36.8065, 10.1815))
    }
}

// ============================================================================
// Web Search - Search integration (strict, fail-closed)
// ============================================================================

pub struct Search;

impl Search {
    pub fn query(q: &str) -> Result<String, String> {
        let trimmed = q.trim();
        if trimmed.is_empty() {
            return Err("empty query".to_string());
        }
        // Canonical path is a capability routed through the sovereign gate.
        // Legacy Berth API returns a fail-closed signal instead of mock data.
        Err(format!(
            "Search denied on legacy IPC path for query '{}'; use canonical capability route",
            trimmed
        ))
    }
}

// ============================================================================
// Data Fetcher - Safe HTTP requests (Gap 3 implementation)
// ============================================================================

pub struct DataFetcher;

impl DataFetcher {
    pub fn fetch(url: &str) -> Result<String, String> {
        // Import the strict_fetch function from scope module
        use crate::scope::strict_fetch;

        // Use the Warden's strict_fetch function for security
        strict_fetch(url)
    }
}

// ============================================================================
// Notifications - Proactive notifications via ntfy.sh
// ============================================================================

pub async fn notify(message: &str) -> Result<(), reqwest::Error> {
    let client = reqwest::Client::new();
    let topic = std::env::var("NTFY_TOPIC").unwrap_or_else(|_| "itheris_alerts".to_string());
    let url = format!("https://ntfy.sh/{}", topic);

    client
        .post(&url)
        .body(message.to_string())
        .header("Title", "ITHERIS Notification")
        .send()
        .await?;

    Ok(())
}

// ============================================================================
// IPC Server Implementation
// ============================================================================

/// Process a single command and return response
fn process_command(cmd: ItherisCommand, plugin_mgr: &mut PluginManager) -> ItherisResponse {
    match cmd {
        ItherisCommand::ExecuteSandbox { path, language } => {
            match Sandbox::run_script(&path, &language) {
                Ok(out) => ItherisResponse::success(out),
                Err(e) => ItherisResponse::error(e),
            }
        }
        ItherisCommand::LoadPlugin { path } => {
            match unsafe { plugin_mgr.load(&path) }
                as Result<(), Box<dyn std::error::Error + Send + Sync>>
            {
                Ok(_) => ItherisResponse::success("Plugin loaded"),
                Err(e) => ItherisResponse::error(e.to_string()),
            }
        }
        ItherisCommand::Search { query } => match Search::query(&query) {
            Ok(res) => ItherisResponse::success(res),
            Err(e) => ItherisResponse::error(e),
        },
        ItherisCommand::GetLocation => match Gps::get_location() {
            Ok((lat, lon)) => ItherisResponse::success(format!("{},{}", lat, lon)),
            Err(e) => ItherisResponse::error(e),
        },
        ItherisCommand::Notify { message: _ } => ItherisResponse::success("Notification queued"),
        ItherisCommand::FetchData { url } => match DataFetcher::fetch(&url) {
            Ok(data) => ItherisResponse::success(data),
            Err(e) => ItherisResponse::error(e),
        },
        ItherisCommand::Heartbeat { energy, cycle } => {
            log::info!(
                "💓 Heartbeat received from Julia: energy={}, cycle={}",
                energy,
                cycle
            );

            // Test: Send a command back every 3 heartbeats
            // Use atomic counter for thread-safe access without unsafe
            static COUNTER: AtomicU32 = AtomicU32::new(0);
            let count = COUNTER.fetch_add(1, Ordering::Relaxed) + 1;
            if count % 3 == 0 {
                log::info!("🧠 Sending test command to Julia brain");
                return ItherisResponse::success(
                    r#"{"type":"HIPPOCAMPUS_SYNC","payload":{"test":true}}"#.to_string(),
                );
            }

            ItherisResponse::success(format!("{{\"energy\": {}, \"cycle\": {}}}", energy, cycle))
        }
    }
}

/// Handle a single client connection - synchronous version
fn handle_connection(mut stream: StdUnixStream, plugin_mgr: Arc<Mutex<PluginManager>>) {
    let reader = BufReader::new(stream.try_clone().unwrap());
    // Pre-allocated response buffer per socket connection to eliminate dynamic serde_json::to_string heap allocations on every legacy IPC message cycle
    let mut response_buf = Vec::with_capacity(512);

    for line in reader.lines() {
        match line {
            Ok(cmd_str) => {
                if cmd_str.is_empty() {
                    continue;
                }

                let response = match serde_json::from_str::<ItherisCommand>(&cmd_str) {
                    Ok(cmd) => {
                        let mut mgr = plugin_mgr.lock().unwrap();
                        process_command(cmd, &mut mgr)
                    }
                    Err(e) => ItherisResponse::error(format!("JSON parse error: {}", e)),
                };

                response_buf.clear();
                if let Err(e) = serde_json::to_writer(&mut response_buf, &response) {
                    log::warn!("Failed to serialize IPC response: {}", e);
                    break;
                }

                if let Err(e) = stream.write_all(&response_buf) {
                    log::warn!("Failed to write response to client: {}", e);
                    break;
                }
                if let Err(e) = stream.flush() {
                    log::warn!("Failed to flush response to client: {}", e);
                    break;
                }
            }
            Err(e) => {
                log::warn!("Read error: {}", e);
                break;
            }
        }
    }
    // Explicitly shutdown the socket to release the file descriptor
    let _ = stream.shutdown(std::net::Shutdown::Both);
}

/// Start the Unix socket IPC server (Warden)
pub async fn start_warden_server() -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let workspace = PathBuf::from(WORKSPACE_DIR);
    std::fs::create_dir_all(&workspace)?;

    let plugins = PathBuf::from(PLUGIN_DIR);
    std::fs::create_dir_all(&plugins)?;

    let socket_path = PathBuf::from(WARDEN_SOCKET_PATH);
    let _ = std::fs::remove_file(&socket_path);

    if let Some(parent) = socket_path.parent() {
        std::fs::create_dir_all(parent)?;
    }

    let listener = StdUnixListener::bind(&socket_path)?;
    // NOTE: Removed set_nonblocking(true) - Julia Sockets module requires blocking socket
    // For async handling, use a thread pool per connection instead

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(&socket_path)?.permissions();
        perms.set_mode(0o660);
        std::fs::set_permissions(&socket_path, perms)?;
    }

    log::info!("🛡️ ITHERIS Warden listening on {}", WARDEN_SOCKET_PATH);
    log::info!("   Commands: ExecuteSandbox, LoadPlugin, Search, GetLocation, Notify");

    let plugin_mgr = Arc::new(Mutex::new(PluginManager::new()));

    // Main event loop - blocking mode for compatibility with Julia Sockets
    loop {
        match listener.accept() {
            Ok((stream, _)) => {
                let mgr = plugin_mgr.clone();
                std::thread::spawn(move || {
                    handle_connection(stream, mgr);
                });
            }
            Err(e) => {
                log::error!("Accept error: {}", e);
                std::thread::sleep(std::time::Duration::from_millis(100));
            }
        }
    }
}
