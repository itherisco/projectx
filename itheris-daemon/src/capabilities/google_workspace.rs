//! # Google Workspace Warden Capability
//!
//! Secure OAuth token management and Google Workspace API execution.
//! Tokens are stored in the encrypted vault (AES-256-GCM sealed) and
//! optionally TPM-sealed if hardware is available.
//!
//! ## Security Properties
//! - OAuth tokens never leave Rust memory unencrypted
//! - Tokens can be sealed to TPM PCRs for hardware-bound storage
//! - ZMQ IPC only transmits sanitized data, never raw tokens

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::Arc;
use thiserror::Error;
use tokio::sync::Mutex;

use crate::secrets::{is_unlocked_global, get_global, store_global};

#[derive(Error, Debug)]
pub enum GoogleWorkspaceError {
    #[error("Authentication error: {0}")]
    AuthError(String),
    
    #[error("API error: {0}")]
    ApiError(String),
    
    #[error("Vault locked - cannot access tokens")]
    VaultLocked,
    
    #[error("Invalid intent: {0}")]
    InvalidIntent(String),
}

const OAUTH_CLIENT_ID_KEY: &str = "google_oauth_client_id";
const OAUTH_CLIENT_SECRET_KEY: &str = "google_oauth_client_secret";
const OAUTH_REFRESH_TOKEN_KEY: &str = "google_oauth_refresh_token";

pub struct WorkspaceWarden {
    http_client: reqwest::Client,
    access_token: Arc<Mutex<Option<String>>>,
}

impl WorkspaceWarden {
    pub fn new() -> Self {
        Self {
            http_client: reqwest::Client::new(),
            access_token: Arc::new(Mutex::new(None)),
        }
    }

    pub async fn initialize(&self, client_id: &str, client_secret: &str, refresh_token: &str) -> Result<(), GoogleWorkspaceError> {
        if !is_unlocked_global() {
            return Err(GoogleWorkspaceError::VaultLocked);
        }

        store_global(OAUTH_CLIENT_ID_KEY, client_id)
            .map_err(|e| GoogleWorkspaceError::AuthError(e.to_string()))?;
        
        log::info!("[WARDEN] Stored Google OAuth client ID in encrypted vault");
        
        store_global(OAUTH_CLIENT_SECRET_KEY, client_secret)
            .map_err(|e| GoogleWorkspaceError::AuthError(e.to_string()))?;
        
        store_global(OAUTH_REFRESH_TOKEN_KEY, refresh_token)
            .map_err(|e| GoogleWorkspaceError::AuthError(e.to_string()))?;

        self.refresh_access_token().await?;

        Ok(())
    }

    async fn refresh_access_token(&self) -> Result<(), GoogleWorkspaceError> {
        let refresh_token = get_refresh_token()?;
        let client_id = get_oauth_client_id()?;
        let client_secret = get_oauth_client_secret()?;

        let params: [(&str, &str); 4] = [
            ("client_id", client_id.as_str()),
            ("client_secret", client_secret.as_str()),
            ("refresh_token", refresh_token.as_str()),
            ("grant_type", "refresh_token"),
        ];

        let resp = self.http_client
            .post("https://oauth2.googleapis.com/token")
            .form(&params)
            .send()
            .await
            .map_err(|e| GoogleWorkspaceError::AuthError(e.to_string()))?;

        if !resp.status().is_success() {
            return Err(GoogleWorkspaceError::AuthError(format!(
                "Token refresh failed: HTTP {}",
                resp.status()
            )));
        }

        let token_response: TokenResponse = resp
            .json()
            .await
            .map_err(|e| GoogleWorkspaceError::AuthError(e.to_string()))?;

        {
            let mut token = self.access_token.lock().await;
            *token = Some(token_response.access_token.clone());
        }

        log::info!("[WARDEN] OAuth access token refreshed");
        Ok(())
    }

    pub async fn execute_intent(&self, intent: &str, payload: Value) -> Result<Value, String> {
        if !is_unlocked_global() {
            return Err("Vault locked".to_string());
        }

        let token = {
            let token_guard = self.access_token.lock().await;
            token_guard.clone()
        };

        let token = match token {
            Some(t) => t,
            None => {
                self.refresh_access_token().await.map_err(|e| e.to_string())?;
                self.access_token.lock().await.clone().ok_or_else(|| "Token unavailable".to_string())?
            }
        };

        match intent {
            "fetch_recent_emails" => self.fetch_recent_emails(&token, payload).await,
            "create_calendar_block" => self.create_calendar_block(&token, payload).await,
            "stage_email_draft" => self.stage_email_draft(&token, payload).await,
            _ => Err(format!("UNAUTHORIZED_INTENT: {}", intent))
        }
    }

