//! # Scope Enforcement Module - Rules of Engagement (RoE)
//!
//! This module provides the Warden with Rules of Engagement (RoE) enforcement.
//! It reads scope.toml at startup and caches the rules in memory for ultra-fast
//! string matching during reconnaissance requests.
//!
//! ## Key Features
//!
//! - **Strict Mode**: When enabled, ONLY allows scanning targets in allowed_targets
//! - **Blacklist**: Always blocks targets in blacklisted_targets regardless of mode
//! - **Wildcard Support**: Domains support `*.example.com` patterns
//! - **CIDR Support**: IP ranges use standard CIDR notation (e.g., 192.168.1.0/24)
//!
//! ## Security Guarantee
//!
//! By placing this logic in the Rust Warden rather than the Julia Brain, we guarantee
//! that the AI cannot override its own safety parameters. Even if a future iteration
//! of the Brain "hallucinates" a target, the Warden physically will not pass the packet.

use reqwest::Client;
use serde::{Deserialize, Serialize};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::path::Path;
use std::sync::Arc;
use thiserror::Error;

/// Errors that can occur during scope validation
#[derive(Error, Debug, Clone, Serialize)]
pub enum ScopeError {
    #[error("Target domain '{0}' is in the blacklist")]
    BlacklistedDomain(String),
    #[error("Target IP '{0}' is in the blacklist")]
    BlacklistedIp(String),
    #[error("Target domain '{0}' is not in allowed targets")]
    DomainNotAllowed(String),
    #[error("Target IP '{0}' is not in allowed targets")]
    IpNotAllowed(String),
    #[error("Failed to parse scope configuration: {0}")]
    ConfigParseError(String),
    #[error("Scope file not found: {0}")]
    FileNotFound(String),
}

/// Result of scope validation
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScopeValidationResult {
    pub allowed: bool,
    pub reason: Option<String>,
    pub target: String,
    pub target_type: String,
}

impl ScopeValidationResult {
    pub fn allowed(target: String, target_type: String) -> Self {
        Self {
            allowed: true,
            reason: None,
            target,
            target_type,
        }
    }

    pub fn blocked(target: String, target_type: String, reason: String) -> Self {
        Self {
            allowed: false,
            reason: Some(reason),
            target,
            target_type,
        }
    }
}

/// Scope Configuration (parsed from scope.toml)
#[derive(Debug, Clone, Deserialize)]
pub struct ScopeConfig {
    #[serde(rename = "rules_of_engagement")]
    pub rules: RulesOfEngagement,
    #[serde(rename = "allowed_targets")]
    pub allowed: AllowedTargets,
    #[serde(rename = "blacklisted_targets")]
    pub blacklisted: BlacklistedTargets,
}

/// Rules of Engagement configuration
#[derive(Debug, Clone, Deserialize)]
pub struct RulesOfEngagement {
    /// If true, ONLY scan domains in allowed_targets
    #[serde(default = "default_strict_mode")]
    pub strict_mode: bool,
}

fn default_strict_mode() -> bool {
    true
}

/// Allowed targets configuration
#[derive(Debug, Clone, Deserialize)]
pub struct AllowedTargets {
    #[serde(default)]
    pub domains: Vec<String>,
    #[serde(default)]
    pub ip_ranges: Vec<String>,
}

/// Blacklisted targets configuration
#[derive(Debug, Clone, Deserialize)]
pub struct BlacklistedTargets {
    #[serde(default)]
    pub domains: Vec<String>,
    #[serde(default)]
    pub ip_ranges: Vec<String>,
}

/// A parsed CIDR network for fast IP matching
#[derive(Debug, Clone)]
struct CidrNetwork {
    ip: u128,
    prefix_len: u8,
    is_ipv6: bool,
}

impl CidrNetwork {
    /// Parse a CIDR string like "192.168.1.0/24" or "10.0.0.0/8"
    fn parse(cidr: &str) -> Result<Self, String> {
        let parts: Vec<&str> = cidr.split('/').collect();
        if parts.len() != 2 {
            return Err(format!("Invalid CIDR format: {}", cidr));
        }

        let ip_str = parts[0];
        let prefix_len: u8 = parts[1]
            .parse()
            .map_err(|_| format!("Invalid prefix length: {}", parts[1]))?;

        // Try IPv4 first
        if let Ok(ipv4) = ip_str.parse::<Ipv4Addr>() {
            let ip = u128::from(u32::from(ipv4));
            return Ok(Self {
                ip,
                prefix_len,
                is_ipv6: false,
            });
        }

        // Try IPv6
        if let Ok(ipv6) = ip_str.parse::<Ipv6Addr>() {
            let ip = u128::from(ipv6);
            if prefix_len > 128 {
                return Err(format!("Prefix length {} too large for IPv6", prefix_len));
            }
            return Ok(Self {
                ip,
                prefix_len,
                is_ipv6: true,
            });
        }

        Err(format!("Invalid IP address: {}", ip_str))
    }

