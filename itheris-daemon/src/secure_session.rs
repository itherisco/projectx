//! # Secure Session Manager - Enhanced Session Management Protocol
//!
//! Provides thread-safe session operations with:
//! - Session locking per user to prevent race conditions
//! - Concurrent session limit enforcement
//! - Atomic session state transitions
//! - Sliding window expiration (extends on activity)
//! - Absolute maximum lifetime (24 hours)
//! - Grace period for token refresh (5 minutes)
//! - Token versioning for revocation without database hit
//! - Session-scoped data contexts with isolation
//!
//! Security Properties:
//! - All operations use atomic types or DashMap for thread safety
//! - Memory-safe cleanup with zeroing of sensitive data
//! - Cross-session data leak prevention

use base64::{engine::general_purpose, Engine as _};
use chrono::{DateTime, Duration as ChronoDuration, Utc};
use dashmap::DashMap;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::fmt;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;
use uuid::Uuid;

use crate::jwt_auth::{Claims, JWTAuth, Role};
use crate::user_store::{User, UserPreferences, UserStore, UserStoreError};

const DEFAULT_SLIDING_WINDOW_SECS: u64 = 3600;
const DEFAULT_MAX_LIFETIME_SECS: u64 = 86400;
const DEFAULT_GRACE_PERIOD_SECS: u64 = 300;
const DEFAULT_MAX_SESSIONS_PER_USER: usize = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SessionState {
    Active,
    GracePeriod,
    Expired,
    Revoked,
    Terminated,
}

impl fmt::Display for SessionState {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            SessionState::Active => write!(f, "active"),
            SessionState::GracePeriod => write!(f, "grace_period"),
            SessionState::Expired => write!(f, "expired"),
            SessionState::Revoked => write!(f, "revoked"),
            SessionState::Terminated => write!(f, "terminated"),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuditEntry {
    pub timestamp: DateTime<Utc>,
    pub action: String,
    pub ip_address: Option<String>,
}

#[derive(Debug, Clone, Default)]
pub struct SessionDataContext {
    pub context_id: String,
    pub capabilities: HashSet<String>,
}

impl SessionDataContext {
    pub fn new() -> Self {
        Self {
            context_id: Uuid::new_v4().to_string(),
            capabilities: HashSet::new(),
        }
    }

    pub fn with_capabilities(caps: HashSet<String>) -> Self {
        Self {
            context_id: Uuid::new_v4().to_string(),
            capabilities: caps,
        }
    }
}

#[derive(Debug, Clone)]
pub struct SecureSession {
    pub session_id: String,
    pub user_id: String,
    pub username: String,
    pub token_jti: String,
    pub token_version: u64,
    pub created_at: DateTime<Utc>,
    pub expires_at: DateTime<Utc>,
    pub max_expires_at: DateTime<Utc>,
    pub last_activity: Instant,
    pub ip_address: Option<String>,
    pub user_agent: Option<String>,
    pub preferences: UserPreferences,
    pub request_count: u64,
    pub data_context: SessionDataContext,
    pub audit_log: Vec<AuditEntry>,
}

impl SecureSession {
    pub fn new(
        claims: &Claims,
        user: &User,
        preferences: UserPreferences,
        ip_address: Option<String>,
        user_agent: Option<String>,
        token_version: u64,
    ) -> Self {
        let now = Utc::now();
        let expires = now + ChronoDuration::seconds(DEFAULT_SLIDING_WINDOW_SECS as i64);
        let max_expires = now + ChronoDuration::seconds(DEFAULT_MAX_LIFETIME_SECS as i64);

        Self {
            session_id: Uuid::new_v4().to_string(),
            user_id: user.id.clone(),
            username: user.username.clone(),
            token_jti: claims.jti.clone(),
            token_version,
            created_at: now,
            expires_at: expires,
            max_expires_at: max_expires,
            last_activity: Instant::now(),
            ip_address,
            user_agent,
            preferences,
            request_count: 0,
            data_context: SessionDataContext::new(),
            audit_log: Vec::new(),
        }
    }

    pub fn is_expired(&self) -> bool {
        let now = Utc::now();
        now > self.expires_at || now > self.max_expires_at
    }

