use crossterm::{
    event::{self, Event, KeyCode, KeyModifiers},
    execute,
    terminal::{disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen},
};
use ratatui::{
    backend::CrosstermBackend,
    layout::{Constraint, Direction, Layout, Rect},
    style::{Color, Style},
    widgets::{Block, Borders, List, ListItem, Paragraph, Clear},
    Frame, Terminal,
};
use std::{io, time::Duration};
use tokio::sync::mpsc;
use tokio::io::{AsyncBufReadExt, BufReader};

mod ipc;
mod perception;
use ipc::{IpcMessage, SocketClient};
use perception::PerceptionCollector;

#[derive(Clone, Debug)]
enum AppEvent {
    Input(event::KeyEvent),
    IpcIncoming(String),
    SystemAlert(String),
    PerceptionTick,
}

struct App {
    messages: Vec<String>,
    input: String,
    ghost_mode: bool,
    briefing: Option<String>,
    status: String,
    perception_data: Vec<String>,
    active_window: String,
}

impl App {
    fn new() -> Self {
        Self {
            messages: vec!["Welcome to ITHERIS Communication Layer".to_string()],
            input: String::new(),
            ghost_mode: false,
            briefing: None,
            status: "Disconnected".to_string(),
            perception_data: vec![],
            active_window: "Unknown".to_string(),
        }
    }
}

#[tokio::main]
async fn main() -> Result<(), io::Error> {
    // Setup terminal
    enable_raw_mode()?;
    let mut stdout = io::stdout();
    execute!(stdout, EnterAlternateScreen)?;
    let backend = CrosstermBackend::new(stdout);
    let mut terminal = Terminal::new(backend)?;

    let mut app = App::new();
    let (tx, mut rx) = mpsc::channel(100);

    // Input thread
    let tx_input = tx.clone();
    tokio::spawn(async move {
        loop {
            if event::poll(Duration::from_millis(100)).unwrap() {
                if let Event::Key(key) = event::read().unwrap() {
                    let _ = tx_input.send(AppEvent::Input(key)).await;
                }
            }
        }
    });

    // Perception thread
    let tx_perception = tx.clone();
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(Duration::from_secs(30));
        loop {
            interval.tick().await;
            let _ = tx_perception.send(AppEvent::PerceptionTick).await;
        }
    });

    // IPC task
    let socket_path = "/run/itheris/itheris.sock";
    let client = SocketClient::new(socket_path);
    let tx_ipc = tx.clone();

    let mut writer_opt = None;

    if let Ok(stream) = client.connect().await {
        let (read_half, write_half) = tokio::io::split(stream);
        writer_opt = Some(write_half);
        let _ = tx_ipc.send(AppEvent::SystemAlert("Connected to Warden".to_string())).await;

        tokio::spawn(async move {
            let mut reader = BufReader::new(read_half);
            let mut line = String::new();
            while let Ok(n) = reader.read_line(&mut line).await {
                if n == 0 { break; }
                let _ = tx_ipc.send(AppEvent::IpcIncoming(line.trim().to_string())).await;
                line.clear();
            }
        });
    }

    loop {
        terminal.draw(|f| ui(f, &app))?;

        if let Some(event) = rx.recv().await {
            match event {
                AppEvent::Input(key) => {
                    if key.modifiers.contains(KeyModifiers::ALT) && key.code == KeyCode::Char(' ') {
                        app.ghost_mode = !app.ghost_mode;
                    } else if app.ghost_mode {
                        match key.code {
                            KeyCode::Enter => {
                                if !app.input.is_empty() {
                                    let msg = IpcMessage {
                                        intent: "user_message".to_string(),
                                        target: "brain".to_string(),
                                        params: serde_json::json!({ "text": app.input }),
                                        flow_token: None,
                                    };

                                    if let Some(ref mut w) = writer_opt {
                                        if ipc::SocketClient::send_message(w, &msg).await.is_err() {
                                            app.messages.push("Failed to send message".to_string());
                                        } else {
                                            app.messages.push(format!("You: {}", app.input));
                                        }
                                    } else {
                                        app.messages.push("Error: Not connected to Warden".to_string());
                                    }
                                    app.input.clear();
                                    app.ghost_mode = false;
                                }
                            }
                            KeyCode::Char(c) => {
                                app.input.push(c);
                            }
                            KeyCode::Backspace => {
                                app.input.pop();
                            }
                            KeyCode::Esc => {
                                app.ghost_mode = false;
                                app.input.clear();
                            }
                            _ => {}
                        }
                    } else {
                        match key.code {
                            KeyCode::Char('q') => break,
                            KeyCode::Char('b') => {
                                if app.briefing.is_none() {
                                    app.briefing = Some("MORNING BRIEFING: System Healthy. No active threats.".to_string());
                                } else {
                                    app.briefing = None;
                                }
                            }
                            _ => {}
                        }
                    }
                }
                AppEvent::IpcIncoming(raw) => {
                    // Law #3: Dumb Terminal - Simple string handling
                    if let Ok(json) = serde_json::from_str::<serde_json::Value>(&raw) {
                        if let Some(content) = json.get("content").and_then(|v| v.as_str()) {
                             app.messages.push(format!("ITHERIS: {}", content));
                             if raw.contains("BRIEFING:") {
                                 app.briefing = Some(content.to_string());
                             }
                        } else if let Some(result) = json.get("result").and_then(|v| v.as_str()) {
                             app.messages.push(format!("ITHERIS: {}", result));
                        } else {
                             app.messages.push(format!("ITHERIS: {}", raw));
                        }
                    } else {
                         app.messages.push(format!("ITHERIS: {}", raw));
                    }
                }
                AppEvent::SystemAlert(alert) => {
                    app.messages.push(format!("System: {}", alert));
                    app.status = alert;
                }
                AppEvent::PerceptionTick => {
                    app.perception_data = PerceptionCollector::get_recent_commands(5);
                    app.active_window = PerceptionCollector::get_active_window_title();

                    if let Some(ref mut w) = writer_opt {
                        let msg = IpcMessage {
                            intent: "perception_update".to_string(),
                            target: "brain".to_string(),
                            params: serde_json::json!({
                                "recent_commands": app.perception_data,
                                "active_window": app.active_window
                            }),
                            flow_token: None,
                        };
                        let _ = ipc::SocketClient::send_message(w, &msg).await;
                    }
                }
            }
        }
    }

    // Restore terminal
    disable_raw_mode()?;
    execute!(terminal.backend_mut(), LeaveAlternateScreen)?;

    Ok(())
}