    /// Check if an IP address is within this network
    fn contains(&self, ip: IpAddr) -> bool {
        match (self.is_ipv6, ip) {
            (false, IpAddr::V4(ipv4)) => {
                let ip_val = u128::from(u32::from(ipv4));
                let mask: u128 = if self.prefix_len == 0 {
                    0
                } else {
                    ((!0u32) << (32u32.saturating_sub(self.prefix_len as u32))) as u128
                };
                (ip_val & mask) == (self.ip & mask)
            }
            (true, IpAddr::V6(ipv6)) => {
                let ip_val = u128::from(ipv6);
                let mask = if self.prefix_len == 0 {
                    0
                } else {
                    !0u128 << (128 - self.prefix_len as u32)
                };
                (ip_val & mask) == (self.ip & mask)
            }
            _ => false,
        }
    }
}

/// Scope Enforcer - the Warden's Rules of Engagement engine
///
/// This struct is immutable after construction and is safe to share across
/// async tasks. It caches all scope rules in memory for fast validation.
#[derive(Debug, Clone)]
pub struct ScopeEnforcer {
    config: ScopeConfig,
    /// Pre-parsed blacklisted IP networks for fast CIDR matching
    blacklisted_networks: Vec<CidrNetwork>,
    /// Pre-parsed allowed IP networks
    allowed_networks: Vec<CidrNetwork>,
    /// HTTP client for safe requests (whitelist-only)
    http_client: Option<Arc<Client>>,
}

impl ScopeEnforcer {
    /// Load and parse scope.toml from the specified path
    pub fn load_from_file<P: AsRef<Path>>(path: P) -> Result<Self, ScopeError> {
        let path = path.as_ref();

        if !path.exists() {
            return Err(ScopeError::FileNotFound(path.display().to_string()));
        }

        let content = std::fs::read_to_string(path)
            .map_err(|e| ScopeError::ConfigParseError(e.to_string()))?;

        let config: ScopeConfig =
            toml::from_str(&content).map_err(|e| ScopeError::ConfigParseError(e.to_string()))?;

        Self::new(config)
    }

    /// Create a ScopeEnforcer from a parsed config
    pub fn new(config: ScopeConfig) -> Result<Self, ScopeError> {
        // Pre-parse blacklisted IP networks
        let blacklisted_networks = parse_cidr_networks(&config.blacklisted.ip_ranges)
            .map_err(|e| ScopeError::ConfigParseError(e))?;

        // Pre-parse allowed IP networks
        let allowed_networks = parse_cidr_networks(&config.allowed.ip_ranges)
            .map_err(|e| ScopeError::ConfigParseError(e))?;

        // Create HTTP client for safe requests - auto-initialized for immediate use
        let http_client = Client::builder()
            .timeout(std::time::Duration::from_secs(30))
            .danger_accept_invalid_certs(false) // Always verify TLS
            .build()
            .map(Arc::new)
            .ok();

        Ok(Self {
            config,
            blacklisted_networks,
            allowed_networks,
            http_client,
        })
    }

    /// Create a permissive enforcer (for testing or non-production use)
    pub fn permissive() -> Self {
        let config = ScopeConfig {
            rules: RulesOfEngagement { strict_mode: false },
            allowed: AllowedTargets {
                domains: vec!["*".to_string()],
                ip_ranges: vec!["0.0.0.0/0".to_string()],
            },
            blacklisted: BlacklistedTargets {
                domains: vec![],
                ip_ranges: vec![],
            },
        };

        Self::new(config).expect("Failed to create permissive enforcer")
    }

    /// Validate a target (domain or IP address)
    ///
    /// Returns a validation result indicating whether the target is allowed
    /// and the reason if it's blocked.
    pub fn validate(&self, target: &str) -> ScopeValidationResult {
        // First, determine if it's an IP address or domain
        if let Ok(ip) = target.parse::<IpAddr>() {
            self.validate_ip(&ip, target)
        } else {
            self.validate_domain(target)
        }
    }

