use ed25519_dalek::SigningKey;
use itheris_execution_contract::*;
use rand::rngs::OsRng;

fn test_signing_key() -> SigningKey {
    SigningKey::generate(&mut OsRng)
}

#[test]
fn golden_cortex_action_digest_deterministic() {
    let env = CanonicalActionEnvelope::new_cortex_action(
        "entity:test".into(),
        "unix:1000:1000".into(),
        "cycle-1".into(),
        "proposal-1".into(),
        2,
        "policy-v1".into(),
    );
    let d1 = compute_action_digest(&env).unwrap();
    let d2 = compute_action_digest(&env).unwrap();
    assert_eq!(d1, d2);
    assert_eq!(d1.len(), 64);
}

#[test]
fn golden_signature_verify_and_tamper_detected() {
    let sk = test_signing_key();
    let vk = sk.verifying_key();
    let env = CanonicalActionEnvelope::new_cortex_action(
        "entity:test".into(),
        "unix:1000:1000".into(),
        "cycle-1".into(),
        "proposal-1".into(),
        2,
        "policy-v1".into(),
    );
    let digest = compute_action_digest(&env).unwrap();
    let claims = AuthorizationReceiptClaims {
        contract_version: CONTRACT_VERSION,
        receipt_id: "rcpt-1".into(),
        authority_id: "auth-1".into(),
        authority_boot_id: "boot-1".into(),
        key_id: key_id_fingerprint(&vk),
        requester_principal: env.requester_principal.clone(),
        entity_id: env.entity_id.clone(),
        cycle_id: env.cycle_id.clone(),
        proposal_id: env.proposal_id.clone(),
        action_digest: digest,
        policy_version: env.policy_version.clone(),
        execution_backend: "Sim".into(),
        issued_at_unix_ms: 1000,
        expires_at_unix_ms: 2000,
        nonce: "nonce-1".into(),
    };
    let sig = sign_claims(&claims, &sk).unwrap();
    let receipt = AuthorizationReceipt { claims: claims.clone(), signature_hex: sig };
    assert!(verify_receipt(&receipt, &env, &vk, "auth-1", "boot-1", "policy-v1").is_ok());

    let mut tampered_env = env.clone();
    tampered_env.canonical_payload.action_id = 3;
    let err = verify_receipt(&receipt, &tampered_env, &vk, "auth-1", "boot-1", "policy-v1").unwrap_err();
    assert_eq!(err, "ACTION_DIGEST_MISMATCH");

    let mut tampered_receipt = receipt.clone();
    tampered_receipt.signature_hex = "00".repeat(64);
    let err = verify_receipt(&tampered_receipt, &env, &vk, "auth-1", "boot-1", "policy-v1").unwrap_err();
    assert_eq!(err, "INVALID_SIGNATURE");
}

#[test]
fn canonical_json_sorts_keys() {
    let env = CanonicalActionEnvelope::new_cortex_action(
        "e".into(), "p".into(), "c".into(), "pr".into(), 1, "pol".into(),
    );
    let bytes = canonical_json_bytes(&env).unwrap();
    let s = String::from_utf8(bytes).unwrap();
    // keys should appear in sorted order at top level
    assert!(s.starts_with("{\"action_kind\""));
}
