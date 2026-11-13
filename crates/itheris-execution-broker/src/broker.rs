use crate::authority::Authority;
use crate::config::BrokerConfig;
use crate::ledger::AuthorityLedger;
use crate::peer::peer_identity;
use crate::sim_dispatch::{dispatch_claims_digest, SimDispatchClaims, SimDispatchRequest, SimDispatchResult};
use chrono::Utc;
use ed25519_dalek::Signer;
use itheris_execution_contract::*;
use std::path::Path;
use std::sync::Arc;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{UnixListener, UnixStream};
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FaultPoint {
    /// a. after receipt issuance, before consumption
    AfterIssueBeforeConsume,
    /// b. after consumption, before dispatch
    AfterConsumeBeforeDispatch,
    /// c. after dispatch, before broker completion persistence
    AfterDispatchBeforeBrokerCompletion,
    /// d. simulate broker losing dispatch result after SIM commit (treat as transport/result loss)
    AfterSimCommitBeforeBrokerReceivesResult,
    /// mutate action after issuance but before gateway verification/consumption (production path tamper)
    MutateActionAfterIssueBeforeConsume,
}

pub struct BrokerState {
    pub cfg: BrokerConfig,
    pub authority: Authority,
    /// Test-only deterministic fault injection; None in normal operation.
    pub fault_injection: Option<FaultPoint>,
}

impl BrokerState {
    pub fn new(cfg: BrokerConfig) -> Result<Self, String> {
        let ledger = Arc::new(AuthorityLedger::open(&cfg.authority_db_path)?);
        let authority = Authority::init(&cfg.key_dir, ledger, cfg.allow_ephemeral_test_keys, cfg.receipt_ttl_ms)?;
        Ok(Self { cfg, authority, fault_injection: None })
    }

