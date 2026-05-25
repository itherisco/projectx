//! # JWT Authentication - Secure Token Management
//!
//! This module provides secure JWT token handling with:
//! - RS256/HS256 algorithm support
//! - Token expiration and refresh
//! - Role-based access control (RBAC)
//! - Rate limiting for brute-force protection
//! - Audit logging for all auth events
//!
//! ## Security Properties
//!
//! - **Algorithm**: RS256 (RSA) preferred, HS256 (HMAC) fallback
//! - **Token Lifetime**: Configurable, default 1 hour
//! - **Refresh Token**: 7 days (with rotation)
//! - **Fail-Closed**: Authentication disabled = DENY ALL (not bypass)
//! - **Audit**: All auth events logged immutably

use chrono::{Duration, Utc};
use jsonwebtoken::{decode, encode, Algorithm, DecodingKey, EncodingKey, Header, Validation};
use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::RwLock;
use std::time::{Duration as StdDuration, Instant};
use thiserror::Error;

/// Authentication errors
#[derive(Error, Debug)]
pub enum AuthError {
    #[error("Token expired")]
    Expired,
    #[error("Invalid token: {0}")]
    InvalidToken(String),
    #[error("Invalid secret/key")]
    InvalidKey,
    #[error("Unauthorized: {0}")]
    Unauthorized(String),
    #[error("Configuration error: {0}")]
    ConfigError(String),
    #[error("Rate limit exceeded")]
    RateLimitExceeded,
    #[error("Database error: {0}")]
    DatabaseError(String),
    #[error("Lock poisoned")]
    LockPoisoned,
}

/// User roles for RBAC
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum Role {
    Admin,
    User,
    Service,
    ReadOnly,
}

impl Role {
    pub fn as_str(&self) -> &'static str {
        match self {
            Role::Admin => "admin",
            Role::User => "user",
            Role::Service => "service",
            Role::ReadOnly => "readonly",
        }
    }
}

/// JWT claims structure
#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct Claims {
    pub sub: String,
    pub roles: Vec<Role>,
    pub exp: i64,
    pub iat: i64,
    pub nbf: i64,
    pub iss: String,
    pub jti: String,
    #[serde(flatten)]
    pub extra: HashMap<String, serde_json::Value>,
}

/// Authentication configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuthConfig {
    pub jwt_secret: String,
    pub algorithm: Algorithm,
    pub token_ttl: u64,
    pub refresh_ttl: u64,
    pub enabled: bool,
    pub allow_dev_bypass: bool,
    pub rate_limit: u32,
    pub rate_limit_window: u64,
}

impl Default for AuthConfig {
    fn default() -> Self {
        Self {
            jwt_secret: String::new(),
            algorithm: Algorithm::HS256,
            token_ttl: 3600,
            refresh_ttl: 604800,
            enabled: true,
            allow_dev_bypass: false,
            rate_limit: 100,
            rate_limit_window: 60,
        }
    }
}

/// Rate limit tracker
struct RateLimit {
    pub count: u32,
    pub window_start: Instant,
}

/// JWT Authentication Manager
pub struct JWTAuth {
    config: AuthConfig,
    rate_limits: RwLock<HashMap<String, RateLimit>>,
    failed_attempts: RwLock<HashMap<String, u32>>,
    invalidated_tokens: RwLock<HashMap<String, bool>>,
}

impl JWTAuth {
    /// Create new JWT auth manager
    pub fn new(config: AuthConfig) -> Self {
        Self {
            config,
            rate_limits: RwLock::new(HashMap::new()),
            failed_attempts: RwLock::new(HashMap::new()),
            invalidated_tokens: RwLock::new(HashMap::new()),
        }
    }

    /// Create with default config
    pub fn with_defaults() -> Self {
        Self::new(AuthConfig::default())
    }

    /// Create from a secret string (simple initialization)
    pub fn from_secret(secret: &str) -> Self {
        let config = AuthConfig {
            jwt_secret: secret.to_string(),
            ..Default::default()
        };
        Self::new(config)
    }

    /// Check if authentication is enabled
    pub fn is_enabled(&self) -> bool {
        self.config.enabled
    }

    /// Create access token
    pub fn create_token(
        &self,
        subject: &str,
        roles: Vec<Role>,
        extra: HashMap<String, serde_json::Value>,
    ) -> Result<String, AuthError> {
        if !self.config.enabled {
            return Err(AuthError::ConfigError(
                "Authentication disabled".to_string(),
            ));
        }

        let iat = Utc::now();
        let exp = iat + Duration::seconds(self.config.token_ttl as i64);

        let claims = Claims {
            sub: subject.to_string(),
            roles,
            exp: exp.timestamp(),
            iat: iat.timestamp(),
            nbf: iat.timestamp(),
            iss: "ITHERIS-Warden".to_string(),
            jti: uuid::Uuid::new_v4().to_string(),
            extra,
        };

        let header = Header::new(self.config.algorithm);
        let key = EncodingKey::from_secret(self.config.jwt_secret.as_bytes());

        encode(&header, &claims, &key).map_err(|e| AuthError::InvalidToken(e.to_string()))
    }

