//! ITHERIS Kernel - Law enforcement, capability management, and veto authority

use crate::crypto::{CryptoAuthority, SignedThought};
use serde_json::{json, Value};
use std::collections::HashMap;
use chrono::Local;

/// A capability grant - allows an identity to perform specific intents
#[derive(Clone, Debug)]
pub struct CapabilityGrant {
    pub identity: String,
    pub permissions: Vec<String>,
    pub expires_at: i64,
    pub granted_by: String,
}

/// The ITHERIS Kernel - final authority on all decisions
pub struct ItherisKernel {
    pub crypto: CryptoAuthority,
    capabilities: HashMap<String, CapabilityGrant>,
    decision_log: Vec<Value>,
}

impl ItherisKernel {
    /// Initialize the kernel with cognitive identities
    pub fn new(identities: Vec<&str>) -> Self {
        let crypto = CryptoAuthority::new(identities);

        ItherisKernel {
            crypto,
            capabilities: HashMap::new(),
            decision_log: Vec::new(),
        }
    }

    /// Grant capabilities to an identity (Rust-only authority)
    pub fn grant_capability(
        &mut self,
        identity: &str,
        permissions: Vec<&str>,
        duration_secs: i64,
    ) {
        let grant = CapabilityGrant {
            identity: identity.to_string(),
            permissions: permissions.iter().map(|s| s.to_string()).collect(),
            expires_at: Local::now().timestamp() + duration_secs,
            granted_by: "KERNEL".to_string(),
        };

        self.capabilities.insert(identity.to_string(), grant);
        println!(
            "[KERNEL] ✓ Granted capabilities to {}: {:?}",
            identity, permissions
        );
    }

    /// Revoke all capabilities for an identity (emergency)
    pub fn revoke_capabilities(&mut self, identity: &str) {
        self.capabilities.remove(identity);
        println!("[KERNEL] ⚠️  REVOKED capabilities for {}", identity);
    }

    /// Verify capability for an intent
    pub fn verify_capability(&self, identity: &str, intent: &str) -> bool {
        if let Some(grant) = self.capabilities.get(identity) {
            let now = Local::now().timestamp();
            if now > grant.expires_at {
                println!("[KERNEL] ✗ Capabilities expired for {}", identity);
                return false;
            }
            if grant.permissions.contains(&intent.to_string()) {
                println!("[KERNEL] ✓ Capability verified: {} → {}", identity, intent);
                return true;
            }
        }
        println!("[KERNEL] ✗ DENIED: {} tried {}", identity, intent);
        false
    }

    /// Process and enforce a signed thought (LAW ENFORCEMENT POINT)
    pub fn enforce(&mut self, thought: &SignedThought) -> Result<Value, String> {
        // STEP 1: Verify cryptographic signature
        let verified = self.crypto.verify_thought(thought)?;
        if !verified {
            return Err("SIGNATURE VERIFICATION FAILED".to_string());
        }

        // STEP 2: Verify capability
        if !self.verify_capability(&thought.identity, &thought.intent) {
            return Err("CAPABILITY DENIED".to_string());
        }

        // STEP 3: Validate evidence (if required for high-risk intents)
        if thought.intent.contains("EXECUTION") || thought.intent.contains("DANGER") {
            if thought.evidence.is_none() {
                println!("[KERNEL] ⚠️  WARNING: High-risk intent {} without evidence", thought.intent);
                // Still allow, but flag it
            } else {
                println!("[KERNEL] ✓ Evidence provided for high-risk intent");
            }
        }

        // STEP 4: Log decision (immutable)
        let decision = json!({
            "timestamp": Local::now().to_rfc3339(),
            "thought_hash": thought.message_hash,
            "identity": thought.identity,
            "intent": thought.intent,
            "status": "ACCEPTED",
            "verdict": "APPROVED_BY_LAW"
        });

        self.decision_log.push(decision.clone());

        println!("[KERNEL] ✓ Thought enforced: {}", thought.identity);

        Ok(decision)
    }

    /// Get decision log (immutable audit trail)
    pub fn get_decision_log(&self) -> &Vec<Value> {
        &self.decision_log
    }

    /// Get capability grants for verification
    pub fn get_capabilities(&self, identity: &str) -> Option<CapabilityGrant> {
        self.capabilities.get(identity).cloned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_grant_and_verify_capability() {
        let mut kernel = ItherisKernel::new(vec!["TEST"]);
        kernel.grant_capability("TEST", vec!["ACTION"], 3600);
        
        assert!(kernel.verify_capability("TEST", "ACTION"));
        assert!(!kernel.verify_capability("TEST", "OTHER"));
    }

    #[test]
    fn test_revoke_capabilities() {
        let mut kernel = ItherisKernel::new(vec!["TEST"]);
        kernel.grant_capability("TEST", vec!["ACTION"], 3600);
        kernel.revoke_capabilities("TEST");
        
        assert!(!kernel.verify_capability("TEST", "ACTION"));
    }
}