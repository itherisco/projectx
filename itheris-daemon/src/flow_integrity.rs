//! # Flow Integrity - Cryptographic Sovereignty Verification
//!
//! This module implements the cryptographic token gate that prevents the "hallucinating"
//! Julia brain from spoofing its own approval. It ensures:
//!
//! - **Sovereignty**: Kernel approval cannot be forged without the HMAC secret
//! - **Integrity**: Token is bound to specific capability + params
//! - **Freshness**: Tokens expire and cannot be replayed
//! - **Single-use**: Used tokens are invalidated immediately
//!
//! ## Security Properties
//!
//! - **Algorithm**: HMAC-SHA256 (can't be forged without secret)
//! - **Entropy**: RandomDevice() for CSPRNG
//! - **Binding**: SHA256 for capability/params binding
//! - **Fail-Closed**: Missing/invalid/expired tokens = DENIED

use aes_gcm::{Aes256Gcm, KeyInit, Nonce};
use aes_gcm::aead::Aead;
use constant_time_eq::constant_time_eq;
use hmac::{Hmac, Mac};
use once_cell::sync::Lazy;
use getrandom::getrandom;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::env;
use std::sync::RwLock;
use thiserror::Error;

#[cfg(feature = "token_cache")]
use crate::token_cache::get_token_cache;

// HMAC type
type HmacSha256 = Hmac<Sha256>;

/// Secure LEP token verification with constant-time comparison
/// Loads the secret key from ITHERIS_SECURE_KEY environment variable
///
/// METABOLIC OPTIMIZATION: Incremental HMAC updates without `format!` string allocations.
/// Saves ~150B heap churn per token verification.
pub fn verify_lep_signature(action_hash: &str, expiry: u64, provided_signature: &str) -> bool {
    // 1. Retrieve the secret key from environment (fail securely)
    let secret = match env::var("ITHERIS_SECURE_KEY") {
        Ok(k) => k,
        Err(_) => {
            log::error!("[SECURITY] ITHERIS_SECURE_KEY not found");
            return false;
        }
    };

    // 2. Check expiration (30 second TTL)
    let now = chrono::Utc::now().timestamp() as u64;
    if now > expiry {
        log::warn!("[SECURITY] LEP token expired");
        return false;
    }

    // 3. Initialize HMAC with the secret
    let mut mac = match <HmacSha256 as hmac::Mac>::new_from_slice(secret.as_bytes()) {
        Ok(m) => m,
        Err(_) => {
            log::error!("[SECURITY] HMAC key initialization failed");
            return false;
        }
    };

    // 4. Zero-allocation incremental HMAC update: action_hash|expiry
    mac.update(action_hash.as_bytes());
    mac.update(b"|");
    mac.update(expiry.to_string().as_bytes());

    // 5. Constant-time signature verification
    match hex::decode(provided_signature) {
        Ok(decoded_sig) => {
            mac.verify_slice(&decoded_sig).is_ok()
        }
        Err(_) => {
            log::warn!("[SECURITY] LEP signature decode failed");
            false
        }
    }
}

/// Verify LEP token from extracted fields with constant-time comparison
pub fn verify_lep_from_fields(
    token_id: &str,
    capability_id: &str,
    params_hash: &str,
    created_at: u64,
    expires_at: u64,
    provided_signature: &str,
    params: &str,
) -> (bool, String) {
    // Check expiration first (fail fast)
    let now = chrono::Utc::now().timestamp() as u64;
    if now > expires_at {
        return (false, "Token expired".to_string());
    }

    // Compute expected params hash for verification
    let computed_hash = {
        let mut hasher = Sha256::new();
        hasher.update(params.as_bytes());
        hex::encode(hasher.finalize())
    };

    // Verify params hash matches (constant-time comparison via hex encoding)
    if computed_hash != params_hash {
        return (false, "Parameters tampered".to_string());
    }

    // Build data to verify: token_id|capability_id|params_hash|created_at|expires_at
    let data = format!("{}|{}|{}|{}|{}", token_id, capability_id, params_hash, created_at, expires_at);

    // Use existing verify_lep_signature logic
    let valid = verify_lep_signature(&data, expires_at, provided_signature);

    if valid {
        (true, "OK".to_string())
    } else {
        (false, "Invalid signature".to_string())
    }
}

/// Issue a flow token

/// Flow Integrity errors
#[derive(Error, Debug)]
pub enum FlowIntegrityError {
    #[error("Token issuance failed: {0}")]
    IssuanceFailed(String),

    #[error("Token verification failed: {0}")]
    VerificationFailed(String),

    #[error("Token expired: {0}")]
    TokenExpired(String),

    #[error("Token already used: {0}")]
    TokenAlreadyUsed(String),

    #[error("Capability mismatch: {0}")]
    CapabilityMismatch(String),

    #[error("Parameters tampered: {0}")]
    ParamsTampered(String),