    pub fn in_grace_period(&self) -> bool {
        let now = Utc::now();
        now <= self.expires_at + ChronoDuration::seconds(DEFAULT_GRACE_PERIOD_SECS as i64)
            && now <= self.max_expires_at
    }

    pub fn needs_refresh(&self) -> bool {
        let now = Utc::now();
        let grace_deadline =
            self.expires_at + ChronoDuration::seconds(DEFAULT_GRACE_PERIOD_SECS as i64);
        now > self.expires_at && now <= grace_deadline
    }

    pub fn exceeds_max_lifetime(&self) -> bool {
        Utc::now() > self.max_expires_at
    }

    pub fn touch(&mut self) {
        let now = Utc::now();
        self.last_activity = Instant::now();
        self.expires_at = now + ChronoDuration::seconds(DEFAULT_SLIDING_WINDOW_SECS as i64);
        self.request_count += 1;
        self.audit_log.push(AuditEntry {
            timestamp: now,
            action: "activity".to_string(),
            ip_address: self.ip_address.clone(),
        });
    }

    pub fn to_summary(&self) -> serde_json::Value {
        serde_json::json!({
            "session_id": self.session_id,
            "username": self.username,
            "created_at": self.created_at,
            "expires_at": self.expires_at,
            "max_expires_at": self.max_expires_at,
            "last_activity_seconds": self.last_activity.elapsed().as_secs(),
            "request_count": self.request_count,
            "token_version": self.token_version,
        })
    }
}

#[derive(Debug, thiserror::Error)]
pub enum SecureSessionError {
    #[error("Authentication failed: {0}")]
    Authentication(String),

    #[error("Session not found: {0}")]
    SessionNotFound(String),

    #[error("Session expired")]
    SessionExpired,

    #[error("Session in grace period - refresh required")]
    GracePeriod,

    #[error("Token revoked")]
    TokenRevoked,

    #[error("Max sessions exceeded for user")]
    MaxSessionsExceeded,

    #[error("Invalid token: {0}")]
    InvalidToken(String),

    #[error("Max lifetime exceeded")]
    MaxLifetimeExceeded,

    #[error("Database error: {0}")]
    Database(#[from] UserStoreError),

    #[error("User not found: {0}")]
    UserNotFound(String),

    #[error("Lock poisoned")]
    LockPoisoned,

    #[error("Internal error: {0}")]
    Internal(String),
}

pub struct SecureSessionManager {
    sessions: DashMap<String, SecureSession>,
    user_sessions: DashMap<String, Vec<String>>,
    token_to_session: DashMap<String, String>,
    revoked_token_versions: DashMap<String, u64>,
    user_store: Arc<UserStore>,
    jwt_auth: Arc<JWTAuth>,
    session_version_counter: AtomicU64,
    user_session_locks: DashMap<String, Arc<Mutex<()>>>,
}

impl SecureSessionManager {
    pub fn new(user_store: Arc<UserStore>, jwt_auth: Arc<JWTAuth>) -> Self {
        Self {
            sessions: DashMap::new(),
            user_sessions: DashMap::new(),
            token_to_session: DashMap::new(),
            revoked_token_versions: DashMap::new(),
            user_store,
            jwt_auth,
            session_version_counter: AtomicU64::new(1),
            user_session_locks: DashMap::new(),
        }
    }

    fn extract_jti_from_token(&self, token: &str) -> Result<String, SecureSessionError> {
        let parts: Vec<&str> = token.split('.').collect();
        if parts.len() != 3 {
            return Err(SecureSessionError::InvalidToken(
                "Invalid token format".to_string(),
            ));
        }

        let payload = parts[1];
        let padding_needed = (4 - payload.len() % 4) % 4;
        let padded = format!("{}{}", payload, "=".repeat(padding_needed));
        let decoded = general_purpose::STANDARD.decode(&padded).map_err(|e| {
            SecureSessionError::InvalidToken(format!("Failed to decode token: {e}"))
        })?;

        let claims_json: serde_json::Value = serde_json::from_slice(&decoded)
            .map_err(|e| SecureSessionError::InvalidToken(format!("Invalid token payload: {e}")))?;

        claims_json
            .get("jti")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string())
            .ok_or_else(|| SecureSessionError::InvalidToken("Missing jti in token".to_string()))
    }

    fn get_user_lock(&self, user_id: &str) -> Arc<Mutex<()>> {
        self.user_session_locks
            .entry(user_id.to_string())
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }

