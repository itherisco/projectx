//! ITHERIS TUI - gRPC-based Terminal Interface for Warden Service
//!
//! Full implementation of WardenService gRPC client with real-time telemetry,
//! decision streaming, proposal submission, and emergency containment.

// Switch Allocators (The Secret Weapon)
#[cfg(feature = "mimalloc")]
use mimalloc::MiMalloc;

#[cfg(feature = "mimalloc")]
#[global_allocator]
static GLOBAL: MiMalloc = MiMalloc;

use crossterm::{
    event::{self, Event, KeyCode},
    execute,
    terminal::{disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen},
};
use futures::StreamExt;
use ratatui::{
    backend::CrosstermBackend,
    layout::{Constraint, Direction, Layout},
    style::{Color, Style},
    widgets::{Block, Borders, Gauge, Paragraph, List, ListItem},
    Terminal,
};
use std::collections::{HashSet, VecDeque};
use std::fs;
use std::io;
use std::sync::Arc;
use std::time::Duration;
use sysinfo::{Pid, System};
use tokio::sync::{mpsc, Mutex};
use tonic::transport::Channel;

// Generated protobuf code
pub mod warden {
    tonic::include_proto!("warden");
}

use warden::{
    warden_service_client::WardenServiceClient,
    CognitiveMode, ContainmentRequest, ContainmentResponse, ContainmentStatus,
    DecisionEvent, DecisionEventType, DecisionRequest, DecisionStatus,
    HealthCheckRequest, HealthCheckResponse, ProposalRequest, ProposalResponse,
    ProposalStatus, RecoveryModeRequest, RecoveryModeResponse, RiskLevel,
    TelemetryRequest, TelemetryResponse,
};

/// Application state shared between gRPC tasks and UI
#[derive(Debug, Clone)]
struct AppState {
    /// Current telemetry data
    telemetry: Option<TelemetryResponse>,
    /// Recent decision events
    decisions: VecDeque<DecisionEvent>,
    /// Current containment status
    containment_status: ContainmentStatus,
    /// Connection status
    connected: bool,
    /// Log messages
    logs: VecDeque<String>,
    /// Current cognitive mode
    cognitive_mode: CognitiveMode,
    /// Brain PID if available
    brain_pid: Option<u32>,
    /// Goal tracking
    current_goal: Option<String>,
    goal_progress: u32,
    /// Discovered assets
    assets: Vec<(String, String, String)>,
    critical_assets: Vec<(String, String, String)>,
    /// Recent thoughts/reasoning
    recent_thoughts: VecDeque<String>,
    /// Risk aversion level (0.0-1.0)
    risk_aversion: f64,
    /// Security violation state
    violation_alert: bool,
    violation_id: u32,
    /// VDB sync status
    vdb_sync_status: String,
    /// Journal file path and size
    journal_path: String,
    journal_size_kb: u64,
}

impl AppState {
    fn new(journal_path: String) -> Self {
        Self {
            telemetry: None,
            decisions: VecDeque::with_capacity(50),
            containment_status: ContainmentStatus::Inactive,
            connected: false,
            logs: VecDeque::with_capacity(100),
            cognitive_mode: CognitiveMode::Idle,
            brain_pid: None,
            current_goal: None,
            goal_progress: 0,
            assets: Vec::new(),
            critical_assets: Vec::new(),
            recent_thoughts: VecDeque::with_capacity(20),
            risk_aversion: 0.5,
            violation_alert: false,
            violation_id: 0,
            vdb_sync_status: "NOT SYNCED".to_string(),
            journal_path,
            journal_size_kb: 0,
        }
    }

    fn add_log(&mut self, msg: String) {
        if self.logs.len() >= 100 {
            self.logs.pop_front();
        }
        self.logs.push_back(msg);
    }

    fn add_decision(&mut self, event: DecisionEvent) {
        if self.decisions.len() >= 50 {
            self.decisions.pop_front();
        }
        self.decisions.push_back(event);
    }

    fn add_thought(&mut self, thought: String) {
        if self.recent_thoughts.len() >= 20 {
            self.recent_thoughts.pop_back();
        }
        self.recent_thoughts.push_front(thought);
    }
}

