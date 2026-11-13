use crate::peer::peer_identity;
use crate::sim_actuator::{deterministic_outcome, verify_dispatch, SimLedger};
use crate::sim_dispatch::{SimDispatchRequest, SimDispatchResult};
use crate::config::SimActuatorConfig;
use std::sync::Arc;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{UnixListener, UnixStream};

pub struct SimState {
    pub ledger: Arc<SimLedger>,
    pub cfg: SimActuatorConfig,
}

pub async fn run_sim_server(cfg: SimActuatorConfig) -> Result<(), String> {
    let ledger = Arc::new(SimLedger::open(&cfg.sim_ledger_path)?);
    let state = Arc::new(SimState { ledger, cfg: cfg.clone() });
    if let Some(parent) = cfg.sim_socket.parent() { std::fs::create_dir_all(parent).map_err(|e| e.to_string())?; }
    let _ = std::fs::remove_file(&cfg.sim_socket);
    let listener = UnixListener::bind(&cfg.sim_socket).map_err(|e| format!("bind sim: {e}"))?;
    use std::os::unix::fs::PermissionsExt;
    let _ = std::fs::set_permissions(&cfg.sim_socket, std::fs::Permissions::from_mode(0o660));
    loop {
        let (stream, _) = listener.accept().await.map_err(|e| e.to_string())?;
        let st = state.clone();
        tokio::spawn(async move { let _ = handle(stream, st).await; });
    }
}

async fn handle(stream: UnixStream, state: Arc<SimState>) -> Result<(), String> {
    let peer = peer_identity(&stream).map_err(|e| e.to_string())?;
    // If authorized broker principals configured, enforce; otherwise allow (test/dev convenience) but still require signed dispatch.
    if !state.cfg.authorized_broker_principals.is_empty() && !state.cfg.authorized_broker_principals.contains(&peer.principal) {
        // cannot respond meaningfully without protocol exchange; close.
        return Err("UNAUTHORIZED_BROKER".into());
    }
    let (r,w) = stream.into_split();
    let mut reader = BufReader::new(r);
    let mut writer = w;
    let mut line = String::new();
    if reader.read_line(&mut line).await.map_err(|e| e.to_string())? == 0 { return Ok(()); }
    let req: SimDispatchRequest = match serde_json::from_str(line.trim()) {
        Ok(v) => v,
        Err(_) => { return Ok(()); }
    };
    let resp = match verify_dispatch(&req) {
        Ok(()) => {
            let (status, outcome) = deterministic_outcome(req.canonical_payload.action_id);
            match state.ledger.execute_once(&req, &outcome, &status) {
                Ok(r) => r,
                Err(e) => SimDispatchResult{ exec_id: req.exec_id, status: "ERROR".into(), invocation_count: 0, simulated_outcome: "none".into(), reason: e },
            }
        }
        Err(e) => SimDispatchResult{ exec_id: req.exec_id, status: "DENY".into(), invocation_count: 0, simulated_outcome: "none".into(), reason: e },
    };
    let out = serde_json::to_string(&resp).map_err(|e| e.to_string())? + "\n";
    writer.write_all(out.as_bytes()).await.map_err(|e| e.to_string())?;
    Ok(())
}
