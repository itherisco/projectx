//! # Veto Gate - Trusted Action Registry for Physical Device Control
//!
//! Implements the "Cryptographic Action Manifest" - a strict enumeration of allowable
//! actions that the Julia brain can request. The brain only outputs integer action IDs;
//! Rust holds the actual keys and payloads.
//!
//! ## Security Properties
//!
//! - **State Isolation**: Julia never knows network topology or IP addresses
//! - **Payload Isolation**: All HTTP/MQTT payloads are hardcoded in Rust
//! - **Fail-Closed**: Unknown action IDs are automatically blocked

use once_cell::sync::Lazy;
use serde::Deserialize;
use std::collections::HashMap;
use std::net::IpAddr;

/// Represents a device endpoint with its IP, API path, and hardcoded payload
#[derive(Debug, Clone)]
pub struct DeviceEndpoint {
    pub ip: String,
    pub path: String,
    pub payload: String,
}

/// Trustless Action - the only form of input the Julia brain can provide
#[derive(Debug, Clone, Deserialize)]
pub struct CortexAction {
    pub action_id: i32,
}

/// Result of executing a trusted action
#[derive(Debug, Clone)]
pub struct ActionResult {
    pub success: bool,
    pub message: String,
}

/// Lazy static initialization of the trusted action registry.
/// Eliminates HashMap re-creation and 12 heap String allocations per action evaluation call.
static TRUSTED_REGISTRY: Lazy<HashMap<i32, DeviceEndpoint>> = Lazy::new(|| {
    let mut registry: HashMap<i32, DeviceEndpoint> = HashMap::new();

    // ACTION ID 1: Idle/Wait (baseline fallback)
    // No execution required - safely swallowed by the Warden.

    // ACTION ID 2: Living Room Lights ON
    registry.insert(2, DeviceEndpoint {
        ip: "192.168.1.50".to_string(),
        path: "/api/lights/state".to_string(),
        payload: r#"{"state": "ON", "brightness": 100}"#.to_string(),
    });

    // ACTION ID 3: Living Room Lights OFF
    registry.insert(3, DeviceEndpoint {
        ip: "192.168.1.50".to_string(),
        path: "/api/lights/state".to_string(),
        payload: r#"{"state": "OFF"}"#.to_string(),
    });

    // ACTION ID 4: Kitchen Lights ON
    registry.insert(4, DeviceEndpoint {
        ip: "192.168.1.51".to_string(),
        path: "/api/lights/state".to_string(),
        payload: r#"{"state": "ON", "brightness": 80}"#.to_string(),
    });

    // ACTION ID 5: Kitchen Lights OFF
    registry.insert(5, DeviceEndpoint {
        ip: "192.168.1.51".to_string(),
        path: "/api/lights/state".to_string(),
        payload: r#"{"state": "OFF"}"#.to_string(),
    });

    registry
});

/// The Veto Gate: Maps Julia's cognitive output integers to strictly trusted physical actions.
/// Any action ID not in this registry is blocked by default.
///
/// OPTIMIZATION: Uses Lazy static initialization and inlining to eliminate HashMap re-creation
/// and 12 heap String allocations per action evaluation call in the cognitive loop.
#[inline(always)]
pub fn get_trusted_action_registry() -> &'static HashMap<i32, DeviceEndpoint> {
    &TRUSTED_REGISTRY
}

/// Evaluate action through the Veto Gate
/// Returns Ok(Some(endpoint)) if action is trusted and IP is safe
/// Returns Ok(None) if action ID is 1 (idle) - no action needed
/// Returns Err if action is unknown or IP fails safety check
pub fn evaluate_action(cortex_action_id: i32) -> Result<Option<DeviceEndpoint>, String> {
    let registry = get_trusted_action_registry();

    match registry.get(&cortex_action_id) {
        Some(endpoint) => {
            let ip: IpAddr = endpoint.ip.parse().map_err(|e| format!("Invalid IP in registry: {}", e))?;

            if crate::security::is_safe_lan_ip(ip) {
                log::info!("🛡️ [VETO GATE] Action {} explicitly trusted. Proceeding to execution.", cortex_action_id);
                Ok(Some(endpoint.clone()))
            } else {
                log::error!("🚨 [VETO GATE] Action {} targets untrusted IP: {}. Veto applied.", cortex_action_id, endpoint.ip);
                Err(format!("Veto: Action {} targets untrusted IP {}", cortex_action_id, endpoint.ip))
            }
        }
        None => {
            if cortex_action_id == 1 {
                log::debug!("💤 [VETO GATE] Baseline idle state requested. No action required.");
                Ok(None)
            } else {
                log::warn!("🛑 [VETO GATE] Unknown or untrusted action index: {}. Execution blocked.", cortex_action_id);
                Err(format!("Veto: Unknown action index {}", cortex_action_id))
            }
        }
    }
}

