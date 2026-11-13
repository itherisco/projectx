use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;
use std::sync::Mutex;
use chrono::Utc;

pub struct AuthorityLedger {
    pub conn: Mutex<Connection>,
}

#[derive(Debug, Clone)]
pub struct BootInfo {
    pub authority_id: String,
    pub authority_boot_id: String,
    pub key_id: String,
    pub boot_monotonic_anchor_ns: i64,
    pub boot_wall_unix_ms: i64,
}

impl AuthorityLedger {
    pub fn open(path: &Path) -> Result<Self, String> {
        let conn = Connection::open(path).map_err(|e| format!("db open: {e}"))?;
        conn.execute_batch(
            "PRAGMA journal_mode=WAL;
             PRAGMA synchronous=FULL;
             PRAGMA foreign_keys=ON;",
        ).map_err(|e| format!("pragma: {e}"))?;
        let l = Self { conn: Mutex::new(conn) };
        l.init_schema()?;
        Ok(l)
    }

    fn init_schema(&self) -> Result<(), String> {
        let c = self.conn.lock().map_err(|_| "db lock poisoned")?;
        c.execute_batch(
            "CREATE TABLE IF NOT EXISTS schema_version(version INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS boots(
                authority_id TEXT NOT NULL,
                authority_boot_id TEXT PRIMARY KEY,
                key_id TEXT NOT NULL,
                boot_monotonic_anchor_ns INTEGER NOT NULL,
                boot_wall_unix_ms INTEGER NOT NULL,
                active INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS receipts(
                receipt_id TEXT PRIMARY KEY,
                authority_boot_id TEXT NOT NULL,
                key_id TEXT NOT NULL,
                requester_principal TEXT NOT NULL,
                entity_id TEXT NOT NULL,
                cycle_id TEXT NOT NULL,
                proposal_id TEXT NOT NULL,
                action_digest TEXT NOT NULL,
                policy_version TEXT NOT NULL,
                execution_backend TEXT NOT NULL,
                nonce TEXT NOT NULL UNIQUE,
                issued_at_unix_ms INTEGER NOT NULL,
                expires_at_unix_ms INTEGER NOT NULL,
                monotonic_deadline_ns INTEGER NOT NULL,
                signature_hex TEXT NOT NULL,
                claims_json TEXT NOT NULL,
                state TEXT NOT NULL
             );
             CREATE TABLE IF NOT EXISTS executions(
                exec_id TEXT PRIMARY KEY,
                receipt_id TEXT NOT NULL UNIQUE,
                authority_boot_id TEXT NOT NULL,
                entity_id TEXT NOT NULL,
                cycle_id TEXT NOT NULL,
                proposal_id TEXT NOT NULL,
                action_digest TEXT NOT NULL,
                state TEXT NOT NULL,
                created_at_unix_ms INTEGER NOT NULL,
                updated_at_unix_ms INTEGER NOT NULL,
                result_json TEXT
             );
             CREATE UNIQUE INDEX IF NOT EXISTS idx_receipts_binding
               ON receipts(entity_id, cycle_id, proposal_id, action_digest, policy_version, execution_backend, authority_boot_id);
             CREATE TABLE IF NOT EXISTS boot_invalidation_log(
                invalidated_boot_id TEXT NOT NULL,
                invalidated_at_unix_ms INTEGER NOT NULL,
                count INTEGER NOT NULL
             );",
        ).map_err(|e| format!("schema: {e}"))?;
        let v: Option<i64> = c.query_row("SELECT version FROM schema_version LIMIT 1", [], |r| r.get(0)).optional().map_err(|e| e.to_string())?;
        if v.is_none() {
            c.execute("INSERT INTO schema_version(version) VALUES(1)", []).map_err(|e| e.to_string())?;
        }
        Ok(())
    }

    pub fn register_boot(&self, boot: &BootInfo) -> Result<(), String> {
        let mut c = self.conn.lock().map_err(|_| "db lock poisoned")?;
        let tx = c.transaction().map_err(|e| e.to_string())?;
        // deactivate old boots and invalidate their issued receipts
        let old_boots: Vec<String> = {
            let mut stmt = tx.prepare("SELECT authority_boot_id FROM boots WHERE active=1").map_err(|e| e.to_string())?;
            let rows = stmt.query_map([], |r| r.get(0)).map_err(|e| e.to_string())?;
            rows.filter_map(|r| r.ok()).collect()
        };
        for b in &old_boots {
            let count = tx.execute(
                "UPDATE receipts SET state='INVALIDATED_RESTART' WHERE authority_boot_id=?1 AND state='Issued'",
                params![b],
            ).map_err(|e| e.to_string())?;
            tx.execute("UPDATE boots SET active=0 WHERE authority_boot_id=?1", params![b]).map_err(|e| e.to_string())?;
            tx.execute(
                "INSERT INTO boot_invalidation_log(invalidated_boot_id, invalidated_at_unix_ms, count) VALUES(?1,?2,?3)",
                params![b, Utc::now().timestamp_millis(), count as i64],
            ).map_err(|e| e.to_string())?;
        }
        tx.execute(
            "INSERT INTO boots(authority_id, authority_boot_id, key_id, boot_monotonic_anchor_ns, boot_wall_unix_ms, active)
             VALUES(?1,?2,?3,?4,?5,1)",
            params![boot.authority_id, boot.authority_boot_id, boot.key_id, boot.boot_monotonic_anchor_ns, boot.boot_wall_unix_ms],
        ).map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn insert_issued_receipt(&self, claims: &itheris_execution_contract::AuthorizationReceiptClaims, signature_hex: &str, monotonic_deadline_ns: i64) -> Result<(), String> {
        let c = self.conn.lock().map_err(|_| "db lock poisoned")?;
        let claims_json = serde_json::to_string(claims).map_err(|e| e.to_string())?;
        c.execute(
            "INSERT INTO receipts(receipt_id, authority_boot_id, key_id, requester_principal, entity_id, cycle_id, proposal_id, action_digest, policy_version, execution_backend, nonce, issued_at_unix_ms, expires_at_unix_ms, monotonic_deadline_ns, signature_hex, claims_json, state)
             VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,'Issued')",
            params![
                claims.receipt_id, claims.authority_boot_id, claims.key_id, claims.requester_principal,
                claims.entity_id, claims.cycle_id, claims.proposal_id, claims.action_digest,
                claims.policy_version, claims.execution_backend, claims.nonce,
                claims.issued_at_unix_ms, claims.expires_at_unix_ms, monotonic_deadline_ns,
                signature_hex, claims_json
            ],
        ).map_err(|e| format!("insert receipt: {e}"))?;
        Ok(())
    }

