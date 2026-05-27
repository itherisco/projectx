//! # LLM Client - Chat Response Generation
//!
//! Provides async HTTP client for Groq API to generate intelligent chat responses.
//! Supports conversation context and system prompts.

use serde::{Deserialize, Serialize};
use std::time::Duration;

const GROQ_API_BASE: &str = "https://api.groq.com/openai/v1";
const DEFAULT_MODEL: &str = "llama-3.1-8b-instant";
const DEFAULT_TIMEOUT_SECS: u64 = 30;
const MAX_RETRIES: u32 = 2;

/// LLM message for chat completion
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Message {
    pub role: String,
    pub content: String,
}

impl Message {
    pub fn system(content: impl Into<String>) -> Self {
        Self {
            role: "system".to_string(),
            content: content.into(),
        }
    }

    pub fn user(content: impl Into<String>) -> Self {
        Self {
            role: "user".to_string(),
            content: content.into(),
        }
    }

    pub fn assistant(content: impl Into<String>) -> Self {
        Self {
            role: "assistant".to_string(),
            content: content.into(),
        }
    }
}

/// Chat completion request
#[derive(Debug, Serialize)]
struct ChatCompletionRequest {
    model: String,
    messages: Vec<Message>,
    temperature: f32,
    max_tokens: i32,
    stream: bool,
}

/// Chat completion response
#[derive(Debug, Deserialize)]
struct ChatCompletionResponse {
    choices: Vec<Choice>,
    usage: Option<Usage>,
}

#[derive(Debug, Deserialize)]
struct Choice {
    message: ResponseMessage,
    finish_reason: Option<String>,
}

#[derive(Debug, Deserialize)]
struct ResponseMessage {
    #[allow(dead_code)]
    role: String,
    content: String,
}

#[derive(Debug, Deserialize)]
struct Usage {
    #[allow(dead_code)]
    prompt_tokens: i32,
    #[allow(dead_code)]
    completion_tokens: i32,
    total_tokens: i32,
}

/// LLM response with metadata
#[derive(Debug, Clone)]
pub struct LLMResponse {
    pub content: String,
    pub tokens_used: i32,
    pub finish_reason: String,
}

/// LLM Client for chat completions
#[derive(Clone)]
pub struct LLMClient {
    client: reqwest::Client,
    api_key: String,
    model: String,
    system_prompt: String,
}

impl LLMClient {
    /// Create new LLM client from environment
    /// SECURITY: Only creates client if offline mode is disabled AND API key is present
    pub fn new() -> Option<Self> {
        // SECURITY FIX: Check offline mode before allowing external LLM connections
        let offline_mode = std::env::var("JULIA_OFFLINE")
            .map(|v| v == "true" || v == "1")
            .unwrap_or(false);
        
        let offline_transition = std::env::var("ITHERIS_OFFLINE_MODE")
            .map(|v| v == "true" || v == "1")
            .unwrap_or(false);
        
        // Block external LLM in offline mode - prevents SIGKILL violations
        if offline_mode || offline_transition {
            log::debug!("LLM client disabled: offline mode active");
            return None;
        }
        
        let api_key = std::env::var("ITHERIS_GROQ_API_KEY").ok()?;

        let model = std::env::var("GROQ_MODEL").unwrap_or_else(|_| DEFAULT_MODEL.to_string());

        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(DEFAULT_TIMEOUT_SECS))
            .build()
            .ok()?;

        let system_prompt = std::env::var("ITHERIS_SYSTEM_PROMPT")
            .ok()
            .unwrap_or_else(Self::default_system_prompt);

