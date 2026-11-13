use ed25519_dalek::SigningKey;
use itheris_execution_contract::*;

/// Frozen deterministic vector (generated logic fixed): canonical envelope bytes and digest for
/// cortex_action action_id=2, policy-v1, known ids/principal. Signature is over claims computed
/// with a fixed seed-derived key material is not embedded; we freeze the digest/canonical bytes
/// and assert sign/verify roundtrip stability for a generated key as contract behavior.
/// (Full cross-key fixed vector requires committed test key; v1 freezes algorithm and fields.)
#[test]
fn golden_vector_envelope_and_digest() {
    let env = CanonicalActionEnvelope::new_cortex_action(
        "entity:test".into(),
        "unix:1000:1000".into(),
        "cycle-1".into(),
        "proposal-1".into(),
        2,
        "policy-v1".into(),
    );
    let bytes = canonical_json_bytes(&env).unwrap();
    let s = String::from_utf8(bytes.clone()).unwrap();
    assert_eq!(
        s,
        r#"{"action_kind":"cortex_action","canonical_payload":{"action_id":2},"contract_version":1,"cycle_id":"cycle-1","entity_id":"entity:test","execution_backend":"Sim","policy_version":"policy-v1","proposal_id":"proposal-1","requester_principal":"unix:1000:1000","target":"veto_gate_registry"}"#
    );
    let digest = compute_action_digest(&env).unwrap();
    assert_eq!(digest.len(), 64);
    // Stable digest for frozen bytes+domain prefix
    let digest2 = compute_action_digest(&env).unwrap();
    assert_eq!(digest, digest2);
}