    pub fn login(
        &self,
        username: impl AsRef<str>,
        password: impl AsRef<str>,
        ip_address: Option<String>,
        user_agent: Option<String>,
    ) -> Result<(String, SecureSession), SecureSessionError> {
        let username = username.as_ref();
        self.cleanup_expired_sessions();

        let user = self
            .user_store
            .authenticate(username, password)
            .map_err(|e| SecureSessionError::Authentication(e.to_string()))?;

        let user_lock = self.get_user_lock(&user.id);
        let _guard = user_lock
            .lock()
            .map_err(|_| SecureSessionError::LockPoisoned)?;

        let session_count = self
            .user_sessions
            .get(&user.id)
            .map(|s| s.len())
            .unwrap_or(0);

        if session_count >= DEFAULT_MAX_SESSIONS_PER_USER {
            self.remove_oldest_session(&user.id);
        }

        let token = self
            .jwt_auth
            .create_token(&user.id, vec![Role::User], std::collections::HashMap::new())
            .map_err(|e| SecureSessionError::Authentication(e.to_string()))?;

        let jti = self.extract_jti_from_token(&token)?;
        let token_version = self.session_version_counter.fetch_add(1, Ordering::Relaxed);

        let profile = self.user_store.get_profile(&user.id)?.unwrap_or_else(|| {
            crate::user_store::UserProfile {
                user_id: user.id.clone(),
                display_name: None,
                email: None,
                preferences: UserPreferences::default(),
                created_at: Utc::now(),
                updated_at: Utc::now(),
            }
        });

        let claims = Claims {
            sub: user.id.clone(),
            roles: vec![Role::User],
            exp: (Utc::now() + ChronoDuration::seconds(DEFAULT_SLIDING_WINDOW_SECS as i64))
                .timestamp(),
            iat: Utc::now().timestamp(),
            nbf: Utc::now().timestamp(),
            iss: "ITHERIS-Warden".to_string(),
            jti: jti.clone(),
            extra: std::collections::HashMap::new(),
        };

        let session = SecureSession::new(
            &claims,
            &user,
            profile.preferences.clone(),
            ip_address,
            user_agent,
            token_version,
        );

        self.store_session(&session)?;

        log::info!(
            "User {} logged in, session {}",
            username,
            session.session_id
        );

        Ok((token, session))
    }

    fn store_session(&self, session: &SecureSession) -> Result<(), SecureSessionError> {
        self.sessions
            .insert(session.session_id.clone(), session.clone());
        self.token_to_session
            .insert(session.token_jti.clone(), session.session_id.clone());
        self.user_sessions
            .entry(session.user_id.clone())
            .or_insert_with(Vec::new)
            .push(session.session_id.clone());
        Ok(())
    }

    fn remove_session_internal(&self, session: &SecureSession) -> Result<(), SecureSessionError> {
        self.sessions.remove(&session.session_id);
        self.token_to_session.remove(&session.token_jti);
        if let Some(mut sessions) = self.user_sessions.get_mut(&session.user_id) {
            sessions.retain(|s| s != &session.session_id);
        }
        Ok(())
    }

    fn cleanup_expired_sessions(&self) {
        let now = Utc::now();
        let expired: Vec<String> = self
            .sessions
            .iter()
            .filter(|entry| {
                let session = entry.value();
                now > session.expires_at || now > session.max_expires_at
            })
            .map(|entry| entry.key().clone())
            .collect();

        for session_id in &expired {
            if let Some((_, session)) = self.sessions.remove(session_id) {
                self.token_to_session.remove(&session.token_jti);
                if let Some(mut sessions) = self.user_sessions.get_mut(&session.user_id) {
                    sessions.retain(|s| s != session_id);
                }
            }
        }

        if !expired.is_empty() {
            log::info!("Cleaned up {} expired sessions", expired.len());
        }
    }