        Some(Self {
            client,
            api_key,
            model,
            system_prompt,
        })
    }

    /// Create with explicit API key
    pub fn with_api_key(api_key: impl Into<String>) -> Option<Self> {
        let model = std::env::var("GROQ_MODEL").unwrap_or_else(|_| DEFAULT_MODEL.to_string());

        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(DEFAULT_TIMEOUT_SECS))
            .build()
            .ok()?;

        let system_prompt = std::env::var("ITHERIS_SYSTEM_PROMPT")
            .ok()
            .unwrap_or_else(Self::default_system_prompt);

        Some(Self {
            client,
            api_key: api_key.into(),
            model,
            system_prompt,
        })
    }

    /// Default system prompt for Itheris assistant
    fn default_system_prompt() -> String {
        r#"You are Itheris, an autonomous AI assistant with access to system capabilities.

Your role:
- Answer user questions helpfully and accurately
- Execute system commands when requested
- Maintain a professional but friendly tone

Available capabilities:
- System monitoring (CPU, memory, disk usage)
- File operations (read, write, browse)
- Process management
- Network monitoring
- Calendar and email integration (when configured)
- IoT device control (when configured)

Security:
- Never execute destructive commands without confirmation
- Respect scope boundaries
- Log all actions for audit

Respond concisely but completely. When executing commands, explain what you're doing."#
            .to_string()
    }

    /// Check if LLM is available
    pub fn is_available(&self) -> bool {
        !self.api_key.is_empty()
    }

    /// Generate chat completion
    pub async fn chat(&self, messages: Vec<Message>) -> Result<LLMResponse, String> {
        let mut all_messages = vec![Message::system(&self.system_prompt)];
        all_messages.extend(messages);

        let request = ChatCompletionRequest {
            model: self.model.clone(),
            messages: all_messages,
            temperature: 0.7,
            max_tokens: 1024,
            stream: false,
        };

        let url = format!("{}/chat/completions", GROQ_API_BASE);

        for attempt in 0..MAX_RETRIES {
            match self.try_chat(&url, &request).await {
                Ok(response) => return Ok(response),
                Err(e) => {
                    if attempt < MAX_RETRIES - 1 {
                        log::warn!(
                            "LLM request failed (attempt {}): {}, retrying...",
                            attempt + 1,
                            e
                        );
                        tokio::time::sleep(Duration::from_millis(500u64 * (attempt as u64 + 1)))
                            .await;
                    } else {
                        return Err(e);
                    }
                }
            }
        }

        Err("Max retries exceeded".to_string())
    }

    async fn try_chat(
        &self,
        url: &str,
        request: &ChatCompletionRequest,
    ) -> Result<LLMResponse, String> {
        let response = self
            .client
            .post(url)
            .header("Authorization", format!("Bearer {}", self.api_key))
            .header("Content-Type", "application/json")
            .json(request)
            .send()
            .await
            .map_err(|e| format!("HTTP request failed: {}", e))?;

        let status = response.status();

        if !status.is_success() {
            let error_text = response
                .text()
                .await
                .unwrap_or_else(|_| "Unknown error".to_string());
            return Err(format!("API error ({}): {}", status, error_text));
        }

        let completion: ChatCompletionResponse = response
            .json()
            .await
            .map_err(|e| format!("Failed to parse response: {}", e))?;

        if completion.choices.is_empty() {
            return Err("No response choices returned".to_string());
        }

        let choice = &completion.choices[0];

        Ok(LLMResponse {
            content: choice.message.content.clone(),
            tokens_used: completion
                .usage
                .as_ref()
                .map(|u| u.total_tokens)
                .unwrap_or(0),
            finish_reason: choice
                .finish_reason
                .clone()
                .unwrap_or_else(|| "unknown".to_string()),
        })
    }

    /// Quick chat with single user message
    pub async fn quick_chat(&self, user_message: impl Into<String>) -> Result<String, String> {
        let messages = vec![Message::user(user_message)];
        let response = self.chat(messages).await?;
        Ok(response.content)
    }

    /// Set custom system prompt
    pub fn set_system_prompt(&mut self, prompt: impl Into<String>) {
        self.system_prompt = prompt.into();
    }
}

/// Create LLM client or return None if not configured
pub fn create_llm_client() -> Option<LLMClient> {
    LLMClient::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_message_creation() {
        let system = Message::system("You are a helpful assistant");
        assert_eq!(system.role, "system");
        assert_eq!(system.content, "You are a helpful assistant");

        let user = Message::user("Hello");
        assert_eq!(user.role, "user");
        assert_eq!(user.content, "Hello");

        let assistant = Message::assistant("Hi there!");
        assert_eq!(assistant.role, "assistant");
        assert_eq!(assistant.content, "Hi there!");
    }

    #[test]
    fn test_client_without_api_key() {
        // Should return None when ITHERIS_GROQ_API_KEY is not set
        std::env::remove_var("ITHERIS_GROQ_API_KEY");
        let client = LLMClient::new();
        assert!(client.is_none());
    }
}