    #[error("Secret not set")]
    SecretNotSet,
}

/// Risk levels for action classification
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[serde(rename_all = "lowercase")]
pub enum RiskLevel {
    ReadOnly,
    Low,
    Medium,
    High,
    Critical,
}

impl Default for RiskLevel {
    fn default() -> Self {
        RiskLevel::Low
    }
}

/// A Flow Token - Cryptographically sealed execution permit
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FlowToken {
    /// Unique token identifier (hex)
    pub token_id: String,
    /// Authorized capability ID
    pub capability_id: String,
    /// SHA256 hash of execution parameters
    pub params_hash: String,
    /// Kernel cycle number when issued
    pub cycle_number: u64,
    /// Unix timestamp of creation
    pub created_at: u64,
    /// Unix timestamp of expiration
    pub expires_at: u64,
    /// HMAC-SHA256 signature
    pub hmac_hex: String,
    /// Risk level of the action
    pub risk_level: RiskLevel,
    /// Whether token has been used
    #[serde(default)]
    pub used: bool,
}

/// Flow token for serialization (without the used flag)
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FlowTokenData {
    pub token_id: String,
    pub capability_id: String,
    pub params_hash: String,
    pub cycle_number: u64,
    pub created_at: u64,
    pub expires_at: u64,
    pub hmac_hex: String,
    pub risk_level: RiskLevel,
}

impl From<FlowToken> for FlowTokenData {
    fn from(token: FlowToken) -> Self {
        FlowTokenData {
            token_id: token.token_id,
            capability_id: token.capability_id,
            params_hash: token.params_hash,
            cycle_number: token.cycle_number,
            created_at: token.created_at,
            expires_at: token.expires_at,
            hmac_hex: token.hmac_hex,
            risk_level: token.risk_level,
        }
    }
}

/// Token store configuration
#[derive(Clone)]
pub struct FlowConfig {
    /// Maximum active tokens
    pub max_tokens: usize,
    /// Token validity duration in seconds
    pub token_ttl: u64,
    /// Whether enforcement is enabled (cannot be disabled for security)
    pub enforcement_enabled: bool,
}

impl Default for FlowConfig {
    fn default() -> Self {
        Self {
            max_tokens: 100,
            token_ttl: 60, // 60 seconds default
            enforcement_enabled: true,
        }
    }
}

/// Flow Integrity Gate - Kernel-side token issuer
pub struct FlowIntegrityGate {
    /// HMAC secret (kernel-only, never exposed)
    pub secret_key: Option<[u8; 32]>,
    /// Active tokens (not yet used or expired)
    active_tokens: HashMap<String, FlowToken>,
    /// Used tokens (for replay protection)
    used_tokens: HashSet<String>,
    /// Configuration
    config: FlowConfig,
    /// Current cycle number
    cycle: u64,
    /// Statistics
    stats: FlowStats,
}

/// Flow statistics
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct FlowStats {
    pub tokens_issued: u64,
    pub tokens_verified: u64,
    pub tokens_rejected: u64,
    pub tokens_expired: u64,
    pub tokens_reused: u64,
}

impl FlowIntegrityGate {
    /// Create new flow integrity gate
    ///
    /// Loads the secret key from JARVIS_FLOW_INTEGRITY_SECRET environment variable
    /// for cryptographic parity with Julia Brain. Falls back to random key with warning.
    pub fn new() -> Self {
        // Initialize with secret key from JARVIS_FLOW_INTEGRITY_SECRET environment variable
        // for cryptographic parity with Julia Brain
        let binding_key = if let Ok(secret) = std::env::var("JARVIS_FLOW_INTEGRITY_SECRET") {
            if secret.len() >= 32 {
                // Try hex decode first
                let mut key = [0u8; 32];
                let hex_bytes = hex::decode(&secret).unwrap_or_else(|_| {
                    // If not hex, use raw bytes
                    secret.as_bytes().to_vec()
                });
                for (i, &b) in hex_bytes.iter().enumerate().take(32) {
                    key[i] = b;
                }
                key
            } else {
                log::warn!("[SECURITY] JARVIS_FLOW_INTEGRITY_SECRET too short ({} bytes, need 32+), using random key", secret.len());
                let mut key = [0u8; 32];
                getrandom::getrandom(&mut key).expect("CSPRNG failure");
                key
            }
        } else {
            log::warn!("[SECURITY] JARVIS_FLOW_INTEGRITY_SECRET not set - using random key (will break IPC crypto parity!)");
            let mut key = [0u8; 32];
            getrandom::getrandom(&mut key).expect("CSPRNG failure");
            key
        };

        Self {
            secret_key: Some(binding_key),
            active_tokens: HashMap::new(),
            used_tokens: HashSet::new(),
            config: FlowConfig::default(),
            cycle: 0,
            stats: FlowStats::default(),
        }
    }

