//! ITHERIS TUI - Terminal User Interface for Jarvis/ITHERIS Full OS
//! 
//! Phase 1: Low-overhead headless monitoring component
//! Implements Section 9.4 of the architecture document

use ratatui::{
    backend::CrosstermBackend,
    layout::{Constraint, Direction, Layout, Rect},
    style::{Color, Modifier, Style},
    text::{Line, Span},
    widgets::{Block, Borders, Gauge, List, ListItem, Paragraph},
    Frame, Terminal,
};
use crossterm::{
    event::{self, DisableMouseCapture, EnableMouseCapture, Event, KeyCode, KeyEventKind},
    execute,
    terminal::{disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen},
};
use std::{
    io,
    sync::Arc,
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};
use tokio::sync::Mutex;
use tracing::{error, info};

use itheris::warden::{
    warden_service_client::WardenServiceClient,
    TelemetryRequest, TelemetryResponse, DecisionEvent, DecisionRequest,
    ProposalRequest, AgentType, RiskLevel, EventUpdate,
};

mod event_client;

/// Application state
struct App {
    telemetry: Arc<Mutex<Option<TelemetryResponse>>>,
    decisions: Arc<Mutex<Vec<DecisionEvent>>>,
    live_events: Arc<Mutex<Vec<EventUpdate>>>,
    should_quit: AtomicBool,
    selected_panel: usize, // 0: Metabolic, 1: Decision Spine, 2: Warden Status
    connected: Arc<AtomicBool>,
    input: String,
    chat_history: Vec<String>,
}

impl App {
    fn new() -> Self {
        Self {
            telemetry: Arc::new(Mutex::new(None)),
            decisions: Arc::new(Mutex::new(Vec::new())),
            live_events: Arc::new(Mutex::new(Vec::new())),
            should_quit: AtomicBool::new(false),
            selected_panel: 0,
            connected: Arc::new(AtomicBool::new(false)),
            input: String::new(),
            chat_history: Vec::new(),
        }
    }

    fn toggle_quit(&self) {
        self.should_quit.store(true, Ordering::SeqCst);
    }

    fn move_selection_up(&mut self) {
        if self.selected_panel > 0 {
            self.selected_panel -= 1;
        }
    }

    fn move_selection_down(&mut self) {
        if self.selected_panel < 2 {
            self.selected_panel += 1;
        }
    }
}

/// Render the metabolic panel
fn render_metabolic_panel(
    frame: &mut Frame,
    area: Rect,
    telemetry: &Option<TelemetryResponse>,
    selected: bool,
) {
    let border_style = if selected {
        Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)
    } else {
        Style::default().fg(Color::White)
    };

    let block = Block::default()
        .title(" Metabolic Panel ")
        .borders(Borders::ALL)
        .border_style(border_style);

    let inner = block.inner(area);
    frame.render_widget(block, area);

    if let Some(data) = telemetry {
        // Energy gauge
        let energy_gauge = Gauge::default()
            .ratio((data.metabolic_energy / 100.0).clamp(0.0, 1.0) as f64)
            .label(format!("Energy: {:.1}%", data.metabolic_energy))
            .style(Style::default().fg(if data.metabolic_energy > 50.0 {
                Color::Green
            } else if data.metabolic_energy > 20.0 {
                Color::Yellow
            } else {
                Color::Red
            }))
            .block(Block::default().title("Energy"));

        // CPU and Memory info
        let metrics = vec![
            Line::from(vec![
                Span::raw("CPU Usage: "),
                Span::styled(
                    format!("{:.1}%", data.cpu_usage),
                    Style::default().fg(Color::LightBlue),
                ),
            ]),
            Line::from(vec![
                Span::raw("Memory: "),
                Span::styled(
                    format!("{:.1}%", data.memory_usage),
                    Style::default().fg(Color::LightMagenta),
                ),
            ]),
            Line::from(vec![
                Span::raw("Tick Rate: "),
                Span::styled(
                    format!("{:.1} Hz", data.tick_rate),
                    Style::default().fg(Color::LightGreen),
                ),
            ]),
        ];

        let chunks = Layout::default()
            .direction(Direction::Vertical)
            .constraints([
                Constraint::Length(3),
                Constraint::Length(1),
                Constraint::Length(1),
                Constraint::Length(1),
            ])
            .split(inner);

        frame.render_widget(energy_gauge, chunks[0]);
        frame.render_widget(Paragraph::new(metrics[0].clone()), chunks[1]);
        frame.render_widget(Paragraph::new(metrics[1].clone()), chunks[2]);
        frame.render_widget(Paragraph::new(metrics[2].clone()), chunks[3]);
    } else {
        frame.render_widget(Paragraph::new("Waiting for telemetry..."), inner);
    }
}

