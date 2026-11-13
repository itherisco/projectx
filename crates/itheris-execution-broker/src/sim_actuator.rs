use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;
use std::sync::Mutex;
use chrono::Utc;
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use crate::sim_dispatch::{dispatch_claims_digest, SimDispatchClaims, SimDispatchRequest, SimDispatchResult};

pub struct SimLedger {
    pub conn: Mutex<Connection>,
}

impl SimLedger {
    pub fn open(path: &Path) -> Result<Self, String> {
        let conn = Connection::open(path).map_err(|e| format!("sim db: {e}"))?;
        conn.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;").map_err(|e| e.to_string())?;
        let s = Self { conn: Mutex::new(conn) };
        s.init()?;
        Ok(s)
    }
    fn init(&self) -> Result<(), String> {
        let c = self.conn.lock().map_err(|_| "db lock")?;
        c.execute_batch(
            "CREATE TABLE IF NOT EXISTS sim_invocations(
                exec_id TEXT PRIMARY KEY,
                receipt_id TEXT NOT NULL,
                authority_boot_id TEXT NOT NULL,
                entity_id TEXT NOT NULL,
                cycle_id TEXT NOT NULL,
                proposal_id TEXT NOT NULL,
                action_digest TEXT NOT NULL,
                execution_backend TEXT NOT NULL,
                invocation_count INTEGER NOT NULL,
                execution_status TEXT NOT NULL,
                simulated_outcome TEXT NOT NULL,
                timestamp_unix_ms INTEGER NOT NULL
             );",
        ).map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn get(&self, exec_id: &str) -> Result<Option<SimDispatchResult>, String> {
        let c = self.conn.lock().map_err(|_| "db lock")?;
        c.query_row(
            "SELECT exec_id, execution_status, invocation_count, simulated_outcome FROM sim_invocations WHERE exec_id=?1",
            params![exec_id],
            |r| Ok(SimDispatchResult{ exec_id: r.get(0)?, status: r.get(1)?, invocation_count: r.get(2)?, simulated_outcome: r.get(3)?, reason: "OK".into() })
        ).optional().map_err(|e| e.to_string())
    }

    /// Execute once per exec_id. Returns existing result if already executed.
    pub fn execute_once(&self, req: &SimDispatchRequest, outcome: &str, status: &str) -> Result<SimDispatchResult, String> {
        let mut c = self.conn.lock().map_err(|_| "db lock")?;
        let tx = c.transaction().map_err(|e| e.to_string())?;
        let existing: Option<SimDispatchResult> = tx.query_row(
            "SELECT exec_id, execution_status, invocation_count, simulated_outcome FROM sim_invocations WHERE exec_id=?1",
            params![req.exec_id],
            |r| Ok(SimDispatchResult{ exec_id: r.get(0)?, status: r.get(1)?, invocation_count: r.get(2)?, simulated_outcome: r.get(3)?, reason: "DEDUPLICATED".into() })
        ).optional().map_err(|e| e.to_string())?;
        if let Some(e) = existing { return Ok(e); }
        tx.execute(
            "INSERT INTO sim_invocations(exec_id,receipt_id,authority_boot_id,entity_id,cycle_id,proposal_id,action_digest,execution_backend,invocation_count,execution_status,simulated_outcome,timestamp_unix_ms)
             VALUES(?1,?2,?3,?4,?5,?6,?7,'Sim',1,?8,?9,?10)",
            params![req.exec_id, req.receipt_id, req.authority_boot_id, req.entity_id, req.cycle_id, req.proposal_id, req.action_digest, status, outcome, Utc::now().timestamp_millis()],
        ).map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
        Ok(SimDispatchResult{ exec_id: req.exec_id.clone(), status: status.into(), invocation_count: 1, simulated_outcome: outcome.into(), reason: "EXECUTED".into() })
    }
}

pub fn verify_dispatch(req: &SimDispatchRequest) -> Result<(), String> {
    if req.contract_version != 1 { return Err("INVALID_CONTRACT_VERSION".into()); }
    if req.execution_backend != "Sim" { return Err("INVALID_BACKEND".into()); }
    let claims = SimDispatchClaims {
        contract_version: req.contract_version,
        exec_id: req.exec_id.clone(),
        receipt_id: req.receipt_id.clone(),
        authority_id: req.authority_id.clone(),
        authority_boot_id: req.authority_boot_id.clone(),
        entity_id: req.entity_id.clone(),
        cycle_id: req.cycle_id.clone(),
        proposal_id: req.proposal_id.clone(),
        action_digest: req.action_digest.clone(),
        policy_version: req.policy_version.clone(),
        execution_backend: req.execution_backend.clone(),
        canonical_payload: req.canonical_payload.clone(),
    };
    let digest = dispatch_claims_digest(&claims)?;
    let pk_bytes = hex::decode(&req.broker_pubkey_hex).map_err(|_| "BAD_PUBKEY")?;
    let pk_arr: [u8;32] = pk_bytes.try_into().map_err(|_| "BAD_PUBKEY_LEN")?;
    let vk = VerifyingKey::from_bytes(&pk_arr).map_err(|_| "BAD_PUBKEY")?;
    let sig_bytes = hex::decode(&req.dispatch_signature_hex).map_err(|_| "BAD_SIGNATURE")?;
    let sig = Signature::from_slice(&sig_bytes).map_err(|_| "BAD_SIGNATURE")?;
    vk.verify(&digest, &sig).map_err(|_| "INVALID_DISPATCH_SIGNATURE".to_string())?;
    Ok(())
}

pub fn deterministic_outcome(action_id: i32) -> (String,String) {
    match action_id {
        1 => ("EXECUTION_COMPLETED".into(), "sim_idle_noop".into()),
        2 => ("EXECUTION_COMPLETED".into(), "sim_living_room_lights_on".into()),
        3 => ("EXECUTION_COMPLETED".into(), "sim_living_room_lights_off".into()),
        4 => ("EXECUTION_COMPLETED".into(), "sim_kitchen_lights_on".into()),
        5 => ("EXECUTION_COMPLETED".into(), "sim_kitchen_lights_off".into()),
        _ => ("DENY".into(), "sim_unknown_action_denied".into()),
    }
}