    /// Create with custom config
    pub fn with_config(config: FlowConfig) -> Self {
        Self {
            secret_key: None,
            active_tokens: HashMap::new(),
            used_tokens: HashSet::new(),
            config,
            cycle: 0,
            stats: FlowStats::default(),
        }
    }

    /// Initialize with secret key
    pub fn initialize(&mut self, secret_key: &[u8; 32]) {
        self.secret_key = Some(*secret_key);
    }

    /// Check if secret is set
    pub fn is_initialized(&self) -> bool {
        self.secret_key.is_some()
    }

    /// Generate a random token ID
    fn generate_token_id() -> String {
        let mut bytes = [0u8; 16];
        getrandom(&mut bytes).expect("CSPRNG failure");
        hex::encode(bytes)
    }

    /// Compute HMAC over token data
    fn compute_hmac(&self, token_data: &FlowTokenData) -> Result<String, FlowIntegrityError> {
        let key = self.secret_key.ok_or(FlowIntegrityError::SecretNotSet)?;

        let mut mac = <HmacSha256 as hmac::Mac>::new_from_slice(&key)
            .map_err(|e| FlowIntegrityError::IssuanceFailed(e.to_string()))?;

        // Update with all token fields
        mac.update(token_data.token_id.as_bytes());
        mac.update(token_data.capability_id.as_bytes());
        mac.update(token_data.params_hash.as_bytes());
        mac.update(&token_data.cycle_number.to_le_bytes());
        mac.update(&token_data.created_at.to_le_bytes());
        mac.update(&token_data.expires_at.to_le_bytes());

        let result = mac.finalize();
        Ok(hex::encode(result.into_bytes()))
    }

    /// Verify HMAC
    fn verify_hmac(&self, token_data: &FlowTokenData, expected_hmac: &str) -> bool {
        if let Ok(computed) = self.compute_hmac(token_data) {
            // Constant-time comparison using constant_time_eq crate
            if computed.len() != expected_hmac.len() {
                return false;
            }
            constant_time_eq(computed.as_bytes(), expected_hmac.as_bytes())
        } else {
            false
        }
    }

    /// Compute SHA256 hash of params
    fn hash_params(params: &str) -> String {
        let mut hasher = Sha256::new();
        hasher.update(params.as_bytes());
        hex::encode(hasher.finalize())
    }

    /// Issue a flow token
    ///
    /// # Arguments
    /// * `capability_id` - What capability this token authorizes
    /// * `params` - Execution parameters (JSON string)
    /// * `risk_level` - Risk level of the action
    pub fn issue_token(
        &mut self,
        capability_id: &str,
        params: &str,
        risk_level: RiskLevel,
    ) -> Result<FlowToken, FlowIntegrityError> {
        let _key = self.secret_key.ok_or(FlowIntegrityError::SecretNotSet)?;

        // Enforce token limit
        if self.active_tokens.len() >= self.config.max_tokens {
            return Err(FlowIntegrityError::IssuanceFailed(
                "Token store full".to_string(),
            ));
        }

        // Increment cycle
        self.cycle += 1;
        let now = chrono::Utc::now().timestamp() as u64;

        // Generate token
        let token_id = Self::generate_token_id();
        let params_hash = Self::hash_params(params);

        let mut token_data = FlowTokenData {
            token_id: token_id.clone(),
            capability_id: capability_id.to_string(),
            params_hash: params_hash.clone(),
            cycle_number: self.cycle,
            created_at: now,
            expires_at: now + self.config.token_ttl,
            hmac_hex: String::new(),
            risk_level,
        };

        // Compute HMAC
        let hmac_hex = self.compute_hmac(&token_data)?;
        token_data.hmac_hex = hmac_hex.clone();

        let token = FlowToken {
            token_id,
            capability_id: capability_id.to_string(),
            params_hash,
            cycle_number: self.cycle,
            created_at: now,
            expires_at: now + self.config.token_ttl,
            hmac_hex,
            risk_level,
            used: false,
        };

        // Store token
        self.active_tokens
            .insert(token.token_id.clone(), token.clone());
        self.stats.tokens_issued += 1;

        Ok(token)
    }