fn resolve_runtime_paths() -> (String, String) {
    let data_dir = std::env::var("ITHERIS_DATA_DIR")
        .unwrap_or_else(|_| format!("{}/.itheris", std::env::var("HOME").unwrap_or_else(|_| ".".to_string())));
    let journal_path = std::env::var("ITHERIS_JOURNAL_PATH")
        .unwrap_or_else(|_| format!("{}/goal_journal.jsonl", data_dir));
    let grpc_addr = std::env::var("ITHERIS_GRPC_ADDR")
        .unwrap_or_else(|_| "http://127.0.0.1:9090".to_string());
    (journal_path, grpc_addr)
}

fn is_force_kill_enabled() -> bool {
    std::env::var("ITHERIS_ALLOW_FORCE_KILL")
        .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
        .unwrap_or(false)
}

fn parse_assets_from_journal(path: &str) -> Vec<(String, String, String)> {
    let mut result = Vec::new();
    if let Ok(content) = fs::read_to_string(path) {
        for line in content.lines() {
            if let Ok(entry) = serde_json::from_str::<serde_json::Value>(line) {
                if let Some(state) = entry.get("state") {
                    if let Some(name) = state.get("goal_name").and_then(|v| v.as_str()) {
                        if name.starts_with("ASSET:") {
                            let parts: Vec<&str> = name.split(':').collect();
                            if parts.len() >= 3 {
                                let target = parts.get(1).unwrap_or(&"unknown").to_string();
                                let port = parts.get(2).unwrap_or(&"0").to_string();
                                let service = state
                                    .get("metadata")
                                    .and_then(|m| m.get("service"))
                                    .and_then(|v| v.as_str())
                                    .unwrap_or("unknown")
                                    .to_string();
                                result.push((target, port, service));
                            }
                        }
                    }
                }
            }
        }
    }
    result
}

fn is_high_value_port(port: &str) -> bool {
    match port.parse::<u16>().ok() {
        Some(p) => matches!(
            p,
            21 | 22 | 23 | 445 | 3389 | 5900 | 6379 | 8080 | 8443 | 9200 | 27017
        ),
        None => false,
    }
}

/// gRPC client task: handles telemetry streaming
async fn telemetry_task(
    mut client: WardenServiceClient<Channel>,
    state: Arc<Mutex<AppState>>,
    mut shutdown: mpsc::Receiver<()>,
) {
    let request = TelemetryRequest {
        interval_ms: 1000,
        include_agents: true,
        include_ipc_latency: true,
        metric_categories: vec![],
    };

    match client.stream_telemetry(tokio_stream::iter(vec![request])).await {
        Ok(response) => {
            let mut stream = response.into_inner();
            loop {
                tokio::select! {
                    msg = stream.next() => {
                        match msg {
                            Some(Ok(telemetry)) => {
                                let mut st = state.lock().await;
                                st.telemetry = Some(telemetry);
                                st.connected = true;
                            }
                            Some(Err(e)) => {
                                let mut st = state.lock().await;
                                st.add_log(format!("Telemetry error: {}", e));
                                st.connected = false;
                            }
                            None => {
                                let mut st = state.lock().await;
                                st.add_log("Telemetry stream ended".to_string());
                                st.connected = false;
                                break;
                            }
                        }
                    }
                    _ = shutdown.recv() => {
                        break;
                    }
                }
            }
        }
        Err(e) => {
            let mut st = state.lock().await;
            st.add_log(format!("Failed to start telemetry: {}", e));
            st.connected = false;
        }
    }
}

