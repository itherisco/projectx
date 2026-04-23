//! # User Session Manager - Authenticated Session Lifecycle
//!
//! Manages active user sessions with:
//! - JWT token validation
//! - Session metadata (user_id, login time, last activity)
//! - Automatic cleanup of expired sessions
//! - Integration with UserStore for persistence
//!
//! Security:
//! - Sessions expire after 1 hour of inactivity
//! - Tokens can be revoked via UserStore (logout)
//! - Rate limiting per session

use std::collections::HashMap;
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::jwt_auth::{Claims, JWTAuth};
use crate::user_store::{UserStore, User, UserPreferences, UserStoreError};

const SESSION_TTL_SECONDS: u64 = 3600; // 1 hour inactivity timeout
const MAX_SESSIONS_PER_USER: usize = 5; // Max concurrent sessions

/// Active user session
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UserSession {
    pub session_id: String,
    pub user_id: String,
    pub username: String,
    pub token_jti: String,
    pub created_at: DateTime<Utc>,
    #[serde(skip, default = "Instant::now")]
    pub last_activity: Instant,
    pub expires_at: DateTime<Utc>,
    pub ip_address: Option<String>,
    pub user_agent: Option<String>,
    pub preferences: UserPreferences,
    pub request_count: u64,
    pub is_active: bool,
}

impl UserSession {
    /// Create new session from JWT claims and user data
    pub fn new(
        claims: &Claims,
        user: &User,
        preferences: UserPreferences,
        ip_address: Option<String>,
        user_agent: Option<String>,
    ) -> Self {
        let now = Utc::now();
        let expires = now + chrono::Duration::seconds(SESSION_TTL_SECONDS as i64);
        
        Self {
            session_id: Uuid::new_v4().to_string(),
            user_id: user.id.clone(),
            username: user.username.clone(),
            token_jti: claims.jti.clone(),
            created_at: now,
            last_activity: Instant::now(),
            expires_at: expires,
            ip_address,
            user_agent,
            preferences,
            request_count: 0,
            is_active: true,
        }
    }
    
    /// Check if session is expired
    pub fn is_expired(&self) -> bool {
        self.last_activity.elapsed().as_secs() > SESSION_TTL_SECONDS
    }
    
    /// Update activity timestamp
    pub fn touch(&mut self) {
        self.last_activity = Instant::now();
        self.request_count += 1;
    }
    
    /// Get session summary for API responses
    pub fn to_summary(&self) -> serde_json::Value {
        serde_json::json!({
            "session_id": self.session_id,
            "username": self.username,
            "created_at": self.created_at,
            "expires_at": self.expires_at,
            "last_activity_seconds": self.last_activity.elapsed().as_secs(),
            "request_count": self.request_count,
            "is_active": self.is_active,
        })
    }
}

/// Session manager error types
#[derive(Debug, thiserror::Error)]
pub enum SessionError {
    #[error("Authentication failed: {0}")]
    Authentication(String),
    
    #[error("Session not found: {0}")]
    SessionNotFound(String),
    
    #[error("Session expired")]
    SessionExpired,
    
    #[error("Token revoked")]
    TokenRevoked,
    
    #[error("Max sessions exceeded for user")]
    MaxSessionsExceeded,
    
    #[error("Invalid token: {0}")]
    InvalidToken(String),
    
    #[error("Database error: {0}")]
    Database(#[from] UserStoreError),
    
    #[error("User not found: {0}")]
    UserNotFound(String),
}

/// User session manager
pub struct UserSessionManager {
    sessions: Arc<RwLock<HashMap<String, UserSession>>>,
    user_sessions: Arc<RwLock<HashMap<String, Vec<String>>>>, // user_id -> session_ids
    user_store: Arc<UserStore>,
    jwt_auth: Arc<JWTAuth>,
    last_cleanup: Arc<RwLock<Instant>>,
}

impl UserSessionManager {
    /// Create new session manager
    pub fn new(user_store: Arc<UserStore>, jwt_auth: Arc<JWTAuth>) -> Self {
        Self {
            sessions: Arc::new(RwLock::new(HashMap::new())),
            user_sessions: Arc::new(RwLock::new(HashMap::new())),
            user_store,
            jwt_auth,
            last_cleanup: Arc::new(RwLock::new(Instant::now())),
        }
    }
    