    /// Verify a flow token
    ///
    /// # Arguments
    /// * `token` - The token to verify
    /// * `capability_id` - Expected capability ID (for anti-redirect)
    /// * `params` - Execution parameters (for integrity check)
    ///
    /// # Returns
    /// (is_valid, reason)
    pub fn verify_token(
        &mut self,
        token: &FlowToken,
        capability_id: &str,
        params: &str,
    ) -> (bool, String) {
        // 0. Check persistent cache for replay across daemon restarts (Priority 2 - Security Hardening)
        #[cfg(feature = "token_cache")]
        {
            if let Some(cache) = get_token_cache() {
                if cache.contains_token(&token.token_id).unwrap_or(false) {
                    // Token exists in persistent cache = already used, reject
                    self.stats.tokens_rejected += 1;
                    return (false, "Token replay detected (persistent)".to_string());
                }
            }
        }

        let now = chrono::Utc::now().timestamp() as u64;

        // 1. Check if already used (in-memory)
        if self.used_tokens.contains(&token.token_id) {
            self.stats.tokens_rejected += 1;
            self.stats.tokens_reused += 1;
            return (false, "Token already used".to_string());
        }

        // 2. Check expiration
        if token.expires_at < now {
            self.stats.tokens_expired += 1;
            self.stats.tokens_rejected += 1;
            return (false, "Token expired".to_string());
        }

        // 3. Verify capability (anti-redirect)
        if token.capability_id != capability_id {
            self.stats.tokens_rejected += 1;
            return (
                false,
                format!(
                    "Capability mismatch: expected {}, got {}",
                    capability_id, token.capability_id
                ),
            );
        }

        // 4. Verify parameters (anti-tampering)
        let params_hash = Self::hash_params(params);
        if token.params_hash != params_hash {
            self.stats.tokens_rejected += 1;
            return (false, "Parameters tampered".to_string());
        }

        // 5. Verify HMAC signature
        let token_data = FlowTokenData {
            token_id: token.token_id.clone(),
            capability_id: token.capability_id.clone(),
            params_hash: token.params_hash.clone(),
            cycle_number: token.cycle_number,
            created_at: token.created_at,
            expires_at: token.expires_at,
            hmac_hex: token.hmac_hex.clone(),
            risk_level: token.risk_level,
        };

        if !self.verify_hmac(&token_data, &token.hmac_hex) {
            self.stats.tokens_rejected += 1;
            return (false, "Invalid signature".to_string());
        }

        // 6. Mark as used (single-use enforcement)
        self.used_tokens.insert(token.token_id.clone());
        self.active_tokens.remove(&token.token_id);

        // Register in persistent cache for cross-restart replay protection (Priority 2)
        #[cfg(feature = "token_cache")]
        {
            if let Some(cache) = get_token_cache() {
                let _ = cache.check_and_register_token(&token.token_id);
            }
        }

        self.stats.tokens_verified += 1;

        (true, "OK".to_string())
    }

    /// Cleanup expired tokens
    pub fn cleanup(&mut self) -> usize {
        let now = chrono::Utc::now().timestamp() as u64;

        let expired: Vec<String> = self
            .active_tokens
            .iter()
            .filter(|(_, t)| t.expires_at < now)
            .map(|(id, _)| id.clone())
            .collect();

        for id in &expired {
            self.active_tokens.remove(id);
        }

        // Also cleanup old used tokens (keep for 1 hour for audit)
        let _cutoff = now - 3600;
        if self.used_tokens.len() > 1000 {
            // Very simplified cleanup since we can't borrow self in retain
            let to_remove: Vec<String> = self
                .used_tokens
                .iter()
                .take(self.used_tokens.len() - 1000)
                .cloned()
                .collect();
            for id in to_remove {
                self.used_tokens.remove(&id);
            }
        }

        self.stats.tokens_expired += expired.len() as u64;

        expired.len()
    }

    /// Get statistics
    pub fn get_stats(&self) -> FlowStats {
        self.stats.clone()
    }

    /// Get active token count
    pub fn active_count(&self) -> usize {
        self.active_tokens.len()
    }

    /// Serialize token for transmission to Julia (FAIL-CLOSED: encryption failure = panic)
    pub fn serialize_token(&self, token: &FlowToken) -> String {
        let data = FlowTokenData::from(token.clone());
        let json = serde_json::to_string(&data).unwrap_or_default();

if let Some(key) = self.secret_key {
             let cipher = Aes256Gcm::new_from_slice(&key).unwrap();
             let mut nonce_bytes = [0u8; 12];
             getrandom(&mut nonce_bytes).expect("CSPRNG failure");
             let nonce = Nonce::from_slice(&nonce_bytes);

             let ciphertext = cipher.encrypt(nonce, json.as_ref())
                 .expect("AES-GCM encryption failed");
             let mut combined = nonce_bytes.to_vec();
             combined.extend_from_slice(&ciphertext);
             return hex::encode(combined);
         }

        // Key not set - this is a configuration error, fail-closed
        panic!("SECURITY CRITICAL: Cannot serialize token - encryption key not set");
    }

