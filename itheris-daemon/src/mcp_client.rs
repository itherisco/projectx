//! # MCP Client - Model Context Protocol Integration
//!
//! Provides Rust-side MCP client for connecting to community MCP servers.
//! All tool calls are gated through the existing LEP/safety infrastructure.

use std::collections::HashMap;
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::sync::{mpsc, oneshot, RwLock};

use crate::scope::ScopeEnforcer;
use crate::orchestrator::ClawResult;

/// MCP tool call result passed to Julia brain
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct McpToolResult {
    pub tool_name: String,
    pub success: bool,
    pub content: Value,
    pub error: Option<String>,
}

/// Configuration for an MCP server
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct McpServerConfig {
    pub name: String,
    pub command: String,
    pub args: Vec<String>,
    #[serde(default)]
    pub enabled: bool,
}

/// MCP Client - manages connections to MCP servers
pub struct McpClient {
    servers: Arc<RwLock<HashMap<String, McpServerHandle>>>,
    scope: Arc<ScopeEnforcer>,
}

/// Internal handle for connected MCP server
struct McpServerHandle {
    #[allow(dead_code)]
    config: McpServerConfig,
    request_tx: mpsc::Sender<McpRequest>,
}

/// Internal MCP request with response channel
struct McpRequest {
    id: String,
    tool_name: String,
    params: Value,
    response_tx: oneshot::Sender<Result<McpToolResult, String>>,
}

impl McpClient {
    pub fn new(scope: Arc<ScopeEnforcer>) -> Self {
        Self {
            servers: Arc::new(RwLock::new(HashMap::new())),
            scope,
        }
    }

    /// Load MCP server configuration from environment
    pub fn load_default_config() -> HashMap<String, McpServerConfig> {
        let mut config = HashMap::new();

        // Filesystem MCP server - for local file operations
        let fs_enabled = std::env::var("ITHERIS_MCP_FILESYSTEM")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(false);
        config.insert("filesystem".to_string(), McpServerConfig {
            name: "filesystem".to_string(),
            command: std::env::var("ITHERIS_MCP_FS_COMMAND")
                .unwrap_or_else(|_| "npx".to_string()),
            args: vec![
                "-y".to_string(),
                "@modelcontextprotocol/server-filesystem".to_string(),
            ],
            enabled: fs_enabled,
        });

        // Shell MCP server - for safe terminal execution
        let shell_enabled = std::env::var("ITHERIS_MCP_SHELL")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(false);
        config.insert("shell".to_string(), McpServerConfig {
            name: "shell".to_string(),
            command: std::env::var("ITHERIS_MCP_SHELL_COMMAND")
                .unwrap_or_else(|_| "npx".to_string()),
            args: vec![
                "-y".to_string(),
                "@modelcontextprotocol/server-shell".to_string(),
            ],
            enabled: shell_enabled,
        });

        config
    }

    /// Connect to an MCP server via stdio JSON-RPC
    pub async fn connect_server(&self, config: McpServerConfig) -> Result<String, String> {
        let server_key = config.name.clone();

        let (request_tx, _request_rx) = mpsc::channel::<McpRequest>(32);

        // Spawn task to handle MCP protocol communication (placeholder)
        tokio::spawn(async move {
            // Placeholder - actual implementation would manage stdio JSON-RPC
        });

        let handle = McpServerHandle {
            config,
            request_tx,
        };

        self.servers.write().await.insert(server_key.clone(), handle);
        Ok(server_key)
    }

    /// Call an MCP tool through the Rust kernel (fail-closed)
    pub async fn call_tool(
        &self,
        _server_name: &str,
        _tool_name: &str,
        _params: Value,
    ) -> Result<McpToolResult, String> {
        Err("MCP client not fully implemented".to_string())
    }

    /// List available tools from a server
    pub async fn list_tools(&self, _server_name: &str) -> Result<Vec<String>, String> {
        // Placeholder - real implementation needs to send tools/list request
        Ok(vec![])
    }
}

/// MCP Actuator - bridges MCP tools to Itheris actuator framework
pub struct McpActuator;

impl McpActuator {
    pub fn meta() -> serde_json::Value {
        serde_json::json!({
            "id": "mcp_actuator",
            "name": "MCP Tool Caller",
            "description": "Execute MCP tools through fail-closed Rust kernel",
            "inputs": { "server": "string", "tool": "string", "params": "object" },
            "outputs": { "success": "bool", "content": "object" },
            "cost": 0.1,
            "risk": "medium",
            "reversible": true
        })
    }

    /// Execute MCP tool call (called from orchestrator)
    pub async fn execute(
        client: &McpClient,
        _server_name: &str,
        _tool_name: &str,
        _params: serde_json::Value,
    ) -> Result<ClawResult, String> {
        Err("MCP actuator not fully implemented".to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_mcp_meta() {
        let meta = McpActuator::meta();
        assert_eq!(meta["id"], "mcp_actuator");
        assert_eq!(meta["inputs"]["server"], "string");
    }

    #[test]
    fn test_default_config() {
        let config = McpClient::load_default_config();
        assert!(config.contains_key("filesystem"));
        assert!(config.contains_key("shell"));
    }
}