/// gRPC client task: handles decision event streaming
async fn decisions_task(
    mut client: WardenServiceClient<Channel>,
    state: Arc<Mutex<AppState>>,
    mut shutdown: mpsc::Receiver<()>,
) {
    let request = DecisionRequest {
        filter_agent_ids: vec![],
        filter_event_types: vec![],
        filter_statuses: vec![],
        history_seconds: 60,
        max_events_per_second: 10,
    };

    match client.stream_decisions(request).await {
        Ok(response) => {
            let mut stream = response.into_inner();
            loop {
                tokio::select! {
                    msg = stream.next() => {
                        match msg {
                            Some(Ok(event)) => {
                                let mut st = state.lock().await;
                                st.add_decision(event.clone());

                                // Extract thoughts from decision events
                                if let Some(reasoning) = event.metadata.get("reasoning") {
                                    st.add_thought(format!("[{}] {}", event.agent_id, reasoning));
                                }

                                // Update goal progress if present
                                if let Some(goal) = event.metadata.get("goal") {
                                    st.current_goal = Some(goal.clone());
                                }
                                if let Some(progress) = event.metadata.get("progress") {
                                    if let Ok(p) = progress.parse::<u32>() {
                                        st.goal_progress = p;
                                    }
                                }
                            }
                            Some(Err(e)) => {
                                let mut st = state.lock().await;
                                st.add_log(format!("Decision stream error: {}", e));
                            }
                            None => break,
                        }
                    }
                    _ = shutdown.recv() => {
                        break;
                    }
                }
            }
        }
        Err(e) => {
            let mut st = state.lock().await;
            st.add_log(format!("Failed to start decision stream: {}", e));
        }
    }
}

/// Health check task
async fn health_check_task(
    mut client: warden::health_client::HealthClient<Channel>,
    state: Arc<Mutex<AppState>>,
    mut shutdown: mpsc::Receiver<()>,
) {
    let mut interval = tokio::time::interval(Duration::from_secs(5));

    loop {
        tokio::select! {
            _ = interval.tick() => {
                let request = HealthCheckRequest { service: "".to_string() };
                match client.check(request).await {
                    Ok(response) => {
                        let health = response.into_inner();
                        let mut st = state.lock().await;
                        st.connected = health.status == 1; // SERVING = 1
                    }
                    Err(e) => {
                        let mut st = state.lock().await;
                        st.connected = false;
                        st.add_log(format!("Health check failed: {}", e));
                    }
                }
            }
            _ = shutdown.recv() => {
                break;
            }
        }
    }
}