    pub async fn submit_and_execute(&self, requester_principal: &str, req: SubmitAndExecuteRequest) -> ExecutionResult {
        if req.contract_version != CONTRACT_VERSION {
            return ExecutionResult::deny("INVALID_CONTRACT_VERSION");
        }
        if req.action.kind != "cortex_action" {
            return ExecutionResult::deny("UNSUPPORTED_ACTION_KIND");
        }
        let entity_id = match self.cfg.resolve_entity(requester_principal, req.entity_id_hint.as_deref()) {
            Ok(e) => e,
            Err(r) => return ExecutionResult::deny(r),
        };

        let envelope = CanonicalActionEnvelope::new_cortex_action(
            entity_id.clone(),
            requester_principal.to_string(),
            req.cycle_id.clone(),
            req.proposal_id.clone(),
            req.action.action_id,
            self.cfg.policy_version.clone(),
        );
        if let Err(e) = envelope.validate_basic() { return ExecutionResult::deny(e.to_string()); }

        // Policy evaluation (v1): only cortex_action ids 1..=5 allowed as known; others denied before actuator.
        if !(1..=5).contains(&req.action.action_id) {
            return ExecutionResult::deny("ACTION_NOT_AUTHORIZED");
        }

        let (receipt, _deadline) = match self.authority.issue_receipt(&envelope) {
            Ok(r) => r,
            Err(e) => {
                if e.contains("UNAVAILABLE") { return ExecutionResult::deny("AUTHORITY_UNAVAILABLE"); }
                return ExecutionResult::error(format!("RECEIPT_ISSUE_FAILED:{e}"));
            }
        };

        // Optional deterministic tamper through production gateway path: mutate envelope after issue.
        let envelope_for_validation = if self.fault_injection == Some(FaultPoint::MutateActionAfterIssueBeforeConsume) {
            let mut tampered = envelope.clone();
            tampered.canonical_payload.action_id = if tampered.canonical_payload.action_id == 2 { 3 } else { 2 };
            tampered
        } else {
            envelope.clone()
        };

        // Validate receipt immediately before consumption
        let vk = self.authority.verifying_key();
        if let Err(reason) = verify_receipt(&receipt, &envelope_for_validation, vk, &self.authority.authority_id, &self.authority.authority_boot_id, &self.cfg.policy_version) {
            return ExecutionResult::deny(reason);
        }

        if self.fault_injection == Some(FaultPoint::AfterIssueBeforeConsume) {
            // Deterministic fault: receipt issued/persisted but never consumed/dispatched.
            return ExecutionResult {
                contract_version: CONTRACT_VERSION,
                status: "DENY".into(),
                exec_id: None,
                receipt_id: Some(receipt.claims.receipt_id),
                reason: "FAULT_INJECTED_AFTER_ISSUE_BEFORE_CONSUME".into(),
                details: serde_json::Value::Null,
            };
        }

        let exec_id = format!("exec_{}", Uuid::new_v4());
        let now_ms = Utc::now().timestamp_millis();
        let now_ns = self.authority.now_monotonic_ns();
        // Atomic consume + reserve
        if let Err(e) = self.authority.ledger().consume_and_reserve(
            &receipt.claims.receipt_id,
            &self.authority.authority_boot_id,
            &receipt.claims.action_digest,
            &self.cfg.policy_version,
            now_ms,
            now_ns,
            &exec_id,
        ) {
            if e.starts_with("RECEIPT_NOT_CONSUMABLE") { return ExecutionResult::deny("RECEIPT_REPLAYED_OR_CONSUMED"); }
            return ExecutionResult::deny(e);
        }
        let _ = self.authority.ledger().update_execution_state(&exec_id, "ExecutionStarted", None);

        if self.fault_injection == Some(FaultPoint::AfterConsumeBeforeDispatch) {
            // Deterministic fault: consumed/reserved but dispatch never sent.
            let _ = self.authority.ledger().update_execution_state(&exec_id, "ExecutionUnknown", None);
            return ExecutionResult {
                contract_version: CONTRACT_VERSION,
                status: "ERROR".into(),
                exec_id: Some(exec_id),
                receipt_id: Some(receipt.claims.receipt_id),
                reason: "FAULT_INJECTED_AFTER_CONSUME_BEFORE_DISPATCH".into(),
                details: serde_json::json!({"execution_state":"ExecutionUnknown"}),
            };
        }

        // Dispatch to SIM actuator
        match self.dispatch_to_sim(&envelope, &receipt, &exec_id).await {
            Ok(sim) => {
                if self.fault_injection == Some(FaultPoint::AfterDispatchBeforeBrokerCompletion) {
                    // SIM may have executed; broker fails before persisting terminal state.
                    let _ = self.authority.ledger().update_execution_state(&exec_id, "ExecutionUnknown", None);
                    return ExecutionResult {
                        contract_version: CONTRACT_VERSION,
                        status: "ERROR".into(),
                        exec_id: Some(exec_id),
                        receipt_id: Some(receipt.claims.receipt_id),
                        reason: "FAULT_INJECTED_AFTER_DISPATCH_BEFORE_BROKER_COMPLETION".into(),
                        details: serde_json::json!({"sim_observed_status": sim.status, "simulated_outcome": sim.simulated_outcome, "invocation_count": sim.invocation_count}),
                    };
                }
                if self.fault_injection == Some(FaultPoint::AfterSimCommitBeforeBrokerReceivesResult) {
                    // Modeled as broker receiving transport/result failure after SIM commit possibility;
                    // handled in Err path equivalent by caller tests where needed. Here treat as unknown.
                    let _ = self.authority.ledger().update_execution_state(&exec_id, "ExecutionUnknown", None);
                    return ExecutionResult {
                        contract_version: CONTRACT_VERSION,
                        status: "ERROR".into(),
                        exec_id: Some(exec_id),
                        receipt_id: Some(receipt.claims.receipt_id),
                        reason: "FAULT_INJECTED_AFTER_SIM_COMMIT_BEFORE_BROKER_RECEIVES_RESULT".into(),
                        details: serde_json::json!({"sim_observed_status": sim.status, "simulated_outcome": sim.simulated_outcome, "invocation_count": sim.invocation_count}),
                    };
                }
                let result_json = serde_json::to_string(&sim).ok();
                let final_state = if sim.status == "EXECUTION_COMPLETED" { "ExecutionCompleted" } else if sim.status == "DENY" { "ExecutionFailed" } else { "ExecutionCompleted" };
                let _ = self.authority.ledger().update_execution_state(&exec_id, final_state, result_json.as_deref());
                ExecutionResult {
                    contract_version: CONTRACT_VERSION,
                    status: sim.status.clone(),
                    exec_id: Some(exec_id),
                    receipt_id: Some(receipt.claims.receipt_id),
                    reason: sim.reason,
                    details: serde_json::json!({ "simulated_outcome": sim.simulated_outcome, "invocation_count": sim.invocation_count }),
                }
            }
            Err(e) => {
                let _ = self.authority.ledger().update_execution_state(&exec_id, "ExecutionUnknown", None);
                ExecutionResult { contract_version: CONTRACT_VERSION, status: "ERROR".into(), exec_id: Some(exec_id), receipt_id: Some(receipt.claims.receipt_id), reason: format!("SIM_DISPATCH_FAILED:{e}"), details: serde_json::Value::Null }
            }
        }
    }

