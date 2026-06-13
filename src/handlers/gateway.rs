//! Gateway action handler - processes fetch requests via file-based IPC

use std::sync::Arc;
use tokio::sync::Mutex;
use crate::feed_gateway::{fetch_and_sanitize_feed, write_payload, FeedConfig};
use serde_json::Value;
use std::io::Write;

pub async fn handle_gateway_action(
    data: &str,
    stdin_ref: &Arc<Mutex<Option<std::process::ChildStdin>>>
) -> Result<(), String> {
    let payload: Value = serde_json::from_str(data)
        .map_err(|e| format!("Invalid JSON payload: {}", e))?;
    
    let url = payload["url"].as_str()
        .ok_or("Missing url in gateway request")?;
    
    let config = FeedConfig::default();
    
    match fetch_and_sanitize_feed(url, &config).await {
        Ok(feed_payload) => {
            let incoming_path = std::path::PathBuf::from(&config.incoming_dir);
            if let Ok(_path) = write_payload(&feed_payload, &incoming_path) {
                let response = serde_json::json!({
                    "status": "success",
                    "entry_count": feed_payload.entry_count
                });
                
                let mut stdin_lock = stdin_ref.lock().await;
                if let Some(ref mut stdin) = *stdin_lock {
                    let _ = writeln!(stdin, "ITH_EVENT|GATEWAY_RESULT|{}", response);
                }
            }
            Ok(())
        },
        Err(e) => {
            eprintln!("⚠️  Gateway fetch failed: {}", e);
            Err(e)
        }
    }
}