/// Render the decision spine panel
fn render_decision_spine_panel(
    frame: &mut Frame,
    area: Rect,
    decisions: &[DecisionEvent],
    selected: bool,
) {
    let border_style = if selected {
        Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)
    } else {
        Style::default().fg(Color::White)
    };

    let block = Block::default()
        .title(" Decision Spine ")
        .borders(Borders::ALL)
        .border_style(border_style);

    let inner = block.inner(area);
    frame.render_widget(block, area);

    // Create proposal list
    let list_items: Vec<ListItem> = if decisions.is_empty() {
        vec![ListItem::new(Line::from(vec![
            Span::styled("No decisions recorded", Style::default().fg(Color::DarkGray)),
        ]))]
    } else {
        decisions
            .iter()
            .rev()
            .take(10)
            .map(|d| {
                let status_color = match d.status {
                    2 => Color::Green, // Approved
                    3 => Color::Red,   // Rejected
                    _ => Color::Yellow,
                };
                let status_str = match d.status {
                    2 => "APPROVED",
                    3 => "REJECTED",
                    4 => "PENDING",
                    5 => "CONTAINED",
                    _ => "UNKNOWN",
                };
                ListItem::new(Line::from(vec![
                    Span::raw(format!("{}: ", d.agent_id)),
                    Span::styled(&d.decision, Style::default().fg(Color::White)),
                    Span::raw(" ["),
                    Span::styled(status_str, Style::default().fg(status_color)),
                    Span::raw("]"),
                ]))
            })
            .collect()
    };

    let list = List::new(list_items)
        .block(Block::default());

    frame.render_widget(list, inner);
}

/// Render the warden status panel
fn render_warden_panel(
    frame: &mut Frame,
    area: Rect,
    connected: bool,
    telemetry: &Option<TelemetryResponse>,
    selected: bool,
) {
    let border_style = if selected {
        Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)
    } else {
        Style::default().fg(Color::White)
    };

    let block = Block::default()
        .title(" Warden Status ")
        .borders(Borders::ALL)
        .border_style(border_style);

    let inner = block.inner(area);
    frame.render_widget(block, area);

    let connection_status = if connected {
        Span::styled("CONNECTED", Style::default().fg(Color::Green).add_modifier(Modifier::BOLD))
    } else {
        Span::styled("DISCONNECTED", Style::default().fg(Color::Red).add_modifier(Modifier::BOLD))
    };

    let mut status_lines = vec![
        Line::from(vec![
            Span::raw("Status: "),
            connection_status,
        ]),
        Line::from(vec![
            Span::raw("Endpoint: "),
            Span::styled("localhost:9090", Style::default().fg(Color::DarkGray)),
        ]),
    ];

    if let Some(data) = telemetry {
        status_lines.push(Line::from(vec![
            Span::raw("Cognitive Mode: "),
            Span::styled(format!("{}", data.cognitive_mode), Style::default().fg(Color::LightCyan)),
        ]));
        status_lines.push(Line::from(vec![
            Span::raw("Active Agents: "),
            Span::styled(format!("{}", data.active_agent_count), Style::default().fg(Color::LightCyan)),
        ]));
    }

    let paragraph = Paragraph::new(status_lines).block(Block::default());
    frame.render_widget(paragraph, inner);
}