    async fn dispatch_to_sim(&self, envelope: &CanonicalActionEnvelope, receipt: &AuthorizationReceipt, exec_id: &str) -> Result<SimDispatchResult, String> {
        let claims = SimDispatchClaims {
            contract_version: CONTRACT_VERSION,
            exec_id: exec_id.to_string(),
            receipt_id: receipt.claims.receipt_id.clone(),
            authority_id: receipt.claims.authority_id.clone(),
            authority_boot_id: receipt.claims.authority_boot_id.clone(),
            entity_id: envelope.entity_id.clone(),
            cycle_id: envelope.cycle_id.clone(),
            proposal_id: envelope.proposal_id.clone(),
            action_digest: receipt.claims.action_digest.clone(),
            policy_version: envelope.policy_version.clone(),
            execution_backend: "Sim".to_string(),
            canonical_payload: envelope.canonical_payload.clone(),
        };
        let digest = dispatch_claims_digest(&claims)?;
        let sig = self.authority.signing_key.sign(&digest);
        let req = SimDispatchRequest {
            contract_version: CONTRACT_VERSION,
            exec_id: exec_id.to_string(),
            receipt_id: receipt.claims.receipt_id.clone(),
            authority_id: receipt.claims.authority_id.clone(),
            authority_boot_id: receipt.claims.authority_boot_id.clone(),
            entity_id: envelope.entity_id.clone(),
            cycle_id: envelope.cycle_id.clone(),
            proposal_id: envelope.proposal_id.clone(),
            action_digest: receipt.claims.action_digest.clone(),
            policy_version: envelope.policy_version.clone(),
            execution_backend: "Sim".to_string(),
            canonical_payload: envelope.canonical_payload.clone(),
            dispatch_signature_hex: hex::encode(sig.to_bytes()),
            broker_pubkey_hex: hex::encode(self.authority.verifying_key().to_bytes()),
        };
        let stream = UnixStream::connect(&self.cfg.sim_socket).await.map_err(|e| format!("connect sim: {e}"))?;
        let (r,w) = stream.into_split();
        let mut reader = BufReader::new(r);
        let mut writer = w;
        let line = serde_json::to_string(&req).map_err(|e| e.to_string())? + "\n";
        writer.write_all(line.as_bytes()).await.map_err(|e| e.to_string())?;
        writer.flush().await.map_err(|e| e.to_string())?;
        let mut resp = String::new();
        reader.read_line(&mut resp).await.map_err(|e| e.to_string())?;
        serde_json::from_str::<SimDispatchResult>(resp.trim()).map_err(|e| format!("sim resp parse: {e}"))
    }
}

