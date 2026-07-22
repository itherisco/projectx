//! Persistent Token Replay Cache
//!
//! Provides a key-value persistent backend to track previously authorized
//! HMAC-SHA256 signatures across daemon restarts, preventing token replay attacks.

use sled::Db;
use std::path::Path;
use std::sync::{Arc, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

/// Persistent cache for token signatures to prevent replay attacks across daemon restarts.
/// Uses sled embedded database for thread-safe, crash-recoverable storage.
pub struct PersistentTokenCache {
    db: Db,
    ttl_seconds: u64,
}

impl PersistentTokenCache {
    /// Create a new token cache with the specified TTL.
    /// The cache will store token signatures persistently across daemon restarts.
    pub fn new(storage_path: &str, ttl_seconds: u64) -> Result<Self, sled::Error> {
        let db = sled::open(storage_path)?;
        Ok(Self { db, ttl_seconds })
    }

    /// Create a new token cache in the default location with default TTL (3600s = 1 hour).
    pub fn open_default() -> Result<Self, sled::Error> {
        let cache_dir = std::env::var("ITHERIS_CACHE_DIR")
            .unwrap_or_else(|_| "/var/cache/itheris".to_string());

        let db = if !Path::new(&cache_dir).exists() {
            let home = std::env::var("HOME")
                .map(|h| format!("{}/.itheris/cache", h))
                .unwrap_or_else(|_| "/tmp/.itheris/cache".to_string());

            let _ = std::fs::create_dir_all(&home);
            sled::open(&home)?
        } else {
            std::fs::create_dir_all(&cache_dir).ok();
            sled::open(&cache_dir)?
        };

        Ok(Self {
            db,
            ttl_seconds: 3600,
        })
    }

    /// Check if token signature has been seen and register it if not.
    /// Returns true if the token is unique and was successfully recorded.
    /// Returns false if the token signature has been seen before (replay attack).
    pub fn check_and_register_token(&self, token_signature: &str) -> Result<bool, sled::Error> {
        if self.db.contains_key(token_signature)? {
            return Ok(false);
        }

        let current_time = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_secs();

        self.db.insert(token_signature, &current_time.to_be_bytes())?;

        // METABOLIC OPTIMIZATION: Removed redundant synchronous self.db.flush() call.
        // Sled performs asynchronous/buffered background flushes (by default every 500ms)
        // while maintaining immediate memory consistency. Eliminating the synchronous fsync()
        // prevents blocking the caller/worker thread for disk I/O on every token check/handshake,
        // dropping verification latency from milliseconds to microseconds and reducing SSD wear.

        Ok(true)
    }

    /// Check if a token signature exists in the cache (replay detection).
    pub fn contains_token(&self, token_signature: &str) -> Result<bool, sled::Error> {
        self.db.contains_key(token_signature)
    }

    /// Remove expired tokens from the cache.
    /// Call periodically to manage disk space.
    pub fn prune_expired(&self) -> Result<usize, sled::Error> {
        let current_time = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_secs();

        let cutoff = current_time.saturating_sub(self.ttl_seconds);
        let mut pruned_count = 0;

        for item in self.db.iter() {
            let (key, value) = item?;
            if let Ok(stored_time) = value.as_ref().try_into() {
                let stored_time = u64::from_be_bytes(stored_time);
                if stored_time < cutoff {
                    self.db.remove(&key)?;
                    pruned_count += 1;
                }
            }
        }

        Ok(pruned_count)
    }

    /// Get approximate number of tokens in the cache.
    pub fn token_count(&self) -> usize {
        self.db.len()
    }
}

/// Global token cache instance
static TOKEN_CACHE: OnceLock<Arc<PersistentTokenCache>> = OnceLock::new();

/// Initialize the global token cache
pub fn init_token_cache(storage_path: Option<&str>, ttl_seconds: u64) -> Result<(), String> {
    let cache = Arc::new(
        PersistentTokenCache::new(
            storage_path.unwrap_or("/var/cache/itheris/tokens"),
            ttl_seconds
        ).map_err(|e| e.to_string())?
    );

    TOKEN_CACHE.set(cache)
        .map_err(|_| "Token cache already initialized".to_string())
}

/// Get the global token cache instance
pub fn get_token_cache() -> Option<Arc<PersistentTokenCache>> {
    TOKEN_CACHE.get().cloned()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::atomic::{AtomicU64, Ordering};

    static TEST_COUNTER: AtomicU64 = AtomicU64::new(0);

    fn unique_cache_dir(name: &str) -> String {
        let id = TEST_COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir = std::env::temp_dir().join(format!("itheris_test_cache_{}_{}", id, name));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap_or_default();
        dir.to_string_lossy().to_string()
    }

    #[test]
    fn test_token_not_seen_initially() {
        let cache = PersistentTokenCache::new(&unique_cache_dir("initial"), 3600).unwrap();
        let signature = "test_sig_123_unique";
        let result = cache.check_and_register_token(signature).unwrap();
        assert!(result);
    }

    #[test]
    fn test_token_replay_detected() {
        let cache = PersistentTokenCache::new(&unique_cache_dir("replay"), 3600).unwrap();
        let signature = "test_sig_replay_456_unique";

        let first = cache.check_and_register_token(signature).unwrap();
        assert!(first);

        let second = cache.check_and_register_token(signature).unwrap();
        assert!(!second);
    }

    #[test]
    fn test_warden_ipc_token_validation() {
        let cache = PersistentTokenCache::new(&unique_cache_dir("warden_ipc"), 3600).unwrap();
        let valid_signature = "sig_valid_8f3a9b1c";
        
        let is_valid = cache.check_and_register_token(valid_signature).unwrap();
        assert!(is_valid, "First use of token should be accepted");

        let is_valid_replay = cache.check_and_register_token(valid_signature).unwrap();
        assert!(!is_valid_replay, "Replayed token MUST be rejected by the cache");
    }

    #[test]
    fn test_ipc_malformed_json_rejection() {
        let malformed_payload = r#"{ "intent": "sensory_input", "type": "voice", "data": "missing quote }"#;
        let parse_result: Result<serde_json::Value, _> = serde_json::from_str(malformed_payload);
        
        assert!(parse_result.is_err(), "Daemon must safely reject malformed JSON frames");
    }

    #[test]
    fn test_valid_json_parsing() {
        let valid_payload = r#"{ "intent": "sensory_input", "type": "voice", "data": "test" }"#;
        let parse_result: Result<serde_json::Value, _> = serde_json::from_str(valid_payload);
        
        assert!(parse_result.is_ok(), "Valid JSON should parse successfully");
        let value = parse_result.unwrap();
        assert_eq!(value["intent"], "sensory_input");
        assert_eq!(value["type"], "voice");
    }

    #[test]
    fn test_token_cache_persistence_across_instances() {
        let dir = unique_cache_dir("persistent");
        {
            let cache = PersistentTokenCache::new(&dir, 3600).unwrap();
            cache.check_and_register_token("persistent_sig_1").unwrap();
            cache.check_and_register_token("persistent_sig_2").unwrap();
        }
        
        let cache2 = PersistentTokenCache::new(&dir, 3600).unwrap();
        assert!(cache2.contains_token("persistent_sig_1").unwrap(), "Token should persist across instances");
        assert!(cache2.contains_token("persistent_sig_2").unwrap(), "Token should persist across instances");
    }
}