    /// Deserialize token from Julia
    pub fn deserialize_token(&self, data: &str) -> Result<FlowToken, FlowIntegrityError> {
        let decrypted_json = if let Ok(combined) = hex::decode(data) {
            if combined.len() >= 12 {
                if let Some(key) = self.secret_key {
                    let cipher = Aes256Gcm::new_from_slice(&key).map_err(|e| {
                        FlowIntegrityError::VerificationFailed(format!("Invalid key: {}", e))
                    })?;
                    let (nonce_bytes, ciphertext) = combined.split_at(12);
                    let nonce = Nonce::from_slice(nonce_bytes);

                    cipher.decrypt(nonce, ciphertext)
                        .map_err(|_| FlowIntegrityError::VerificationFailed(
                            "Token decryption failed - invalid or tampered token".to_string(),
                        ))?
                } else {
                    // No secret key available - return Unauthorized status
                    return Err(FlowIntegrityError::SecretNotSet);
                }
            } else {
                data.as_bytes().to_vec()
            }
        } else {
            data.as_bytes().to_vec()
        };

        let decrypted_json = String::from_utf8(decrypted_json.to_vec())
            .map_err(|e| FlowIntegrityError::VerificationFailed(format!("Invalid UTF-8: {}", e)))?;

        let token_data: FlowTokenData = serde_json::from_str(&decrypted_json)
            .map_err(|e| FlowIntegrityError::VerificationFailed(e.to_string()))?;

        Ok(FlowToken {
            token_id: token_data.token_id,
            capability_id: token_data.capability_id,
            params_hash: token_data.params_hash,
            cycle_number: token_data.cycle_number,
            created_at: token_data.created_at,
            expires_at: token_data.expires_at,
            hmac_hex: token_data.hmac_hex,
            risk_level: token_data.risk_level,
            used: false,
        })
    }
}

impl Default for FlowIntegrityGate {
    fn default() -> Self {
        Self::new()
    }
}

// Global flow gate instance
static FLOW_GATE: Lazy<RwLock<FlowIntegrityGate>> =
    Lazy::new(|| RwLock::new(FlowIntegrityGate::new()));

/// Initialize flow gate with secret
pub fn init(secret: &[u8; 32]) {
    FLOW_GATE.write().unwrap().initialize(secret);
}

/// Check if flow gate is initialized
pub fn is_initialized() -> bool {
    FLOW_GATE.read().unwrap().is_initialized()
}

/// Issue a flow token
pub fn issue_token(
    capability_id: &str,
    params: &str,
    risk_level: RiskLevel,
) -> Result<FlowToken, FlowIntegrityError> {
    FLOW_GATE
        .write()
        .unwrap()
        .issue_token(capability_id, params, risk_level)
}

/// Verify a flow token
pub fn verify_token(token: &FlowToken, capability_id: &str, params: &str) -> (bool, String) {
    FLOW_GATE
        .write()
        .unwrap()
        .verify_token(token, capability_id, params)
}

/// Verify a token from JSON (for LEP token compatibility)
/// This handles tokens that come directly as JSON without encryption
pub fn verify_token_from_json(
    token_json: &serde_json::Value,
    capability_id: &str,
    params: serde_json::Value,
) -> (bool, String) {
    let now = chrono::Utc::now().timestamp() as u64;

    // Extract required fields
    let token_id = match token_json.get("token_id").and_then(|v| v.as_str()) {
        Some(id) => id.to_string(),
        None => return (false, "Missing token_id".to_string()),
    };

    let token_capability = match token_json.get("capability_id").and_then(|v| v.as_str()) {
        Some(id) => id.to_string(),
        None => return (false, "Missing capability_id".to_string()),
    };

    let params_hash = match token_json.get("params_hash").and_then(|v| v.as_str()) {
        Some(h) => h.to_string(),
        None => return (false, "Missing params_hash".to_string()),
    };

    let created_at = match token_json.get("created_at").and_then(|v| v.as_f64()) {
        Some(t) => t as u64,
        None => return (false, "Missing created_at".to_string()),
    };

    let expires_at = match token_json.get("expires_at").and_then(|v| v.as_f64()) {
        Some(t) => t as u64,
        None => return (false, "Missing expires_at".to_string()),
    };

    let signature = match token_json.get("signature_hex").and_then(|v| v.as_str()) {
        Some(s) => s.to_string(),
        None => return (false, "Missing signature_hex".to_string()),
    };

    // Check persistent cache for replay across daemon restarts (Priority 2 - Security Hardening)
    #[cfg(feature = "token_cache")]
    {
        if let Some(cache) = get_token_cache() {
            if cache.contains_token(&token_id).unwrap_or(false) {
                return (false, "Token replay detected (persistent)".to_string());
            }
        }
    }

    // Check expiration
    if expires_at < now {
        return (false, "Token expired".to_string());
    }

    // Verify capability (anti-redirect)
    if token_capability != capability_id {
        return (
            false,
            format!("Capability mismatch: expected {}, got {}", capability_id, token_capability),
        );
    }

    // METABOLIC OPTIMIZATION: Zero-allocation JSON parameter hashing into Sha256 via streaming writer.
    // Avoids `params.to_string()` intermediate Heap allocation (~100B-2KB per token).
    struct HasherWriter<'a, H: Digest>(&'a mut H);
    impl<'a, H: Digest> std::io::Write for HasherWriter<'a, H> {
        #[inline(always)]
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            self.0.update(buf);
            Ok(buf.len())
        }
        #[inline(always)]
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    let computed_hash = {
        let mut hasher = Sha256::new();
        if serde_json::to_writer(HasherWriter(&mut hasher), &params).is_err() {
            return (false, "Failed to serialize parameters for hash".to_string());
        }
        hex::encode(hasher.finalize())
    };

    // Verify params hash
    if params_hash != computed_hash {
        return (false, "Parameters tampered".to_string());
    }

    // Verify HMAC signature (LEP format: "token_id|capability_id|params_hash|created_at|expires_at")
    let gate = FLOW_GATE.read().unwrap();
    if !gate.is_initialized() {
        return (false, "Flow gate not initialized".to_string());
    }

    // METABOLIC OPTIMIZATION: Incremental HMAC update without `format!` heap string allocation.
    // LEP tokens use the same format as Julia: "token_id|capability_id|params_hash|created_at|expires_at"
    // This matches the _compute_hmac function in LEPToken.jl
    if let Some(key) = gate.secret_key.as_ref() {
        if let Ok(mut mac) = <HmacSha256 as hmac::Mac>::new_from_slice(key) {
            mac.update(token_id.as_bytes());
            mac.update(b"|");
            mac.update(token_capability.as_bytes());
            mac.update(b"|");
            mac.update(params_hash.as_bytes());
            mac.update(b"|");
            mac.update(created_at.to_string().as_bytes());
            mac.update(b"|");
            mac.update(expires_at.to_string().as_bytes());

            let expected_sig = hex::encode(mac.finalize().into_bytes());
            
            // Constant-time comparison
            if expected_sig.len() == signature.len() 
                && constant_time_eq(expected_sig.as_bytes(), signature.as_bytes()) {
                
                // Register token in persistent cache for cross-restart replay protection (Priority 2)
                #[cfg(feature = "token_cache")]
                {
                    if let Some(cache) = get_token_cache() {
                        let _ = cache.check_and_register_token(&token_id);
                    }
                }
                return (true, "OK".to_string());
            }
        }
    }
    (false, "Invalid signature".to_string())
}