#[tokio::main]
async fn main() -> Result<(), io::Error> {
    // Initialize tracing
    tracing_subscriber::fmt::init();

    let (journal_path, grpc_addr) = resolve_runtime_paths();

    // Setup shared state
    let state = Arc::new(Mutex::new(AppState::new(journal_path.clone())));
    {
        let mut st = state.lock().await;
        st.add_log("> Initializing gRPC client...".to_string());
        st.add_log(format!("> Connecting to {}", grpc_addr));
    }

    // Connect to gRPC server
    let client = match WardenServiceClient::connect(grpc_addr.clone()).await {
        Ok(client) => {
            let mut st = state.lock().await;
            st.add_log("> gRPC connection established".to_string());
            st.connected = true;
            client
        }
        Err(e) => {
            let mut st = state.lock().await;
            st.add_log(format!("> Failed to connect: {}", e));
            st.connected = false;
            // Create a placeholder - we'll retry in background
            return Err(io::Error::new(io::ErrorKind::ConnectionRefused, e));
        }
    };

    // Clone clients for different tasks
    let telemetry_client = client.clone();
    let decisions_client = client.clone();

    // Create separate channel for health client
    let health_channel = tonic::transport::Channel::from_shared(grpc_addr.clone())
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidInput, e))?
        .connect()
        .await
        .map_err(|e| io::Error::new(io::ErrorKind::ConnectionRefused, e))?;
    let health_client = warden::health_client::HealthClient::new(health_channel);

    // Create shutdown channels
    let (telemetry_shutdown_tx, telemetry_shutdown_rx) = mpsc::channel(1);
    let (decisions_shutdown_tx, decisions_shutdown_rx) = mpsc::channel(1);
    let (health_shutdown_tx, health_shutdown_rx) = mpsc::channel(1);

    // Spawn gRPC tasks
    let telemetry_handle = tokio::spawn(telemetry_task(
        telemetry_client,
        state.clone(),
        telemetry_shutdown_rx,
    ));
    let decisions_handle = tokio::spawn(decisions_task(
        decisions_client,
        state.clone(),
        decisions_shutdown_rx,
    ));
    let health_handle = tokio::spawn(health_check_task(
        health_client,
        state.clone(),
        health_shutdown_rx,
    ));

    // Setup Terminal
    enable_raw_mode()?;
    let mut stdout = io::stdout();
    execute!(stdout, EnterAlternateScreen)?;
    let backend = CrosstermBackend::new(stdout);
    let mut terminal = Terminal::new(backend)?;

    // System monitor
    let mut sys = System::new_all();

    // Main UI loop
    let mut last_journal_check = std::time::Instant::now();

    loop {
        // Check journal file for updates
        if last_journal_check.elapsed() >= Duration::from_secs(2) {
            if let Ok(metadata) = fs::metadata(&journal_path) {
                let new_size = metadata.len();
                let mut st = state.lock().await;
                if new_size > st.journal_size_kb * 1024 {
                    st.assets = parse_assets_from_journal(&journal_path);
                }
                st.journal_size_kb = new_size / 1024;
            }
            last_journal_check = std::time::Instant::now();
        }

        // Update system info
        sys.refresh_all();

        // Get current state for rendering
        let state_snapshot = state.lock().await.clone();

        // Render UI
        terminal.draw(|f| {
            render_ui(f, &state_snapshot, &sys);
        })?;

        // Handle keyboard input
        if event::poll(Duration::from_millis(100))? {
            if let Event::Key(key) = event::read()? {
                match key.code {
                    KeyCode::Char('q') => break,
                    KeyCode::Char('k') => {
                        // Kill brain process if PID known
                        if let Some(pid) = state_snapshot.brain_pid {
                            let allow_force = is_force_kill_enabled();
                            let _ = std::process::Command::new("kill")
                                .arg("-15")
                                .arg(pid.to_string())
                                .spawn();
                            let mut st = state.lock().await;
                            st.add_log(format!("Sent SIGTERM to brain PID {}", pid));
                            if allow_force {
                                let _ = std::process::Command::new("kill")
                                    .arg("-9")
                                    .arg(pid.to_string())
                                    .spawn();
                                st.add_log("Force kill enabled - SIGKILL sent".to_string());
                            }
                        } else {
                            let mut st = state.lock().await;
                            st.add_log("No brain PID available to kill".to_string());
                        }
                    }
                    KeyCode::Char('c') => {
                        // Trigger containment
                        let mut client_clone = client.clone();
                        let state_clone = state.clone();
                        tokio::spawn(async move {
                            let request = ContainmentRequest {
                                reason: "Manual containment triggered from TUI".to_string(),
                                triggered_by: "TUI".to_string(),
                                hard_containment: false,
                                target_agent_ids: vec![],
                                scope: "all".to_string(),
                                tpm_registers: vec![],
                            };
                            match client_clone.trigger_containment(request).await {
                                Ok(response) => {
                                    let response = response.into_inner();
                                    let mut st = state_clone.lock().await;
                                    st.containment_status = ContainmentStatus::try_from(response.status)
                                        .unwrap_or(ContainmentStatus::Inactive);
                                    st.add_log(format!(
                                        "Containment triggered: {} - {}",
                                        response.success, response.message
                                    ));
                                }
                                Err(e) => {
                                    let mut st = state_clone.lock().await;
                                    st.add_log(format!("Containment failed: {}", e));
                                }
                            }
                        });
                    }
                    KeyCode::Char('r') => {
                        // Trigger recovery mode
                        let mut client_clone = client.clone();
                        let state_clone = state.clone();
                        tokio::spawn(async move {
                            let request = RecoveryModeRequest {
                                reason: "Manual recovery mode from TUI".to_string(),
                                source: "TUI".to_string(),
                            };
                            match client_clone.trigger_recovery_mode(request).await {
                                Ok(response) => {
                                    let response = response.into_inner();
                                    let mut st = state_clone.lock().await;
                                    st.add_log(format!(
                                        "Recovery mode: {} - {}",
                                        response.success, response.message
                                    ));
                                }
                                Err(e) => {
                                    let mut st = state_clone.lock().await;
                                    st.add_log(format!("Recovery mode failed: {}", e));
                                }
                            }
                        });
                    }
                    KeyCode::Char('a') => {
                        // Acknowledge violation
                        let mut st = state.lock().await;
                        if st.violation_alert {
                            st.violation_alert = false;
                            st.violation_id = 0;
                            st.add_log("Violation alert acknowledged".to_string());
                        }
                    }
                    KeyCode::Char('p') => {
                        // Submit test proposal
                        let mut client_clone = client.clone();
                        let state_clone = state.clone();
                        tokio::spawn(async move {
                            let request = ProposalRequest {
                                proposal_id: uuid::Uuid::new_v4().to_string(),
                                agent_id: "tui_test".to_string(),
                                agent_type: 2, // Strategist
                                decision: "Test proposal from TUI".to_string(),
                                confidence: 0.9,
                                reasoning: "Testing proposal submission".to_string(),
                                evidence: vec![],
                                metadata: std::collections::HashMap::new(),
                                risk_level: 2, // Low
                            };
                            match client_clone.submit_proposal(request).await {
                                Ok(response) => {
                                    let response = response.into_inner();
                                    let mut st = state_clone.lock().await;
                                    st.add_log(format!(
                                        "Proposal {}: {:?}",
                                        response.proposal_id,
                                        ProposalStatus::try_from(response.status)
                                            .unwrap_or(ProposalStatus::Unspecified)
                                    ));
                                }
                                Err(e) => {
                                    let mut st = state_clone.lock().await;
                                    st.add_log(format!("Proposal submission failed: {}", e));
                                }
                            }
                        });
                    }
                    _ => {}
                }
            }
        }
    }

    // Shutdown gRPC tasks
    let _ = telemetry_shutdown_tx.send(()).await;
    let _ = decisions_shutdown_tx.send(()).await;
    let _ = health_shutdown_tx.send(()).await;

    // Wait for tasks to complete
    let _ = tokio::time::timeout(Duration::from_secs(2), telemetry_handle).await;
    let _ = tokio::time::timeout(Duration::from_secs(2), decisions_handle).await;
    let _ = tokio::time::timeout(Duration::from_secs(2), health_handle).await;

    // Restore terminal
    disable_raw_mode()?;
    execute!(terminal.backend_mut(), LeaveAlternateScreen)?;

    Ok(())
}