fn ui(f: &mut Frame, app: &App) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Length(3),
            Constraint::Min(10),
            Constraint::Length(3),
        ])
        .split(f.size());

    // Title / Status
    let title = Paragraph::new(format!(" ITHERIS COMM | Status: {} | 'b' for Briefing ", app.status))
        .block(Block::default().borders(Borders::ALL).title(" System "));
    f.render_widget(title, chunks[0]);

    // Message Log
    let messages: Vec<ListItem> = app.messages
        .iter()
        .rev()
        .map(|m| ListItem::new(m.as_str()))
        .collect();
    let messages_list = List::new(messages)
        .block(Block::default().borders(Borders::ALL).title(" Interaction Stream "));
    f.render_widget(messages_list, chunks[1]);

    // Perception Status
    let perception_text = format!(
        " Perception: {} commands buffered | Window: {} ",
        app.perception_data.len(),
        app.active_window
    );
    let perception = Paragraph::new(perception_text)
        .block(Block::default().borders(Borders::ALL).title(" Context Awareness "));
    f.render_widget(perception, chunks[2]);

    // Briefing Overlay
    if let Some(ref text) = app.briefing {
        let area = centered_rect(80, 60, f.size());
        f.render_widget(Clear, area);
        let briefing_block = Paragraph::new(text.as_str())
            .block(Block::default().borders(Borders::ALL).title(" Morning Briefing (Press 'b' to close) ")
                .border_style(Style::default().fg(Color::Cyan)))
            .wrap(ratatui::widgets::Wrap { trim: true });
        f.render_widget(briefing_block, area);
    }

    // Ghost Input Pop-up
    if app.ghost_mode {
        let area = centered_rect(60, 20, f.size());
        f.render_widget(Clear, area);
        let input_block = Paragraph::new(app.input.as_str())
            .block(Block::default().borders(Borders::ALL).title(" Ghost Input (Alt+Space to toggle) ")
                .border_style(Style::default().fg(Color::Yellow)));
        f.render_widget(input_block, area);
    }
}

fn centered_rect(percent_x: u16, percent_y: u16, r: Rect) -> Rect {
    let popup_layout = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Percentage((100 - percent_y) / 2),
            Constraint::Percentage(percent_y),
            Constraint::Percentage((100 - percent_y) / 2),
        ])
        .split(r);

    Layout::default()
        .direction(Direction::Horizontal)
        .constraints([
            Constraint::Percentage((100 - percent_x) / 2),
            Constraint::Percentage(percent_x),
            Constraint::Percentage((100 - percent_x) / 2),
        ])
        .split(popup_layout[1])[1]
}