    /// Login user with username/password, return JWT token and session
    pub fn login(
        &self,
        username: impl AsRef<str>,
        password: impl AsRef<str>,
        ip_address: Option<String>,
        user_agent: Option<String>,
    ) -> Result<(String, UserSession), SessionError> {
        let username = username.as_ref();
        
        // Cleanup expired sessions periodically
        self.cleanup_if_needed();
        
        // Authenticate user
        let user = self.user_store.authenticate(username, password)
            .map_err(|e| SessionError::Authentication(e.to_string()))?;
        
        // Get user profile for preferences
        let profile = self.user_store.get_profile(&user.id)?
            .unwrap_or_else(|| crate::user_store::UserProfile {
                user_id: user.id.clone(),
                display_name: None,
                email: None,
                preferences: UserPreferences::default(),
                created_at: Utc::now(),
                updated_at: Utc::now(),
            });
        
        // Check max sessions per user
        let user_session_count = {
            let user_sessions = self.user_sessions.read().unwrap();
            user_sessions.get(&user.id).map(|s| s.len()).unwrap_or(0)
        };
        
        if user_session_count >= MAX_SESSIONS_PER_USER {
            log::warn!("User {} has max sessions ({}), removing oldest", username, MAX_SESSIONS_PER_USER);
            self.remove_oldest_session(&user.id);
        }
        
        // Generate JWT token
        let token = self.jwt_auth.create_token(&user.id, vec![crate::jwt_auth::Role::User], std::collections::HashMap::new())
            .map_err(|e| SessionError::Authentication(e.to_string()))?;
        
        // Parse token to get claims
        let claims = self.jwt_auth.validate_token(&token)
            .map_err(|e| SessionError::InvalidToken(e.to_string()))?;
        
        // Create session
        let session = UserSession::new(
            &claims,
            &user,
            profile.preferences,
            ip_address,
            user_agent,
        );
        
        // Store session
        {
            let mut sessions = self.sessions.write().unwrap();
            sessions.insert(session.session_id.clone(), session.clone());
        }
        
        // Track session for user
        {
            let mut user_sessions = self.user_sessions.write().unwrap();
            user_sessions.entry(user.id.clone())
                .or_insert_with(Vec::new)
                .push(session.session_id.clone());
        }
        
        log::info!("User {} logged in, session {}", username, session.session_id);
        
        Ok((token, session))
    }
    
    /// Validate JWT token and get/create session
    pub fn validate_token(&self, token: impl AsRef<str>) -> Result<UserSession, SessionError> {
        self.cleanup_if_needed();
        
        let token = token.as_ref();
        
        // Validate JWT
        let claims = self.jwt_auth.validate_token(token)
            .map_err(|e| SessionError::InvalidToken(e.to_string()))?;
        
        // Check if token is revoked
        if self.user_store.is_token_revoked(&claims.jti)? {
            return Err(SessionError::TokenRevoked);
        }
        
        // Find existing session by token JTI
        {
            let sessions = self.sessions.read().unwrap();
            for session in sessions.values() {
                if session.token_jti == claims.jti {
                    if session.is_expired() {
                        return Err(SessionError::SessionExpired);
                    }
                    // Return clone without updating (read lock)
                    return Ok(session.clone());
                }
            }
        }
        
        // Session not found, create new one from token
        let user = self.user_store.get_user(&claims.sub)?
            .ok_or_else(|| SessionError::UserNotFound(claims.sub.clone()))?;
        
        let profile = self.user_store.get_profile(&user.id)?;
        let preferences = profile.as_ref()
            .map(|p| p.preferences.clone())
            .unwrap_or_default();
        
        let session = UserSession::new(
            &claims,
            &user,
            preferences,
            None,
            None,
        );
        
        // Store new session
        {
            let mut sessions = self.sessions.write().unwrap();
            sessions.insert(session.session_id.clone(), session.clone());
        }
        
        {
            let mut user_sessions = self.user_sessions.write().unwrap();
            user_sessions.entry(user.id.clone())
                .or_insert_with(Vec::new)
                .push(session.session_id.clone());
        }
        
        log::info!("Restored session for user {} from token", user.username);
        
        Ok(session)
    }
    