    async fn fetch_recent_emails(&self, token: &str, payload: Value) -> Result<Value, String> {
        let max_results = payload.get("max_results")
            .and_then(|v| v.as_u64())
            .unwrap_or(20)
            .min(100);

        let resp = self.http_client
            .get("https://gmail.googleapis.com/gmail/v1/users/me/messages")
            .bearer_auth(token)
            .query(&[("maxResults", max_results)])
            .send()
            .await
            .map_err(|e| e.to_string())?;

        let mut data: Value = resp.json().await.map_err(|e| e.to_string())?;
        
        if let Some(messages) = data.get("messages").and_then(|m| m.as_array()).cloned() {
            if let Some(obj) = data.get_mut("messages") {
                for message in messages {
                    if let Some(msg_id) = message.get("id").and_then(|v| v.as_str()) {
                        if let Ok(full_msg) = self.fetch_email_full(token, msg_id).await {
                            if let Some(arr) = obj.as_array_mut() {
                                for m in arr.iter_mut() {
                                    if m.get("id").and_then(|v| v.as_str()) == Some(msg_id) {
                                        if let Some(thread_id) = full_msg.get("threadId") {
                                            m["threadId"] = thread_id.clone();
                                        }
                                        if let Some(snippet) = full_msg.get("snippet") {
                                            m["snippet"] = snippet.clone();
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        Ok(data)
    }

    async fn fetch_email_full(&self, token: &str, msg_id: &str) -> Result<Value, String> {
        let resp = self.http_client
            .get(format!("https://gmail.googleapis.com/gmail/v1/users/me/messages/{}", msg_id))
            .bearer_auth(token)
            .send()
            .await
            .map_err(|e| e.to_string())?;

        resp.json().await.map_err(|e| e.to_string())
    }

    async fn create_calendar_block(&self, token: &str, payload: Value) -> Result<Value, String> {
        let start = payload.get("start")
            .and_then(|v| v.as_str())
            .ok_or("start time required")?;
        
        let duration = payload.get("duration")
            .and_then(|v| v.as_u64())
            .unwrap_or(60);

        let title = payload.get("title")
            .and_then(|v| v.as_str())
            .unwrap_or("[Itheris] Deep Work Sprint");

        let end_time = chrono::DateTime::parse_from_rfc3339(start)
            .map(|dt| (dt + chrono::Duration::minutes(duration as i64)).to_rfc3339())
            .unwrap_or_else(|_| start.to_string());

        let event = serde_json::json!({
            "summary": title,
            "start": {
                "dateTime": start,
                "timeZone": "UTC"
            },
            "end": {
                "dateTime": end_time,
                "timeZone": "UTC"
            }
        });

        let resp = self.http_client
            .post("https://www.googleapis.com/calendar/v3/calendars/primary/events")
            .bearer_auth(token)
            .json(&event)
            .send()
            .await
            .map_err(|e| e.to_string())?;

        let created: Value = resp.json().await.map_err(|e| e.to_string())?;
        
        Ok(serde_json::json!({
            "status": "success",
            "event_id": created.get("id").and_then(|v| v.as_str()).unwrap_or("unknown")
        }))
    }

    async fn stage_email_draft(&self, token: &str, payload: Value) -> Result<Value, String> {
        let thread_id = payload.get("thread_id")
            .and_then(|v| v.as_str())
            .ok_or("thread_id required")?;
        
        let draft_body = payload.get("draft_body")
            .and_then(|v| v.as_str())
            .ok_or("draft_body required")?;

        let draft = serde_json::json!({
            "message": {
                "threadId": thread_id,
                "raw": base64_encode_rfc285(draft_body)
            }
        });

        let resp = self.http_client
            .post("https://gmail.googleapis.com/gmail/v1/users/me/drafts")
            .bearer_auth(token)
            .json(&draft)
            .send()
            .await
            .map_err(|e| e.to_string())?;

        let result: Value = resp.json().await.map_err(|e| e.to_string())?;

        Ok(serde_json::json!({
            "status": "success",
            "draft_id": result.get("id").and_then(|v| v.as_str()).unwrap_or("unknown")
        }))
    }
}

#[derive(Debug, Serialize, Deserialize)]
struct TokenResponse {
    access_token: String,
    expires_in: u64,
    token_type: String,
    scope: String,
}

fn get_refresh_token() -> Result<String, GoogleWorkspaceError> {
    get_global(OAUTH_REFRESH_TOKEN_KEY)
        .map_err(|_| GoogleWorkspaceError::VaultLocked)
}

fn get_oauth_client_id() -> Result<String, GoogleWorkspaceError> {
    get_global(OAUTH_CLIENT_ID_KEY)
        .map_err(|_| GoogleWorkspaceError::VaultLocked)
}

fn get_oauth_client_secret() -> Result<String, GoogleWorkspaceError> {
    get_global(OAUTH_CLIENT_SECRET_KEY)
        .map_err(|_| GoogleWorkspaceError::VaultLocked)
}

fn base64_encode_rfc285(s: &str) -> String {
    URL_SAFE_NO_PAD.encode(s)
}

pub async fn handle_zmq_intent(payload: &str) -> Result<String, String> {
    let intent_request: IntentRequest = serde_json::from_str(payload)
        .map_err(|e| format!("Invalid intent request: {}", e))?;

    let warden = WorkspaceWarden::new();
    
    let result = warden.execute_intent(&intent_request.intent, intent_request.payload).await?;
    
    serde_json::to_string(&result).map_err(|e| e.to_string())
}

#[derive(Debug, Serialize, Deserialize)]
pub struct IntentRequest {
    pub intent: String,
    pub payload: Value,
}