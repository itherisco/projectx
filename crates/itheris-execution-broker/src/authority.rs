use ed25519_dalek::{SigningKey, VerifyingKey};
use itheris_execution_contract::*;
use rand::rngs::OsRng;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::time::Instant;
use chrono::Utc;
use uuid::Uuid;

use crate::ledger::{AuthorityLedger, BootInfo};

pub struct Authority {
    pub authority_id: String,
    pub authority_boot_id: String,
    pub key_id: String,
    pub signing_key: SigningKey,
    pub verifying_key: VerifyingKey,
    pub boot_instant: Instant,
    pub boot_monotonic_anchor_ns: i64,
    pub receipt_ttl_ms: i64,
    ledger: std::sync::Arc<AuthorityLedger>,
}

impl Authority {
    pub fn init(
        key_dir: &Path,
        ledger: std::sync::Arc<AuthorityLedger>,
        allow_ephemeral_test_keys: bool,
        receipt_ttl_ms: i64,
    ) -> Result<Self, String> {
        let (signing_key, verifying_key, key_id, authority_id) = load_or_generate_key(key_dir, allow_ephemeral_test_keys)?;
        let boot_instant = Instant::now();
        let anchor = monotonic_ns();
        let boot_info = BootInfo {
            authority_id: authority_id.clone(),
            authority_boot_id: Uuid::new_v4().to_string(),
            key_id: key_id.clone(),
            boot_monotonic_anchor_ns: anchor,
            boot_wall_unix_ms: Utc::now().timestamp_millis(),
        };
        ledger.register_boot(&boot_info)?;
        Ok(Self {
            authority_id,
            authority_boot_id: boot_info.authority_boot_id,
            key_id,
            signing_key,
            verifying_key,
            boot_instant,
            boot_monotonic_anchor_ns: anchor,
            receipt_ttl_ms,
            ledger,
        })
    }

    pub fn now_monotonic_ns(&self) -> i64 {
        monotonic_ns()
    }

    pub fn issue_receipt(&self, envelope: &CanonicalActionEnvelope) -> Result<(AuthorizationReceipt, i64), String> {
        envelope.validate_basic().map_err(|e| e.to_string())?;
        let digest = compute_action_digest(envelope).map_err(|e| e.to_string())?;
        let issued = Utc::now().timestamp_millis();
        let expires = issued + self.receipt_ttl_ms;
        let now_ns = self.now_monotonic_ns();
        let deadline_ns = now_ns + self.receipt_ttl_ms * 1_000_000;
        let claims = AuthorizationReceiptClaims {
            contract_version: CONTRACT_VERSION,
            receipt_id: format!("rcpt_{}", Uuid::new_v4()),
            authority_id: self.authority_id.clone(),
            authority_boot_id: self.authority_boot_id.clone(),
            key_id: self.key_id.clone(),
            requester_principal: envelope.requester_principal.clone(),
            entity_id: envelope.entity_id.clone(),
            cycle_id: envelope.cycle_id.clone(),
            proposal_id: envelope.proposal_id.clone(),
            action_digest: digest,
            policy_version: envelope.policy_version.clone(),
            execution_backend: "Sim".to_string(),
            issued_at_unix_ms: issued,
            expires_at_unix_ms: expires,
            nonce: format!("nonce_{}", Uuid::new_v4()),
        };
        let signature_hex = sign_claims(&claims, &self.signing_key).map_err(|e| e.to_string())?;
        self.ledger.insert_issued_receipt(&claims, &signature_hex, deadline_ns)?;
        Ok((AuthorizationReceipt { claims, signature_hex }, deadline_ns))
    }

    pub fn verifying_key(&self) -> &VerifyingKey { &self.verifying_key }

    pub fn ledger(&self) -> std::sync::Arc<AuthorityLedger> { self.ledger.clone() }
}

fn monotonic_ns() -> i64 {
    // Use CLOCK_MONOTONIC via Instant elapsed is process-relative but sufficient within same boot process;
    // we persist anchor at boot and compare using current monotonic clock reading.
    // For v1 we use libc clock_gettime(CLOCK_MONOTONIC).
    let mut ts = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts) };
    ts.tv_sec as i64 * 1_000_000_000i64 + ts.tv_nsec as i64
}

fn load_or_generate_key(key_dir: &Path, allow_ephemeral: bool) -> Result<(SigningKey, VerifyingKey, String, String), String> {
    fs::create_dir_all(key_dir).map_err(|e| format!("key dir: {e}"))?;
    let sk_path = key_dir.join("ed25519.sk");
    let pk_path = key_dir.join("ed25519.pk");
    let signing_key = if sk_path.exists() {
        let bytes = fs::read(&sk_path).map_err(|e| format!("read key: {e}"))?;
        let arr: [u8; 32] = bytes.try_into().map_err(|_| "invalid key length".to_string())?;
        SigningKey::from_bytes(&arr)
    } else if allow_ephemeral {
        // Production hardening: ephemeral/test key generation requires explicit test-mode opt-in.
        // This prevents accidental or config-only enablement in production deployments.
        if std::env::var("IOCAFL_ALLOW_EPHEMERAL_TEST_KEYS").ok().as_deref() != Some("1") {
            return Err("EPHEMERAL_TEST_KEYS_NOT_PERMITTED".to_string());
        }
        let sk = SigningKey::generate(&mut OsRng);
        fs::write(&sk_path, sk.to_bytes()).map_err(|e| format!("write key: {e}"))?;
        let _ = fs::set_permissions(&sk_path, fs::Permissions::from_mode(0o600));
        fs::write(&pk_path, sk.verifying_key().to_bytes()).map_err(|e| format!("write pub: {e}"))?;
        sk
    } else {
        return Err("KEY_PROVISIONING_UNAVAILABLE".to_string());
    };
    let verifying_key = signing_key.verifying_key();
    let key_id = key_id_fingerprint(&verifying_key);
    let authority_id = format!("authority:{}", &key_id);
    Ok((signing_key, verifying_key, key_id, authority_id))
}
