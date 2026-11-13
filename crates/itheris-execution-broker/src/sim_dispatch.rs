use itheris_execution_contract::*;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SimDispatchRequest {
    pub contract_version: u32,
    pub exec_id: String,
    pub receipt_id: String,
    pub authority_id: String,
    pub authority_boot_id: String,
    pub entity_id: String,
    pub cycle_id: String,
    pub proposal_id: String,
    pub action_digest: String,
    pub policy_version: String,
    pub execution_backend: String,
    pub canonical_payload: CortexActionPayload,
    pub dispatch_signature_hex: String,
    pub broker_pubkey_hex: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SimDispatchClaims {
    pub contract_version: u32,
    pub exec_id: String,
    pub receipt_id: String,
    pub authority_id: String,
    pub authority_boot_id: String,
    pub entity_id: String,
    pub cycle_id: String,
    pub proposal_id: String,
    pub action_digest: String,
    pub policy_version: String,
    pub execution_backend: String,
    pub canonical_payload: CortexActionPayload,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SimDispatchResult {
    pub exec_id: String,
    pub status: String,
    pub invocation_count: i64,
    pub simulated_outcome: String,
    pub reason: String,
}

pub fn dispatch_claims_digest(claims: &SimDispatchClaims) -> Result<[u8; 32], String> {
    let canonical = canonical_json_bytes(claims).map_err(|e| e.to_string())?;
    let mut input = Vec::with_capacity(DOMAIN_PREFIX.len() + b"SIM_DISPATCH\0".len() + canonical.len());
    input.extend_from_slice(DOMAIN_PREFIX);
    input.extend_from_slice(b"SIM_DISPATCH\0");
    input.extend_from_slice(&canonical);
    let mut hasher = sha2::Sha256::new();
    use sha2::Digest;
    hasher.update(&input);
    Ok(hasher.finalize().into())
}