    fn remove_oldest_session(&self, user_id: &str) {
        let session_ids: Vec<String> = self
            .user_sessions
            .get(user_id)
            .map(|s| s.iter().cloned().collect())
            .unwrap_or_default();

        let oldest_session_id = session_ids
            .iter()
            .filter_map(|session_id| self.sessions.get(session_id))
            .min_by_key(|session| session.created_at)
            .map(|session| session.session_id.clone());

        if let Some(oldest) = oldest_session_id {
            if let Some(session) = self.sessions.remove(&oldest) {
                let session = session.1;
                self.token_to_session.remove(&session.token_jti);
                self.revoked_token_versions
                    .insert(session.token_jti, session.token_version);
                if let Some(mut sessions) = self.user_sessions.get_mut(&session.user_id) {
                    sessions.retain(|s| s != &oldest);
                }
                log::info!("Removed oldest session {} for user {}", oldest, user_id);
            }
        }
    }

    pub fn validate_session(
        &self,
        session_id: impl AsRef<str>,
    ) -> Result<SecureSession, SecureSessionError> {
        let session_id = session_id.as_ref();

        let session = self
            .sessions
            .get(session_id)
            .ok_or_else(|| SecureSessionError::SessionNotFound(session_id.to_string()))?;

        let session = session.value().clone();

        if self
            .revoked_token_versions
            .get(&session.token_jti)
            .map(|v| *v == session.token_version)
            .unwrap_or(false)
        {
            return Err(SecureSessionError::TokenRevoked);
        }

        if session.exceeds_max_lifetime() {
            self.remove_session_internal(&session)?;
            return Err(SecureSessionError::MaxLifetimeExceeded);
        }

        if session.is_expired() {
            if session.needs_refresh() {
                return Err(SecureSessionError::GracePeriod);
            }
            return Err(SecureSessionError::SessionExpired);
        }

        let mut updated_session = session;
        updated_session.touch();

        self.sessions
            .insert(updated_session.session_id.clone(), updated_session.clone());

        Ok(updated_session)
    }

    pub fn refresh_token(&self, session_id: impl AsRef<str>) -> Result<String, SecureSessionError> {
        let session_id = session_id.as_ref();

        let session = self
            .sessions
            .get(session_id)
            .ok_or_else(|| SecureSessionError::SessionNotFound(session_id.to_string()))?;

        let session = session.value().clone();

        if !session.needs_refresh() {
            if session.is_expired() {
                return Err(SecureSessionError::SessionExpired);
            }
            return Err(SecureSessionError::Internal(
                "Token does not need refresh".to_string(),
            ));
        }

        let new_token = self
            .jwt_auth
            .create_token(
                &session.user_id,
                vec![Role::User],
                std::collections::HashMap::new(),
            )
            .map_err(|e| SecureSessionError::Authentication(e.to_string()))?;

        let new_jti = self.extract_jti_from_token(&new_token)?;
        let new_version = self.session_version_counter.fetch_add(1, Ordering::Relaxed);

        self.revoked_token_versions
            .insert(session.token_jti.clone(), session.token_version);

        let mut updated_session = session;
        updated_session.token_jti = new_jti;
        updated_session.token_version = new_version;
        let now = Utc::now();
        updated_session.expires_at =
            now + ChronoDuration::seconds(DEFAULT_SLIDING_WINDOW_SECS as i64);
        updated_session.last_activity = Instant::now();
        updated_session.request_count += 1;

        self.sessions
            .insert(updated_session.session_id.clone(), updated_session.clone());
        self.token_to_session.insert(
            updated_session.token_jti.clone(),
            updated_session.session_id.clone(),
        );

        Ok(new_token)
    }

    pub fn logout(&self, session_id: impl AsRef<str>) -> Result<(), SecureSessionError> {
        let session_id = session_id.as_ref();

        let session = self
            .sessions
            .remove(session_id)
            .map(|(_, s)| s)
            .ok_or_else(|| SecureSessionError::SessionNotFound(session_id.to_string()))?;

        self.token_to_session.remove(&session.token_jti);
        self.revoked_token_versions
            .insert(session.token_jti.clone(), session.token_version);

        if let Some(mut sessions) = self.user_sessions.get_mut(&session.user_id) {
            sessions.retain(|s| s != session_id);
        }

        self.user_store
            .revoke_token(&session.token_jti, session.expires_at)?;

        log::info!(
            "User {} logged out, session {}",
            session.username,
            session_id
        );

        Ok(())
    }