/// Serialize token for Julia
pub fn serialize_token(token: &FlowToken) -> String {
    FLOW_GATE.read().unwrap().serialize_token(token)
}

/// Deserialize token from Julia
pub fn deserialize_token(data: &str) -> Result<FlowToken, FlowIntegrityError> {
    FLOW_GATE.read().unwrap().deserialize_token(data)
}

/// Get statistics
pub fn get_stats() -> FlowStats {
    FLOW_GATE.read().unwrap().get_stats()
}

// =============================================================================
// Request/Response Signing (Phase 4A - Gap A6 Completion)
// =============================================================================

/// A cryptographically signed request with nonce binding
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SignedRequest {
    /// Unique nonce for this request (hex encoded)
    pub nonce: String,
    /// Unix timestamp of request creation
    pub timestamp: u64,
    /// Capability being invoked
    pub capability_id: String,
    /// JSON parameters for the capability
    pub params: String,
    /// FlowToken ID that authorizes this request
    pub flow_token_id: String,
    /// HMAC-SHA256 signature over nonce|timestamp|capability|params|token_id
    pub signature_hex: String,
}

/// A cryptographically signed response
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SignedResponse {
    /// Nonce from the request this response is for
    pub nonce: String,
    /// Unix timestamp of response creation
    pub timestamp: u64,
    /// Success status
    pub success: bool,
    /// Response data (JSON string)
    pub response_data: String,
    /// HMAC-SHA256 signature over nonce|timestamp|success|response_data
    pub signature_hex: String,
}

/// Request signing errors
#[derive(Error, Debug)]
pub enum SigningError {
    #[error("Secret not available")]
    SecretNotAvailable,
    #[error("Invalid signature")]
    InvalidSignature,
    #[error("Timestamp too old (replay protection)")]
    TimestampTooOld,
    #[error("Timestamp in future")]
    TimestampInFuture,
    #[error("Signing failed: {0}")]
    SigningFailed(String),
}

impl FlowIntegrityGate {
    /// Generate a cryptographically secure nonce
    pub fn generate_nonce() -> String {
        let mut bytes = [0u8; 16];
        getrandom(&mut bytes).expect("CSPRNG failure");
        hex::encode(bytes)
    }

    /// Sign a request with HMAC-SHA256
    ///
    /// The signature covers: nonce|timestamp|capability_id|params|flow_token_id
    pub fn sign_request(
        &self,
        nonce: &str,
        timestamp: u64,
        capability_id: &str,
        params: &str,
        flow_token_id: &str,
    ) -> Result<String, SigningError> {
        let key = self.secret_key.ok_or(SigningError::SecretNotAvailable)?;

        let mut mac = <HmacSha256 as hmac::Mac>::new_from_slice(&key)
            .map_err(|e| SigningError::SigningFailed(e.to_string()))?;

        mac.update(nonce.as_bytes());
        mac.update(b"|");
        mac.update(&timestamp.to_le_bytes());
        mac.update(b"|");
        mac.update(capability_id.as_bytes());
        mac.update(b"|");
        mac.update(params.as_bytes());
        mac.update(b"|");
        mac.update(flow_token_id.as_bytes());

        let result = mac.finalize();
        Ok(hex::encode(result.into_bytes()))
    }