/// Main render function
fn render(frame: &mut Frame, app: &App, telemetry: &Option<TelemetryResponse>, decisions: &[DecisionEvent]) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Length(3),  // Header
            Constraint::Min(10),  // Main content
            Constraint::Length(7),  // Chat / Input
            Constraint::Length(3), // Footer
        ])
        .split(frame.size());

    // Header
    let header = Paragraph::new(vec![
        Line::from(vec![
            Span::styled(" ITHERIS ", Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)),
            Span::styled(" Jarvis/ITHERIS Full OS Interface ", Style::default().fg(Color::White)),
        ]),
    ])
    .block(Block::default().borders(Borders::ALL).title(" ITHERIS TUI "))
    .style(Style::default().bg(Color::Black));
    frame.render_widget(header, chunks[0]);

    // Main content - split into 3 panels
    let main_chunks = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([
            Constraint::Percentage(30),
            Constraint::Percentage(30),
            Constraint::Percentage(40),
        ])
        .split(chunks[1]);

    render_metabolic_panel(frame, main_chunks[0], telemetry, app.selected_panel == 0);
    render_decision_spine_panel(frame, main_chunks[1], decisions, app.selected_panel == 1);

    // Split the 3rd panel into Warden Status and Live Events
    let right_chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Length(7),
            Constraint::Min(5),
        ])
        .split(main_chunks[2]);

    render_warden_panel(frame, right_chunks[0], app.connected.load(Ordering::Acquire), telemetry, app.selected_panel == 2);

    // Render Live Events Panel
    let events_guard = app.live_events.try_lock();
    let event_items: Vec<ListItem> = if let Ok(guard) = events_guard {
        if guard.is_empty() {
            vec![ListItem::new("No live events recorded")]
        } else {
            guard.iter().rev().take(10).map(|e| {
                let msg = format!("[{}] {}", e.action_type, e.message);
                ListItem::new(msg)
            }).collect()
        }
    } else {
        vec![ListItem::new("Loading events...")]
    };
    let events_list = List::new(event_items)
        .block(Block::default().title(" Live Events ").borders(Borders::ALL))
        .style(Style::default().fg(Color::Gray));
    frame.render_widget(events_list, right_chunks[1]);

    // Chat / Input
    let chat_chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Length(4), // Chat history
            Constraint::Length(3), // Input field
        ])
        .split(chunks[2]);

    let chat_items: Vec<ListItem> = app.chat_history.iter().rev().take(3).map(|s| ListItem::new(Line::from(s.as_str()))).collect();
    let chat_list = List::new(chat_items).block(Block::default().title(" Chat ").borders(Borders::ALL));
    frame.render_widget(chat_list, chat_chunks[0]);

    let input = Paragraph::new(app.input.as_str())
        .style(Style::default().fg(Color::Yellow))
        .block(Block::default().borders(Borders::ALL).title(" Input "));
    frame.render_widget(input, chat_chunks[1]);

    // Footer
    let footer = Paragraph::new(Line::from(vec![
        Span::raw("["),
        Span::styled("↑/↓", Style::default().fg(Color::Yellow)),
        Span::raw(" Navigate ] "),
        Span::raw("["),
        Span::styled("Enter", Style::default().fg(Color::Yellow)),
        Span::raw(" Submit ] "),
        Span::raw("["),
        Span::styled("q", Style::default().fg(Color::Yellow)),
        Span::raw(" Quit ] "),
    ]))
    .block(Block::default().borders(Borders::ALL).title(" Controls "));
    frame.render_widget(footer, chunks[3]);
}