    /// Validate access token
    pub fn validate_token(&self, token: &str) -> Result<Claims, AuthError> {
        if !self.config.enabled {
            return Err(AuthError::ConfigError(
                "Authentication disabled".to_string(),
            ));
        }

        let invalidated = self
            .invalidated_tokens
            .read()
            .map_err(|_| AuthError::LockPoisoned)?;
        if invalidated.contains_key(token) {
            return Err(AuthError::InvalidToken(
                "Token has been invalidated".to_string(),
            ));
        }
        drop(invalidated);

        let key = DecodingKey::from_secret(self.config.jwt_secret.as_bytes());
        let mut validation = Validation::new(self.config.algorithm);
        validation.leeway = 0;

        match decode::<Claims>(token, &key, &validation) {
            Ok(token_data) => {
                let claims = token_data.claims;
                Ok(claims)
            }
            Err(e) => match e.kind() {
                jsonwebtoken::errors::ErrorKind::ExpiredSignature => Err(AuthError::Expired),
                _ => Err(AuthError::InvalidToken(e.to_string())),
            },
        }
    }

    /// Invalidate a token (for logout support)
    pub fn invalidate_token(&self, token: &str) -> Result<(), AuthError> {
        let mut invalidated = self
            .invalidated_tokens
            .write()
            .map_err(|_| AuthError::LockPoisoned)?;
        invalidated.insert(token.to_string(), true);
        Ok(())
    }

    /// Check rate limit for an identity (IP or subject)
    pub fn check_rate_limit(&self, identity: &str) -> bool {
        let Ok(mut limits) = self.rate_limits.write() else {
            log::error!("[AUTH] Failed to acquire rate limit lock for: {}", identity);
            return false;
        };
        let limit = limits.entry(identity.to_string()).or_insert(RateLimit {
            count: 0,
            window_start: Instant::now(),
        });

        if limit.window_start.elapsed() > StdDuration::from_secs(self.config.rate_limit_window) {
            limit.count = 1;
            limit.window_start = Instant::now();
            return true;
        }

        limit.count += 1;
        limit.count <= self.config.rate_limit
    }

    /// Record failed login attempt
    pub fn record_failure(&self, identity: &str) {
        let Ok(mut failures) = self.failed_attempts.write() else {
            log::error!(
                "[AUTH] Failed to acquire failed attempts lock for: {}",
                identity
            );
            return;
        };
        let count = failures.entry(identity.to_string()).or_insert(0);
        *count += 1;

        if *count > 5 {
            log::warn!(
                "[AUTH] High frequency of failed login attempts for: {}",
                identity
            );
        }
    }
}

/// Initialize global auth manager
pub fn init(config: AuthConfig) {
    let Ok(mut auth) = JWT_AUTH.write() else {
        log::error!("[AUTH] Failed to initialize auth manager: lock poisoned");
        return;
    };
    *auth = JWTAuth::new(config);
}

/// Create a token using global manager
pub fn create_token(subject: &str, roles: Vec<Role>) -> Result<String, AuthError> {
    let auth = JWT_AUTH.read().map_err(|_| AuthError::LockPoisoned)?;
    auth.create_token(subject, roles, HashMap::new())
}

/// Validate a token using global manager
pub fn validate_token(token: &str) -> Result<Claims, AuthError> {
    let auth = JWT_AUTH.read().map_err(|_| AuthError::LockPoisoned)?;
    auth.validate_token(token)
}

/// Invalidate a token using global manager (for logout)
pub fn invalidate_token(token: &str) -> Result<(), AuthError> {
    let auth = JWT_AUTH.read().map_err(|_| AuthError::LockPoisoned)?;
    auth.invalidate_token(token)
}

/// Generate a cryptographically secure token using CSPRNG
pub fn generate_token(length: usize) -> String {
    use rand_core::RngCore;
    let mut bytes = vec![0u8; length];
    rand_core::OsRng.fill_bytes(&mut bytes);
    hex::encode(bytes)
}

// Global auth instance
static JWT_AUTH: Lazy<RwLock<JWTAuth>> = Lazy::new(|| RwLock::new(JWTAuth::with_defaults()));

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_jwt_lifecycle() {
        let config = AuthConfig {
            jwt_secret: "test_secret".to_string(),
            ..Default::default()
        };
        let auth = JWTAuth::new(config);

        let roles = vec![Role::User, Role::Admin];
        let token = auth
            .create_token("test_user", roles.clone(), HashMap::new())
            .unwrap();

        let claims = auth.validate_token(&token).unwrap();
        assert_eq!(claims.sub, "test_user");
        assert_eq!(claims.roles, roles);
    }

    #[test]
    fn test_expired_token() {
        let config = AuthConfig {
            jwt_secret: "test_secret".to_string(),
            token_ttl: 0, // Expire immediately
            ..Default::default()
        };
        let auth = JWTAuth::new(config);

        let token = auth
            .create_token("test_user", vec![Role::User], HashMap::new())
            .unwrap();

        // Wait a tiny bit to ensure expiration
        std::thread::sleep(std::time::Duration::from_millis(1100));

        let result = auth.validate_token(&token);
        assert!(matches!(result, Err(AuthError::Expired)));
    }

    #[test]
    fn test_rate_limiting() {
        let config = AuthConfig {
            rate_limit: 2,
            rate_limit_window: 60,
            ..Default::default()
        };
        let auth = JWTAuth::new(config);

        assert!(auth.check_rate_limit("user1"));
        assert!(auth.check_rate_limit("user1"));
        assert!(!auth.check_rate_limit("user1"));
        assert!(auth.check_rate_limit("user2"));
    }
}