/// Render the TUI dashboard
fn render_ui(f: &mut ratatui::Frame, state: &AppState, sys: &System) {
    // Main vertical layout
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Percentage(25), // Top: Warden + Brain
            Constraint::Percentage(25), // Middle: Assets + Reasoning
            Constraint::Percentage(25), // Decisions list
            Constraint::Percentage(25), // Logs
        ])
        .split(f.size());

    // Top horizontal: Warden | Brain
    let top_chunks = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Percentage(50), Constraint::Percentage(50)])
        .split(chunks[0]);

    // Middle horizontal: Assets | Reasoning
    let middle_chunks = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Percentage(60), Constraint::Percentage(40)])
        .split(chunks[1]);

    // --- WARDEN PANEL ---
    let warden_block = Block::default()
        .title(format!(" WARDEN [{}] ", if state.connected { "●" } else { "○" }))
        .borders(Borders::ALL)
        .style(Style::default().fg(Color::Cyan));

    let security_color = if state.violation_alert { Color::Red } else { Color::Green };
    let security_status = if state.violation_alert {
        format!("🚨 ALERT: Violation {}", state.violation_id)
    } else {
        "🛡️ SECURE".to_string()
    };

    let containment_text = match state.containment_status {
        ContainmentStatus::Active => "🔒 ACTIVE",
        ContainmentStatus::Escalated => "⚠ ESCALATED",
        _ => "○ INACTIVE",
    };

    let warden_content = format!(
        "Security: {}\nContainment: {}\nVDB Status: {}\n\n[Press 'c' for containment]",
        security_status, containment_text, state.vdb_sync_status
    );

    let warden_para = Paragraph::new(warden_content)
        .block(warden_block)
        .style(Style::default().fg(security_color));
    f.render_widget(warden_para, top_chunks[0]);

    // --- BRAIN PANEL ---
    let brain_block = Block::default()
        .title(" ITHERIS BRAIN ")
        .borders(Borders::ALL)
        .style(Style::default().fg(Color::Green));

    let mode_text = match state.cognitive_mode {
        CognitiveMode::Active => "🟢 ACTIVE",
        CognitiveMode::Idle => "⚪ IDLE",
        CognitiveMode::Sleep => "💤 SLEEP",
        CognitiveMode::Dream => "🌙 DREAM",
        CognitiveMode::Emergency => "🔴 EMERGENCY",
        _ => "⚪ UNKNOWN",
    };

    let goal_text = state.current_goal.as_ref()
        .map(|g| format!("{} ({}%)", g, state.goal_progress))
        .unwrap_or_else(|| "None".to_string());

    let brain_content = format!(
        "Mode: {}\nGoal: {}\nJournal: {} KB\n\n[Press 'p' for test proposal]",
        mode_text, goal_text, state.journal_size_kb
    );

    let brain_para = Paragraph::new(brain_content)
        .block(brain_block);
    f.render_widget(brain_para, top_chunks[1]);

    // --- ASSETS PANEL ---
    let asset_block = Block::default()
        .title(" DISCOVERED ASSETS ")
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::Yellow));

    let asset_content = if state.assets.is_empty() && state.critical_assets.is_empty() {
        "Waiting for assets...\n\nRun recon to discover attack surface.".to_string()
    } else {
        let mut lines = vec![
            " TARGET          PORT   SERVICE         PRIORITY".to_string(),
            " ------          ----   -------         --------".to_string(),
        ];

        for (target, port, service) in &state.critical_assets {
            lines.push(format!(" {:15} {:5}  {:15} CRITICAL", target, port, service));
        }

        let critical_set: HashSet<String> = state.critical_assets
            .iter()
            .map(|(t, p, _)| format!("{}:{}", t, p))
            .collect();

        for (target, port, service) in &state.assets {
            let key = format!("{}:{}", target, port);
            if !critical_set.contains(&key) {
                let priority = if is_high_value_port(port) { "HIGH" } else { "NORMAL" };
                lines.push(format!(" {:15} {:5}  {:15} {}", target, port, service, priority));
            }
        }
        lines.join("\n")
    };

    let asset_para = Paragraph::new(asset_content)
        .block(asset_block)
        .style(Style::default().fg(Color::Yellow));
    f.render_widget(asset_para, middle_chunks[0]);

    // --- REASONING PANEL ---
    let reasoning_block = Block::default()
        .title(" BRAIN REASONING ")
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::Magenta));

    let reasoning_content: String = if state.recent_thoughts.is_empty() {
        "Waiting for thoughts...\n\n(THOUGHT pulses appear here)".to_string()
    } else {
        state.recent_thoughts.iter().take(10).map(|t| format!("• {}\n", t)).collect()
    };

    let reasoning_para = Paragraph::new(reasoning_content)
        .block(reasoning_block)
        .style(Style::default().fg(Color::LightMagenta));
    f.render_widget(reasoning_para, middle_chunks[1]);

    // --- DECISIONS PANEL ---
    let decisions_block = Block::default()
        .title(" RECENT DECISIONS ")
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::Blue));

    let decision_items: Vec<ListItem> = state.decisions.iter().rev().take(8).map(|d| {
        let status_str = match DecisionStatus::try_from(d.status) {
            Ok(DecisionStatus::Approved) => "✓",
            Ok(DecisionStatus::Rejected) => "✗",
            Ok(DecisionStatus::Processing) => "⋯",
            Ok(DecisionStatus::PendingConfirmation) => "?",
            Ok(DecisionStatus::Contained) => "🔒",
            _ => "?",
        };
        let content = format!("{} {}: {}", status_str, d.agent_id, d.decision);
        ListItem::new(content)
    }).collect();

    let decisions_list = List::new(decision_items)
        .block(decisions_block);
    f.render_widget(decisions_list, chunks[2]);

    // --- LOGS PANEL ---
    let logs_block = Block::default()
        .title(" SYSTEM LOGS [q:quit k:kill c:contain r:recovery a:ack p:proposal] ")
        .borders(Borders::ALL)
        .style(Style::default().fg(Color::DarkGray));

    let log_content = state.logs.iter().rev().take(12).cloned().collect::<Vec<_>>().join("\n");
    let logs_para = Paragraph::new(log_content)
        .block(logs_block);
    f.render_widget(logs_para, chunks[3]);

    // --- TELEMETRY OVERLAY ---
    if let Some(telemetry) = &state.telemetry {
        let cpu_gauge = Gauge::default()
            .block(Block::default().title(" CPU ").borders(Borders::ALL))
            .gauge_style(Style::default().fg(
                if telemetry.cpu_usage > 80.0 { Color::Red }
                else if telemetry.cpu_usage > 60.0 { Color::Yellow }
                else { Color::Green }
            ))
            .label(format!("{:.1}%", telemetry.cpu_usage))
            .percent(telemetry.cpu_usage as u16);

        let mem_gauge = Gauge::default()
            .block(Block::default().title(" MEM ").borders(Borders::ALL))
            .gauge_style(Style::default().fg(
                if telemetry.memory_usage > 80.0 { Color::Red }
                else if telemetry.memory_usage > 60.0 { Color::Yellow }
                else { Color::Green }
            ))
            .label(format!("{:.1}%", telemetry.memory_usage))
            .percent(telemetry.memory_usage as u16);

        let energy_gauge = Gauge::default()
            .block(Block::default().title(" ENERGY ").borders(Borders::ALL))
            .gauge_style(Style::default().fg(
                if telemetry.metabolic_energy < 20.0 { Color::Red }
                else if telemetry.metabolic_energy < 50.0 { Color::Yellow }
                else { Color::Green }
            ))
            .label(format!("{:.0}%", telemetry.metabolic_energy))
            .percent(telemetry.metabolic_energy as u16);

        // Render gauges in bottom corners
        let gauge_width = 20u16;
        let y_pos = f.size().height.saturating_sub(5);

        let cpu_area = ratatui::layout::Rect::new(2, y_pos, gauge_width, 5);
        let mem_area = ratatui::layout::Rect::new(24, y_pos, gauge_width, 5);
        let energy_area = ratatui::layout::Rect::new(46, y_pos, gauge_width, 5);

        f.render_widget(cpu_gauge, cpu_area);
        f.render_widget(mem_gauge, mem_area);
        f.render_widget(energy_gauge, energy_area);
    }

    // --- COGNITIVE STABILITY GAUGE ---
    let stability_color = if state.risk_aversion < 0.3 {
        Color::Green
    } else if state.risk_aversion < 0.7 {
        Color::Yellow
    } else {
        Color::Red
    };

    let stability_percent = ((1.0 - state.risk_aversion) * 100.0) as u16;
    let stability_gauge = Gauge::default()
        .block(Block::default().title(" STABILITY ").borders(Borders::ALL))
        .gauge_style(Style::default().fg(stability_color))
        .label(format!("{}%", stability_percent))
        .percent(stability_percent);

    let stab_area = ratatui::layout::Rect::new(
        f.size().width.saturating_sub(22),
        f.size().height.saturating_sub(5),
        20,
        5,
    );
    f.render_widget(stability_gauge, stab_area);
}