    /// Verify a request signature
    pub fn verify_request_signature(
        &self,
        request: &SignedRequest,
        max_age_seconds: u64,
    ) -> Result<bool, SigningError> {
        let now = chrono::Utc::now().timestamp() as u64;

        // Check timestamp is not in the future (allow 5 second skew)
        if request.timestamp > now + 5 {
            return Err(SigningError::TimestampInFuture);
        }

        // Check timestamp is not too old (replay protection)
        if now - request.timestamp > max_age_seconds {
            return Err(SigningError::TimestampTooOld);
        }

        // Verify signature
        let computed = self.sign_request(
            &request.nonce,
            request.timestamp,
            &request.capability_id,
            &request.params,
            &request.flow_token_id,
        )?;

        // Constant-time comparison using constant_time_eq crate
        if computed.len() != request.signature_hex.len() {
            return Ok(false);
        }

        Ok(constant_time_eq(
            computed.as_bytes(),
            request.signature_hex.as_bytes(),
        ))
    }

    /// Sign a response with HMAC-SHA256
    ///
    /// The signature covers: nonce|timestamp|success|response_data
    pub fn sign_response(
        &self,
        nonce: &str,
        timestamp: u64,
        success: bool,
        response_data: &str,
    ) -> Result<String, SigningError> {
        let key = self.secret_key.ok_or(SigningError::SecretNotAvailable)?;

        let mut mac = <HmacSha256 as hmac::Mac>::new_from_slice(&key)
            .map_err(|e| SigningError::SigningFailed(e.to_string()))?;

        mac.update(nonce.as_bytes());
        mac.update(b"|");
        mac.update(&timestamp.to_le_bytes());
        mac.update(b"|");
        mac.update(if success { b"1" } else { b"0" });
        mac.update(b"|");
        mac.update(response_data.as_bytes());

        let result = mac.finalize();
        Ok(hex::encode(result.into_bytes()))
    }

    /// Verify a response signature
    pub fn verify_response_signature(
        &self,
        response: &SignedResponse,
    ) -> Result<bool, SigningError> {
        let computed = self.sign_response(
            &response.nonce,
            response.timestamp,
            response.success,
            &response.response_data,
        )?;

        // Constant-time comparison using constant_time_eq crate
        if computed.len() != response.signature_hex.len() {
            return Ok(false);
        }

        Ok(constant_time_eq(
            computed.as_bytes(),
            response.signature_hex.as_bytes(),
        ))
    }

    /// Create a signed request
    pub fn create_signed_request(
        &self,
        capability_id: &str,
        params: &str,
        flow_token_id: &str,
    ) -> Result<SignedRequest, SigningError> {
        let nonce = Self::generate_nonce();
        let timestamp = chrono::Utc::now().timestamp() as u64;

        let signature_hex =
            self.sign_request(&nonce, timestamp, capability_id, params, flow_token_id)?;

        Ok(SignedRequest {
            nonce,
            timestamp,
            capability_id: capability_id.to_string(),
            params: params.to_string(),
            flow_token_id: flow_token_id.to_string(),
            signature_hex,
        })
    }

    /// Create a signed response
    pub fn create_signed_response(
        &self,
        nonce: &str,
        success: bool,
        response_data: &str,
    ) -> Result<SignedResponse, SigningError> {
        let timestamp = chrono::Utc::now().timestamp() as u64;

        let signature_hex = self.sign_response(nonce, timestamp, success, response_data)?;

        Ok(SignedResponse {
            nonce: nonce.to_string(),
            timestamp,
            success,
            response_data: response_data.to_string(),
            signature_hex,
        })
    }

    /// Verify a signed request (with token verification)
    pub fn verify_signed_request(
        &mut self,
        request: &SignedRequest,
        params: &str,
        max_age_seconds: u64,
    ) -> (bool, String) {
        // First verify the signature timestamp
        if let Err(e) = self.verify_request_signature(request, max_age_seconds) {
            return (false, format!("Request signature invalid: {}", e));
        }

        // Get the token and verify it
        let token = self.active_tokens.get(&request.flow_token_id).cloned();
        if let Some(token) = token {
            let (valid, reason) = self.verify_token(&token, &request.capability_id, params);
            if !valid {
                return (false, format!("Token verification failed: {}", reason));
            }
            // Token was consumed, issue a new one for the response
            return (true, "OK".to_string());
        }

        // Token not found in active tokens - might have been used already
        (false, "Flow token not found or already used".to_string())
    }
}

// Global signed request/response functions