    /// Get session by ID (updates last activity)
    pub fn get_session(&self, session_id: impl AsRef<str>) -> Result<UserSession, SessionError> {
        self.cleanup_if_needed();
        
        let session_id = session_id.as_ref();
        
        let mut sessions = self.sessions.write().unwrap();
        
        if let Some(session) = sessions.get_mut(session_id) {
            if session.is_expired() {
                return Err(SessionError::SessionExpired);
            }
            
            session.touch();
            Ok(session.clone())
        } else {
            Err(SessionError::SessionNotFound(session_id.to_string()))
        }
    }
    
    /// Logout user (revoke token and remove session)
    pub fn logout(&self, session_id: impl AsRef<str>) -> Result<(), SessionError> {
        let session_id = session_id.as_ref();
        
        let session = {
            let mut sessions = self.sessions.write().unwrap();
            sessions.remove(session_id)
        };
        
        if let Some(session) = session {
            // Revoke token
            self.user_store.revoke_token(&session.token_jti, session.expires_at)?;
            
            // Remove from user sessions tracking
            {
                let mut user_sessions = self.user_sessions.write().unwrap();
                if let Some(sessions) = user_sessions.get_mut(&session.user_id) {
                    sessions.retain(|s| s != session_id);
                }
            }
            
            log::info!("User {} logged out, session {}", session.username, session_id);
        }
        
        Ok(())
    }
    
    /// Logout all sessions for a user
    pub fn logout_all(&self, user_id: impl AsRef<str>) -> Result<usize, SessionError> {
        let user_id = user_id.as_ref();
        
        let session_ids: Vec<String> = {
            let user_sessions = self.user_sessions.read().unwrap();
            user_sessions.get(user_id)
                .map(|s| s.clone())
                .unwrap_or_default()
        };
        
        let count = session_ids.len();
        
        for session_id in &session_ids {
            let _ = self.logout(session_id);
        }
        
        {
            let mut user_sessions = self.user_sessions.write().unwrap();
            user_sessions.remove(user_id);
        }
        
        log::info!("Logged out all {} sessions for user {}", count, user_id);
        
        Ok(count)
    }
    
    /// Update session preferences
    pub fn update_preferences(
        &self,
        session_id: impl AsRef<str>,
        preferences: UserPreferences,
    ) -> Result<(), SessionError> {
        let session_id = session_id.as_ref();
        
        let mut sessions = self.sessions.write().unwrap();
        
        if let Some(session) = sessions.get_mut(session_id) {
            session.preferences = preferences.clone();
            
            // Also update in database
            self.user_store.update_preferences(&session.user_id, &preferences)?;
            
            log::info!("Updated preferences for session {}", session_id);
            Ok(())
        } else {
            Err(SessionError::SessionNotFound(session_id.to_string()))
        }
    }
    
    /// List all active sessions (for admin)
    pub fn list_sessions(&self) -> Vec<UserSession> {
        self.cleanup_if_needed();
        
        let sessions = self.sessions.read().unwrap();
        sessions.values().cloned().collect()
    }
    
    /// List sessions for a specific user
    pub fn list_user_sessions(&self, user_id: impl AsRef<str>) -> Vec<UserSession> {
        let user_id = user_id.as_ref();
        
        let session_ids: Vec<String> = {
            let user_sessions = self.user_sessions.read().unwrap();
            user_sessions.get(user_id)
                .map(|s| s.clone())
                .unwrap_or_default()
        };
        
        let sessions = self.sessions.read().unwrap();
        session_ids.iter()
            .filter_map(|id| sessions.get(id).cloned())
            .collect()
    }
    
    /// Get session count
    pub fn session_count(&self) -> usize {
        let sessions = self.sessions.read().unwrap();
        sessions.len()
    }
    
    /// Cleanup expired sessions
    fn cleanup_if_needed(&self) {
        let should_cleanup = {
            let last = self.last_cleanup.read().unwrap();
            last.elapsed() > Duration::from_secs(300) // Every 5 minutes
        };
        
        if should_cleanup {
            self.cleanup();
        }
    }
    