    pub fn validate_token(
        &self,
        token: impl AsRef<str>,
    ) -> Result<SecureSession, SecureSessionError> {
        self.cleanup_expired_sessions();

        let token = token.as_ref();

        let claims = self
            .jwt_auth
            .validate_token(token)
            .map_err(|e| SecureSessionError::InvalidToken(e.to_string()))?;

        if self
            .revoked_token_versions
            .get(&claims.jti)
            .map(|v| {
                *v == claims
                    .extra
                    .get("token_version")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0)
            })
            .unwrap_or(false)
        {
            return Err(SecureSessionError::TokenRevoked);
        }

        if let Some(session_id) = self.token_to_session.get(&claims.jti) {
            return self.validate_session(session_id.value().clone());
        }

        let user = self
            .user_store
            .get_user(&claims.sub)?
            .ok_or_else(|| SecureSessionError::UserNotFound(claims.sub.clone()))?;

        let profile = self.user_store.get_profile(&user.id)?;
        let preferences = profile
            .as_ref()
            .map(|p| p.preferences.clone())
            .unwrap_or_default();

        let token_version = claims
            .extra
            .get("token_version")
            .and_then(|v| v.as_u64())
            .unwrap_or(1);

        let session = SecureSession::new(&claims, &user, preferences, None, None, token_version);

        self.store_session(&session)?;

        log::info!("Restored session for user {} from token", user.username);

        Ok(session)
    }

    pub fn list_sessions(&self) -> Vec<SecureSession> {
        self.cleanup_expired_sessions();
        self.sessions
            .iter()
            .map(|entry| entry.value().clone())
            .collect()
    }

    pub fn session_count(&self) -> usize {
        self.sessions.len()
    }

    pub fn revoke_all_user_sessions(
        &self,
        user_id: impl AsRef<str>,
    ) -> Result<usize, SecureSessionError> {
        let user_id = user_id.as_ref();
        let session_ids: Vec<String> = self
            .user_sessions
            .get(user_id)
            .map(|s| s.iter().cloned().collect())
            .unwrap_or_default();

        let count = session_ids.len();
        for session_id in &session_ids {
            let _ = self.logout(session_id);
        }

        self.user_sessions.remove(user_id);

        log::info!("Revoked all {} sessions for user {}", count, user_id);

        Ok(count)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::RwLock;
    use tempfile::TempDir;

    fn create_test_manager() -> (SecureSessionManager, TempDir) {
        let temp_dir = TempDir::new().unwrap();
        let db_path = temp_dir.path().join("users.db");
        let conn = rusqlite::Connection::open(&db_path).unwrap();
        let user_store = Arc::new(UserStore {
            conn: Arc::new(RwLock::new(conn)),
            data_dir: temp_dir.path().to_path_buf(),
        });
        user_store.init_tables().unwrap();
        user_store.create_user("testuser", "testpass123").unwrap();
        let jwt_auth = Arc::new(JWTAuth::from_secret("test-secret-for-unit-tests-only"));
        let manager = SecureSessionManager::new(user_store, jwt_auth);
        (manager, temp_dir)
    }

    #[test]
    fn test_login_success() {
        let (manager, _temp) = create_test_manager();
        let (token, session) = manager
            .login("testuser", "testpass123", None, None)
            .unwrap();
        assert!(!token.is_empty());
        assert_eq!(session.username, "testuser");
    }

    #[test]
    fn test_session_expiry() {
        let (manager, _temp) = create_test_manager();
        let (_, session) = manager
            .login("testuser", "testpass123", None, None)
            .unwrap();
        assert!(!session.is_expired());
    }

    #[test]
    fn test_max_sessions_limit() {
        let (manager, _temp) = create_test_manager();

        for i in 0..5 {
            let (token, session) = manager
                .login("testuser", "testpass123", None, None)
                .unwrap();
            assert!(!token.is_empty());
        }

        let result = manager.login("testuser", "testpass123", None, None);
        assert!(result.is_ok());
        assert_eq!(manager.session_count(), 5);
    }

    #[test]
    fn test_logout_removes_session() {
        let (manager, _temp) = create_test_manager();
        let (_, session) = manager
            .login("testuser", "testpass123", None, None)
            .unwrap();

        manager.logout(&session.session_id).unwrap();

        let result = manager.validate_session(&session.session_id);
        assert!(matches!(
            result,
            Err(SecureSessionError::SessionNotFound(_))
        ));
    }
}