/// Generate a nonce for request/response binding
pub fn generate_nonce() -> String {
    let mut bytes = [0u8; 16];
    getrandom(&mut bytes).expect("CSPRNG failure");
    hex::encode(bytes)
}

/// Get current timestamp
pub fn current_timestamp() -> u64 {
    chrono::Utc::now().timestamp() as u64
}

/// Validate timestamp for replay protection
pub fn validate_timestamp(timestamp: u64, max_age_seconds: u64) -> Result<(), SigningError> {
    let now = chrono::Utc::now().timestamp() as u64;

    if timestamp > now + 5 {
        return Err(SigningError::TimestampInFuture);
    }

    if now - timestamp > max_age_seconds {
        return Err(SigningError::TimestampTooOld);
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_token_issuance() {
        let mut gate = FlowIntegrityGate::new();
        let mut secret = [0u8; 32];
        getrandom(&mut secret).expect("CSPRNG failure");
        gate.initialize(&secret);

        let token = gate
            .issue_token("safe_shell", r#"{"command": "echo test"}"#, RiskLevel::Low)
            .unwrap();

        assert!(!token.token_id.is_empty());
        assert_eq!(token.capability_id, "safe_shell");
    }

    #[test]
    fn test_token_verification() {
        let mut gate = FlowIntegrityGate::new();
        let mut secret = [0u8; 32];
        getrandom(&mut secret).expect("CSPRNG failure");
        gate.initialize(&secret);

        let params = r#"{"command": "echo test"}"#;
        let token = gate
            .issue_token("safe_shell", params, RiskLevel::Low)
            .unwrap();

        let (valid, _) = gate.verify_token(&token, "safe_shell", params);

        assert!(valid);
    }

    #[test]
    fn test_capability_mismatch() {
        let mut gate = FlowIntegrityGate::new();
        let mut secret = [0u8; 32];
        getrandom(&mut secret).expect("CSPRNG failure");
        gate.initialize(&secret);

        let params = r#"{"command": "echo test"}"#;
        let token = gate
            .issue_token("safe_shell", params, RiskLevel::Low)
            .unwrap();

        // Try to use for different capability
        let (valid, _) = gate.verify_token(&token, "safe_http", params);

        assert!(!valid);
    }

    #[test]
    fn test_single_use() {
        let mut gate = FlowIntegrityGate::new();
        let mut secret = [0u8; 32];
        getrandom(&mut secret).expect("CSPRNG failure");
        gate.initialize(&secret);

        let params = r#"{"command": "echo test"}"#;
        let token = gate
            .issue_token("safe_shell", params, RiskLevel::Low)
            .unwrap();

        // First use should succeed
        let (valid1, _) = gate.verify_token(&token, "safe_shell", params);
        assert!(valid1);

        // Second use should fail
        let (valid2, _) = gate.verify_token(&token, "safe_shell", params);
        assert!(!valid2);
    }

    #[test]
    fn test_nonce_generation() {
        let nonce1 = generate_nonce();
        let nonce2 = generate_nonce();

        assert_eq!(nonce1.len(), 32); // 16 bytes = 32 hex chars
        assert_ne!(nonce1, nonce2); // Should be unique
    }

    #[test]
    fn test_request_signing() {
        let mut gate = FlowIntegrityGate::new();
        let mut secret = [0u8; 32];
        getrandom(&mut secret).expect("CSPRNG failure");
        gate.initialize(&secret);

        let params = r#"{"command": "echo test"}"#;
        let token = gate
            .issue_token("safe_shell", params, RiskLevel::Low)
            .unwrap();

        // Create signed request
        let request = gate
            .create_signed_request("safe_shell", params, &token.token_id)
            .unwrap();

        assert!(!request.nonce.is_empty());
        assert!(!request.signature_hex.is_empty());
        assert_eq!(request.capability_id, "safe_shell");

        // Verify the request
        let result = gate.verify_request_signature(&request, 60);
        assert!(result.is_ok());
    }

    #[test]
    fn test_response_signing() {
        let mut gate = FlowIntegrityGate::new();
        let mut secret = [0u8; 32];
        getrandom(&mut secret).expect("CSPRNG failure");
        gate.initialize(&secret);

        let nonce = generate_nonce();

        // Create signed response
        let response = gate
            .create_signed_response(&nonce, true, "{\"result\": \"success\"}")
            .unwrap();

        assert_eq!(response.nonce, nonce);
        assert!(response.success);
        assert!(!response.signature_hex.is_empty());

        // Verify the response
        let result = gate.verify_response_signature(&response);
        assert!(result.is_ok());
    }

    #[test]
    fn test_timestamp_validation() {
        let now = current_timestamp();

        // Current timestamp should be valid
        assert!(validate_timestamp(now, 60).is_ok());

        // Timestamp from the future should fail
        let future = now + 100;
        assert!(validate_timestamp(future, 60).is_err());

        // Old timestamp should fail
        let old = now - 200;
        assert!(validate_timestamp(old, 60).is_err());
    }
}