    fn cleanup(&self) {
        let mut sessions = self.sessions.write().unwrap();
        let before_count = sessions.len();
        
        // Find expired sessions
        let expired: Vec<(String, String)> = sessions.iter()
            .filter(|(_, s)| s.is_expired())
            .map(|(id, s)| (id.clone(), s.user_id.clone()))
            .collect();
        
        // Remove expired sessions
        for (session_id, _) in &expired {
            sessions.remove(session_id);
        }
        
        // Update user session tracking
        {
            let mut user_sessions = self.user_sessions.write().unwrap();
            for (session_id, user_id) in expired {
                if let Some(sessions) = user_sessions.get_mut(&user_id) {
                    sessions.retain(|s| s != &session_id);
                }
            }
        }
        
        let removed = before_count - sessions.len();
        if removed > 0 {
            log::info!("Cleaned up {} expired sessions", removed);
        }
        
        // Cleanup revoked tokens from database
        if let Ok(deleted) = self.user_store.cleanup_revoked_tokens() {
            if deleted > 0 {
                log::info!("Cleaned up {} expired revoked tokens", deleted);
            }
        }
        
        if let Ok(mut last) = self.last_cleanup.write() {
            *last = Instant::now();
        }
    }
    
    fn remove_oldest_session(&self, user_id: &str) {
        let session_ids: Vec<String> = {
            let user_sessions = self.user_sessions.read().unwrap();
            user_sessions.get(user_id)
                .map(|s| s.clone())
                .unwrap_or_default()
        };
        
        let sessions = self.sessions.read().unwrap();
        let oldest = session_ids.iter()
            .filter_map(|id| sessions.get(id))
            .min_by_key(|s| s.last_activity);
        
        if let Some(oldest) = oldest {
            let _ = self.logout(&oldest.session_id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;
    
    fn create_test_manager() -> (UserSessionManager, TempDir) {
        let temp_dir = TempDir::new().unwrap();
        let user_store = Arc::new(UserStore::new(temp_dir.path()).unwrap());
        let jwt_auth = Arc::new(JWTAuth::new("test-secret-for-unit-tests-only").unwrap());
        let manager = UserSessionManager::new(user_store, jwt_auth);
        (manager, temp_dir)
    }
    
    #[test]
    fn test_login_success() {
        let (manager, _temp) = create_test_manager();
        
        // Create user first
        manager.user_store.create_user("testuser", "testpass123").unwrap();
        
        // Login
        let (token, session) = manager.login("testuser", "testpass123", None, None).unwrap();
        
        assert!(!token.is_empty());
        assert_eq!(session.username, "testuser");
        assert!(session.is_active);
    }
    
    #[test]
    fn test_login_wrong_password() {
        let (manager, _temp) = create_test_manager();
        
        manager.user_store.create_user("testuser", "testpass123").unwrap();
        
        let result = manager.login("testuser", "wrongpass", None, None);
        assert!(matches!(result, Err(SessionError::Authentication(_))));
    }
    
    #[test]
    fn test_validate_token() {
        let (manager, _temp) = create_test_manager();
        
        manager.user_store.create_user("testuser", "testpass123").unwrap();
        let (token, _) = manager.login("testuser", "testpass123", None, None).unwrap();
        
        // Validate token
        let session = manager.validate_token(&token).unwrap();
        assert_eq!(session.username, "testuser");
    }
    
    #[test]
    fn test_logout() {
        let (manager, _temp) = create_test_manager();
        
        manager.user_store.create_user("testuser", "testpass123").unwrap();
        let (token, session) = manager.login("testuser", "testpass123", None, None).unwrap();
        
        // Logout
        manager.logout(&session.session_id).unwrap();
        
        // Token should be revoked
        let result = manager.validate_token(&token);
        assert!(matches!(result, Err(SessionError::TokenRevoked)));
    }
    
    #[test]
    fn test_get_session() {
        let (manager, _temp) = create_test_manager();
        
        manager.user_store.create_user("testuser", "testpass123").unwrap();
        let (_, session) = manager.login("testuser", "testpass123", None, None).unwrap();
        
        // Get session
        let retrieved = manager.get_session(&session.session_id).unwrap();
        assert_eq!(retrieved.session_id, session.session_id);
        assert_eq!(retrieved.request_count, 1); // Touch increments count
    }
    
    #[test]
    fn test_list_sessions() {
        let (manager, _temp) = create_test_manager();
        
        manager.user_store.create_user("testuser", "testpass123").unwrap();
        let (_, session1) = manager.login("testuser", "testpass123", None, None).unwrap();
        
        let sessions = manager.list_sessions();
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].session_id, session1.session_id);
    }
}
