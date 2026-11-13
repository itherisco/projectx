//! IOCAFL-001 daemon integration closure tests for cortex_action SIM-only vertical slice.
//!
//! Exercises actual production daemon IPC server/handler path through a separate harness process:
//! Test runner / original IPC client -> daemon harness process (production ipc_server/start_ipc_server,
//! handle_connection, handle_request) -> cortex_action broker forwarding -> Execution Broker process
//! -> SIM Actuator process -> independent SIM ledger -> result returned through daemon IPC.
//!
//! Safety: isolated temp sockets/DBs/keys/configs only. SIM-only, no LIVE/network/GPIO/serial/MQTT/devices,
//! no production daemon config, no destructive operations on real runtime state.

use serde_json::{json, Value};
use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

#[derive(Debug)]
struct ChildGuard {
    name: &'static str,
    child: Child,
}
impl ChildGuard {
    fn spawn(name: &'static str, mut cmd: Command) -> Self {
        let child = cmd.spawn().unwrap_or_else(|e| panic!("spawn {name}: {e}"));
        Self { name, child }
    }
    fn id(&self) -> u32 {
        self.child.id()
    }
    fn kill_and_wait(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
impl Drop for ChildGuard {
    fn drop(&mut self) {
        // Best-effort cleanup on panic/failure paths.
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn uid_gid() -> (u32, u32) {
    unsafe { (libc::getuid() as u32, libc::getgid() as u32) }
}
fn principal() -> String {
    let (u, g) = uid_gid();
    format!("unix:{u}:{g}")
}

fn manifest_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}
fn repo_root() -> PathBuf {
    manifest_dir().parent().expect("repo root").to_path_buf()
}
fn harness_bin() -> PathBuf {
    // Preferred: Cargo-provided path for package binaries when running integration tests.
    if let Some(p) = std::env::var_os("CARGO_BIN_EXE_iocafl_ipc_harness") {
        return PathBuf::from(p);
    }
    // Fallbacks for direct execution of a precompiled test binary.
    let manifest = manifest_dir();
    for c in [
        manifest.join("target/debug/iocafl_ipc_harness"),
        manifest.join("target/release/iocafl_ipc_harness"),
        manifest.join("../target/debug/iocafl_ipc_harness"),
    ] {
        if c.exists() {
            return c;
        }
    }
    manifest.join("target/debug/iocafl_ipc_harness")
}
fn broker_bin() -> PathBuf {
    repo_root().join("crates/itheris-execution-broker/target/debug/itheris_exec_broker")
}
fn sim_bin() -> PathBuf {
    repo_root().join("crates/itheris-execution-broker/target/debug/itheris_sim_actuator")
}

fn wait_for_socket(path: &Path, timeout_ms: u64) -> bool {
    let start = Instant::now();
    while start.elapsed() < Duration::from_millis(timeout_ms) {
        if path.exists() {
            // Also verify connectable to avoid race where file appears before accept loop ready.
            if UnixStream::connect(path).is_ok() {
                return true;
            }
        }
        thread::sleep(Duration::from_millis(25));
    }
    path.exists() && UnixStream::connect(path).is_ok()
}

fn open_sim_conn(sim_db: &Path) -> rusqlite::Connection {
    let start = Instant::now();
    loop {
        match rusqlite::Connection::open(sim_db) {
            Ok(c) => return c,
            Err(e) if start.elapsed() < Duration::from_secs(3) => {
                thread::sleep(Duration::from_millis(25));
                if start.elapsed() >= Duration::from_secs(3) {
                    panic!("open sim db {:?}: {e}", sim_db);
                }
            }
            Err(e) => panic!("open sim db {:?}: {e}", sim_db),
        }
    }
}

fn total_sim_invocations(sim_db: &Path) -> i64 {
    if !sim_db.exists() {
        return 0;
    }
    let conn = open_sim_conn(sim_db);
    conn.query_row(
        "SELECT COALESCE(SUM(invocation_count),0) FROM sim_invocations",
        [],
        |r| r.get(0),
    )
    .unwrap_or(0)
}

fn sim_invocation_for_exec(sim_db: &Path, exec_id: &str) -> Option<(i64, String, String)> {
    if !sim_db.exists() {
        return None;
    }
    let conn = open_sim_conn(sim_db);
    conn.query_row(
        "SELECT invocation_count, execution_status, simulated_outcome FROM sim_invocations WHERE exec_id=?1",
        rusqlite::params![exec_id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )
    .ok()
}

fn send_daemon_request_raw(daemon_sock: &Path, raw_line: &str) -> std::io::Result<String> {
    let mut stream = UnixStream::connect(daemon_sock)?;
    stream.set_read_timeout(Some(Duration::from_secs(20))).ok();
    stream.set_write_timeout(Some(Duration::from_secs(20))).ok();
    stream.write_all(raw_line.as_bytes())?;
    if !raw_line.ends_with('\n') {
        stream.write_all(b"\n")?;
    }
    stream.flush().ok();
    let mut reader = BufReader::new(stream);
    let mut resp = String::new();
    reader.read_line(&mut resp)?;
    Ok(resp)
}

fn send_daemon_request_json(daemon_sock: &Path, req: &Value) -> Value {
    let line = serde_json::to_string(req).expect("serialize request");
    let resp = send_daemon_request_raw(daemon_sock, &line).expect("daemon response");
    serde_json::from_str(resp.trim()).unwrap_or_else(|e| panic!("parse daemon JSON response: {e}; raw={resp}"))
}

fn cortex_req(action_id: Value, cycle_id: &str, proposal_id: &str, entity_id: Option<&str>) -> Value {
    let mut params = json!({
        "action_id": action_id,
        "cycle_id": cycle_id,
        "proposal_id": proposal_id,
    });
    if let Some(e) = entity_id {
        params["entity_id"] = json!(e);
    }
    json!({
        "intent": "cortex_action",
        "target": "iocafl",
        "params": params,
        "flow_token": null,
        "requested_by": "julia_brain"
    })
}

#[derive(Clone)]
struct EnvCfg {
    base: PathBuf,
    run_dir: PathBuf,
    daemon_sock: PathBuf,
    broker_sock: PathBuf,
    sim_sock: PathBuf,
    authority_db: PathBuf,
    sim_db: PathBuf,
    broker_cfg_path: PathBuf,
    sim_cfg_path: PathBuf,
}

fn make_env() -> (tempfile::TempDir, EnvCfg) {
    let tmp = tempfile::tempdir().expect("tempdir");
    let base = tmp.path().to_path_buf();
    let run_dir = base.join("run");
    let keys_dir = base.join("keys");
    fs::create_dir_all(&run_dir).expect("run dir");
    fs::create_dir_all(&keys_dir).expect("keys dir");
    let cfg = EnvCfg {
        daemon_sock: run_dir.join("itheris.sock"),
        broker_sock: run_dir.join("iocafl_broker.sock"),
        sim_sock: run_dir.join("iocafl_sim.sock"),
        authority_db: base.join("authority.db"),
        sim_db: base.join("sim.db"),
        broker_cfg_path: base.join("broker.json"),
        sim_cfg_path: base.join("sim.json"),
        base,
        run_dir,
    };
    (tmp, cfg)
}

fn write_broker_cfg(cfg: &EnvCfg, entity_bindings: HashMap<String, String>, authorized_proxy_principals: Vec<String>) {
    let broker_cfg = json!({
        "broker_socket": cfg.broker_sock,
        "sim_socket": cfg.sim_sock,
        "authority_db_path": cfg.authority_db,
        "sim_ledger_path": cfg.sim_db,
        "key_dir": cfg.base.join("keys"),
        "policy_version": "policy-v1",
        "entity_bindings": entity_bindings,
        "authorized_broker_principals": [],
        "authorized_proxy_principals": authorized_proxy_principals,
        "receipt_ttl_ms": 60000,
        "allow_ephemeral_test_keys": true
    });
    fs::write(&cfg.broker_cfg_path, broker_cfg.to_string()).expect("write broker cfg");
}
fn write_sim_cfg(cfg: &EnvCfg) {
    let sim_cfg = json!({
        "sim_socket": cfg.sim_sock,
        "sim_ledger_path": cfg.sim_db,
        "authorized_broker_principals": []
    });
    fs::write(&cfg.sim_cfg_path, sim_cfg.to_string()).expect("write sim cfg");
}

fn spawn_sim(cfg: &EnvCfg) -> ChildGuard {
    let mut cmd = Command::new(sim_bin());
    cmd.arg(&cfg.sim_cfg_path)
        .env("IOCAFL_ALLOW_EPHEMERAL_TEST_KEYS", "1")
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let child = ChildGuard::spawn("sim_actuator", cmd);
    assert!(wait_for_socket(&cfg.sim_sock, 7000), "sim socket not ready: {:?}", cfg.sim_sock);
    child
}
fn spawn_broker(cfg: &EnvCfg) -> ChildGuard {
    let mut cmd = Command::new(broker_bin());
    cmd.arg(&cfg.broker_cfg_path)
        .env("IOCAFL_ALLOW_EPHEMERAL_TEST_KEYS", "1")
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let child = ChildGuard::spawn("execution_broker", cmd);
    assert!(wait_for_socket(&cfg.broker_sock, 7000), "broker socket not ready: {:?}", cfg.broker_sock);
    child
}
fn spawn_daemon_harness(cfg: &EnvCfg) -> ChildGuard {
    let mut cmd = Command::new(harness_bin());
    cmd.env("ITHERIS_SOCKET_PATH", &cfg.daemon_sock)
        .env("ITHERIS_IOCAFL_BROKER_SOCKET", &cfg.broker_sock)
        .env("IOCAFL_ALLOW_EPHEMERAL_TEST_KEYS", "1")
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let child = ChildGuard::spawn("daemon_ipc_harness", cmd);
    assert!(
        wait_for_socket(&cfg.daemon_sock, 12000),
        "daemon ipc socket not ready: {:?}",
        cfg.daemon_sock
    );
    child
}

fn assert_distinct_pids(test_runner: u32, daemon: u32, broker: u32, sim: u32) {
    assert_ne!(daemon, broker, "daemon and broker must be distinct processes");
    assert_ne!(daemon, sim, "daemon and sim must be distinct processes");
    assert_ne!(broker, sim, "broker and sim must be distinct processes");
    assert_ne!(test_runner, daemon, "test runner/client and daemon harness must be distinct processes");
    assert_ne!(test_runner, broker, "test runner and broker must be distinct processes");
    assert_ne!(test_runner, sim, "test runner and sim must be distinct processes");
}

fn print_topology(label: &str, test_runner: u32, daemon: u32, broker: Option<u32>, sim: Option<u32>) {
    eprintln!(
        "[IOCAFL_TOPOLOGY] {label} test_runner_pid={test_runner} daemon_harness_pid={daemon} broker_pid={:?} sim_actuator_pid={:?} principal={}",
        broker,
        sim,
        principal()
    );
}

fn assert_not_sanctioned(resp: &Value) {
    assert_ne!(resp.get("status").and_then(|v| v.as_str()), Some("sanctioned"), "must not be sanctioned: {resp}");
}

fn assert_no_physical_indication(resp: &Value) {
    let s = resp.to_string().to_lowercase();
    assert!(!s.contains("http://") && !s.contains("https://"), "must not indicate physical/http execution: {resp}");
    assert!(!s.contains("direct_physical_execution"), "must not indicate direct physical execution: {resp}");
}

fn extract_exec_id(resp: &Value) -> Option<String> {
    resp.get("result")
        .and_then(|r| r.get("broker_result"))
        .and_then(|b| b.get("exec_id"))
        .and_then(|v| v.as_str())
        .map(|s| s.to_string())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_001_valid_action() {
    assert!(sim_bin().exists(), "sim actuator binary missing: {:?}", sim_bin());
    assert!(broker_bin().exists(), "broker binary missing: {:?}", broker_bin());
    assert!(harness_bin().exists(), "daemon harness binary missing: {:?}", harness_bin());

    let (_tmp, cfg) = make_env();
    let pr = principal();
    let mut bindings = HashMap::new();
    bindings.insert(pr.clone(), "entity:test".to_string());
    write_sim_cfg(&cfg);
    write_broker_cfg(&cfg, bindings, vec![pr.clone()]);

    let sim = spawn_sim(&cfg);
    let broker = spawn_broker(&cfg);
    let daemon = spawn_daemon_harness(&cfg);
    let runner = std::process::id();
    assert_distinct_pids(runner, daemon.id(), broker.id(), sim.id());
    print_topology("DAEMON-IPC-001", runner, daemon.id(), Some(broker.id()), Some(sim.id()));

    let req = cortex_req(json!(2), "cycle-ipc-001", "proposal-ipc-001", None);
    let resp = send_daemon_request_json(&cfg.daemon_sock, &req);
    assert_eq!(resp.get("status").and_then(|v| v.as_str()), Some("sanctioned"), "resp={resp}");
    let result = resp.get("result").cloned().expect("result");
    assert_eq!(result.get("status").and_then(|v| v.as_str()), Some("executed_via_iocafl_sim"));
    let broker_result = result.get("broker_result").cloned().expect("broker_result");
    assert_eq!(broker_result.get("status").and_then(|v| v.as_str()), Some("EXECUTION_COMPLETED"));
    let exec_id = extract_exec_id(&resp).expect("exec_id");
    let inv = sim_invocation_for_exec(&cfg.sim_db, &exec_id).expect("sim invocation for exec_id");
    assert_eq!(inv.0, 1, "exactly one SIM invocation required");
    assert_eq!(inv.1, "EXECUTION_COMPLETED");
    assert_eq!(total_sim_invocations(&cfg.sim_db), 1);
    assert_no_physical_indication(&resp);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_002_broker_unavailable() {
    let (_tmp, cfg) = make_env();
    write_sim_cfg(&cfg);
    let sim = spawn_sim(&cfg);
    let daemon = spawn_daemon_harness(&cfg);
    let runner = std::process::id();
    assert_ne!(daemon.id(), sim.id());
    assert_ne!(runner, daemon.id());
    print_topology("DAEMON-IPC-002", runner, daemon.id(), None, Some(sim.id()));

    let before = total_sim_invocations(&cfg.sim_db);
    let req = cortex_req(json!(2), "cycle-ipc-002", "proposal-ipc-002", None);
    let resp = send_daemon_request_json(&cfg.daemon_sock, &req);
    assert_eq!(resp.get("status").and_then(|v| v.as_str()), Some("vetoed"), "resp={resp}");
    let err = resp.get("error").and_then(|v| v.as_str()).unwrap_or("");
    assert!(err.contains("IOCAFL_DENY"), "expected IOCAFL_DENY, got {err}");
    assert!(err.contains("BROKER_UNAVAILABLE") || err.contains("BROKER_IO"), "expected broker unavailable/io denial, got {err}");
    assert_no_physical_indication(&resp);
    assert_eq!(total_sim_invocations(&cfg.sim_db), before, "zero invocations when broker unavailable");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_003_malformed_unsupported_request() {
    let (_tmp, cfg) = make_env();
    let pr = principal();
    let mut bindings = HashMap::new();
    bindings.insert(pr.clone(), "entity:test".to_string());
    write_sim_cfg(&cfg);
    write_broker_cfg(&cfg, bindings, vec![pr]);
    let _sim = spawn_sim(&cfg);
    let _broker = spawn_broker(&cfg);
    let _daemon = spawn_daemon_harness(&cfg);

    let before = total_sim_invocations(&cfg.sim_db);

    // Missing action_id (daemon-side validation)
    let missing = json!({"intent":"cortex_action","target":"iocafl","params":{"cycle_id":"c3","proposal_id":"p3-missing"},"requested_by":"julia_brain"});
    let r1 = send_daemon_request_json(&cfg.daemon_sock, &missing);
    assert_eq!(r1.get("status").and_then(|v| v.as_str()), Some("vetoed"), "r1={r1}");
    assert!(r1.get("error").and_then(|v| v.as_str()).unwrap_or("").contains("action_id"), "r1={r1}");

    // Wrong action_id type -> treated as missing/invalid by daemon extraction
    let wrong_type = cortex_req(json!("2"), "cycle-ipc-003", "proposal-ipc-003-wrongtype", None);
    let r2 = send_daemon_request_json(&cfg.daemon_sock, &wrong_type);
    assert_eq!(r2.get("status").and_then(|v| v.as_str()), Some("vetoed"), "r2={r2}");

    // Malformed JSON
    let raw = send_daemon_request_raw(&cfg.daemon_sock, "{not-json").expect("response for malformed json");
    let r3: Value = serde_json::from_str(raw.trim()).unwrap_or_else(|e| panic!("malformed-json response parse: {e}; raw={raw}"));
    assert_eq!(r3.get("status").and_then(|v| v.as_str()), Some("error"), "r3={r3}");

    // Unknown/unsupported action id reaches broker and is denied
    let unknown = cortex_req(json!(99), "cycle-ipc-003", "proposal-ipc-003-unknown", None);
    let r4 = send_daemon_request_json(&cfg.daemon_sock, &unknown);
    assert_eq!(r4.get("status").and_then(|v| v.as_str()), Some("vetoed"), "r4={r4}");
    assert!(r4.get("error").and_then(|v| v.as_str()).unwrap_or("").contains("IOCAFL_DENY"), "r4={r4}");

    assert_no_physical_indication(&r1);
    assert_no_physical_indication(&r2);
    assert_no_physical_indication(&r3);
    assert_no_physical_indication(&r4);
    assert_eq!(total_sim_invocations(&cfg.sim_db), before, "malformed/unsupported requests must not add SIM invocations");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_004_entity_mismatch() {
    let (_tmp, cfg) = make_env();
    let pr = principal();
    let mut bindings = HashMap::new();
    bindings.insert(pr.clone(), "entity:test".to_string());
    write_sim_cfg(&cfg);
    write_broker_cfg(&cfg, bindings, vec![pr]);
    let _sim = spawn_sim(&cfg);
    let _broker = spawn_broker(&cfg);
    let _daemon = spawn_daemon_harness(&cfg);

    let before = total_sim_invocations(&cfg.sim_db);
    let req = cortex_req(json!(2), "cycle-ipc-004", "proposal-ipc-004", Some("entity:someone-else"));
    let resp = send_daemon_request_json(&cfg.daemon_sock, &req);
    assert_eq!(resp.get("status").and_then(|v| v.as_str()), Some("vetoed"), "resp={resp}");
    let err = resp.get("error").and_then(|v| v.as_str()).unwrap_or("");
    assert!(err.contains("IOCAFL_DENY") && err.contains("ENTITY_BINDING_MISMATCH"), "expected entity mismatch denial, got {err}");
    assert_no_physical_indication(&resp);
    assert_eq!(total_sim_invocations(&cfg.sim_db), before, "entity mismatch must produce zero invocations");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_005_unauthorized_principal() {
    let (_tmp, cfg) = make_env();
    let pr = principal();
    // Daemon/proxied principal is trusted as proxy but not authorized for any entity mapping.
    let mut bindings = HashMap::new();
    bindings.insert("unix:99999:99999".to_string(), "entity:other".to_string());
    write_sim_cfg(&cfg);
    write_broker_cfg(&cfg, bindings, vec![pr]);
    let _sim = spawn_sim(&cfg);
    let _broker = spawn_broker(&cfg);
    let _daemon = spawn_daemon_harness(&cfg);

    let before = total_sim_invocations(&cfg.sim_db);
    let req = cortex_req(json!(2), "cycle-ipc-005", "proposal-ipc-005", None);
    let resp = send_daemon_request_json(&cfg.daemon_sock, &req);
    assert_eq!(resp.get("status").and_then(|v| v.as_str()), Some("vetoed"), "resp={resp}");
    let err = resp.get("error").and_then(|v| v.as_str()).unwrap_or("");
    assert!(err.contains("IOCAFL_DENY") && err.contains("REQUESTER_NOT_AUTHORIZED"), "expected requester not authorized denial, got {err}");
    assert_no_physical_indication(&resp);
    assert_eq!(total_sim_invocations(&cfg.sim_db), before, "unauthorized principal must produce zero invocations");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_006_duplicate_replay_no_additional_invocation() {
    let (_tmp, cfg) = make_env();
    let pr = principal();
    let mut bindings = HashMap::new();
    bindings.insert(pr.clone(), "entity:test".to_string());
    write_sim_cfg(&cfg);
    write_broker_cfg(&cfg, bindings, vec![pr]);
    let _sim = spawn_sim(&cfg);
    let _broker = spawn_broker(&cfg);
    let _daemon = spawn_daemon_harness(&cfg);

    let req = cortex_req(json!(2), "cycle-ipc-006", "proposal-ipc-006", None);
    let first = send_daemon_request_json(&cfg.daemon_sock, &req);
    assert_eq!(first.get("status").and_then(|v| v.as_str()), Some("sanctioned"), "first={first}");
    let exec_id = extract_exec_id(&first).expect("exec_id");
    let inv = sim_invocation_for_exec(&cfg.sim_db, &exec_id).expect("invocation");
    assert_eq!(inv.0, 1);
    assert_eq!(total_sim_invocations(&cfg.sim_db), 1);

    // Same logical request again: must not create additional SIM invocation.
    let second = send_daemon_request_json(&cfg.daemon_sock, &req);
    assert_not_sanctioned(&second);
    assert_no_physical_indication(&second);
    assert_eq!(total_sim_invocations(&cfg.sim_db), 1, "duplicate logical request must not add SIM invocation");
    let inv_after = sim_invocation_for_exec(&cfg.sim_db, &exec_id).expect("invocation after duplicate");
    assert_eq!(inv_after.0, 1, "no second invocation for same exec_id");

    // Broker-level actual receipt replay/consume semantics are covered by broker crate tests
    // (vertical_slice) and must remain valid; daemon path enforces no additional invocation.
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_007_sim_unavailable_no_live_fallback() {
    let (_tmp, cfg) = make_env();
    let pr = principal();
    let mut bindings = HashMap::new();
    bindings.insert(pr.clone(), "entity:test".to_string());
    // No SIM actuator started; broker will fail to dispatch to sim socket.
    write_sim_cfg(&cfg);
    write_broker_cfg(&cfg, bindings, vec![pr]);
    let _broker = spawn_broker(&cfg);
    let _daemon = spawn_daemon_harness(&cfg);

    let req = cortex_req(json!(2), "cycle-ipc-007", "proposal-ipc-007", None);
    let resp = send_daemon_request_json(&cfg.daemon_sock, &req);
    assert_not_sanctioned(&resp);
    let status = resp.get("status").and_then(|v| v.as_str()).unwrap_or("");
    assert!(status == "error" || status == "vetoed", "expected error/denial when SIM unavailable, got {resp}");
    let err = resp.get("error").and_then(|v| v.as_str()).unwrap_or("");
    assert!(err.contains("IOCAFL_ERROR") || err.contains("IOCAFL_DENY") || err.contains("SIM"), "expected SIM-related failure, got {resp}");
    assert_no_physical_indication(&resp);
    assert_eq!(total_sim_invocations(&cfg.sim_db), 0, "no SIM invocation possible when SIM unavailable");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_008_shutdown_restart_no_duplicate_execution() {
    let (_tmp, cfg) = make_env();
    let pr = principal();
    let mut bindings = HashMap::new();
    bindings.insert(pr.clone(), "entity:test".to_string());
    write_sim_cfg(&cfg);
    write_broker_cfg(&cfg, bindings, vec![pr]);
    let _sim = spawn_sim(&cfg);
    let _broker = spawn_broker(&cfg);
    let mut daemon = spawn_daemon_harness(&cfg);

    let req1 = cortex_req(json!(2), "cycle-ipc-008-a", "proposal-ipc-008-a", None);
    let resp1 = send_daemon_request_json(&cfg.daemon_sock, &req1);
    assert_eq!(resp1.get("status").and_then(|v| v.as_str()), Some("sanctioned"), "resp1={resp1}");
    assert_eq!(total_sim_invocations(&cfg.sim_db), 1);

    // Shutdown daemon harness process and ensure socket can be rebound.
    daemon.kill_and_wait();
    // Best-effort cleanup of daemon sockets to allow clean restart in isolated run dir.
    let _ = fs::remove_file(&cfg.daemon_sock);
    let _ = fs::remove_file(cfg.run_dir.join("itheris_actions.sock"));
    let _ = fs::remove_file(cfg.run_dir.join("itheris_bridge.sock"));
    thread::sleep(Duration::from_millis(150));

    let daemon2 = spawn_daemon_harness(&cfg);
    assert!(cfg.daemon_sock.exists(), "daemon socket must exist after restart");
    assert_ne!(daemon.id(), daemon2.id(), "restarted daemon should be a different process");

    let req2 = cortex_req(json!(3), "cycle-ipc-008-b", "proposal-ipc-008-b", None);
    let resp2 = send_daemon_request_json(&cfg.daemon_sock, &req2);
    assert_eq!(resp2.get("status").and_then(|v| v.as_str()), Some("sanctioned"), "resp2={resp2}");
    assert_eq!(total_sim_invocations(&cfg.sim_db), 2, "restart must allow correct new execution without duplication of prior one");
    let exec2 = extract_exec_id(&resp2).expect("exec2");
    let inv2 = sim_invocation_for_exec(&cfg.sim_db, &exec2).expect("inv2");
    assert_eq!(inv2.0, 1);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_ipc_009_response_mapping() {
    let (_tmp, cfg) = make_env();
    let pr = principal();
    let mut bindings = HashMap::new();
    bindings.insert(pr.clone(), "entity:test".to_string());
    write_sim_cfg(&cfg);
    write_broker_cfg(&cfg, bindings, vec![pr]);

    // Completed mapping
    let _sim = spawn_sim(&cfg);
    let _broker = spawn_broker(&cfg);
    let _daemon = spawn_daemon_harness(&cfg);
    let ok = send_daemon_request_json(&cfg.daemon_sock, &cortex_req(json!(2), "cycle-ipc-009-ok", "proposal-ipc-009-ok", None));
    assert_eq!(ok.get("status").and_then(|v| v.as_str()), Some("sanctioned"), "completed must map to sanctioned: {ok}");

    // Denied mapping (broker DENY -> daemon vetoed)
    let denied = send_daemon_request_json(&cfg.daemon_sock, &cortex_req(json!(99), "cycle-ipc-009-deny", "proposal-ipc-009-deny", None));
    assert_eq!(denied.get("status").and_then(|v| v.as_str()), Some("vetoed"), "DENY must map to vetoed: {denied}");
    assert!(denied.get("error").and_then(|v| v.as_str()).unwrap_or("").contains("IOCAFL_DENY"));

    // Unavailable mapping (daemon cannot reach broker -> vetoed, not sanctioned)
    drop(_broker);
    thread::sleep(Duration::from_millis(200));
    let unavail = send_daemon_request_json(&cfg.daemon_sock, &cortex_req(json!(2), "cycle-ipc-009-unavail", "proposal-ipc-009-unavail", None));
    assert_eq!(unavail.get("status").and_then(|v| v.as_str()), Some("vetoed"), "broker unavailable must map to vetoed: {unavail}");
    assert!(unavail.get("error").and_then(|v| v.as_str()).unwrap_or("").contains("BROKER_UNAVAILABLE")
        || unavail.get("error").and_then(|v| v.as_str()).unwrap_or("").contains("BROKER_IO"));

    // Uncertain/error states must never map to sanctioned. SIM-unavailable dispatch failures are
    // represented by broker as ERROR (execution reservation may be unknown) and mapped by daemon to error.
    // (Code-inspected: handle_request only returns sanctioned for broker status EXECUTION_COMPLETED.)
    assert_not_sanctioned(&unavail);
    assert_no_physical_indication(&ok);
    assert_no_physical_indication(&denied);
    assert_no_physical_indication(&unavail);
}
