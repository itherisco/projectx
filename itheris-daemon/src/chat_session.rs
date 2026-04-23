//! # Chat Session Manager
//!
//! Manages conversation history and session state for chat interactions.
//! Provides in-memory storage with TTL-based cleanup.

use std::collections::HashMap;
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

const SESSION_TTL_SECONDS: u64 = 3600; // 1 hour
const MAX_MESSAGES_PER_SESSION: usize = 50;
const MAX_CONTEXT_MESSAGES: usize = 20; // Last 20 messages for LLM context

/// Single chat message
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChatMessage {
    pub role: String, // "user", "assistant", "system"
    pub content: String,
    pub timestamp: DateTime<Utc>,
    pub intent: Option<String>,
    pub metadata: Option<serde_json::Value>,
}

impl ChatMessage {
    pub fn new(role: impl Into<String>, content: impl Into<String>) -> Self {
        Self {
            role: role.into(),
            content: content.into(),
            timestamp: Utc::now(),
            intent: None,
            metadata: None,
        }
    }

    pub fn with_intent(mut self, intent: impl Into<String>) -> Self {
        self.intent = Some(intent.into());
        self
    }

    pub fn with_metadata(mut self, metadata: serde_json::Value) -> Self {
        self.metadata = Some(metadata);
        self
    }
}

/// Chat session with message history
#[derive(Debug, Clone)]
pub struct ChatSession {
    pub session_id: String,
    pub user_id: Option<String>,
    pub created_at: DateTime<Utc>,
    pub last_activity: Instant,
    pub messages: Vec<ChatMessage>,
    pub context_data: HashMap<String, String>, // e.g., extracted entities, user preferences
}

impl ChatSession {
    pub fn new(session_id: impl Into<String>) -> Self {
        let now = Utc::now();
        Self {
            session_id: session_id.into(),
            user_id: None,
            created_at: now,
            last_activity: Instant::now(),
            messages: Vec::new(),
            context_data: HashMap::new(),
        }
    }

    pub fn with_user_id(mut self, user_id: impl Into<String>) -> Self {
        self.user_id = Some(user_id.into());
        self
    }

    /// Add a message to the session
    pub fn add_message(&mut self, message: ChatMessage) {
        self.messages.push(message);
        self.last_activity = Instant::now();
        
        // Trim to max messages
        if self.messages.len() > MAX_MESSAGES_PER_SESSION {
            let excess = self.messages.len() - MAX_MESSAGES_PER_SESSION;
            self.messages.drain(0..excess);
        }
    }

    /// Get messages formatted for LLM context
    pub fn get_context_messages(&self) -> Vec<super::llm_client::Message> {
        // Get last N messages for context
        let start_idx = self.messages.len().saturating_sub(MAX_CONTEXT_MESSAGES);
        
        self.messages[start_idx..]
            .iter()
            .map(|msg| super::llm_client::Message {
                role: msg.role.clone(),
                content: msg.content.clone(),
            })
            .collect()
    }

    /// Get conversation summary
    pub fn get_summary(&self) -> serde_json::Value {
        serde_json::json!({
            "session_id": self.session_id,
            "user_id": self.user_id,
            "message_count": self.messages.len(),
            "created_at": self.created_at,
            "last_activity": self.last_activity.elapsed().as_secs(),
        })
    }

    /// Check if session has expired
    pub fn is_expired(&self) -> bool {
        self.last_activity.elapsed().as_secs() > SESSION_TTL_SECONDS
    }

    /// Set context data
    pub fn set_context(&mut self, key: impl Into<String>, value: impl Into<String>) {
        self.context_data.insert(key.into(), value.into());
    }

    /// Get context data
    pub fn get_context(&self, key: &str) -> Option<&String> {
        self.context_data.get(key)
    }
}

/// Thread-safe session manager
pub struct SessionManager {
    sessions: Arc<RwLock<HashMap<String, ChatSession>>>,
    last_cleanup: Arc<RwLock<Instant>>,
}

impl SessionManager {
    pub fn new() -> Self {
        Self {
            sessions: Arc::new(RwLock::new(HashMap::new())),
            last_cleanup: Arc::new(RwLock::new(Instant::now())),
        }
    }