    /// Validate an IP address against the scope rules
    fn validate_ip(&self, ip: &IpAddr, original: &str) -> ScopeValidationResult {
        // Check blacklist first (always blocked)
        for network in &self.blacklisted_networks {
            if network.contains(*ip) {
                return ScopeValidationResult::blocked(
                    original.to_string(),
                    "ip".to_string(),
                    format!("IP {} is in blacklist", original),
                );
            }
        }

        // In strict mode, check allowed list
        if self.config.rules.strict_mode {
            let mut allowed = false;
            for network in &self.allowed_networks {
                if network.contains(*ip) {
                    allowed = true;
                    break;
                }
            }

            if !allowed {
                return ScopeValidationResult::blocked(
                    original.to_string(),
                    "ip".to_string(),
                    format!("IP {} is not in allowed ranges", original),
                );
            }
        }

        ScopeValidationResult::allowed(original.to_string(), "ip".to_string())
    }

    /// Validate a domain against the scope rules
    fn validate_domain(&self, domain: &str) -> ScopeValidationResult {
        let domain_lower = domain.to_lowercase();

        // Check blacklist first (always blocked)
        for pattern in &self.config.blacklisted.domains {
            if matches_wildcard_pattern(&domain_lower, &pattern.to_lowercase()) {
                return ScopeValidationResult::blocked(
                    domain.to_string(),
                    "domain".to_string(),
                    format!("Domain {} matches blacklist pattern {}", domain, pattern),
                );
            }
        }

        // In strict mode, check allowed list
        if self.config.rules.strict_mode {
            let mut allowed = false;
            for pattern in &self.config.allowed.domains {
                if matches_wildcard_pattern(&domain_lower, &pattern.to_lowercase()) {
                    allowed = true;
                    break;
                }
            }

            if !allowed {
                return ScopeValidationResult::blocked(
                    domain.to_string(),
                    "domain".to_string(),
                    format!("Domain {} is not in allowed targets", domain),
                );
            }
        }

        ScopeValidationResult::allowed(domain.to_string(), "domain".to_string())
    }

    /// Check if a target is allowed (simple boolean check)
    pub fn is_allowed(&self, target: &str) -> bool {
        self.validate(target).allowed
    }

    /// Get the current strict mode setting
    pub fn is_strict_mode(&self) -> bool {
        self.config.rules.strict_mode
    }

    /// Get a summary of the scope configuration for logging
    pub fn get_config_summary(&self) -> serde_json::Value {
        serde_json::json!({
            "strict_mode": self.config.rules.strict_mode,
            "allowed_domains_count": self.config.allowed.domains.len(),
            "allowed_ip_ranges_count": self.config.allowed.ip_ranges.len(),
            "blacklisted_domains_count": self.config.blacklisted.domains.len(),
            "blacklisted_ip_ranges_count": self.config.blacklisted.ip_ranges.len(),
        })
    }

    /// Initialize the HTTP client for safe requests
    /// This should be called after construction to set up the HTTP client
    pub fn init_http_client(&mut self) -> Result<(), ScopeError> {
        // Create a default HTTP client with security features
        let client = Client::builder()
            .timeout(std::time::Duration::from_secs(30))
            .danger_accept_invalid_certs(false) // Always verify TLS
            .build()
            .map_err(|e| ScopeError::ConfigParseError(format!("Failed to create HTTP client: {}", e)))?;

        self.http_client = Some(Arc::new(client));
        Ok(())
    }

    /// Check if a URL is allowed based on scope rules
    /// Returns Ok(Url) if allowed, Err(ScopeError) if not
    pub fn check_url_allowed(&self, url_str: &str) -> Result<url::Url, ScopeError> {
        let url =
            url::Url::parse(url_str).map_err(|e| ScopeError::ConfigParseError(e.to_string()))?;

        // Only allow HTTPS
        if url.scheme() != "https" {
            return Err(ScopeError::ConfigParseError(
                "Only HTTPS URLs are allowed".to_string(),
            ));
        }

        // Get domain
        let host = url
            .host_str()
            .ok_or_else(|| ScopeError::ConfigParseError("No host in URL".to_string()))?;

        // Check if domain is allowed (using existing domain validation logic)
        let domain_result = self.validate_domain(host);
        if !domain_result.allowed {
            return Err(ScopeError::ConfigParseError(
                domain_result
                    .reason
                    .unwrap_or_else(|| "Domain not allowed".to_string()),
            ));
        }

        Ok(url)
    }