#[cfg(test)]
mod tests {
    use super::{is_force_kill_enabled, resolve_runtime_paths, parse_assets_from_journal, is_high_value_port};

    #[test]
    fn test_force_kill_env_parsing() {
        std::env::set_var("ITHERIS_ALLOW_FORCE_KILL", "true");
        assert!(is_force_kill_enabled());
        std::env::set_var("ITHERIS_ALLOW_FORCE_KILL", "1");
        assert!(is_force_kill_enabled());
        std::env::set_var("ITHERIS_ALLOW_FORCE_KILL", "false");
        assert!(!is_force_kill_enabled());
        std::env::remove_var("ITHERIS_ALLOW_FORCE_KILL");
    }

    #[test]
    fn test_runtime_paths_from_env() {
        std::env::set_var("ITHERIS_JOURNAL_PATH", "/tmp/test_goal_journal.jsonl");
        std::env::set_var("ITHERIS_GRPC_ADDR", "http://127.0.0.1:99999");
        let (journal, grpc) = resolve_runtime_paths();
        assert_eq!(journal, "/tmp/test_goal_journal.jsonl");
        assert_eq!(grpc, "http://127.0.0.1:99999");
        std::env::remove_var("ITHERIS_JOURNAL_PATH");
        std::env::remove_var("ITHERIS_GRPC_ADDR");
    }

    #[test]
    fn test_high_value_ports() {
        assert!(is_high_value_port("22"));
        assert!(is_high_value_port("445"));
        assert!(is_high_value_port("8080"));
        assert!(!is_high_value_port("1234"));
        assert!(!is_high_value_port("80"));
    }
}