    /// Create or get existing session
    pub fn get_or_create(&self, session_id: &str) -> Option<ChatSession> {
        self.cleanup_if_needed();
        
        let mut sessions = self.sessions.write().ok()?;
        
        if let Some(session) = sessions.get_mut(session_id) {
            // Update last activity
            session.last_activity = Instant::now();
            Some(session.clone())
        } else {
            // Create new session
            let session = ChatSession::new(session_id);
            sessions.insert(session_id.to_string(), session.clone());
            log::info!("Created new chat session: {}", session_id);
            Some(session)
        }
    }

    /// Get session if it exists and is not expired
    pub fn get(&self, session_id: &str) -> Option<ChatSession> {
        self.cleanup_if_needed();
        
        let mut sessions = self.sessions.write().ok()?;
        
        if let Some(session) = sessions.get_mut(session_id) {
            if session.is_expired() {
                log::info!("Session {} expired, removing", session_id);
                sessions.remove(session_id);
                None
            } else {
                session.last_activity = Instant::now();
                Some(session.clone())
            }
        } else {
            None
        }
    }

    /// Add message to session
    pub fn add_message(&self, session_id: &str, message: ChatMessage) -> bool {
        let mut sessions = match self.sessions.write() {
            Ok(s) => s,
            Err(_) => return false,
        };
        
        if let Some(session) = sessions.get_mut(session_id) {
            session.add_message(message);
            true
        } else {
            // Auto-create session
            let mut session = ChatSession::new(session_id);
            session.add_message(message);
            sessions.insert(session_id.to_string(), session);
            true
        }
    }

    /// Remove session
    pub fn remove(&self, session_id: &str) -> bool {
        let mut sessions = match self.sessions.write() {
            Ok(s) => s,
            Err(_) => return false,
        };
        
        sessions.remove(session_id).is_some()
    }

    /// Get all active sessions
    pub fn list_sessions(&self) -> Vec<String> {
        self.cleanup_if_needed();
        
        let sessions = match self.sessions.read() {
            Ok(s) => s,
            Err(_) => return Vec::new(),
        };
        
        sessions.keys().cloned().collect()
    }

    /// Get session count
    pub fn session_count(&self) -> usize {
        let sessions = match self.sessions.read() {
            Ok(s) => s,
            Err(_) => return 0,
        };
        
        sessions.len()
    }

    /// Cleanup expired sessions
    fn cleanup_if_needed(&self) {
        let should_cleanup = {
            let last = self.last_cleanup.read().unwrap();
            last.elapsed() > Duration::from_secs(300) // Cleanup every 5 minutes
        };
        
        if should_cleanup {
            self.cleanup();
        }
    }

    fn cleanup(&self) {
        let mut sessions = match self.sessions.write() {
            Ok(s) => s,
            Err(_) => return,
        };
        
        let before_count = sessions.len();
        sessions.retain(|id, session| {
            if session.is_expired() {
                log::info!("Cleaning up expired session: {}", id);
                false
            } else {
                true
            }
        });
        
        let removed = before_count - sessions.len();
        if removed > 0 {
            log::info!("Cleaned up {} expired sessions", removed);
        }
        
        if let Ok(mut last) = self.last_cleanup.write() {
            *last = Instant::now();
        }
    }
}

impl Default for SessionManager {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_session_creation() {
        let session = ChatSession::new("test-123");
        assert_eq!(session.session_id, "test-123");
        assert!(session.messages.is_empty());
    }

    #[test]
    fn test_add_message() {
        let mut session = ChatSession::new("test-123");
        let msg = ChatMessage::new("user", "Hello");
        session.add_message(msg);
        
        assert_eq!(session.messages.len(), 1);
        assert_eq!(session.messages[0].role, "user");
        assert_eq!(session.messages[0].content, "Hello");
    }

    #[test]
    fn test_session_manager() {
        let manager = SessionManager::new();
        
        // Create session
        let session = manager.get_or_create("session-1").unwrap();
        assert_eq!(session.session_id, "session-1");
        
        // Add message
        let msg = ChatMessage::new("user", "Test");
        assert!(manager.add_message("session-1", msg));
        
        // Get session
        let session = manager.get("session-1").unwrap();
        assert_eq!(session.messages.len(), 1);
        
        // List sessions
        let sessions = manager.list_sessions();
        assert_eq!(sessions.len(), 1);
        
        // Remove session
        assert!(manager.remove("session-1"));
        assert!(manager.get("session-1").is_none());
    }
}