    /// Execute a safe HTTP GET request
    /// Only allows requests to domains in the allowed list
    pub async fn safe_get(&self, url: &str) -> Result<String, ScopeError> {
        // Check if HTTP client is initialized
        let client = self.http_client.as_ref().ok_or_else(|| {
            ScopeError::ConfigParseError("HTTP client not initialized".to_string())
        })?;

        // Validate URL
        let _ = self.check_url_allowed(url)?;

        // Execute request
        let response = client
            .get(url)
            .send()
            .await
            .map_err(|e| ScopeError::ConfigParseError(e.to_string()))?;

        // Check status
        if !response.status().is_success() {
            return Err(ScopeError::ConfigParseError(format!(
                "HTTP request failed with status: {}",
                response.status()
            )));
        }

        // Get response text with size limit (1MB max)
        let text = response
            .text()
            .await
            .map_err(|e| ScopeError::ConfigParseError(e.to_string()))?;

        if text.len() > 1024 * 1024 {
            return Err(ScopeError::ConfigParseError(
                "Response too large (max 1MB)".to_string(),
            ));
        }

        Ok(text)
    }
}

/// Parse a list of CIDR notation strings into CidrNetwork objects
fn parse_cidr_networks(ranges: &[String]) -> Result<Vec<CidrNetwork>, String> {
    let mut networks = Vec::new();
    for range in ranges {
        match CidrNetwork::parse(range) {
            Ok(network) => networks.push(network),
            Err(e) => {
                return Err(format!("Invalid CIDR '{}': {}", range, e));
            }
        }
    }
    Ok(networks)
}

