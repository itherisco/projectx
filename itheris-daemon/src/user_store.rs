//! # User Store - Database for User Accounts and Profiles
//!
//! Provides SQLite-based storage for:
//! - User accounts (username, password hash)
//! - User profiles (preferences, settings)
//! - Session tokens (JWT storage for revocation)
//!
//! Security:
//! - Argon2 for password hashing
//! - AES-256-GCM for sensitive profile data (optional)
//! - Automatic cleanup of expired sessions

use rusqlite::{Connection, params, Result as SqlResult, OptionalExtension};
use argon2::{Argon2, PasswordHash, PasswordHasher, PasswordVerifier, password_hash::SaltString};
use argon2::password_hash::rand_core::OsRng;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::{Arc, RwLock};
use chrono::{DateTime, Utc};

const DB_VERSION: i32 = 1;
const MAX_FAILED_ATTEMPTS: i32 = 5;
const LOCKOUT_DURATION_MINUTES: i64 = 30;

/// User account information
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct User {
    pub id: String,
    pub username: String,
    pub password_hash: String,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub last_login: Option<DateTime<Utc>>,
    pub failed_attempts: i32,
    pub locked_until: Option<DateTime<Utc>>,
    pub is_active: bool,
}

/// User profile with preferences
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UserProfile {
    pub user_id: String,
    pub display_name: Option<String>,
    pub email: Option<String>,
    pub preferences: UserPreferences,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

/// User preferences for personalization
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UserPreferences {
    pub preferred_voice: String,           // "nova", "alloy", "echo", etc.
    pub voice_enabled: bool,
    pub notification_enabled: bool,
    pub theme: String,                     // "dark", "light", "auto"
    pub language: String,                  // "en", "es", "fr", etc.
    pub default_capabilities: Vec<String>, // Enabled capabilities
    pub timezone: String,                  // "America/New_York", "UTC", etc.
    pub calendar_provider: Option<String>, // "google", "outlook", "apple"
    pub email_provider: Option<String>,   // "gmail", "outlook", "imap"
}

impl Default for UserPreferences {
    fn default() -> Self {
        Self {
            preferred_voice: "nova".to_string(),
            voice_enabled: true,
            notification_enabled: true,
            theme: "dark".to_string(),
            language: "en".to_string(),
            default_capabilities: vec!["chat".to_string(), "system_info".to_string()],
            timezone: "UTC".to_string(),
            calendar_provider: None,
            email_provider: None,
        }
    }
}

/// User store error types
#[derive(Debug, thiserror::Error)]
pub enum UserStoreError {
    #[error("Database error: {0}")]
    Database(#[from] rusqlite::Error),
    
    #[error("Password hashing error: {0}")]
    PasswordHash(String),
    
    #[error("User not found: {0}")]
    UserNotFound(String),
    
    #[error("Username already exists: {0}")]
    UsernameExists(String),
    
    #[error("Invalid password")]
    InvalidPassword,
    
    #[error("Account locked until {0}")]
    AccountLocked(DateTime<Utc>),
    
    #[error("Account disabled")]
    AccountDisabled,
    
    #[error("IO error: {0}")]
    Io(#[from] std::io::Error),
    
    #[error("Serialization error: {0}")]
    Serialization(#[from] serde_json::Error),
}

/// User store with SQLite backend
pub struct UserStore {
    pub(crate) conn: Arc<RwLock<Connection>>,
    pub(crate) data_dir: PathBuf,
}

impl UserStore {
    /// Create or open user store at the given data directory
    /// 
    /// Note: This does NOT create a default admin user - the system requires
    /// explicit user creation for security. Use create_user() to add accounts.
    pub fn new(data_dir: impl Into<PathBuf>) -> Result<Self, UserStoreError> {
        let data_dir = data_dir.into();
        std::fs::create_dir_all(&data_dir)?;
        
        let db_path = data_dir.join("users.db");
        let conn = Connection::open(&db_path)?;
        
        let store = Self {
            conn: Arc::new(RwLock::new(conn)),
            data_dir,
        };
        
        store.init_tables()?;
        
        // SECURITY: Removed auto-creation of default admin user
        // Users must be explicitly created for secure bootstrap
        
        Ok(store)
    }
    
    pub(crate) fn init_tables(&self) -> SqlResult<()> {
        let conn = self.conn.write().unwrap();
        
        // Users table
        conn.execute(
            "CREATE TABLE IF NOT EXISTS users (
                id TEXT PRIMARY KEY,
                username TEXT UNIQUE NOT NULL,
                password_hash TEXT NOT NULL,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                last_login TEXT,
                failed_attempts INTEGER DEFAULT 0,
                locked_until TEXT,
                is_active INTEGER DEFAULT 1
            )",
            [],
        )?;
        
        // User profiles table
        conn.execute(
            "CREATE TABLE IF NOT EXISTS user_profiles (
                user_id TEXT PRIMARY KEY,
                display_name TEXT,
                email TEXT,
                preferences TEXT NOT NULL,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )",
            [],
        )?;
        
        // Revoked tokens table (for logout)
        conn.execute(
            "CREATE TABLE IF NOT EXISTS revoked_tokens (
                token_jti TEXT PRIMARY KEY,
                revoked_at TEXT NOT NULL,
                expires_at TEXT NOT NULL
            )",
            [],
        )?;
        
        // Schema version tracking
        conn.execute(
            "CREATE TABLE IF NOT EXISTS schema_version (
                version INTEGER PRIMARY KEY
            )",
            [],
        )?;
        
        conn.execute(
            "INSERT OR IGNORE INTO schema_version (version) VALUES (?)",
            params![DB_VERSION],
        )?;
        
        // Create indexes
        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_users_username ON users(username)",
            [],
        )?;
        
        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_revoked_tokens_expires ON revoked_tokens(expires_at)",
            [],
        )?;
        
        Ok(())
    }
    
    /// Create a new user
    pub fn create_user(&self, username: impl AsRef<str>, password: impl AsRef<str>) -> Result<User, UserStoreError> {
        let username = username.as_ref();
        let password = password.as_ref();
        
        // Validate username
        if username.len() < 3 || username.len() > 32 {
            return Err(UserStoreError::PasswordHash(
                "Username must be 3-32 characters".to_string()
            ));
        }
        
        // Validate password
        if password.len() < 6 {
            return Err(UserStoreError::PasswordHash(
                "Password must be at least 6 characters".to_string()
            ));
        }
        
        // Hash password with Argon2
        let salt = SaltString::generate(&mut OsRng);
        let argon2 = Argon2::default();
        let password_hash = argon2
            .hash_password(password.as_bytes(), &salt)
            .map_err(|e| UserStoreError::PasswordHash(e.to_string()))?
            .to_string();
        
        let user_id = uuid::Uuid::new_v4().to_string();
        let now = Utc::now();
        
        let conn = self.conn.write().unwrap();
        
        conn.execute(
            "INSERT INTO users (id, username, password_hash, created_at, updated_at, is_active)
             VALUES (?1, ?2, ?3, ?4, ?5, 1)",
            params![
                user_id,
                username,
                password_hash,
                now.to_rfc3339(),
                now.to_rfc3339()
            ],
        ).map_err(|e| {
            if e.to_string().contains("UNIQUE constraint failed") {
                UserStoreError::UsernameExists(username.to_string())
            } else {
                UserStoreError::Database(e)
            }
        })?;
        
        // Create default profile
        let default_profile = UserPreferences::default();
        let preferences_json = serde_json::to_string(&default_profile)?;
        
        conn.execute(
            "INSERT INTO user_profiles (user_id, preferences, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4)",
            params![
                user_id,
                preferences_json,
                now.to_rfc3339(),
                now.to_rfc3339()
            ],
        )?;
        
        log::info!("Created user: {}", username);
        
        Ok(User {
            id: user_id,
            username: username.to_string(),
            password_hash,
            created_at: now,
            updated_at: now,
            last_login: None,
            failed_attempts: 0,
            locked_until: None,
            is_active: true,
        })
    }
    
    /// Authenticate user with username and password
    pub fn authenticate(&self, username: impl AsRef<str>, password: impl AsRef<str>) -> Result<User, UserStoreError> {
        let username = username.as_ref();
        let password = password.as_ref();
        
        let conn = self.conn.write().unwrap();
        
        // Get user
        let user: Option<User> = conn.query_row(
            "SELECT id, username, password_hash, created_at, updated_at, last_login, 
                    failed_attempts, locked_until, is_active
             FROM users WHERE username = ?",
            params![username],
            |row| {
                let locked_until: Option<String> = row.get(7)?;
                Ok(User {
                    id: row.get(0)?,
                    username: row.get(1)?,
                    password_hash: row.get(2)?,
                    created_at: DateTime::parse_from_rfc3339(&row.get::<_, String>(3)?)
                        .map(|dt| dt.with_timezone(&Utc))
                        .unwrap_or_else(|_| Utc::now()),
                    updated_at: DateTime::parse_from_rfc3339(&row.get::<_, String>(4)?)
                        .map(|dt| dt.with_timezone(&Utc))
                        .unwrap_or_else(|_| Utc::now()),
                    last_login: row.get::<_, Option<String>>(5)?
                        .and_then(|s| DateTime::parse_from_rfc3339(&s).ok())
                        .map(|dt| dt.with_timezone(&Utc)),
                    failed_attempts: row.get(6)?,
                    locked_until: locked_until
                        .and_then(|s| DateTime::parse_from_rfc3339(&s).ok())
                        .map(|dt| dt.with_timezone(&Utc)),
                    is_active: row.get::<_, i32>(8)? != 0,
                })
            },
        ).optional()?;
        
        let mut user = match user {
            Some(u) => u,
            None => return Err(UserStoreError::UserNotFound(username.to_string())),
        };
        
        // Check if account is active
        if !user.is_active {
            return Err(UserStoreError::AccountDisabled);
        }
        
        // Check if account is locked
        if let Some(locked_until) = user.locked_until {
            if Utc::now() < locked_until {
                return Err(UserStoreError::AccountLocked(locked_until));
            }
            // Lock expired, reset
            user.locked_until = None;
            user.failed_attempts = 0;
        }
        
        // Verify password
        let parsed_hash = PasswordHash::new(&user.password_hash)
            .map_err(|e| UserStoreError::PasswordHash(e.to_string()))?;
        
        let argon2 = Argon2::default();
        let valid = argon2.verify_password(password.as_bytes(), &parsed_hash).is_ok();
        
        if valid {
            // Update last login and reset failed attempts
            let now = Utc::now();
            conn.execute(
                "UPDATE users SET last_login = ?, failed_attempts = 0, locked_until = NULL 
                 WHERE id = ?",
                params![now.to_rfc3339(), user.id],
            )?;
            
            user.last_login = Some(now);
            user.failed_attempts = 0;
            
            log::info!("User {} authenticated successfully", username);
            Ok(user)
        } else {
            // Increment failed attempts
            let new_failed = user.failed_attempts + 1;
            let mut locked_until: Option<DateTime<Utc>> = None;
            
            if new_failed >= MAX_FAILED_ATTEMPTS {
                locked_until = Some(Utc::now() + chrono::Duration::minutes(LOCKOUT_DURATION_MINUTES));
                log::warn!("User {} locked due to too many failed attempts", username);
            }
            
            conn.execute(
                "UPDATE users SET failed_attempts = ?, locked_until = ? WHERE id = ?",
                params![
                    new_failed,
                    locked_until.map(|d| d.to_rfc3339()),
                    user.id
                ],
            )?;
            
            Err(UserStoreError::InvalidPassword)
        }
    }
    
    /// Get user by ID
    pub fn get_user(&self, user_id: impl AsRef<str>) -> Result<Option<User>, UserStoreError> {
        let user_id = user_id.as_ref();
        
        let conn = self.conn.read().unwrap();
        
        let user = conn.query_row(
            "SELECT id, username, password_hash, created_at, updated_at, last_login, 
                    failed_attempts, locked_until, is_active
             FROM users WHERE id = ?",
            params![user_id],
            |row| {
                let locked_until: Option<String> = row.get(7)?;
                Ok(User {
                    id: row.get(0)?,
                    username: row.get(1)?,
                    password_hash: row.get(2)?,
                    created_at: DateTime::parse_from_rfc3339(&row.get::<_, String>(3)?)
                        .map(|dt| dt.with_timezone(&Utc))
                        .unwrap_or_else(|_| Utc::now()),
                    updated_at: DateTime::parse_from_rfc3339(&row.get::<_, String>(4)?)
                        .map(|dt| dt.with_timezone(&Utc))
                        .unwrap_or_else(|_| Utc::now()),
                    last_login: row.get::<_, Option<String>>(5)?
                        .and_then(|s| DateTime::parse_from_rfc3339(&s).ok())
                        .map(|dt| dt.with_timezone(&Utc)),
                    failed_attempts: row.get(6)?,
                    locked_until: locked_until
                        .and_then(|s| DateTime::parse_from_rfc3339(&s).ok())
                        .map(|dt| dt.with_timezone(&Utc)),
                    is_active: row.get::<_, i32>(8)? != 0,
                })
            },
        ).optional()?;
        
        Ok(user)
    }
    
    /// Get user profile
    pub fn get_profile(&self, user_id: impl AsRef<str>) -> Result<Option<UserProfile>, UserStoreError> {
        let user_id = user_id.as_ref();
        
        let conn = self.conn.read().unwrap();
        
        let profile = conn.query_row(
            "SELECT user_id, display_name, email, preferences, created_at, updated_at
             FROM user_profiles WHERE user_id = ?",
            params![user_id],
            |row| {
                let preferences_json: String = row.get(3)?;
                let preferences: UserPreferences = serde_json::from_str(&preferences_json)
                    .unwrap_or_default();
                
                Ok(UserProfile {
                    user_id: row.get(0)?,
                    display_name: row.get(1)?,
                    email: row.get(2)?,
                    preferences,
                    created_at: DateTime::parse_from_rfc3339(&row.get::<_, String>(4)?)
                        .map(|dt| dt.with_timezone(&Utc))
                        .unwrap_or_else(|_| Utc::now()),
                    updated_at: DateTime::parse_from_rfc3339(&row.get::<_, String>(5)?)
                        .map(|dt| dt.with_timezone(&Utc))
                        .unwrap_or_else(|_| Utc::now()),
                })
            },
        ).optional()?;
        
        Ok(profile)
    }
    
    /// Update user profile
    pub fn update_profile(&self, profile: &UserProfile) -> Result<(), UserStoreError> {
        let now = Utc::now();
        let preferences_json = serde_json::to_string(&profile.preferences)?;
        
        let conn = self.conn.write().unwrap();
        
        conn.execute(
            "UPDATE user_profiles 
             SET display_name = ?, email = ?, preferences = ?, updated_at = ?
             WHERE user_id = ?",
            params![
                profile.display_name,
                profile.email,
                preferences_json,
                now.to_rfc3339(),
                profile.user_id
            ],
        )?;
        
        Ok(())
    }
    
    /// Update preferences for a user
    pub fn update_preferences(&self, user_id: impl AsRef<str>, preferences: &UserPreferences) -> Result<(), UserStoreError> {
        let profile = self.get_profile(&user_id)?;
        
        if let Some(mut profile) = profile {
            profile.preferences = preferences.clone();
            profile.updated_at = Utc::now();
            self.update_profile(&profile)?;
        }
        
        Ok(())
    }
    
    /// Revoke a token (for logout)
    pub fn revoke_token(&self, token_jti: impl AsRef<str>, expires_at: DateTime<Utc>) -> Result<(), UserStoreError> {
        let conn = self.conn.write().unwrap();
        
        conn.execute(
            "INSERT OR REPLACE INTO revoked_tokens (token_jti, revoked_at, expires_at)
             VALUES (?, ?, ?)",
            params![
                token_jti.as_ref(),
                Utc::now().to_rfc3339(),
                expires_at.to_rfc3339()
            ],
        )?;
        
        Ok(())
    }
    
    /// Check if a token is revoked
    pub fn is_token_revoked(&self, token_jti: impl AsRef<str>) -> Result<bool, UserStoreError> {
        let conn = self.conn.read().unwrap();
        
        let count: i64 = conn.query_row(
            "SELECT COUNT(*) FROM revoked_tokens WHERE token_jti = ?",
            params![token_jti.as_ref()],
            |row| row.get(0),
        )?;
        
        Ok(count > 0)
    }
    
    /// Clean up expired revoked tokens
    pub fn cleanup_revoked_tokens(&self) -> Result<usize, UserStoreError> {
        let conn = self.conn.write().unwrap();
        
        let now = Utc::now().to_rfc3339();
        let deleted = conn.execute(
            "DELETE FROM revoked_tokens WHERE expires_at < ?",
            params![now],
        )?;
        
        Ok(deleted)
    }
    
    /// List all users (for admin purposes)
    pub fn list_users(&self) -> Result<Vec<User>, UserStoreError> {
        let conn = self.conn.read().unwrap();
        
        let mut stmt = conn.prepare(
            "SELECT id, username, password_hash, created_at, updated_at, last_login, 
                    failed_attempts, locked_until, is_active
             FROM users ORDER BY created_at DESC"
        )?;
        
        let users = stmt.query_map([], |row| {
            let locked_until: Option<String> = row.get(7)?;
            Ok(User {
                id: row.get(0)?,
                username: row.get(1)?,
                password_hash: row.get(2)?,
                created_at: DateTime::parse_from_rfc3339(&row.get::<_, String>(3)?)
                    .map(|dt| dt.with_timezone(&Utc))
                    .unwrap_or_else(|_| Utc::now()),
                updated_at: DateTime::parse_from_rfc3339(&row.get::<_, String>(4)?)
                    .map(|dt| dt.with_timezone(&Utc))
                    .unwrap_or_else(|_| Utc::now()),
                last_login: row.get::<_, Option<String>>(5)?
                    .and_then(|s| DateTime::parse_from_rfc3339(&s).ok())
                    .map(|dt| dt.with_timezone(&Utc)),
                failed_attempts: row.get(6)?,
                locked_until: locked_until
                    .and_then(|s| DateTime::parse_from_rfc3339(&s).ok())
                    .map(|dt| dt.with_timezone(&Utc)),
                is_active: row.get::<_, i32>(8)? != 0,
            })
        })?;
        
        users.collect::<SqlResult<Vec<_>>>()
            .map_err(UserStoreError::from)
    }
    
    /// Delete a user
    pub fn delete_user(&self, user_id: impl AsRef<str>) -> Result<bool, UserStoreError> {
        let conn = self.conn.write().unwrap();
        
        let deleted = conn.execute(
            "DELETE FROM users WHERE id = ?",
            params![user_id.as_ref()],
        )?;
        
        Ok(deleted > 0)
    }
    
    /// Get data directory path
    pub fn data_dir(&self) -> &PathBuf {
        &self.data_dir
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;
    
    fn create_test_store() -> (UserStore, TempDir) {
        let temp_dir = TempDir::new().unwrap();
        let db_path = temp_dir.path().join("users.db");
        let conn = rusqlite::Connection::open(&db_path).unwrap();
        let store = UserStore {
            conn: Arc::new(RwLock::new(conn)),
            data_dir: temp_dir.path().to_path_buf(),
        };
        store.init_tables().unwrap();
        // Create a test user for tests that need it
        store.create_user("testuser", "testpass123").unwrap();
        (store, temp_dir)
    }
    
    #[test]
    fn test_create_user() {
        let (store, _temp) = create_test_store();
        
        let user = store.create_user("newuser", "password123").unwrap();
        assert_eq!(user.username, "newuser");
        assert!(user.is_active);
    }
    
    #[test]
    fn test_create_duplicate_user() {
        let (store, _temp) = create_test_store();
        
        let result = store.create_user("testuser", "anotherpass123");
        
        assert!(matches!(result, Err(UserStoreError::UsernameExists(_))));
    }
    
    #[test]
    fn test_authenticate_success() {
        let (store, _temp) = create_test_store();
        
        let user = store.authenticate("testuser", "testpass123").unwrap();
        
        assert_eq!(user.username, "testuser");
        assert!(user.last_login.is_some());
    }
    
    #[test]
    fn test_authenticate_wrong_password() {
        let (store, _temp) = create_test_store();
        
        let result = store.authenticate("testuser", "wrongpass");
        
        assert!(matches!(result, Err(UserStoreError::InvalidPassword)));
    }
    
    #[test]
    fn test_authenticate_unknown_user() {
        let (store, _temp) = create_test_store();
        
        let result = store.authenticate("nonexistent", "password");
        
        assert!(matches!(result, Err(UserStoreError::UserNotFound(_))));
    }
    
    #[test]
    fn test_profile_preferences() {
        let (store, _temp) = create_test_store();
        
        let profile = store.get_profile("nonexistent-user-id").unwrap();
        assert!(profile.is_none());
        
        let user = store.create_user("prefsuser", "password123").unwrap();
        let profile = store.get_profile(&user.id).unwrap().unwrap();
        
        assert_eq!(profile.preferences.language, "en");
        assert_eq!(profile.preferences.theme, "dark");
        
        // Update preferences
        let mut new_prefs = profile.preferences.clone();
        new_prefs.language = "es".to_string();
        store.update_preferences(&user.id, &new_prefs).unwrap();
        
        let updated = store.get_profile(&user.id).unwrap().unwrap();
        assert_eq!(updated.preferences.language, "es");
    }
    
    #[test]
    fn test_token_revocation() {
        let (store, _temp) = create_test_store();
        
        let token_jti = "test-token-123";
        let expires = Utc::now() + chrono::Duration::hours(1);
        
        assert!(!store.is_token_revoked(token_jti).unwrap());
        
        store.revoke_token(token_jti, expires).unwrap();
        
        assert!(store.is_token_revoked(token_jti).unwrap());
    }
}
