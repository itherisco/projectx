mod handlers;

use std::process::{Command, Stdio};
use std::io::{Write, BufReader, BufRead};
use std::sync::Arc;
use tokio::sync::Mutex;
use tokio::net::UdpSocket;
use serde::{Deserialize, Serialize};
use std::time::Duration;
use tokio::time::sleep;

#[derive(Serialize, Deserialize, Debug)]
struct UipPayload {
    brick_id: String,
    category: String,
    priority: u32,
    payload: serde_json::Value,
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    println!("🚀 Starting ITHERIS Warden (Nervous System)...");

    let udp_socket = UdpSocket::bind("127.0.0.1:9000").await?;
    let udp_socket = Arc::new(udp_socket);

    let current_brain_stdin: Arc<Mutex<Option<std::process::ChildStdin>>> = Arc::new(Mutex::new(None));

    let stdin_for_udp = Arc::clone(&current_brain_stdin);
    let udp_socket_clone = Arc::clone(&udp_socket);
    tokio::spawn(async move {
        let mut buf = [0u8; 4096];
        loop {
            if let Ok((size, _src)) = udp_socket_clone.recv_from(&mut buf).await {
                let msg = String::from_utf8_lossy(&buf[..size]);
                let payload_to_send = if let Ok(uip_data) = serde_json::from_str::<UipPayload>(&msg) {
                    Some(serde_json::to_string(&uip_data).unwrap())
                } else if let Ok(json_data) = serde_json::from_str::<serde_json::Value>(&msg) {
                    Some(json_data.to_string())
                } else {
                    None
                };

                if let Some(payload) = payload_to_send {
                    let mut stdin_lock = stdin_for_udp.lock().await;
                    if let Some(ref mut stdin) = *stdin_lock {
                        let _ = dispatch_to_brain(stdin, "LEGO_EVENT", &payload);
                    }
                }
            }
            sleep(Duration::from_millis(10)).await;
        }
    });

    loop {
        println!("🧠 Spawning Julia Cortex...");
        let mut child = Command::new("julia")
            .arg("--project=./adaptive-kernel")
            .arg("ItherisCore.jl")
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

        let action_handle = tokio::spawn(async move {
            for line in stdout_reader.lines() {
                if let Ok(cmd) = line {
                    if cmd.starts_with("ITH_ACTION|") {
                        handle_julia_action(&cmd, &stdin_for_actions).await;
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
        sleep(Duration::from_secs(5)).await;
    }
}

fn dispatch_to_brain(stdin: &mut dyn Write, event_type: &str, data: &str) -> std::io::Result<()> {
    writeln!(stdin, "ITH_EVENT|{}|{}", event_type, data)?;
    stdin.flush()
}

async fn handle_julia_action(action_str: &str, stdin_ref: &Arc<Mutex<Option<std::process::ChildStdin>>>) {
    let parts: Vec<&str> = action_str.split('|').collect();
    if parts.len() < 3 { return; }

    let action_type = parts[1];
    let data = parts[2];

    match action_type {
        "SHELL" => {
            println!("Executing Shell Lego: {}", data);
            let output = Command::new("sh").arg("-c").arg(data).output();
            if let Ok(out) = output {
                let stdout_str = String::from_utf8_lossy(&out.stdout);
                let stderr_str = String::from_utf8_lossy(&out.stderr);

                let response = serde_json::json!({
                    "command": data,
                    "stdout": stdout_str,
                    "stderr": stderr_str,
                    "status": out.status.code()
                });

                let mut stdin_lock = stdin_ref.lock().await;
                if let Some(ref mut stdin) = *stdin_lock {
                    let _ = dispatch_to_brain(stdin, "SHELL_RESULT", &response.to_string());
                }
            }
        },
        "VISION" => {
            println!("Warden Vision Task: {}", data);
        },
        "NETWORK" => {
            println!("Warden Network Task: Handling request...");
            match handlers::network::handle_webhook(data).await {
                Ok(resp) => {
                    let mut stdin_lock = stdin_ref.lock().await;
                    if let Some(ref mut stdin) = *stdin_lock {
                        let _ = dispatch_to_brain(stdin, "NETWORK_RESULT", &resp);
                    }
                },
                Err(e) => println!("Network error: {}", e),
            }
        },
        _ => println!("Unknown action: {}", action_type),
    }
}