/// Execute a physical action against a trusted endpoint using blocking HTTP
pub fn execute_physical_action(endpoint: &DeviceEndpoint) -> ActionResult {
    let url = format!("http://{}/{}", endpoint.ip, endpoint.path.trim_start_matches('/'));

    log::info!("🔌 [VETO GATE] Executing action against {}...", endpoint.ip);

    match reqwest::blocking::Client::new()
        .post(&url)
        .header("Content-Type", "application/json")
        .body(endpoint.payload.clone())
        .send()
    {
        Ok(response) => {
            let status_code = response.status().as_u16();
            if response.status().is_success() {
                log::info!("✅ [VETO GATE] Physical action executed successfully (HTTP {})", status_code);
                ActionResult {
                    success: true,
                    message: format!("Action executed: HTTP {}", status_code),
                }
            } else {
                log::error!("❌ [VETO GATE] Physical action failed: HTTP {}", status_code);
                ActionResult {
                    success: false,
                    message: format!("Execution failed: HTTP {}", status_code),
                }
            }
        }
        Err(e) => {
            log::error!("❌ [VETO GATE] HTTP request error: {}", e);
            ActionResult {
                success: false,
                message: format!("HTTP error: {}", e),
            }
        }
    }
}

/// Process a CortexAction through the Veto Gate (public API)
pub fn process_cortex_action(action: CortexAction) -> ActionResult {
    // Step 1: Evaluate action against trusted registry
    match evaluate_action(action.action_id) {
        Ok(Some(endpoint)) => {
            // Step 2: Execute if trusted
            execute_physical_action(&endpoint)
        }
        Ok(None) => {
            // Action ID 1 (idle) - no execution needed
            ActionResult {
                success: true,
                message: "Idle state - no action required".to_string(),
            }
        }
        Err(e) => {
            // Veto - block the action
            ActionResult {
                success: false,
                message: e,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::{Ipv4Addr, Ipv6Addr};

    #[test]
    fn test_registry_contains_lights() {
        let registry = get_trusted_action_registry();
        assert!(registry.contains_key(&2), "Living Room Lights ON should be registered");
        assert!(registry.contains_key(&3), "Living Room Lights OFF should be registered");
        assert!(registry.contains_key(&4), "Kitchen Lights ON should be registered");
        assert!(registry.contains_key(&5), "Kitchen Lights OFF should be registered");
    }

    #[test]
    fn test_registry_rejects_unknown() {
        let result = evaluate_action(99).unwrap_err();
        assert!(result.contains("Unknown action index"));
    }

    #[test]
    fn test_registry_accepts_idle() {
        let result = evaluate_action(1);
        assert!(result.is_ok());
        assert!(result.unwrap().is_none());
    }

    #[test]
    fn test_registry_validates_lan_ip() {
        // Test that registered IPs are RFC 1918 compliant
        let registry = get_trusted_action_registry();
        for (id, endpoint) in registry.iter() {
            let ip: IpAddr = endpoint.ip.parse().expect("Valid IP");
            assert!(crate::security::is_safe_lan_ip(ip), "Action {} has unsafe IP: {}", id, endpoint.ip);
        }
    }

    #[test]
    fn test_ip_whitelist_blocks_public() {
        assert!(!crate::security::is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(8, 8, 8, 8))));
        assert!(!crate::security::is_safe_lan_ip(IpAddr::V6(Ipv6Addr::new(0x2001, 0xdb8, 0, 0, 0, 0, 0, 1))));
    }
}