    /// Atomically consume receipt and reserve execution. Returns exec_id.
    pub fn consume_and_reserve(
        &self,
        receipt_id: &str,
        expected_boot_id: &str,
        expected_action_digest: &str,
        expected_policy_version: &str,
        now_unix_ms: i64,
        now_monotonic_ns: i64,
        exec_id: &str,
    ) -> Result<(String, String, String, String), String> { // (entity_id, cycle_id, proposal_id, action_digest)
        let mut c = self.conn.lock().map_err(|_| "db lock poisoned")?;
        let tx = c.transaction().map_err(|e| e.to_string())?;
        let row: Option<(String,String,String,String,String,String,String,i64,i64,i64,String,String)> = tx.query_row(
            "SELECT state, authority_boot_id, action_digest, policy_version, entity_id, cycle_id, proposal_id, expires_at_unix_ms, monotonic_deadline_ns, issued_at_unix_ms, execution_backend, nonce
             FROM receipts WHERE receipt_id=?1",
            params![receipt_id],
            |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?,r.get(5)?,r.get(6)?,r.get(7)?,r.get(8)?,r.get(9)?,r.get(10)?,r.get(11)?))
        ).optional().map_err(|e| e.to_string())?;
        let (state, boot_id, digest, policy, entity_id, cycle_id, proposal_id, expires_at_unix_ms, mono_deadline, _issued, backend, _nonce) = row.ok_or_else(|| "RECEIPT_NOT_FOUND".to_string())?;
        if state != "Issued" { return Err(format!("RECEIPT_NOT_CONSUMABLE:{state}")); }
        if boot_id != expected_boot_id { return Err("AUTHORITY_BOOT_ID_MISMATCH".into()); }
        if digest != expected_action_digest { return Err("ACTION_DIGEST_MISMATCH".into()); }
        if policy != expected_policy_version { return Err("POLICY_VERSION_MISMATCH".into()); }
        if backend != "Sim" { return Err("INVALID_BACKEND".into()); }
        if now_unix_ms > expires_at_unix_ms { return Err("RECEIPT_EXPIRED".into()); }
        if now_monotonic_ns > mono_deadline { return Err("RECEIPT_EXPIRED_MONOTONIC".into()); }
        // unique exec/receipt binding enforced by schema
        let updated = tx.execute("UPDATE receipts SET state='Consumed' WHERE receipt_id=?1 AND state='Issued'", params![receipt_id]).map_err(|e| e.to_string())?;
        if updated != 1 { return Err("RECEIPT_CONSUME_RACE".into()); }
        let now = Utc::now().timestamp_millis();
        tx.execute(
            "INSERT INTO executions(exec_id, receipt_id, authority_boot_id, entity_id, cycle_id, proposal_id, action_digest, state, created_at_unix_ms, updated_at_unix_ms)
             VALUES(?1,?2,?3,?4,?5,?6,?7,'Consumed',?8,?8)",
            params![exec_id, receipt_id, boot_id, entity_id, cycle_id, proposal_id, digest, now],
        ).map_err(|e| format!("reserve exec: {e}"))?;
        tx.commit().map_err(|e| e.to_string())?;
        Ok((entity_id, cycle_id, proposal_id, digest))
    }

    pub fn update_execution_state(&self, exec_id: &str, state: &str, result_json: Option<&str>) -> Result<(), String> {
        let c = self.conn.lock().map_err(|_| "db lock poisoned")?;
        let now = Utc::now().timestamp_millis();
        c.execute(
            "UPDATE executions SET state=?1, updated_at_unix_ms=?2, result_json=COALESCE(?3,result_json) WHERE exec_id=?4",
            params![state, now, result_json, exec_id],
        ).map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn find_execution_by_receipt(&self, receipt_id: &str) -> Result<Option<(String,String)>, String> {
        let c = self.conn.lock().map_err(|_| "db lock poisoned")?;
        c.query_row("SELECT exec_id,state FROM executions WHERE receipt_id=?1", params![receipt_id], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional().map_err(|e| e.to_string())
    }

    pub fn is_receipt_consumed_or_terminal(&self, receipt_id: &str) -> Result<bool, String> {
        let c = self.conn.lock().map_err(|_| "db lock poisoned")?;
        let state: Option<String> = c.query_row("SELECT state FROM receipts WHERE receipt_id=?1", params![receipt_id], |r| r.get(0)).optional().map_err(|e| e.to_string())?;
        Ok(match state.as_deref() { Some("Issued") => false, Some(_) => true, None => true })
    }
}