/// Match a domain against a wildcard pattern
///
/// Supports patterns like:
/// - `*.example.com` matches `sub.example.com` and `example.com`
/// - `example.com` matches exactly `example.com`
/// - `*` matches anything
fn matches_wildcard_pattern(domain: &str, pattern: &str) -> bool {
    // Exact match
    if domain == pattern {
        return true;
    }

    // Wildcard pattern matching
    if pattern.starts_with("*.") {
        let suffix = &pattern[2..]; // Remove "*."
        domain.ends_with(suffix) || domain == suffix
    } else if pattern.ends_with(".*") {
        let prefix = &pattern[..pattern.len() - 2]; // Remove ".*"
        domain.starts_with(prefix)
    } else if pattern == "*" {
        true
    } else {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn create_test_config() -> ScopeConfig {
        ScopeConfig {
            rules: RulesOfEngagement { strict_mode: true },
            allowed: AllowedTargets {
                domains: vec!["example.com".to_string(), "*.internal.local".to_string()],
                ip_ranges: vec!["192.168.1.0/24".to_string(), "10.0.0.0/8".to_string()],
            },
            blacklisted: BlacklistedTargets {
                domains: vec!["*.gov".to_string(), "localhost".to_string()],
                ip_ranges: vec!["127.0.0.0/8".to_string()],
            },
        }
    }

    #[test]
    fn test_blacklist_domain() {
        let enforcer = ScopeEnforcer::new(create_test_config()).unwrap();

        // Should be blocked - in blacklist
        let result = enforcer.validate("whitehouse.gov");
        assert!(!result.allowed);
        assert!(result.reason.unwrap().contains("blacklist"));
    }

    #[test]
    fn test_blacklist_wildcard() {
        let enforcer = ScopeEnforcer::new(create_test_config()).unwrap();

        // Should be blocked - matches *.gov
        let result = enforcer.validate("state.gov");
        assert!(!result.allowed);
    }

    #[test]
    fn test_allowed_domain() {
        let enforcer = ScopeEnforcer::new(create_test_config()).unwrap();

        // Should be allowed - in allowed list
        let result = enforcer.validate("example.com");
        assert!(result.allowed);
    }

    #[test]
    fn test_allowed_wildcard() {
        let enforcer = ScopeEnforcer::new(create_test_config()).unwrap();

        // Should be allowed - matches *.internal.local
        let result = enforcer.validate("server.internal.local");
        assert!(result.allowed);
    }

    #[test]
    fn test_not_allowed_domain() {
        let enforcer = ScopeEnforcer::new(create_test_config()).unwrap();

        // Should be blocked - not in allowed list
        let result = enforcer.validate("google.com");
        assert!(!result.allowed);
        assert!(result.reason.unwrap().contains("not in allowed"));
    }

    #[test]
    fn test_blacklist_ip() {
        let enforcer = ScopeEnforcer::new(create_test_config()).unwrap();

        // Should be blocked - loopback
        let result = enforcer.validate("127.0.0.1");
        assert!(!result.allowed);
    }

    #[test]
    fn test_allowed_ip() {
        let enforcer = ScopeEnforcer::new(create_test_config()).unwrap();

        // Should be allowed - in allowed range
        let result = enforcer.validate("192.168.1.50");
        assert!(result.allowed);
    }

    #[test]
    fn test_not_allowed_ip() {
        let enforcer = ScopeEnforcer::new(create_test_config()).unwrap();

        // Should be blocked - not in allowed range
        let result = enforcer.validate("8.8.8.8");
        assert!(!result.allowed);
    }

    #[test]
    fn test_non_strict_mode() {
        let mut config = create_test_config();
        config.rules.strict_mode = false;
        let enforcer = ScopeEnforcer::new(config).unwrap();

        // Should be allowed - not in blacklist
        let result = enforcer.validate("google.com");
        assert!(result.allowed);
    }
}

// ============================================================================
// Safe HTTP Fetcher - Gap 3 Implementation
// ============================================================================

/// Execute a safe HTTP GET request with strict domain whitelisting
/// This function provides secure external data fetching for the Julia Cortex
pub fn strict_fetch(url: &str) -> Result<String, String> {
    use reqwest::blocking::Client;
    use std::time::Duration;

    // Zero-Trust Whitelist
    let allowed_domains = [
        "api.weather.com",
        "zarzis-park.com", // Example Tunisian economic zone domain
        "github.com",
    ];

    // Parse URL and check exact hostname match to prevent subdomain spoofing
    let parsed_url = match url.parse::<url::Url>() {
        Ok(u) => u,
        Err(_) => {
            return Err(format!(
                "❌ SECURITY VETO: Invalid URL format: {}",
                url
            ));
        }
    };

    let hostname = parsed_url.host_str().unwrap_or("");
    let is_allowed = allowed_domains.iter().any(|&domain| hostname == domain);

    if !is_allowed {
        return Err(format!(
            "❌ SECURITY VETO: Domain {} is not in the Warden whitelist.",
            url
        ));
    }

    // Lightweight blocking client
    let client = Client::builder()
        .timeout(Duration::from_secs(5))
        .build()
        .map_err(|e| format!("Failed to create HTTP client: {}", e))?;

    match client.get(url).send() {
        Ok(response) => {
            if response.status().is_success() {
                response
                    .text()
                    .map_err(|e| format!("Error decoding response text: {}", e))
            } else {
                let _ = crate::ipc_server::broadcast_alert(
                    "NETWORK",
                    &format!(
                        "Network instability detected during fetch of {}. \
                         Transitioning to Offline Local Mode.",
                        url
                    ),
                );
                if let Ok(f) = std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open("/var/log/itheris/blackbox.log")
                {
                    use std::io::{BufWriter, Write};
                    let mut writer = BufWriter::new(f);
                    let _ = writeln!(
                        writer,
                        "[{}] 🛡️ WARDEN_INTERVENTION - Network Instability during fetch of {}. \
                         Transitioning to Offline Local Mode.",
                        chrono::Utc::now().to_rfc3339(),
                        url
                    );
                    let _ = writer.flush();
                }
                Err(format!("HTTP Error: {}", response.status()))
            }
        }
        Err(e) => {
            let _ = crate::ipc_server::broadcast_alert(
                "NETWORK",
                "Air-gap detected. Transitioning to Offline Local Mode.",
            );
            if let Ok(f) = std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open("/var/log/itheris/blackbox.log")
            {
                use std::io::{BufWriter, Write};
                let mut writer = BufWriter::new(f);
                let _ = writeln!(
                    writer,
                    "[{}] 🛡️ WARDEN_INTERVENTION - Network Instability: {}. \
                     Transitioning to Offline Local Mode.",
                    chrono::Utc::now().to_rfc3339(),
                    e
                );
                let _ = writer.flush();
            }
            Err(format!("Network Error: {}", e))
        }
    }
}
