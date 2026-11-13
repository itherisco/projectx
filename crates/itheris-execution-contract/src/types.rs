use serde::{Deserialize, Serialize};
use std::fmt;

pub const CONTRACT_VERSION: u32 = 1;
pub const DOMAIN_PREFIX: &[u8] = b"ITHERIS_IOCAFL_CONTRACT_V1\0";
pub const RECEIPT_CLAIMS_TAG: &[u8] = b"RECEIPT_CLAIMS\0";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EntityId(pub String);
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RequesterPrincipal(pub String);
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CycleId(pub String);
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProposalId(pub String);
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ExecutionId(pub String);
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReceiptId(pub String);
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionDigest(pub String);
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PolicyVersion(pub String);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ExecutionBackend {
    Sim,
}

impl fmt::Display for ExecutionBackend {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ExecutionBackend::Sim => write!(f, "Sim"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ReceiptState {
    Issued,
    Consumed,
    ExecutionStarted,
    ExecutionCompleted,
    ExecutionFailed,
    ExecutionUnknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ExecutionState {
    ExecutionStarted,
    ExecutionCompleted,
    ExecutionFailed,
    ExecutionUnknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CortexActionPayload {
    pub action_id: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CanonicalActionEnvelope {
    pub contract_version: u32,
    pub entity_id: String,
    pub requester_principal: String,
    pub cycle_id: String,
    pub proposal_id: String,
    pub action_kind: String,
    pub target: String,
    pub canonical_payload: CortexActionPayload,
    pub policy_version: String,
    pub execution_backend: String,
}

impl CanonicalActionEnvelope {
    pub fn new_cortex_action(
        entity_id: String,
        requester_principal: String,
        cycle_id: String,
        proposal_id: String,
        action_id: i32,
        policy_version: String,
    ) -> Self {
        Self {
            contract_version: CONTRACT_VERSION,
            entity_id,
            requester_principal,
            cycle_id,
            proposal_id,
            action_kind: "cortex_action".to_string(),
            target: "veto_gate_registry".to_string(),
            canonical_payload: CortexActionPayload { action_id },
            policy_version,
            execution_backend: "Sim".to_string(),
        }
    }

    pub fn validate_basic(&self) -> Result<(), ContractError> {
        if self.contract_version != CONTRACT_VERSION {
            return Err(ContractError::InvalidContractVersion(self.contract_version));
        }
        if self.action_kind != "cortex_action" {
            return Err(ContractError::InvalidField("action_kind".into()));
        }
        if self.execution_backend != "Sim" {
            return Err(ContractError::InvalidBackend(self.execution_backend.clone()));
        }
        if self.entity_id.is_empty()
            || self.requester_principal.is_empty()
            || self.cycle_id.is_empty()
            || self.proposal_id.is_empty()
            || self.policy_version.is_empty()
        {
            return Err(ContractError::InvalidField("empty_required_field".into()));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AuthorizationReceiptClaims {
    pub contract_version: u32,
    pub receipt_id: String,
    pub authority_id: String,
    pub authority_boot_id: String,
    pub key_id: String,
    pub requester_principal: String,
    pub entity_id: String,
    pub cycle_id: String,
    pub proposal_id: String,
    pub action_digest: String,
    pub policy_version: String,
    pub execution_backend: String,
    pub issued_at_unix_ms: i64,
    pub expires_at_unix_ms: i64,
    pub nonce: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AuthorizationReceipt {
    pub claims: AuthorizationReceiptClaims,
    pub signature_hex: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SubmitAndExecuteRequest {
    pub contract_version: u32,
    pub cycle_id: String,
    pub proposal_id: String,
    pub action: SubmitAction,
    #[serde(default)]
    pub entity_id_hint: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SubmitAction {
    pub kind: String,
    pub action_id: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ExecutionResult {
    pub contract_version: u32,
    pub status: String,
    pub exec_id: Option<String>,
    pub receipt_id: Option<String>,
    pub reason: String,
    #[serde(default)]
    pub details: serde_json::Value,
}

impl ExecutionResult {
    pub fn deny(reason: impl Into<String>) -> Self {
        Self {
            contract_version: CONTRACT_VERSION,
            status: "DENY".to_string(),
            exec_id: None,
            receipt_id: None,
            reason: reason.into(),
            details: serde_json::Value::Null,
        }
    }
    pub fn error(reason: impl Into<String>) -> Self {
        Self {
            contract_version: CONTRACT_VERSION,
            status: "ERROR".to_string(),
            exec_id: None,
            receipt_id: None,
            reason: reason.into(),
            details: serde_json::Value::Null,
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum ContractError {
    #[error("invalid contract version: {0}")]
    InvalidContractVersion(u32),
    #[error("invalid field: {0}")]
    InvalidField(String),
    #[error("invalid execution backend: {0}")]
    InvalidBackend(String),
    #[error("serialization error: {0}")]
    Serialization(String),
    #[error("signature error: {0}")]
    Signature(String),
    #[error("digest mismatch")]
    DigestMismatch,
}
