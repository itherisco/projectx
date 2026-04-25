use serde::{Deserialize, Serialize};
use tokio::net::UnixStream;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, WriteHalf};
use std::path::Path;

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct IpcMessage {
    pub intent: String,
    pub target: String,
    pub params: serde_json::Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub flow_token: Option<String>,
}

pub struct SocketClient {
    path: String,
}

impl SocketClient {
    pub fn new(path: &str) -> Self {
        Self {
            path: path.to_string(),
        }
    }

    pub async fn connect(&self) -> Result<UnixStream, String> {
        if !Path::new(&self.path).exists() {
            return Err(format!("Socket not found at {}", self.path));
        }
        UnixStream::connect(&self.path)
            .await
            .map_err(|e| format!("Failed to connect to socket: {}", e))
    }

    pub async fn send_message(writer: &mut WriteHalf<UnixStream>, msg: &IpcMessage) -> Result<(), String> {
        let json = serde_json::to_string(msg).map_err(|e| e.to_string())?;
        writer.write_all(format!("{}\n", json).as_bytes())
            .await
            .map_err(|e| e.to_string())?;
        writer.flush().await.map_err(|e| e.to_string())?;
        Ok(())
    }
}