pub async fn run_broker_server(cfg: BrokerConfig) -> Result<(), String> {
    let state = Arc::new(BrokerState::new(cfg.clone())?);
    let path = &cfg.broker_socket;
    if let Some(parent) = path.parent() { std::fs::create_dir_all(parent).map_err(|e| e.to_string())?; }
    let _ = std::fs::remove_file(path);
    let listener = UnixListener::bind(path).map_err(|e| format!("bind broker: {e}"))?;
    use std::os::unix::fs::PermissionsExt;
    let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o660));
    loop {
        let (stream, _) = listener.accept().await.map_err(|e| e.to_string())?;
        let st = state.clone();
        tokio::spawn(async move {
            let _ = handle_client(stream, st).await;
        });
    }
}

async fn handle_client(stream: UnixStream, state: Arc<BrokerState>) -> Result<(), String> {
    let peer = peer_identity(&stream).map_err(|e| e.to_string())?;
    let (r,w) = stream.into_split();
    let mut reader = BufReader::new(r);
    let mut writer = w;
    let mut line = String::new();
    let n = reader.read_line(&mut line).await.map_err(|e| e.to_string())?;
    if n == 0 { return Ok(()); }
    let raw: serde_json::Value = match serde_json::from_str(line.trim()) {
        Ok(v) => v,
        Err(_) => {
            let resp = serde_json::to_string(&ExecutionResult::deny("INVALID_REQUEST")).unwrap();
            let _ = writer.write_all((resp+"\n").as_bytes()).await;
            return Ok(());
        }
    };
    let req: SubmitAndExecuteRequest = match serde_json::from_value(raw.clone()) {
        Ok(v) => v,
        Err(_) => {
            let resp = serde_json::to_string(&ExecutionResult::deny("INVALID_REQUEST")).unwrap();
            let _ = writer.write_all((resp+"\n").as_bytes()).await;
            return Ok(());
        }
    };

    // Trusted proxy support (IOCAFL daemon integration): if direct peer is an authorized proxy
    // and asserts proxied_principal, authenticate as that proxied principal. The proxy must
    // derive proxied_principal from OS peer credentials on its own accepted IPC connection.
    let effective_principal = if let Some(p) = raw.get("proxied_principal").and_then(|v| v.as_str()) {
        if !p.is_empty() && state.cfg.authorized_proxy_principals.contains(&peer.principal) {
            p.to_string()
        } else if !p.is_empty() {
            // Untrusted proxy may not assert identity.
            let resp = serde_json::to_string(&ExecutionResult::deny("PROXY_NOT_AUTHORIZED")).unwrap();
            let _ = writer.write_all((resp+"\n").as_bytes()).await;
            return Ok(());
        } else {
            peer.principal.clone()
        }
    } else {
        peer.principal.clone()
    };

    let result = state.submit_and_execute(&effective_principal, req).await;
    let resp = serde_json::to_string(&result).map_err(|e| e.to_string())?;
    writer.write_all((resp+"\n").as_bytes()).await.map_err(|e| e.to_string())?;
    Ok(())
}

/// Convenience client for in-process callers (e.g. daemon adapter) to talk to broker over UDS.
pub async fn submit_to_broker_socket(socket_path: &Path, req: &SubmitAndExecuteRequest) -> Result<ExecutionResult, String> {
    let stream = UnixStream::connect(socket_path).await.map_err(|e| format!("connect broker: {e}"))?;
    let (r,w) = stream.into_split();
    let mut reader = BufReader::new(r);
    let mut writer = w;
    let line = serde_json::to_string(req).map_err(|e| e.to_string())? + "\n";
    writer.write_all(line.as_bytes()).await.map_err(|e| e.to_string())?;
    writer.flush().await.map_err(|e| e.to_string())?;
    let mut resp = String::new();
    reader.read_line(&mut resp).await.map_err(|e| e.to_string())?;
    serde_json::from_str(resp.trim()).map_err(|e| format!("broker resp parse: {e}"))
}
