use crate::types::*;
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use sha2::{Digest, Sha256};

/// Canonical JSON encoding for v1: serde_json with sorted keys via explicit ordered structs.
/// Our structs define fixed field order matching lexicographic requirements for v1 types.
pub fn canonical_json_bytes<T: serde::Serialize>(value: &T) -> Result<Vec<u8>, ContractError> {
    let v = serde_json::to_value(value).map_err(|e| ContractError::Serialization(e.to_string()))?;
    let s = canonical_string(&v);
    Ok(s.into_bytes())
}

fn canonical_string(v: &serde_json::Value) -> String {
    match v {
        serde_json::Value::Null => "null".to_string(),
        serde_json::Value::Bool(b) => if *b { "true" } else { "false" }.to_string(),
        serde_json::Value::Number(n) => n.to_string(),
        serde_json::Value::String(s) => serde_json::to_string(s).unwrap_or_else(|_| "\"\"".to_string()),
        serde_json::Value::Array(arr) => {
            let items: Vec<String> = arr.iter().map(canonical_string).collect();
            format!("[{}]", items.join(","))
        }
        serde_json::Value::Object(map) => {
            let mut keys: Vec<&String> = map.keys().collect();
            keys.sort();
            let items: Vec<String> = keys
                .iter()
                .map(|k| {
                    format!(
                        "{}:{}",
                        serde_json::to_string(k).unwrap(),
                        canonical_string(&map[*k])
                    )
                })
                .collect();
            format!("{{{}}}", items.join(","))
        }
    }
}

pub fn sha256_hex(data: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(data);
    hex::encode(hasher.finalize())
}

pub fn compute_action_digest(envelope: &CanonicalActionEnvelope) -> Result<String, ContractError> {
    envelope.validate_basic()?;
    let canonical = canonical_json_bytes(envelope)?;
    let mut input = Vec::with_capacity(DOMAIN_PREFIX.len() + canonical.len());
    input.extend_from_slice(DOMAIN_PREFIX);
    input.extend_from_slice(&canonical);
    Ok(sha256_hex(&input))
}

pub fn compute_claims_signing_digest(claims: &AuthorizationReceiptClaims) -> Result<[u8; 32], ContractError> {
    let canonical = canonical_json_bytes(claims)?;
    let mut input = Vec::with_capacity(DOMAIN_PREFIX.len() + RECEIPT_CLAIMS_TAG.len() + canonical.len());
    input.extend_from_slice(DOMAIN_PREFIX);
    input.extend_from_slice(RECEIPT_CLAIMS_TAG);
    input.extend_from_slice(&canonical);
    let mut hasher = Sha256::new();
    hasher.update(&input);
    Ok(hasher.finalize().into())
}

pub fn sign_claims(claims: &AuthorizationReceiptClaims, signing_key: &SigningKey) -> Result<String, ContractError> {
    let msg = compute_claims_signing_digest(claims)?;
    let sig: Signature = signing_key.sign(&msg);
    Ok(hex::encode(sig.to_bytes()))
}

pub fn verify_claims_signature(
    claims: &AuthorizationReceiptClaims,
    signature_hex: &str,
    verifying_key: &VerifyingKey,
) -> Result<bool, ContractError> {
    let msg = compute_claims_signing_digest(claims)?;
    let sig_bytes = hex::decode(signature_hex).map_err(|e| ContractError::Signature(e.to_string()))?;
    let sig = Signature::from_slice(&sig_bytes).map_err(|e| ContractError::Signature(e.to_string()))?;
    Ok(verifying_key.verify(&msg, &sig).is_ok())
}

pub fn verifying_key_from_hex(hex_str: &str) -> Result<VerifyingKey, ContractError> {
    let bytes = hex::decode(hex_str).map_err(|e| ContractError::Signature(e.to_string()))?;
    let arr: [u8; 32] = bytes.try_into().map_err(|_| ContractError::Signature("invalid pubkey len".into()))?;
    VerifyingKey::from_bytes(&arr).map_err(|e| ContractError::Signature(e.to_string()))
}

pub fn verify_receipt(
    receipt: &AuthorizationReceipt,
    envelope: &CanonicalActionEnvelope,
    verifying_key: &VerifyingKey,
    expected_authority_id: &str,
    expected_boot_id: &str,
    expected_policy_version: &str,
) -> Result<(), String> {
    if receipt.claims.contract_version != CONTRACT_VERSION {
        return Err("INVALID_CONTRACT_VERSION".into());
    }
    envelope.validate_basic().map_err(|e| e.to_string())?;
    let digest = compute_action_digest(envelope).map_err(|e| e.to_string())?;
    if digest != receipt.claims.action_digest {
        return Err("ACTION_DIGEST_MISMATCH".into());
    }
    if receipt.claims.authority_id != expected_authority_id {
        return Err("AUTHORITY_ID_MISMATCH".into());
    }
    if receipt.claims.authority_boot_id != expected_boot_id {
        return Err("AUTHORITY_BOOT_ID_MISMATCH".into());
    }
    if receipt.claims.policy_version != expected_policy_version || envelope.policy_version != expected_policy_version {
        return Err("POLICY_VERSION_MISMATCH".into());
    }
    if receipt.claims.execution_backend != "Sim" || envelope.execution_backend != "Sim" {
        return Err("INVALID_BACKEND".into());
    }
    if receipt.claims.entity_id != envelope.entity_id
        || receipt.claims.requester_principal != envelope.requester_principal
        || receipt.claims.cycle_id != envelope.cycle_id
        || receipt.claims.proposal_id != envelope.proposal_id
    {
        return Err("CLAIMS_BINDING_MISMATCH".into());
    }
    let ok = verify_claims_signature(&receipt.claims, &receipt.signature_hex, verifying_key)
        .map_err(|e| e.to_string())?;
    if !ok {
        return Err("INVALID_SIGNATURE".into());
    }
    Ok(())
}

pub fn key_id_fingerprint(verifying_key: &VerifyingKey) -> String {
    let bytes = verifying_key.as_bytes();
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex::encode(&hasher.finalize()[..16])
}