#[tokio::main]
async fn main() -> io::Result<()> {
    // Initialize logging
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::from_default_env()
                .add_directive(tracing::Level::INFO.into()),
        )
        .init();

    info!("Starting ITHERIS TUI - Real-time gRPC Monitor");

    // Set up terminal
    enable_raw_mode()?;
    let mut stdout = io::stdout();
    execute!(
        stdout,
        EnterAlternateScreen,
        EnableMouseCapture
    )?;

    let backend = CrosstermBackend::new(stdout);
    let mut terminal = Terminal::new(backend)?;

    // Create application state
    let app = App::new();
    
    // Connect to gRPC
    let addr = "http://localhost:9090";
    let client_res: Result<WardenServiceClient<tonic::transport::Channel>, _> = WardenServiceClient::connect(addr).await;

    let telemetry_clone = Arc::clone(&app.telemetry);
    let decisions_clone = Arc::clone(&app.decisions);
    let connected_clone = Arc::clone(&app.connected);

    let mut client_opt = None;

    if let Ok(client) = client_res {
        connected_clone.store(true, Ordering::Release);

        // Spawn telemetry stream task
        let mut tel_client = client.clone();
        let connected_tel = Arc::clone(&connected_clone);
        let tel_store = Arc::clone(&telemetry_clone);
        tokio::spawn(async move {
            let request = TelemetryRequest {
                interval_ms: 500,
                include_agents: true,
                include_ipc_latency: true,
                metric_categories: vec![],
            };

            let stream = tokio_stream::iter(vec![request]);
            if let Ok(response) = tel_client.stream_telemetry(stream).await {
                let mut stream = response.into_inner();
                while let Ok(Some(telemetry)) = stream.message().await {
                    let mut guard = tel_store.lock().await;
                    *guard = Some(telemetry);
                }
            }
            connected_tel.store(false, Ordering::Release);
        });

        // Spawn decisions stream task
        let mut dec_client = client.clone();
        let dec_store = Arc::clone(&decisions_clone);
        tokio::spawn(async move {
            let request = DecisionRequest::default();
            if let Ok(response) = dec_client.stream_decisions(request).await {
                let mut stream = response.into_inner();
                while let Ok(Some(event)) = stream.message().await {
                    let mut guard = dec_store.lock().await;
                    guard.push(event);
                }
            }
        });

        // Spawn events stream task
        let event_client = client.clone();
        let events_store = Arc::clone(&app.live_events);
        tokio::spawn(async move {
            if let Err(e) = crate::event_client::start_event_subscriber(event_client, events_store).await {
                error!("[FATAL] Event subscriber failed: {}", e);
            }
        });

        client_opt = Some(client);
    }

    // Main event loop
    let result = run_app(&mut terminal, app, client_opt).await;

    // Cleanup
    disable_raw_mode()?;
    execute!(
        terminal.backend_mut(),
        LeaveAlternateScreen,
        DisableMouseCapture
    )?;
    terminal.show_cursor()?;

    if let Err(e) = result {
        error!("Application error: {}", e);
    }

    info!("ITHERIS TUI shutdown complete");
    Ok(())
}

async fn run_app(
    terminal: &mut Terminal<CrosstermBackend<std::io::Stdout>>,
    mut app: App,
    client: Option<WardenServiceClient<tonic::transport::Channel>>,
) -> io::Result<()> {
    let tick_rate = Duration::from_millis(100);
    
    loop {
        {
            let tel_guard = app.telemetry.lock().await;
            let dec_guard = app.decisions.lock().await;

            // Render the UI
            terminal.draw(|f| render(f, &app, &tel_guard, &dec_guard))?;
        }

        // Poll for events
        if event::poll(tick_rate).map_err(|e| io::Error::new(io::ErrorKind::Other, e))? {
            if let Event::Key(key) = event::read().map_err(|e| io::Error::new(io::ErrorKind::Other, e))? {
                if key.kind == KeyEventKind::Press {
                    match key.code {
                        KeyCode::Char('q') | KeyCode::Char('Q') => {
                            app.toggle_quit();
                            break;
                        }
                        KeyCode::Up | KeyCode::Char('k') => {
                            app.move_selection_up();
                        }
                        KeyCode::Down | KeyCode::Char('j') => {
                            app.move_selection_down();
                        }
                        KeyCode::Char(c) => {
                            app.input.push(c);
                        }
                        KeyCode::Backspace => {
                            app.input.pop();
                        }
                        KeyCode::Enter => {
                            let input = app.input.clone();
                            if !input.is_empty() {
                                app.chat_history.push(format!("User: {}", input));
                                app.input.clear();

                                // Send to daemon
                                if let Some(ref c) = client {
                                    let mut c = c.clone();
                                    tokio::spawn(async move {
                                        let request = ProposalRequest {
                                            proposal_id: uuid::Uuid::new_v4().to_string(),
                                            agent_id: "user_assistant".to_string(),
                                            agent_type: AgentType::Executor as i32,
                                            decision: input,
                                            confidence: 1.0,
                                            reasoning: "User requested action via TUI".to_string(),
                                            evidence: vec![],
                                            metadata: std::collections::HashMap::new(),
                                            risk_level: RiskLevel::Medium as i32,
                                        };
                                        let _ = c.submit_proposal(request).await;
                                    });
                                }
                            }
                        }
                        _ => {}
                    }
                }
            }
        }

        // Check quit flag
        if app.should_quit.load(Ordering::SeqCst) {
            break;
        }
    }

    Ok(())
}
