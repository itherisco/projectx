# IOCAFL-001 EXECUTION BOUNDARY ARCHITECTURE DECISION RECORD

**Status:** PROPOSED (architecture decision record only; no source-code implementation performed)  
**Repository:** `/home/badra/Documents/bob/projectx`  
**Baseline:** commit `e0e851259d70488bb0fb0c8f64e6c4b5c7e05141`, branch `main`, working tree clean at start of this task  
**Date:** 2026-11-11  
**Scope:** Stage 0 execution-sink closure + ADR for IOCAFL-001 remediation (architecture/design only). No Phase 1 implementation started. No LIVE Itheris launched. No real devices invoked.

## 1. Purpose and constraints

This ADR closes the foundational design ambiguity identified by Phase 0 (gate `BLOCKED`) before introducing the IOCAFL execution-authorization subsystem.

**Non-negotiable constraints carried forward**
- Every agent-effectful operation must pass one mandatory Rust execution boundary validating a current, unexpired, unconsumed authorization bound to exact `entity_id`, `cycle_id`, `proposal_id`, action payload, `policy_version`, and `execution_backend`.
- Missing/invalid/stale/altered/unavailable authorization => `DENY` and zero actuator invocations.
- Fail-closed on unavailable authority/key/state.
- IOCAFL remediation is SIM-only (no LIVE mode, no real device/GPIO/network actuators for IOCAFL execution).
- No custom crypto; no placeholder/static signatures/tokens for IOCAFL receipts.
- No deletion of existing DB/journal/checkpoint/config state.
- Tests (future implementation) must exercise production paths with isolated simulated actuator and deterministic results.

## 2. Stage 0 — Execution-sink inventory

### 2.1 Methodology and evidence

- Read-only static/source tracing from repository state at `e0e851259d70488bb0fb0c8f64e6c4b5c7e05141`.
- Evidence sources: `grep`/`sed`/`find` across Rust/Julia/Python/proto/config, direct inspection of `itheris-daemon/src/{main,lib,kernel,ipc_server,veto_gate,bridge_protocol,action_listener,zmq_server,grpc,unix_ipc,ffi,flow_integrity,isolation,scope,safe_shell,sandbox,orchestrator,scheduler,lego_discovery,capabilities,database,config,secrets,shared_memory,hardware}`, `itheris-daemon/Cargo.toml`, `Cargo.toml`, `src/{main,feed_gateway,handlers}`, `gpio-bridge/*`, `legos/*`, `proto/warden.proto`, `ui/itheris-comm/src`, `tui/src`, and sampled `adaptive-kernel/**`.
- Runtime reachability is marked **PROVEN** only when daemon wiring/entrypoint evidence exists in inspected source; otherwise **STATIC-ONLY**, **CONDITIONAL**, or **UNKNOWN**. Static existence is distinguished from proven runtime reachability throughout.

### 2.2 Classification legend

| Class | Meaning |
|---|---|
| `AGENT_EFFECTFUL` | Can produce external/world or privileged side effects on behalf of agent-originated intent if reached (process, network, device, filesystem mutation, plugin load, privileged command). |
| `INTERNAL_RUNTIME` | Runtime/maintenance side effect required by daemon operation; not directly agent-actuated intent execution, but may still be privileged and must not become a bypass. |
| `READ_ONLY` | Observation/query without mutating external state (subject to data sensitivity). |
| `SIMULATED` | Explicit simulation/test path with no real actuator side effect (must be proven). |
| `BLOCKED` | Denied/fail-closed by construction in inspected path. |
| `UNKNOWN` | Insufficient evidence to classify safely; treated as potential sink until traced. |

### 2.3 Runtime wiring baseline (proven from `itheris-daemon/src/main.rs`)

| Component | Start/wiring evidence | Proven reachability |
|---|---|---|
| Canonical IPC UDS server (`ipc_server::start_ipc_server`) | `main.rs:~693-701` spawns IPC server | **PROVEN** (daemon runtime) |
| Warden TCP daemon (`ipc_server::init_warden_daemon/start`) | `main.rs:~703-709` | **PROVEN** |
| Memory telemetry, sensor server, ambient sensor pipeline | `main.rs:~711-733` | **PROVEN** |
| Legacy Unix IPC (`unix_ipc::start_warden_server`) | `main.rs:~735-749`, gated by `ITHERIS_ENABLE_LEGACY_IPC` | **CONDITIONAL** (off by default) |
| gRPC server (`grpc::start_grpc_server`) | `main.rs:~2954-3018` | **PROVEN** |
| ZMQ server (`zmq_server::start_zmq_server`) | `main.rs:~3106,3127-3132` | **PROVEN** |
| Orchestrator + scheduler | `main.rs:~2904-2930` (`Orchestrator::new`, scheduler started) | **PROVEN** (objects started; claw execution reachability depends on dispatch inputs) |
| Bridge protocol server (`bridge_protocol::start_bridge_server`) | Not started; comment `main.rs:138-139` notes removal | **STATIC-ONLY / UNWIRED** in inspected daemon main |
| Action listener (`action_listener::start_action_listener`) | Not started by `main.rs` (definition in `action_listener.rs:385`) | **STATIC-ONLY / UNWIRED** in inspected daemon main |

### 2.4 Detailed sink inventory

> Notes: `Privileges` are approximate process privileges of the hosting component as implemented (daemon typically runs as service user; may have socket/fs/device access per deployment). `Auth controls (current)` describe existing checks, not IOCAFL compliance.

#### A. Canonical IPC and kernel decision path (`itheris-daemon`)

| ID | Sink / effect | Location (source) | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| A1 | UDS request handling / dispatch | `src/ipc_server.rs` `create_socket_listener`, `start_ipc_server`, `handle_connection`, `handle_request` (`:481`, `:625+`, `:903+`) | Julia brain / local clients via `ITHERIS_SOCKET_PATH`, actions, bridge UDS paths; TCP WardenDaemon also routes frames | Daemon process, UDS fs perms 0600 | **PROVEN** | `config::ItherisConfig` socket paths, `IPC_MAX_CONNECTIONS` | Request parsing/format checks; intent-specific handling; **no unified IOCAFL envelope/receipt/gateway** | `INTERNAL_RUNTIME` (transport) + routes to effectful handlers |
| A2 | `cortex_action` → physical device HTTP POST | `src/ipc_server.rs` intent handling calls `veto_gate::process_cortex_action` (`:496-497`); `src/veto_gate.rs` `get_trusted_action_registry` (`:40`), `evaluate_action` (`:81`), `execute_physical_action` (`:109-144`, `reqwest::blocking::Client::new().post(&url)...send()`), `process_cortex_action` (`:147`) | Brain/caller submits `cortex_action` with `action_id` over IPC | Daemon network access to LAN targets; hardcoded endpoints/payloads | **PROVEN** path if intent received | None explicit beyond network reachability; trusted registry hardcoded (LAN IPs `192.168.1.50/51`) | Veto gate checks known action ID + `security::is_safe_lan_ip`; **bypasses `kernel.approve` and any IOCAFL receipt/gateway**; uses blocking HTTP client (real network side effect) | **AGENT_EFFECTFUL** (device/network actuator attempt; LIVE-capable sink, must be denied/simulated for IOCAFL) |
| A3 | Kernel approval decision | `src/kernel.rs` `ItherisDaemonKernel::{approve, blocking_approve}` (`:516+`, `:816`) | IPC handlers, ZMQ execute path, bridge protocol, action listener, orchestrator/others via shared kernel | In-process decision state | **PROVEN** for several callers | Capability/trust/warden state, LEP inputs (`priority/reward/risk`) | Gates: warden health/heartbeat, isolation legality (`verify_legality`), maintenance intent, capability/expiry/actions, high-risk path kill-chain trigger, mandatory LEP, logs decision; returns `ApprovalResult { approved, reason, warden_signature: Some("SIGNATURE") }` (placeholder) | `INTERNAL_RUNTIME` control (not effectful by itself) but **non-compliant authority** |
| A4 | Kernel audit/log persistence (append) | `src/kernel.rs` `log_decision` appends `events.log`, diagnostic log via `spawn_blocking` + `OpenOptions` | `approve` path | Daemon filesystem (cwd/diagnostic path) | **PROVEN** when decisions logged | `diagnostic_log_path` (`/var/log/itheris/...` default) | No IOCAFL receipt binding | `INTERNAL_RUNTIME` (audit side effect) |
| A5 | Kernel blackbox/boot manifest record | `src/kernel.rs` constructor writes `/var/log/itheris/blackbox.log` | Kernel init | Daemon filesystem `/var/log/itheris` | **CONDITIONAL** (path writable) | Filesystem permissions | None relevant to IOCAFL | `INTERNAL_RUNTIME` |

#### B. Bridge protocol (`itheris-daemon/src/bridge_protocol.rs`) — static/unwired in default daemon

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| B1 | UDS server bind/accept for bridge | `start_bridge_server` (`:284`), socket create/remove/chmod, `handle_bridge_connection` | Would serve bridge socket clients if started | Daemon UDS/fs | **STATIC-ONLY** (not started by `main.rs`) | `socket_path` arg, `/opt/itheris/legos` manifests dir via state | 64KB payload limit, JSON parse, per-action timeout/write timeout | `INTERNAL_RUNTIME` transport (if wired) |
| B2 | Lego manifest load (`read_to_string`) | `load_manifests` / manifest parsing | Bridge state init | Read filesystem | **STATIC-ONLY** | `legos_dir` | None | `READ_ONLY` / `INTERNAL_RUNTIME` |
| B3 | Kernel approval + optional flow token check + action execution | `process_bridge_action` (`:532`), `action_risk`, `execute_lego_action` (`:677`) | Bridge clients (`BridgeAction`) if server wired | Daemon process; downstream sink privileges | **STATIC-ONLY** | `ITHERIS_STRICT_CONFIRMATION` affects high-risk token requirement | Builds `KernelAction`, awaits `warden.approve`; for high-risk in strict mode requires valid `flow_integrity` token; **not canonical IOCAFL receipt, no durable single-use consumption, not mandatory gateway** | `INTERNAL_RUNTIME` control path |
| B4 | `WEB_SCRAPE` / `HTTP_REQUEST` → `scope::strict_fetch` (HTTP GET) | `execute_lego_action` (`:688-692`) | Bridge action | Network per scope policy | **STATIC-ONLY** (server unwired); sink function reachable elsewhere | `scope` RoE/allowlists, external HTTP denied by `strict_fetch` implementation | `strict_fetch` fail-closed on external/invalid targets | `BLOCKED` for external HTTP by design of `strict_fetch`; **AGENT_EFFECTFUL** if target allowed by policy (needs verification of allowed targets) |
| B5 | `SHELL_EXECUTE` / `EXECUTE` → `safe_shell::execute_with_timeout` | `execute_lego_action` (`:693-699`) | Bridge action | Local process spawn (direct command exec) | **STATIC-ONLY** | Safe-shell whitelist/allowed dirs/chars config | Kernel approval in bridge path + safe_shell validation; **no IOCAFL gateway/receipt binding** | `AGENT_EFFECTFUL` (command execution) |
| B6 | `READ_FILE` → `fs::read_to_string` with path canonicalization/base constraint | `execute_lego_action` (`:700-723`) | Bridge action | Filesystem read | **STATIC-ONLY** | `ITHERIS_DATA_DIR` or `~/tmp` base | Canonicalize + `starts_with(allowed_base)`; returns error on invalid/outside | `READ_ONLY` (guarded) |
| B7 | `WRITE_FILE` denied in bridge handler | `execute_lego_action` (`:724-727`) | Bridge action | N/A | **STATIC-ONLY** | N/A | Explicit deny message | `BLOCKED` |

#### C. Action listener (`itheris-daemon/src/action_listener.rs`) — static/unwired in default daemon

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| C1 | UDS action socket server | `start_action_listener` (`:385`), bind/remove, accept loop | Local clients on actions socket if started | Daemon UDS | **STATIC-ONLY** | socket path arg, `legos/mqtt.json` for telemetry config | 64KB payload limit, strict/legacy schema parsing, JSON-RPC subset | `INTERNAL_RUNTIME` transport |
| C2 | MQTT publish to broker (`rumqttc`) | `handle_mqtt_publish` (`:257`), telemetry stream `start_telemetry_stream` (`:795+`) | `mqtt_publish` payloads / Warden decisions if wired and enabled | Network to MQTT broker | **STATIC-ONLY** | `legos/mqtt.json` (`allow_network`, host/port/client/credentials/topics) | Publish denied when `allow_network` false; no IOCAFL authorization | `AGENT_EFFECTFUL` (network publish) when enabled |
| C3 | JSON-RPC `tools/call execute_command` | `handle_jsonrpc_tools_call` (`:170+`) | Actions socket JSON-RPC clients | Depends on execution path | **STATIC-ONLY** | `ITHERIS_STRICT_CONFIRMATION` | In strict mode returns denial requiring kernel/bridge path; otherwise calls `safe_shell::execute` (see C4) | `BLOCKED` in strict mode; otherwise `AGENT_EFFECTFUL` (shell) |
| C4 | Shell execution via `safe_shell::execute` | `handle_jsonrpc_tools_call` success branch | JSON-RPC execute_command when strict confirm disabled | Local command execution | **STATIC-ONLY** | Safe-shell config | Safe-shell whitelist/char/path checks only; **no kernel approval/IOCAFL in that branch** | `AGENT_EFFECTFUL` |
| C5 | Kernel approval + flow/LEP token verification + decision broadcast/log/voice | main action handling loop (`~520+`) | Parsed action payloads | In-process; may trigger voice/broadcast side effects | **STATIC-ONLY** | `ITHERIS_STRICT_CONFIRMATION`, flow integrity token availability | Dynamic risk assessment, `warden.approve`, LEP/flow token checks, strict-confirm high-risk denial without token; broadcasts decisions/events; optional `voice::speak` | `INTERNAL_RUNTIME` decision path with potential `AGENT_EFFECTFUL` side effects (voice/output/broadcast) — **not a unified execution gateway** |

#### D. Legacy Unix IPC (`itheris-daemon/src/unix_ipc.rs`) — conditional

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| D1 | Legacy UDS server | `start_warden_server` (`:379+`) on `WARDEN_SOCKET_PATH` (`/run/itheris/itheris_legacy.sock`) | Legacy Berth-compatible clients | Daemon UDS | **CONDITIONAL** (`ITHERIS_ENABLE_LEGACY_IPC`) | env flag | No IOCAFL mediation; command dispatch in `process_command` | `INTERNAL_RUNTIME` transport |
| D2 | `ExecuteSandbox` → spawn script interpreter | `Sandbox::run_script` (`:128+`) uses `Command::new(cmd).arg(script_path).spawn()` for `julia|python3|bash`; waits with timeout/kill logic | `ItherisCommand::ExecuteSandbox` | Arbitrary script execution as daemon user (subject to OS perms) | **CONDITIONAL** | Script path exists, protected-path check via `isolation::is_protected_path` | Path protected-dir veto; **no kernel approval, no receipt, no sandbox isolation beyond process spawn** | `AGENT_EFFECTFUL` (code execution) |
| D3 | `LoadPlugin` → dynamic library load | `PluginManager::load` (`:105`) `libloading::Library::new(path)` then optional `initialize()` symbol call | `ItherisCommand::LoadPlugin` | Native code execution in daemon process | **CONDITIONAL** | Library path readable/loadable | No signature/allowlist verification shown; **critical in-process code-loading sink** | `AGENT_EFFECTFUL` / privilege-escalation risk |
| D4 | `Search` fail-closed | `Search::query` (`:233+`) | `ItherisCommand::Search` | None | **CONDITIONAL** | N/A | Returns denial directing canonical capability route | `BLOCKED` |
| D5 | `GetLocation` static value | `Gps::get_location` (`:223`) | `ItherisCommand::GetLocation` | None | **CONDITIONAL** | N/A | Static fallback only | `READ_ONLY` |
| D6 | `Notify` external HTTP POST | `notify` (`:253`) posts to `https://ntfy.sh/{NTFY_TOPIC}` via `reqwest::Client` | `ItherisCommand::Notify` | Outbound network | **CONDITIONAL** | `NTFY_TOPIC` env | No IOCAFL mediation; external network egress | `AGENT_EFFECTFUL` (network) |
| D7 | `FetchData` via `scope::strict_fetch` | `DataFetcher::fetch` (`:247`) | `ItherisCommand::FetchData` | Network per scope | **CONDITIONAL** | Scope config | Scope enforcement/fail-closed behavior | `READ_ONLY`/`BLOCKED` depending on policy (likely blocked for external) |
| D8 | `Heartbeat` handling | `process_command` maps heartbeat | Legacy client | None | **CONDITIONAL** | N/A | Minimal | `INTERNAL_RUNTIME` |

#### E. ZMQ server (`itheris-daemon/src/zmq_server.rs`) — proven running

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| E1 | ZMQ REP/ROUTER-style command/chat handling | `start_zmq_server` (`:900+` region), socket bind | GUI/external ZMQ clients on configured ports | Daemon network sockets | **PROVEN** (started by main) | Port discovery/availability helpers | Message-type dispatch; **no IOCAFL envelope** | `INTERNAL_RUNTIME` transport |
| E2 | `LaunchApp` direct process spawn | `msg_type` handling around `:159`: `std::process::Command::new(app_raw.trim()).spawn()` | ZMQ `launch_app` command with `app` field | Arbitrary local process as daemon user | **PROVEN** if message received | None shown | No kernel approval/token/gateway shown at inspected site | **AGENT_EFFECTFUL** (arbitrary process execution) — critical bypass candidate |
| E3 | `execute_shell` → kernel approval then sandbox execution | `:571-666+` builds `KernelAction`, `kernel_ref.blocking_approve`, then `sandbox::SandboxConfig::with_profile(...).execute(command)` for Safe/Network profile | ZMQ `execute_shell` | Sandboxed bwrap execution; network profile may allow net in sandbox | **PROVEN** | sandbox availability/bwrap, workspace path | Kernel approval present but **not canonical receipt-bound, not durable single-use consumption, not exact IOCAFL envelope/policy/backend binding, not mandatory IOCAFL gateway** | `AGENT_EFFECTFUL` (command execution) |
| E4 | Chat/LLM interaction | chat handling with `llm_client` and session manager | ZMQ chat messages | Outbound model/API per LLM config | **PROVEN** | LLM client config/credentials | Not an actuator sink in IOCAFL sense; data egress implications | `READ_ONLY` / external query side effect (`UNKNOWN` sensitivity) |
| E5 | Workspace directory creation | `std::fs::create_dir_all(workspace)` in execute_shell path | ZMQ execute_shell | Filesystem write | **PROVEN** | workspace path input | No path policy shown beyond usage | `INTERNAL_RUNTIME` / potential `AGENT_EFFECTFUL` (fs mutation) |

#### F. gRPC service (`itheris-daemon/src/grpc.rs`, `proto/warden.proto`) — proven running

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| F1 | gRPC server and RPC handlers (telemetry/proposals/confirmation/decisions/containment/recovery/health) | `grpc.rs` (FlowTokenVerifier, service impl), `proto/warden.proto` service `WardenService`/`Health` | gRPC clients (TUI/UI/other) | Daemon process; RPC-dependent | **PROVEN** server started | gRPC port/config | `FlowTokenVerifier` enforces mandatory `flow-token` metadata and binding/replay checks for some paths; proposal/containment/recovery semantics exist but **not IOCAFL canonical receipt/gateway for agent-effectful execution** | `UNKNOWN` per-RPC effectfulness without full handler audit (many handlers not fully traced in this pass); transport/control plane **PROVEN** |
| F2 | Containment / emergency hardware actions (if invoked by handlers/state) | `grpc.rs` interacts with kernel/hardware state (not fully enumerated) | gRPC containment requests | Potentially high-privilege safety controls | **CONDITIONAL** | Hardware availability | Auth/token checks as implemented | `UNKNOWN` / potentially `AGENT_EFFECTFUL` or safety-critical `INTERNAL_RUNTIME` |

#### G. FFI (C ABI) surface (`itheris-daemon/src/ffi.rs`) — static exports, runtime reachability conditional on loader

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| G1 | File write/append | `write_file` (`:736`), `append_file` (`:808`) with `is_path_allowed` allowlist/canonicalization checks | Any native caller of `libitheris` (Julia `ccall`, plugins, etc.) | Daemon/library process fs perms | **CONDITIONAL** (library loaded/called; Julia integration evidence exists) | Allowed paths list in code | Path allowlist + traversal checks + audit logs; **no IOCAFL receipt/mandatory execution gateway** | `AGENT_EFFECTFUL` (fs mutation) |
| G2 | Shell execution | `shell_execute` (`:2266`) → `safe_shell::execute` | FFI callers | Command execution as caller process user | **CONDITIONAL** | Safe-shell policy | Safe-shell constraints only; **direct bypass of IOCAFL gateway** | `AGENT_EFFECTFUL` |
| G3 | HTTP GET/POST via `safe_http` | `http_get` (`:2340`), `http_post` (`:2394`) create Tokio runtime and call `safe_http::{get,post}`; `http_is_url_allowed` (`:2452`) | FFI callers | Network egress subject to safe_http whitelist/rate/size/TLS rules | **CONDITIONAL** | `safe_http` config/state | URL whitelist/validation in safe_http; **no IOCAFL authorization** | `AGENT_EFFECTFUL` (network) |
| G4 | Kernel/IPC/message/state control exports | `kernel_init`, `send_message`, `recv_message`, `emergency_halt`, `set_panic_state`, `kernel_reset`, `kernel_shutdown`, state transition helpers, etc. (numerous `#[no_mangle]` in file) | FFI callers | In-process kernel/control state | **CONDITIONAL** | Various global atomics/IPC state | Mixed; control-plane primitives can affect safety | `INTERNAL_RUNTIME` / `UNKNOWN` (some may enable effectful flows) |
| G5 | Secrets/JWT/flow/risk/confirmation management exports | `secrets_*`, `jwt_*`, `flow_*`, `risk_*`, `confirmation_*` (`:1721+`) | FFI callers | Crypto/material/state access in-process | **CONDITIONAL** | Env/secret material (`JARVIS_FLOW_INTEGRITY_SECRET` etc. per flow_integrity) | Existing module semantics; **not the IOCAFL receipt authority model** | `INTERNAL_RUNTIME` / security-sensitive |
| G6 | Brick registry, metrics, TPM/crypto helpers, misc exports | remaining FFI functions (registry, ed25519 helpers, RNG, TPM, etc.) | FFI callers | Varies | **CONDITIONAL** | Varies | Varies | `UNKNOWN` (needs per-function sink audit) |

#### H. Orchestrator and subprocess/capability execution (`itheris-daemon`)

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| H1 | Claw dispatch spawns Julia subprocess | `src/orchestrator.rs` `Command::new("julia")` (`:347`), `.spawn()` (`:395`), waits/kills on timeout, writes audit, calls `shm_notify_claw_result` | `Orchestrator::dispatch` / scheduler or internal callers | Local process execution (Julia runtime + claw scripts) | **CONDITIONAL** (orchestrator/scheduler started; dispatch depends on task/LEP/registry selection) | Claw registry/manifests path, `julia` in PATH, token secret, timeout, env | LEP threshold gate, HMAC flow token issuance/verification for claw execution/result, registry selection | `AGENT_EFFECTFUL` (subprocess/code execution) |
| H2 | Capability subprocess manager | `src/capabilities/subprocess_manager.rs` `Command::new(program)...output()` (`:211`) with allowlist/dangerous-pattern/metacharacter/path-traversal validation | Capability callers (not fully traced) | Local process execution | **UNKNOWN** runtime reachability | Allowed command set in code | In-module validation; no IOCAFL gateway shown | `AGENT_EFFECTFUL` if reachable |
| H3 | Google Workspace capability HTTP | `src/capabilities/google_workspace.rs` uses `reqwest::Client`, external API calls | Capability callers | Network egress to Google APIs, OAuth tokens | **UNKNOWN** runtime reachability | OAuth client/secret/refresh token from vault, network | Token refresh/auth flows; **external network side effects** | `AGENT_EFFECTFUL` (network) if reachable |
| H4 | Recon capability simulation | `src/capabilities/recon.rs` | Capability callers | In-process simulated data generation | **UNKNOWN** runtime reachability | None | Returns simulated scan data (no real network in inspected code) | `SIMULATED` (by implementation) — **verify callers do not perform real scans elsewhere** |

#### I. Safe execution primitives and policy modules

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| I1 | `safe_shell` command execution | `src/safe_shell.rs` `Command::new(cmd).args(...).output()` (`:234`), `execute_with_timeout` uses thread but does **not** kill the spawned child on timeout (only returns timeout error after thread wait window) | bridge/action listener/FFI/other modules | Direct process execution (whitelisted cmds/dirs/chars) | **CONDITIONAL** by callers | Allowed dirs/cmds, timeout | Whitelist + char/path checks; timeout termination/reap is **insufficient** per code evidence | `AGENT_EFFECTFUL` primitive |
| I2 | `sandbox` bwrap execution | `src/sandbox.rs` `Command::new("bwrap")...output()` (`:87+`), `execute_timed` spawns thread and polls but does not force-kill sandbox process on timeout | ZMQ execute_shell, unix_ipc helpers, others | Namespaced process execution via bwrap | **CONDITIONAL** | bwrap installed, profile/network/work_dir | Isolation profile + optional safe_shell precheck in `execute_sandboxed`; timeout kill/reap incomplete | `AGENT_EFFECTFUL` primitive |
| I3 | `scope::strict_fetch` / `safe_http` network clients | `src/scope.rs`, `src/safe_http.rs`, `reqwest` usage in multiple modules | bridge/unix_ipc fetch paths, FFI, services | Network | **CONDITIONAL** | RoE/allowlists, URL/domain policy | Fail-closed for disallowed/external targets as implemented; exact allowlist coverage **UNKNOWN** | `READ_ONLY` or `AGENT_EFFECTFUL` depending on target/policy (egress) |
| I4 | `local_policy` iptables/ss commands | `src/local_policy.rs` `Command::new("iptables"|"ss")` (`:125,140,144,151,162,177,253`) | Policy enforcement routines | Root/cap_net_admin typically required | **UNKNOWN** runtime reachability | OS tooling/privileges | No IOCAFL mediation observed | `AGENT_EFFECTFUL` (system/network policy mutation) |
| I5 | Voice subprocesses (`piper`, `aplay`) | `src/voice.rs` (`:11,36`) | Voice/speak paths | Local process/audio device | **CONDITIONAL** | binaries/models/audio device | Not authorization-gated by IOCAFL | `AGENT_EFFECTFUL` (local side effect) |

#### J. Daemon core runtime process/file/sensor sinks

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| J1 | Spawn Julia brain subprocess | `src/main.rs` `Command::new(&config_read.julia_path)` spawn/monitor/kill/ps (`:909,1034,1129,2365`) | Daemon supervisor | Process management | **PROVEN** | Julia path, project args, env | Internal runtime control | `INTERNAL_RUNTIME` |
| J2 | Ambient sensor process probes | `src/ambient_sensor.rs` `tokio::process::Command::new("xdotool")` (`:167,176`) | Ambient sensing loop | User session/X11 tools | **PROVEN** (ambient manager started) | xdotool availability/display | Observation only | `READ_ONLY` |
| J3 | Watchdog kill | `src/hardware/watchdog.rs` `std::process::Command::new("kill")` (`:363`) | Hardware watchdog logic | Signal processes | **CONDITIONAL** | Hardware/runtime state | Safety mechanism | `INTERNAL_RUNTIME` / safety |
| J4 | Database/filesystem state | `src/database.rs` SQLite open/WAL/schema/migrations and blob storage (`MemoryDatabase::new`), `src/config.rs` directory creation, many `OpenOptions::new().append/create/write` across modules | Runtime services | Daemon fs access | **PROVEN** for DB/config use paths | `db_path`, data/log dirs | No IOCAFL ledger/receipt schema present | `INTERNAL_RUNTIME` persistence (candidate for canonical persistence, but currently separate concerns) |
| J5 | Token replay cache (sled) | `src/token_cache.rs` optional feature-backed embedded KV | Flow/token consumers if enabled | fs | **CONDITIONAL** (`token_cache` feature/use) | storage path | Replay detection aid | `INTERNAL_RUNTIME` |
| J6 | Sensor/IPC sockets (Unix/TCP/UDP) creation and IO | `ipc_server`, `sensor_server`, `bridge_protocol` (if wired), `action_listener` (if wired), `unix_ipc`, root `src/main.rs` UDP bind (`:173`) | Runtime/services | Socket namespace/fs/net | **PROVEN** for started services | socket paths/ports | Transport-level checks only | `INTERNAL_RUNTIME` communication |

#### K. Hardware / GPIO / MQTT / device adapters

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| K1 | Emergency GPIO / sysfs GPIO / relay control in daemon | `src/hardware/emergency_gpio.rs`, `src/hardware/heartbeat.rs`, `src/hardware/mod.rs` | Hardware init/safety routines (`init_hardware`, kill-chain/emergency paths) | `/sys/class/gpio`, privileged hw access on target | **CONDITIONAL** (hardware present + init success; falls back/simulates in some environments) | GPIO pin availability, sysfs | Safety-oriented controls, not IOCAFL-authorized agent actions | `INTERNAL_RUNTIME` / safety-critical hardware effect (must remain non-bypassable and SIM-isolated for IOCAFL) |
| K2 | TPM operations | `src/hardware/tpm.rs` (FFI references in `ffi.rs`) | Hardware/security routines | TPM device access | **CONDITIONAL** (`hardware-security` feature / hardware present) | TPM stack | Hardware-bound operations | `INTERNAL_RUNTIME` / security |
| K3 | `gpio-bridge` Python process (separate component) | `gpio-bridge/{main.py,heartbeat_monitor.py,actuator_controller.py,emergency_handler.py,comms.py,config.yaml}`: RPi.GPIO/mock GPIO writes, serial `/dev/ttyS0` and TCP server/client comms, actuator lockdown, network/power relay control | Host/Warden comms commands, emergency/heartbeat signals | Raspberry Pi GPIO, serial device, TCP ports, physical actuators/power/network relays | **UNKNOWN** in this workspace runtime (deployment-specific; mock mode possible). Static code is fully effectful. | `config.yaml`, `GPIO_BRIDGE_*` env vars, pyserial, hardware | Command parsing/callback structure; no IOCAFL receipt boundary; can perform physical lockdown/actuation | **AGENT_EFFECTFUL** / safety-critical hardware control (out-of-daemon-process) — **UNKNOWN** deployment reachability |
| K4 | MQTT in action listener (if wired) | see C2 | action listener clients/telemetry | network | **STATIC-ONLY** | `legos/mqtt.json` | config gate | `AGENT_EFFECTFUL` when enabled |
| K5 | Lego discovery filesystem scan/registration | `src/lego_discovery.rs` scans `/opt/itheris/legos`, reads JSON, registers capabilities with kernel if provided | `create_lego_discovery_service*`, `discover_and_register` callers | fs read, kernel mutation if wired | **CONDITIONAL/UNKNOWN** (service not shown started in main) | legos directory contents | Parsing/registration only; no device actuation by itself | `INTERNAL_RUNTIME` / `READ_ONLY` |

#### L. Julia adaptive-kernel (`adaptive-kernel/**`) — large surface, partially traced

| ID | Sink / effect | Location (representative evidence) | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| L1 | Process execution / shelling / pipelines | `run(...)`, `Cmd(...)`, `pipeline(...)`, backtick commands across `execution/CapabilityExecutor.jl`, `sandbox/ExecutionSandbox.jl`, `perception/{vision,voice}/*.jl`, `evolution/SandboxRunner.jl`, `integrations/email`, etc. (1289+ static matches for run/Cmd/pipeline/ccall/dlopen/open/write/connect patterns) | Cognitive runtime, capabilities, agents, evolution, perception pipelines | User-space process/fs/device access of Julia runtime | **UNKNOWN** (many modules; runtime activation path-dependent) | Tool availability (`ffmpeg`, `tesseract`, `imagemagick`, `aplay`, shell utils), env, socket paths | Some modules route through Rust FFI/capability checks (e.g. `safe_shell.jl`/`safe_http_request.jl`/`write_file.jl` call Rust/FFI and fail closed when unavailable), but **not all `run/Cmd/pipeline` sites were traced to IOCAFL boundary** | `AGENT_EFFECTFUL` (where executed) / `UNKNOWN` per site |
| L2 | FFI to Rust daemon/library (`ccall`, `Libdl.dlopen`, shared-memory/shm ops) | `kernel/ipc/RustIPC.jl`, `kernel/security/Crypto.jl`, `kernel/metrics_service.jl`, `src/CognitiveRuntime.jl` (`malloc_trim`), etc. | Julia brain/runtime | In-process calls into Rust lib + shm/syscalls | **CONDITIONAL/PROVEN** for RustIPC-based runtime integration (widely used) | `LIBITHERIS` path, shm/socket availability, secrets/bootstrap env | Rust-side checks vary by exported function; **FFI is a bypass risk if direct effectful exports remain callable** | `INTERNAL_RUNTIME` control + potential `AGENT_EFFECTFUL` via G1-G3 |
| L3 | Network/socket/MQTT/HTTP clients | `kernel/ipc/ZMQBridge.jl`, socket connectors, `safe_http_request.jl` (FFI-routed), perception/integration modules, sensors (static pattern matches) | Cognitive agents/integrations | Network/file descriptors | **UNKNOWN** per module | Endpoints, credentials, brokers | Mixed; `safe_http_request.jl` attempts sovereign Rust FFI path/fail-closed, others **UNKNOWN** | `AGENT_EFFECTFUL` or `READ_ONLY` (`UNKNOWN`) |
| L4 | Filesystem/database writes | SQLite/persistence modules (`persistence/*`, `SQLiteMemory.jl` etc.), capability/file modules | Runtime/memory subsystems | fs | **UNKNOWN** | DB paths | Internal persistence vs agent-controlled writes **UNKNOWN** per path | `INTERNAL_RUNTIME` or `AGENT_EFFECTFUL` (`UNKNOWN`) |
| L5 | Capability scripts in `adaptive-kernel/capabilities/*.jl` (safe_shell/safe_http/write_file/observe_*) | capability modules dispatch requests | Action/capability executor | Depends on capability | **CONDITIONAL** | executor wiring, Rust availability | Some fail-closed without Rust brain/FFI; policy enforcement delegated partially to Rust/Juila checks | `MIXED` (`READ_ONLY` observers, effectful writers/executors with partial controls) |

#### M. Python, root crate, UI/TUI, scripts, tests (non-daemon or auxiliary)

| ID | Sink / effect | Location | Caller / originating interface | Privileges | Reachability | Config deps | Current auth controls | Class |
|---|---|---|---|---|---|---|---|---|
| M1 | Root `itheris-warden` binary (`src/main.rs`, separate crate) | spawns Julia (`Command::new("julia")`), UDP socket bind/recv, dispatches `SHELL`/`NETWORK`/`LLM_REASON` actions, executes shell via allowlisted `Command::new` | Standalone process entrypoint | Local process/network | **UNKNOWN** in IOCAFL daemon runtime (different binary/crate) | env/config, allowed binaries, `llama-cpp` feature | LEP gate, shell allowlist, localhost-only network handler checks | `AGENT_EFFECTFUL` in that binary's context |
| M2 | `src/handlers/network.rs`, `src/feed_gateway.rs`, `src/handlers/gateway.rs` | reqwest client, URL handling, feed fetch/sanitize, file writes to incoming/archive dirs | Root crate handlers | network/fs | **UNKNOWN** runtime integration with daemon | feed config, local-only policy | localhost-only URL checks in webhook handler; feed gateway writes files | `AGENT_EFFECTFUL` / `READ_ONLY` (mixed) |
| M3 | `ui/itheris-comm` TUI client | `ui/itheris-comm/src/{main.rs,ipc.rs,perception.rs}` uses Unix sockets, process probes (`xdotool`) | User-launched UI | user process | **STATIC-ONLY** relative to daemon authorization boundary | socket path | Client-side; not an authority | `READ_ONLY` / local tooling |
| M4 | `tui/` crate | `tui/src/main.rs` gRPC client, process management (`kill`) | User-launched TUI | user process | **STATIC-ONLY** | gRPC endpoint, PIDs | Client-side | `INTERNAL_RUNTIME` tooling / local effect |
| M5 | `gpio-bridge/*.py` | see K3 | separate host process | hardware/serial/tcp | **UNKNOWN** deployment | config/env/hardware | none IOCAFL | `AGENT_EFFECTFUL` |
| M6 | Scripts/tools/tests (`test_*.py`, `scripts/*`, `probe_brain.py`, `ipc_stress_test.py`, `verify_fixes.py`, `julia llm/*.py`, etc.) | sockets, subprocess, file/network operations | manual/CI/dev invocation | developer/user context | **STATIC-ONLY** (not production daemon paths unless invoked) | varies | none relevant | `UNKNOWN`/tooling (not part of runtime authority boundary, but must not be confused with production paths) |

### 2.5 Explicit unknown / not-fully-traced paths (must not be silently excluded)

| Area | Why unknown | Required follow-up before claiming closure |
|---|---|---|
| gRPC RPC handler bodies (`grpc.rs`) beyond inspected regions | Large service implementation; per-RPC side effects not exhaustively traced | Full handler-to-sink call graph, especially proposal/confirmation/containment/recovery and any command execution/network/fs hooks |
| All ZMQ message types except inspected `launch_app`, chat, `execute_shell`, ping | Protocol surface broader than sampled | Enumerate every `msg_type`/command branch and classify |
| `action_listener` full runtime behavior when wired | Listener not started in daemon main; many branches partially read | Decide wire/disable/remove; audit all branches if enabled |
| `bridge_protocol` full runtime behavior when wired | Unwired in daemon main | Same as above |
| `lego_discovery`, `task_orchestrator`, `capabilities/*` call sites | Definitions exist; dispatch/orchestration into them not fully traced | Trace from all started components (IPC/ZMQ/gRPC/orchestrator/scheduler/FFI) |
| Julia adaptive-kernel per-module runtime reachability | 1200+ static sink-like matches; architecture is modular with dynamic dispatch/includes | Build call graph from actual cognitive runtime entrypoints (`CognitiveRuntime.jl`, orchestrators, capability executor, agent dispatch) to concrete effectful primitives |
| Python `gpio-bridge` deployment topology and any other device adapters | Separate process/possibly separate host; not started by daemon | Document deployment wiring and enforce SIM isolation at integration boundary |
| Dynamic plugins loaded by `unix_ipc::LoadPlugin` / FFI consumers | Arbitrary native code at runtime | Treat as unconstrainable in-process unless moved out-of-process and capability-scoped |
| `root src/main.rs` crate interaction with `itheris-daemon` | Separate binary; potential overlapping concepts | Confirm whether used in IOCAFL deployment; if yes, include in authority boundary |
| `ui/`, `tui/`, scripts/tests as potential operator tooling | Not runtime authority, but can trigger actions | Exclude from agent authority path; document as operator/developer interfaces |

### 2.6 Stage 0 conclusion

- The execution surface is **large and multi-process/multi-language** (Rust daemon, Julia runtime, Python GPIO bridge, optional plugins, auxiliary binaries).
- **Multiple proven or statically-present direct effectful sinks bypass a unified mandatory execution boundary** (notably A2, D2/D3/D6, E2/E3, G1-G3, and conditional/unwired B/C paths).
- Current `kernel.approve` and `flow_integrity`/LEP mechanisms provide partial policy checks but do **not** satisfy IOCAFL invariants (no canonical envelope bound to exact entity/cycle/proposal/payload/policy/backend, no cryptographic authenticated receipt contract as specified, no durable atomic single-use consumption tied to execution, no independent SIM ledger/gateway).
- Safe timeout/termination guarantees are incomplete in inspected primitives (`safe_shell::execute_with_timeout`, `sandbox::execute_timed`).
- **Stage 0 gate for implementation start:** proceed only via constrained vertical slice after ADR acceptance; unresolved unknowns remain release blockers for claiming full remediation.

## 3. Architecture Decision Record

### ADR-01: Trust boundary

#### Options considered

| Option | Description | Strengths | Weaknesses |
|---|---|---|---|
| **A. Rust authority and execution gateway in the same daemon process** | `ExecutionAuthority` and `ExecutionGateway`/SIM adapter live inside `itheris-daemon` process; other components request authorization via IPC/API. | Lower integration complexity; reuses existing daemon, storage, config, and transport infrastructure; fastest path to a provable vertical slice. | **Cannot provide a strong boundary against in-process native code:** FFI exports (G1-G3), `libloading` plugins (D3), any linked native library, or memory-unsafe/compromised in-process component can bypass Rust checks and reach OS/device sinks directly. Subprocesses spawned by the same compromised component may also inherit ambient authority. |
| **B. Separate authority and privileged execution process** | A minimal privileged **Execution Broker** process owns keys, receipt ledger, and the only credentials/interfaces to SIM/LIVE adapters/sinks; untrusted agent/runtime processes (Julia brain, plugin hosts, UI helpers) hold no direct actuator access and can only submit signed/identified requests over an authenticated local channel. Authority (policy + signing/reservation) may be co-located with broker or further separated. | Strongest enforceable OS boundary: direct FFI calls in the brain process cannot invoke privileged sinks in another process; plugin compromise is containable if plugins run out-of-broker; adapter credentials and hardware interfaces are not ambient in agent space. Aligns with fail-closed and least-privilege goals. | Higher operational complexity (process supervision, IPC protocol, bootstrap, key custody, crash recovery across processes), but largely necessary given existing in-process FFI/plugin/native-code exposure. |

#### Decision (recommended)

**Recommend Option B as the target security architecture**, implemented incrementally:

1. **Target (required for enforceable boundary):** a separate privileged **Execution Broker** process that is the *only* holder of:
   - receipt signing private key access (or an HSM/KMS-backed signing interface),
   - authorization ledger write authority for consumption transitions,
   - SIM actuator adapter credentials/interface,
   - (future, out of IOCAFL SIM scope) LIVE adapter interfaces.
   The broker exposes a narrow, authenticated, local-only API: `authorize`, `reserve_and_execute_sim`, `report_execution_outcome`, and read-only audit queries as needed.

2. **Interim (vertical-slice enabling, explicitly weaker):** implement authority + gateway logic in `itheris-daemon` as a **single mandatory code path** for remediated sinks, while simultaneously disabling/denying all direct bypass APIs in that process. This is acceptable only as a transitional step for proving protocol semantics in SIM; it **must not** be described as a strong in-process isolation boundary.

#### Rationale and boundary enforcement

- **Direct FFI:** in-process FFI exports that perform effects (G1-G3, and any other effectful exports discovered) cannot be made unreachable to a loaded native caller; therefore they must be (a) removed/disabled for agent-effectful use, or (b) converted to broker-client calls that require a broker-issued receipt. Under Option B, Julia/plugin code calling into a local shim cannot obtain actuator side effects because the shim has no sink access.
- **Native plugins (`libloading` / D3):** loading untrusted native plugins into the authority/broker process is incompatible with a strong boundary. **Decision:** prohibit in-process agent/plugin loading in privileged processes; run plugins (if retained) in an unprivileged sandboxed helper process with no direct sink credentials and no signing key access, communicating only via vetted IPC. Until such isolation exists, `LoadPlugin` must remain `BLOCKED`/fail-closed.
- **Independent subprocesses:** subprocesses must not inherit secrets, device fds, writable actuator sockets, or ambient network routes to protected targets. The broker performs execution on behalf of authorized requests (SIM adapter) or launches tightly constrained workers with minimal environment; agent-spawned subprocess APIs (D2, E2, H1 direct shelling paths) must be mediated or denied.
- **Residual in-process risk (explicit):** Option A/interim cannot prevent a compromised `itheris-daemon` (or any process holding the key/sink access) from misusing its own privileges. Key confinement to broker + OS-level separation is required to reduce this class.

#### Consequences

- Vertical slice can be delivered first inside daemon for speed, but ADR requires a tracked migration to Option B before claiming strong enforcement against native/FFI/plugin threats.
- Any effectful path that cannot be routed through the broker/gateway in the target architecture must be `BLOCKED`.

### ADR-02: Canonical shared types

#### Existing crate/layout analysis

| Crate/module | Relevant existing types | Suitability |
|---|---|---|
| `itheris-daemon` (`src/types.rs`, `src/kernel.rs`, `src/bridge_protocol.rs`, `src/flow_integrity.rs`, `src/task_orchestrator.rs`, `src/ipc_server.rs`) | `CapabilityRequest`, `KernelAction`, `ApprovalResult`, `FlowToken`, bridge/task IPC structs, ad-hoc action payloads | Rich domain types but daemon-centric and currently inconsistent/duplicative; not a neutral shared contract crate. |
| root `itheris-warden` (`src/*`) | Separate binary models (`UipPayload`, handlers config) | Different crate/binary; not canonical for daemon↔Julia↔Python IOCAFL contract. |
| `ui/itheris-comm`, `tui` | Client/view models | UI-specific; must consume, not define, authority contract. |
| `adaptive-kernel` (Julia), `gpio-bridge` (Python), `legos/*.json` | JSON payloads, action intents, manifest fields | Currently unversioned/ad-hoc relative to IOCAFL. |

**No existing crate currently provides a complete, versioned, cross-language IOCAFL execution-authorization contract.**

#### Decision

- **Create/standardize a dedicated shared contract crate (recommended name):** `itheris-execution-contract` (new crate under workspace, or `itheris-daemon` sub-crate/module promoted to a reusable crate) containing *only* canonical, serialization-stable types and pure validation helpers (no IO, no sink access, no key custody). Rationale: avoids circular deps and prevents daemon/runtime-specific logic leaking into the contract.
- **Single source of truth for:** `EntityId`, `CycleId`, `ProposalId`, `ExecutionId`, `ActionDigest`, `PolicyVersion`, `ExecutionBackend`, `CanonicalActionEnvelope`, `AuthorizationReceipt`, `ReceiptState`, `ExecutionOutcome`, `ExecutionRecord` (ledger entry), and identifier parsing/validation rules.
- **Daemon, Julia bridge, and Python bridge/adapters must not define competing envelope/receipt schemas.** Existing `KernelAction`/`ApprovalResult`/`FlowToken` may remain as legacy/internal structures during migration but must not be used as IOCAFL authorization artifacts.
- **Proto impact:** `proto/warden.proto` currently has no IOCAFL envelope/receipt messages; future gRPC integration (if any) must map to the canonical contract rather than redefining fields.

#### Canonical type proposal (conceptual)

| Type | Required fields (minimum) | Notes |
|---|---|---|
| `EntityId` | opaque string/UUIDv7-compatible id + kind/tag | Stable identity of acting/owning entity. |
| `CycleId` | monotonic or unique per-entity cycle identifier | Binds authorization to cognitive/runtime cycle. |
| `ProposalId` | unique proposal identifier | Binds to originating proposal; unique with `(entity_id, cycle_id)` per policy. |
| `PolicyVersion` | semantic/version string + hash of active policy bundle | Receipt invalid if policy changes. |
| `ExecutionBackend` | enum `{ Sim, Live }` | **IOCAFL phase accepts/executes `Sim` only.** |
| `CanonicalActionEnvelope` | `contract_version`, `entity_id`, `cycle_id`, `proposal_id`, `action_kind`, `target`, `canonical_payload` (bytes/structured), `payload_hash` (algorithm-tagged), `policy_version`, `execution_backend`, `requested_at`, `expires_at`, `nonce`/`envelope_id` | Canonicalized before digest/signing; no ambiguous map ordering. |
| `ActionDigest` | `algorithm` + bytes/hex of digest over canonical encoding | Binds receipt to exact payload. |
| `AuthorizationReceipt` | `contract_version`, `receipt_id`, `authority_id`, `issued_at`, `expires_at`, `envelope_digest`, all bound identifiers, `policy_version`, `execution_backend`, `state`/reservation context, `signature` | Authenticated; verifiable without mutable external context except published verification key + revocation/policy state. |
| `ExecutionId` (`exec_id`) | stable unique id assigned at reservation/start | Idempotency key for retries/recovery. |
| `ExecutionOutcome` / ledger record | `exec_id`, `receipt_id`, `state`, timestamps, backend, SIM actuator observation/result summary, error/denial reason, correlation ids | Independent append-only execution history. |

#### Versioned serialization contract

- **Encoding:** deterministic canonical binary or canonical JSON with explicit rules (UTF-8, sorted object keys where applicable, no insignificant whitespace ambiguity, explicit integer/string forms, fixed field names, explicit enum string values). **Decision:** prefer **CBOR with canonical ordering** or **JCS-canonicalized JSON** for cross-language determinism; final choice must be made with available deps and test vectors. The chosen encoding must be specified as `contract_version` + `encoding` + `hash_alg`.
- **Digest algorithm:** `SHA-256` (already available in repo via `sha2`) over `contract_version || canonical_encoded_envelope_core_fields` (exact field list and domain-separation tag to be frozen in contract spec/tests).
- **Signature payload:** sign the digest plus receipt metadata domain tag (not raw ambiguous structs). Receipt verification must recompute envelope digest from the presented envelope and compare to signed digest.
- **Compatibility/versioning:** additive fields only in minor revisions; breaking changes require `contract_version` bump and dual-parse window only if explicitly planned. Unknown required fields in a newer version must fail closed.
- **Cross-language parity:** publish golden test vectors (envelope bytes, digest, signature input) shared by Rust, Julia, and Python tests in implementation phase.

### ADR-03: Cryptographic authority

#### Observed current state (evidence)

- `kernel.rs` emits `warden_signature: Some("SIGNATURE".into())` on approval — **placeholder, non-cryptographic**.
- `flow_integrity.rs` supports HMAC-SHA256-based token/signing primitives using env-provided or generated secrets (`JARVIS_FLOW_INTEGRITY_SECRET`, `ITHERIS_SECURE_KEY` referenced; random fallback warned in code) — symmetric, process-local/shared-secret style, not equivalent to an external-verifiable asymmetric receipt authority.
- `ed25519-dalek` (v2) is already a dependency in `itheris-daemon/Cargo.toml`; FFI exposes keygen/sign/verify helpers (`ffi.rs`).
- `secrets.rs` provides AES-256-GCM + Argon2id vault primitives; TPM integration is feature-gated/conditional elsewhere (`hardware-security`, `tpm`).

#### Decision

| Concern | Decision | Rationale |
|---|---|---|
| **Signing algorithm** | **Ed25519** (RFC 8032) for IOCAFL authorization receipts | Already available (`ed25519-dalek`), fast, deterministic, small signatures/keys, widely supported in Rust/Julia/Python; suitable for local service signatures. No custom crypto. |
| **Receipt integrity binding** | `SHA-256` digest of canonical envelope (ADR-02) included in signed receipt payload | Binds authorization to exact payload/identifiers/policy/backend. |
| **Key type/ownership** | Ed25519 private key owned exclusively by the **Execution Authority/Broker** process (target Option B). Never exported to Julia, Python, UI, plugins, or untrusted subprocesses. | Prevents agent-side forgery and limits blast radius. |
| **Verification key distribution** | Public verification key published as read-only configuration/material: pinned file under daemon-controlled config/data dir (e.g. `authority_pubkey`), exposed via read-only status endpoint/IPC if needed, and embedded/pinned in SIM adapter/gateway verifier config. Include `key_id`/fingerprint in receipts. | Allows gateway/adapters/auditors to verify without private-key access. |
| **Key generation/provisioning** | Generated offline or at first secure bootstrap by an admin/bootstrap tool (not by agent request) using OS CSPRNG (`getrandom`/`OsRng` already in use). Private key stored encrypted-at-rest in a protected keystore; unlocked only to broker at startup. Preferred: OS keyring/TPM-sealed blob (`hardware-security`) when available; fallback: file with strict permissions (0600), owned by broker user, on trusted local storage, encrypted with a passphrase/key-encryption-key provisioned out-of-band. | Avoids embedded keys and insecure defaults. |
| **Boot identity** | Authority boot produces an `authority_id` = hash/fingerprint of verification key + `boot_epoch`/instance id; logged and included in receipts and ledger entries. | Supports audit correlation and restart detection. |
| **Rotation** | Support overlapping validity via `key_id`: publish new verification key, start issuing with new key, retain old public key for verification of in-flight/unsettled receipts until expiry/reconciliation window closes, then retire. Rotation triggered by admin procedure or scheduled policy; **no agent-triggered rotation**. | Limits key lifetime without breaking crash recovery. |
| **Revocation** | Maintain a signed/local revocation list or monotonic revocation epoch in canonical persistence (ADR-06): revoked `key_id` or `receipt_id` ranges/epochs cause fail-closed denial on verification/resume. Emergency revocation = stop broker + rotate key + invalidate outstanding reservations per ADR-04. | Required for compromised-key/key-roll response. |
| **Validation rules** | Verify signature, `key_id` not revoked, receipt not expired, `execution_backend == Sim` for IOCAFL, policy version active, digest matches presented envelope, identifiers match request, state allows execution, and ledger reservation/consumption constraints hold. Any failure => `DENY`, no side effect. | Enforces stated invariant. |

#### Limitation / blocked capability (explicit)

- **Secure key provisioning may not be available in all environments** (no TPM, no secure secret store, filesystem permissions/user separation not guaranteed). In such environments the implementation must **fail closed for IOCAFL effectful authorization** (refuse to issue executable SIM receipts) and report the missing provisioning prerequisite; it must **not** fall back to embedded keys, hardcoded keys, world-readable key files, or placeholder signatures.
- Existing symmetric env-secret mechanisms (`JARVIS_FLOW_INTEGRITY_SECRET`, `ITHERIS_SECURE_KEY`) are **not sufficient** as the IOCAFL receipt authority and must not be repurposed as private signing keys without a reviewed key-management design.

### ADR-04: Receipt lifecycle and crash consistency

#### Durable receipt/execution states

| State | Meaning | Terminal? |
|---|---|---|
| `ISSUED` | Receipt created and signed after successful authorization; not yet reserved for execution. | No |
| `CONSUMED` | Receipt atomically reserved/marked single-use for exactly one `exec_id`; execution not yet started (or start not recorded). | No |
| `EXECUTION_STARTED` | Gateway recorded dispatch/start intent to SIM adapter for `exec_id`. | No |
| `EXECUTION_COMPLETED` | SIM adapter and ledger recorded successful completion outcome for `exec_id`. | Yes (success) |
| `EXECUTION_FAILED` | Execution attempted and definitively failed with recorded outcome (including adapter-reported failure/denial). | Yes (failure) |
| `EXECUTION_UNKNOWN` | Crash/timeout/partition occurred after `CONSUMED` or `EXECUTION_STARTED` with no definitive adapter outcome; **must be treated as non-replayable and fail-closed until reconciled**. | No (requires reconciliation) |

> Additional internal marker allowed: `DENIED` (no receipt consumable for execution) recorded in audit/ledger for correlation, but not a consumable authorization state.

#### State machine (proposed)

```text
                         +------------------+
 authorization success   |      ISSUED      |
------------------------>| (signed receipt) |
                         +--------+---------+
                                  |
                      atomic reserve/consume(tx)
                      + uniqueness + nonce + exec_id
                                  |
                                  v
                         +------------------+
                         |     CONSUMED     |
                         +--------+---------+
                                  |
                         record dispatch/start
                                  |
                                  v
                         +------------------+
                         | EXECUTION_STARTED|
                         +---+----------+---+
                             |          |
                    success  |          | definitive failure/deny
                             v          v
                   +----------------+  +------------------+
                   |EXECUTION_COMPLETED|  | EXECUTION_FAILED |
                   +----------------+  +------------------+

          crash/timeout after CONSUMED or EXECUTION_STARTED
          without definitive outcome  ---------------------->  +------------------+
                                                              | EXECUTION_UNKNOWN|
                                                              +------------------+
                                                                       |
                                                          reconciliation (admin/probe)
                                                             /                    \
                                                    resolved completed        resolved failed/
                                                                              or remain blocked
```

#### Design rules

- **Atomic receipt reservation/consumption:** perform in one local persistence transaction: verify receipt valid/unexpired/unrevoked/unconsumed, verify `(receipt_id, envelope_digest, proposal_id, cycle_id, entity_id, policy_version, backend, nonce)` uniqueness, allocate stable `exec_id`, transition `ISSUED -> CONSUMED` (or create consumed reservation), persist ledger row with `exec_id` and idempotency key. This transaction is the **single-use gate**.
- **Persistent nonce and approval uniqueness:** enforce unique constraints/indexes on `receipt_id`, `nonce` (scoped as defined), and `(entity_id, cycle_id, proposal_id, action_digest, policy_version, execution_backend)` for active/issued authorizations as policy requires. Replay or duplicate reservation attempts must fail closed.
- **Stable `exec_id`:** generated once at reservation and immutable; all retries/idempotent checks key on `exec_id` and/or `receipt_id`.
- **Idempotency behavior:** if a caller retries with the same authenticated request context after `CONSUMED/STARTED/COMPLETED/FAILED/UNKNOWN`, gateway returns the recorded ledger state/outcome; it must **never** create a second actuator invocation for the same consumed receipt.
- **Crash recovery:**
  - On broker/gateway restart, scan non-terminal ledger states.
  - `ISSUED` unused and unexpired may remain usable only if policy allows and policy/key still valid; otherwise expire/invalidate.
  - `CONSUMED`/`EXECUTION_STARTED` without definitive outcome become/remain `EXECUTION_UNKNOWN` until reconciled.
  - Recovery must be fail-closed: no automatic re-execution.
- **Uncertain execution reconciliation:** because SIM adapter effects may or may not have occurred at crash boundary, reconciliation requires querying the **independent SIM execution ledger/actuator observation store** by `exec_id`. If outcome is provably completed or not executed, transition to terminal state accordingly; if ambiguous, keep `EXECUTION_UNKNOWN` and deny replay.
- **Policy-version invalidation:** receipts bound to inactive/superseded `policy_version` cannot be reserved/executed; unconsumed issued receipts may be marked invalid/expired by policy rollover process.
- **Authority restart behavior:** restart increments `boot_epoch`/instance correlation id; signing capability unavailable until key unlocked/provisioned (fail closed). Previously consumed/unknown records remain durable.

#### Explicit atomicity limitation

**Database receipt consumption and arbitrary actuator execution are not one atomic transaction.** The system can guarantee atomic *reservation/single-use decision* in local persistence and can guarantee idempotent *gateway behavior* given durable state, but it cannot guarantee exactly-once physical-world effects without an actuator that supports atomic commit/compensation. IOCAFL therefore relies on: (1) atomic consume-before-dispatch, (2) stable `exec_id`, (3) independent SIM ledger/actuator observations, and (4) fail-closed `EXECUTION_UNKNOWN` reconciliation.

### ADR-05: SIM/LIVE separation

#### Decision

- **Trusted configuration source:** execution backend mode and adapter endpoints/credentials are defined only in broker/daemon-controlled configuration loaded from trusted local config (e.g. existing config system/environment owned by service operator), validated at startup. For IOCAFL remediation phase, effective backend is hard-constrained to `ExecutionBackend::Sim` by code policy (defense in depth), regardless of incidental config.
- **No client-controlled override:** IPC/gRPC/ZMQ/FFI/bridge/action-listener payloads, Julia/Python requests, env vars supplied by untrusted callers, and plugin inputs cannot select LIVE, cannot supply LIVE endpoints/credentials, and cannot upgrade a SIM receipt to LIVE. Any request indicating `Live` or unknown backend is denied.
- **Separate SIM and LIVE adapters:** define distinct adapter interfaces/implementations (`SimActuatorAdapter`, `LiveActuatorAdapter`) with separate configuration objects and credential stores. IOCAFL build/runtime wires only `SimActuatorAdapter`; `LiveActuatorAdapter` must be unreachable/uninstantiated in this phase.
- **Receipt binding:** `AuthorizationReceipt.execution_backend` and `CanonicalActionEnvelope.execution_backend` must both be `Sim` and must match; gateway rejects mismatches. SIM receipts cannot authorize LIVE dispatch (and vice versa) by type/value check and by adapter isolation.
- **Missing SIM configuration fails closed:** if SIM adapter config, SIM ledger path, or required SIM identity material is missing/invalid, authority/gateway denies all IOCAFL effectful requests and reports blocked state.
- **No real actuator interfaces in IOCAFL process:** veto gate's current real HTTP device path (A2), MQTT publish to real brokers, GPIO/relay/serial hardware bridges, and any LIVE network/device adapters must not be reachable from IOCAFL-authorized execution. In the vertical slice, only the in-process or broker-local **SIM actuator** (recording invocations/outcomes to an independent ledger) may be invoked.
- **GPIO bridge / external device services:** treated as LIVE-capable infrastructure; IOCAFL boundary must not forward commands to `gpio-bridge` comms/hardware channels. Integration, if any, requires explicit SIM stubs with independent ledgers.

### ADR-06: Persistent state

#### Observed current persistence mechanisms

- SQLite via `rusqlite` for memory/experiences (`src/database.rs`, `MemoryDatabase`) and other stores (`user_store`, `rbac`, `secure_session`, `user_session` references).
- Optional sled token cache (`src/token_cache.rs`, feature-gated).
- Filesystem logs/audit/event files (`events.log`, diagnostics, blackbox, path/seccomp audits) and various append-only or ad-hoc writes.
- Shared memory IPC region (`src/shared_memory.rs`, `/dev/shm/itheris_ipc`) — transient transport/state, not durable authority state.

#### Decision

- **Canonical persistence model for IOCAFL security state:** a single **SQLite database** (WAL mode) managed by the authority/broker process as the canonical store for:
  - authority boot/identity metadata (`authority_id`, `key_id`, verification key fingerprint, boot epochs),
  - issued receipts metadata (or receipt references) and envelope digests/bindings as needed for audit,
  - **authorization consumption/reservation state** and nonces/uniqueness constraints,
  - **execution ledger** (`exec_id`, `receipt_id`, state transitions, timestamps, backend, outcome, SIM observation refs),
  - idempotency records and reconciliation markers,
  - policy version records/activation state relevant to validation,
  - checkpoints/recovery cursors needed for restart reconciliation.
- **Rationale:** SQLite/rusqlite is already in use, supports atomic transactions/constraints, WAL durability, and local operational simplicity; avoids introducing a second durable source of truth.
- **Do not create another disconnected persistence implementation:** sled token cache and ad-hoc log files may continue for legacy/diagnostic purposes but must not become authoritative for IOCAFL single-use or execution truth. If token replay caching is needed, it should be derived from or consolidated with canonical ledger constraints (or explicitly documented as non-authoritative).
- **Schema/placement:** prefer a dedicated DB file (e.g. under `ITHERIS_DATA_DIR`, `iocafl_authority.db`) or a clearly namespaced schema within an agreed database, owned and writable only by broker/authority process. Migration/version table required.
- **Durability requirements:** `PRAGMA journal_mode=WAL`, `synchronous` set per durability policy (recommend `FULL` for consumption/ledger transactions), foreign keys/unique indexes for `receipt_id`, `exec_id`, `nonce`, and binding tuples. Checkpointing coordinated with SQLite WAL checkpoints.
- **Independence of execution ledger:** the SIM actuator must produce an **independent observation record** (separate table/append-only log/file namespace or distinct integrity domain) keyed by `exec_id` that the gateway/authority reads for reconciliation but does not trust as a substitute for its own consumption decision. (Same DB engine is acceptable if logically separated and write paths are controlled; physical separation is stronger and preferred if feasible.)

## 4. Trust-boundary diagram (proposed)

```text
+-----------------------------------------------------------------------------------+
|                        UNTRUSTED / LESS-TRUSTED DOMAIN                            |
|                                                                                   |
|  +-------------------+   +-------------------+   +-----------------------------+  |
|  | Julia Brain       |   | Plugins / Scripts |   | UI/TUI/External Clients     |  |
|  | (adaptive-kernel) |   | (if any, sandbox) |   | (ZMQ/gRPC/UDS as allowed)   |  |
|  | - proposals only  |   | - no sink creds   |   | - no sink creds             |  |
|  | - no private key  |   | - no private key  |   | - no private key            |  |
|  +---------+---------+   +---------+---------+   +--------------+--------------+  |
|            |                       |                            |                 |
|            |   CanonicalActionEnvelope (contract vX) / requests|                 |
|            +-----------------------+----------------------------+                 |
|                                    | authenticated local IPC (target Option B)  |
+------------------------------------|----------------------------------------------+
                                     v
+-----------------------------------------------------------------------------------+
|                     PRIVILEGED EXECUTION BROKER (target, Option B)                |
|  +---------------------+    +----------------------+    +-----------------------+ |
|  | Execution Authority |    | Mandatory Gateway    |    | Canonical Persistence | |
|  | - policy evaluation |--->| authorize_and_execute|--->| SQLite WAL: receipts, | |
|  | - Ed25519 signing   |    | - verify receipt     |    | nonce uniqueness,     | |
|  | - key custody       |    | - atomic consume     |    | exec ledger, states   | |
|  +---------------------+    | - idempotency        |    +-----------------------+ |
|                              +----------+-----------+                            |
|                                         | dispatch (SIM only, IOCAFL)            |
|                                         v                                        |
|                              +----------------------+                             |
|                              | SIM Actuator Adapter |                             |
|                              | - no real device IO  |                             |
|                              | - records invocation |                             |
|                              +----------+-----------+                             |
|                                         |                                        |
|                                         v                                        |
|                              +----------------------+                             |
|                              | Independent SIM      |                             |
|                              | Execution Ledger /   |                             |
|                              | Observation Store    |                             |
|                              +----------------------+                             |
|                                                                                   |
|  LIVE Adapter: NOT INSTALLED / NOT REACHABLE in IOCAFL phase                      |
+-----------------------------------------------------------------------------------+
                                     X
                     no direct path / no credentials / fail closed
                                     X
+-----------------------------------------------------------------------------------+
|                         REAL ACTUATORS / LIVE TARGETS                            |
|        HTTP devices, MQTT brokers, GPIO/serial/power relays, external nets        |
|                     (OUT OF SCOPE for IOCAFL SIM execution)                       |
+-----------------------------------------------------------------------------------+

Interim (weaker, transitional): Authority/Gateway/Adapter may be co-located inside
`itheris-daemon` (Option A) only if all direct bypass sinks are removed/blocked in
that process; this does NOT protect against in-process FFI/native/plugin compromise.
```

## 5. SIM/LIVE architecture (proposed)

| Aspect | SIM (IOCAFL) | LIVE (future, not IOCAFL) |
|---|---|---|
| Adapter | `SimActuatorAdapter` only | Separate `LiveActuatorAdapter`, separately configured/credentialed |
| Configuration | Trusted local config; missing/invalid => fail closed; hard policy clamp to SIM | Explicitly enabled trusted config + operational controls; never default |
| Authorization | Receipt `execution_backend == Sim` required | Receipt `execution_backend == Live` required |
| Client influence | None on backend selection or target routing | None |
| Observability | Deterministic invocation records + independent SIM ledger | Real execution records with actuator-specific reconciliation semantics |
| Reachability from IOCAFL paths | Only SIM adapter callable via gateway | Unreachable/absent |

## 6. Persistence design (proposed)

```text
Canonical SQLite (WAL, broker-owned)
  - authorities / keys metadata        (key_id, pubkey_fingerprint, authority_id, boot_epoch, revoked flags/epochs)
  - policies                           (policy_version, hash, active window)
  - receipts                           (receipt_id, envelope_digest, entity/cycle/proposal, backend, policy_version, issued/expiry, nonce, signature_ref/meta, state)
  - receipt_uniqueness / nonces        (unique constraints for anti-replay)
  - execution_ledger                   (exec_id PK, receipt_id FK/unique, state, started_at/completed_at/failed_at, outcome, reason, correlation)
  - idempotency_index                  (request binding -> exec_id/receipt_id)
  - reconciliation_queue/markers       (EXECUTION_UNKNOWN tracking)
  - schema_migrations

Independent SIM observation store (logically separate; same DB namespace allowed only with strict write-path separation)
  - sim_invocations                    (exec_id, receipt_id, action_digest, invoked_at, deterministic result/observation, invocation_count)
```

**Invariants:** single-use enforced by transaction + unique constraints; ledger is append/state-transitioned under controlled authority; SIM observation count for denied requests must remain zero (asserted by tests).

## 7. First vertical-slice implementation plan (proposed, not implemented)

### 7.1 Slice goal

Prove one end-to-end SIM-only path: `cortex_action proposal -> canonical envelope -> Rust authority -> authenticated receipt -> execution gateway -> receipt validation/consumption -> SIM actuator -> independent execution ledger`.

### 7.2 Target path selection

- **Primary candidate:** replace/remediate IPC `cortex_action` handling (A2, `ipc_server.rs` + `veto_gate.rs`) because it is a proven, direct, high-value bypass to a real HTTP actuator today.
- **Vertical-slice scope:** only this remediated intent reaches the new gateway; all other agent-effectful sinks remain denied/blocked or untouched-but-explicitly out of slice (documented) until subsequent stages.

### 7.3 Proposed implementation steps (Stage 1+ execution, future work)

1. **Contract crate/types:** add canonical envelope/receipt/backend/policy/id/digest types and deterministic encoding + SHA-256 digest helpers with golden vectors.
2. **Authority module:** Ed25519 key load/provisioning check, policy evaluation for `cortex_action` SIM mapping, receipt issuance with bound identifiers and expiry.
3. **Persistence:** create canonical SQLite schema for receipts/nonces/ledger/states; implement atomic `reserve_consume(exec_id)` transaction.
4. **SIM adapter + independent ledger:** deterministic SIM actuator recording `exec_id`, envelope digest, mapped action, and invocation counter/timestamp; no `reqwest`/network/device IO.
5. **Gateway:** `authorize_and_execute(envelope, receipt_or_auth_request)` validating signature/digest/bindings/policy/backend/state, consuming once, dispatching SIM, persisting transitions/outcomes.
6. **Route A2 through gateway:** `ipc_server` `cortex_action` constructs canonical envelope and calls gateway; remove direct `veto_gate::execute_physical_action` HTTP path from authorized flow.
7. **Fail-closed guards:** deny on missing/invalid/altered/expired/replayed receipt, unavailable authority/key/db/SIM config, or backend != SIM.

### 7.4 Proof obligations (must be demonstrated in tests, future)

| # | Scenario | Expected result |
|---|---|---|
| 1 | Valid proposal/receipt | Exactly one SIM execution recorded; ledger terminal success; SIM invocation count +1 |
| 2 | Altered proposal/envelope or digest mismatch | `DENY`, zero SIM invocations, no consumed execution |
| 3 | Missing receipt/authorization | `DENY`, zero SIM invocations |
| 4 | Replayed receipt / duplicate consume | `DENY` on replay, zero additional SIM invocations, idempotent recorded outcome |
| 5 | Unavailable authority (key/db/policy/SIM config unavailable) | `DENY`, zero SIM invocations |
| 6 | Independent SIM observation for all denied cases | Independent ledger/counter observes zero invocations |
| 7 | No real HTTP device operation | No outbound device HTTP (assert via adapter isolation/mocked transport boundary; no real LAN devices contacted) |

### 7.5 Test isolation requirements (future)

- Use production code paths for authorization/gateway logic.
- SIM actuator must be the only adapter wired; deterministic outputs.
- Isolated temp DB and disposable test dirs; no external network; no real GPIO/MQTT/serial/device access.
- Verify ledger uniqueness/atomicity under concurrent replay attempts where feasible.

## 8. Remaining uncertainties and blockers

| ID | Uncertainty / blocker | Impact | Resolution needed |
|---|---|---|---|
| U1 | Secure key provisioning material/process in target environments (TPM/keystore/passphrase delivery/permissions) | Blocks authenticated receipt issuance in production-like environments without insecure fallback | Define operator bootstrap procedure and broker key-unlock mechanism; fail closed until available |
| U2 | Final canonical crate location/name and dependency graph (`itheris-execution-contract` vs in-daemon module/crate) | Risk of duplicate types/drift | Decide workspace layout before Stage 1 coding |
| U3 | Deterministic serialization choice (canonical CBOR vs JCS) and cross-language libraries in Julia/Python | Contract interoperability and digest stability | Select encoding, add golden vectors |
| U4 | gRPC/ZMQ/FFI full handler and message-type sink mapping incomplete | Hidden bypasses may remain | Complete per-handler/per-message inventory (Stage 0 extension) |
| U5 | Julia runtime call graph from cognitive entrypoints to all effectful primitives | Agent can reach unmediated sinks via Julia-side execution | Trace and route/deny all agent-originated Julia effectful paths |
| U6 | `gpio-bridge` deployment topology and any external hardware service integrations | LIVE-capable hardware outside daemon process | Document and enforce SIM-only integration boundary; block forwarding |
| U7 | Plugin necessity and isolation model for `libloading`/native extensions | In-process native code defeats gateway guarantees | Disable/ban in privileged process or move to sandboxed out-of-process plugin host |
| U8 | `safe_shell`/`sandbox` timeout kill/reap correctness and bwrap availability assumptions | Resource/process leakage and incomplete fail-safe behavior | Harden primitives or wrap with supervised execution in broker |
| U9 | Reconciliation interface with independent SIM observations across process crashes | `EXECUTION_UNKNOWN` handling correctness | Specify probe/query contract and operator/admin tooling |
| U10 | Scope of "agent-effectful" vs operator-initiated safety actions (kill chain, watchdog, emergency GPIO) | Risk of breaking safety controls while closing bypasses | Classify and preserve safety invariants with explicit trust model |
| U11 | Runtime reachability of `bridge_protocol`, `action_listener`, root `itheris-warden` binary, and auxiliary crates in deployed configurations | Remediation completeness | Confirm deployment manifests/service wiring; include or explicitly exclude with justification |
| U12 | Existing env-secret usage (`JARVIS_FLOW_INTEGRITY_SECRET`, `ITHERIS_SECURE_KEY`) migration strategy | Confusion with IOCAFL authority keys; backward compatibility | Separate IOCAFL key material and document deprecation/mapping |

## 9. Recommended implementation order

1. **Stage 0 closure (prerequisite):** complete unknown handler/message/call-path tracing (U4, U5, U11); freeze inventory as a reviewed artifact.
2. **Stage 1 — Canonical contract:** implement shared types, deterministic encoding, digest, and test vectors (ADR-02).
3. **Stage 2 — Persistence foundation:** create canonical SQLite schema/transactions for receipts, nonces, exec ledger, states, and migration scaffolding (ADR-06, ADR-04).
4. **Stage 3 — Cryptographic authority:** Ed25519 key provisioning/load/verify interfaces with fail-closed behavior when unavailable; boot identity and key-id support (ADR-03).
5. **Stage 4 — SIM adapter + independent ledger:** deterministic SIM actuator and observation store; prove zero real side effects (ADR-05).
6. **Stage 5 — Mandatory gateway:** `authorize_and_execute` with atomic consume, idempotency, state transitions, and reconciliation hooks (ADR-04).
7. **Stage 6 — First vertical slice:** remediate `cortex_action` (A2) end-to-end and satisfy all seven proof obligations (Section 7.4).
8. **Stage 7 — Bypass elimination (high risk first):** FFI effectful exports (G1-G3), legacy unix IPC sinks (D2/D3/D6), ZMQ `launch_app`/`execute_shell` mediation (E2/E3), bridge/action-listener paths if enabled (B/C), orchestrator/subprocess capability mediation (H1-H3), Julia FFI/effectful routes (L1-L4).
9. **Stage 8 — Boundary hardening:** migrate toward Option B broker/process separation; sandbox/isolate plugins and subprocess execution; harden timeout kill/reap (I1/I2).
10. **Stage 9 — Verification and reporting:** AUTH-001..AUTH-035 and mandatory extra tests, regression, safe verification evidence, and `IOCAFL-001 REMEDIATION IMPLEMENTATION REPORT`.

## 10. ADR summary of decisions

| ADR | Decision |
|---|---|
| ADR-01 | **Recommend Option B** (separate privileged execution broker) as target; interim Option A allowed only as transitional single-path implementation with all direct bypasses removed/blocked, not as strong in-process isolation. |
| ADR-02 | Introduce a canonical shared execution-contract crate/types with versioned deterministic serialization and SHA-256 envelope digests; eliminate duplicate IOCAFL representations. |
| ADR-03 | **Ed25519** receipt signatures, broker-owned private key, published read-only verification key, defined rotation/revocation, fail-closed when secure provisioning unavailable; no embedded/custom/placeholder crypto. |
| ADR-04 | Durable states `ISSUED/CONSUMED/EXECUTION_STARTED/EXECUTION_COMPLETED/EXECUTION_FAILED/EXECUTION_UNKNOWN` with atomic consume-before-dispatch, stable `exec_id`, nonce/uniqueness, idempotency, fail-closed crash recovery and reconciliation; explicit no-atomicity guarantee with arbitrary actuators. |
| ADR-05 | Trusted-config SIM-only for IOCAFL, no client override, separate SIM/LIVE adapters and credentials, SIM receipts never authorize LIVE, missing SIM config fails closed, no real actuator interfaces reachable. |
| ADR-06 | Single canonical SQLite (WAL) persistence owned by authority/broker for identity, authorization consumption, ledger, and recovery; independent SIM observation records; no disconnected authoritative stores. |

---
*This document is a proposed architecture/design artifact. It does not claim implementation, enforcement, or runtime verification beyond cited source evidence.*


---

# Revision 1 — Resolved Decisions (2026-11-11, frozen for first vertical slice)

**Revision status:** FROZEN for IOCAFL contract version 1 vertical slice (`cortex_action` only).  
**Supersedes for v1 implementation:** all open alternatives in the original proposed ADR (Sections 3, 7.3, 8.U2/U3 where choices were pending). Original text above is preserved as historical Stage 0/Phase 0 reasoning; this revision records the binding decisions.

## R1.1 ADR-01: Authenticated requester identity and entity binding

**Decision:** The Execution Broker authenticates requesters from kernel-supplied Unix-domain socket peer credentials on the accepted connection and derives a trusted authorization principal from them. Client JSON never supplies authoritative identity.

**Linux mechanism:** `tokio::net::UnixStream::peer_cred()` / `std::os::unix::net::UCred` (Rust std/libc-backed peer credentials), yielding `uid`, `gid`, and `pid`. The broker obtains credentials immediately after accept, before processing request bytes.

**Authenticated context (broker-derived):**
- `requester_uid: u32`
- `requester_gid: u32`
- `requester_pid: u32` (correlation only; **not** a stable authentication credential)
- `requester_principal: String` = canonical principal string `unix:<uid>:<gid>` unless a stricter deployment mapping is configured

**Entity mapping (trusted):** `authenticated requester principal -> authorized entity_id` resolved only from broker-owned trusted configuration (`entity_bindings`: principal -> list of entity IDs, with exactly one default/primary where single-entity callers are expected). Rules:
1. Client cannot establish entity identity by supplying `entity_id` in request JSON; any client-supplied `entity_id` is compared only as a consistency hint and must equal the broker-resolved authorized entity or the request is denied with `ENTITY_BINDING_MISMATCH`.
2. Broker resolves caller against trusted principal-to-entity configuration/registration loaded at startup; missing or invalid mapping => `DENY (REQUESTER_NOT_AUTHORIZED / ENTITY_NOT_BOUND)`.
3. A principal may submit only for entities explicitly authorized for it; cross-entity impersonation => `DENY (ENTITY_BINDING_MISMATCH)`.
4. Missing peer credentials or unknown principal => `DENY`.
5. Peer credentials are checked on the accepted IPC connection, never trusted from request payload.
6. Socket and parent directory use restrictive permissions (directory owned by broker service context, not world-writable; socket mode 0660 or stricter per deployment). Broker rejects startup if socket path parent is unsafe (world-writable or symlink where policy forbids).
7. `requester_principal` and resolved `entity_id` are included in audit context and bound into signed authorization receipt claims.

**Deployment limitation (explicit, fail-closed where relevant):** If agent runtime and broker run under the same Unix UID/GID, peer credentials do **not** distinguish process identity or privilege ownership; same-UID tests do not prove strong OS-level separation. v1 requires support for separate service principals (`itheris-agent`/runtime caller, `itheris-exec-broker`, `itheris-sim-actuator`) in configuration and startup validation. If the host cannot provision distinct principals, the broker must record/document the limitation; production-strength isolation is not claimed. v1 implementation provides configuration checks and isolated-test principals where available.

## R1.2 ADR-02: One externally exposed operation

**Decision:** The external broker API exposes exactly one effectful operation:

```text
submit_and_execute(request: SubmitAndExecuteRequest) -> Result<ExecutionResult, ExecutionError>
```

(`async fn submit_and_execute(&self, request: SubmitAndExecuteRequest) -> Result<ExecutionResult, ExecutionError>` in Rust; signature follows crate conventions.)

**Client submits (non-security-sensitive / correlation only, as applicable):** `cycle_id`, `proposal_id`, `action_kind`/`action_type`, `action_payload`/params, optional correlation metadata. **Client must not control:** `entity_id` (broker-derived), signing key, approval receipt/signature, authorization outcome, trusted execution backend selection, or final `exec_id` (broker-assigned).

**Internal lifecycle (broker-only):**
```text
AUTHENTICATE REQUESTER (peer cred)
  -> RESOLVE ENTITY IDENTITY (trusted mapping)
  -> VALIDATE & CANONICALIZE ACTION ENVELOPE
  -> EVALUATE POLICY (kernel/policy checks, warden/LEP/capability as applicable)
  -> ISSUE INTERNAL RECEIPT (Ed25519, immutable claims)
  -> PERSIST RECEIPT (ISSUED)
  -> VALIDATE RECEIPT (signature/digest/bindings/boot/expiry/policy/backend)
  -> ATOMICALLY CONSUME RECEIPT + RESERVE EXECUTION (ISSUED->CONSUMED, assign exec_id)
  -> DISPATCH TO SIM ACTUATOR (signed dispatch, exec_id)
  -> RECONCILE/RECORD RESULT (EXECUTION_STARTED -> terminal/UNKNOWN)
  -> RETURN EXECUTION RESULT
```

No public `authorize`, `issue_receipt`, or `consume_receipt` operations are exposed to untrusted callers. Receipt remains an internal broker authorization artifact. Test-only injection (`#[cfg(test)]`/private helpers) may create altered/expired/replayed receipts for verification but is not compiled into production external API. SIM actuator accepts only broker-authorized dispatch; its own persisted observation establishes invocation.

## R1.3 ADR-03: Independent SIM actuator and ledger

**Decision:** Separate **SIM Actuator process** (distinct executable/service) with its own invocation ledger and write ownership.

```text
Execution Broker --(authenticated local IPC, signed dispatch)--> SIM Actuator Process
                                                                     |-> deterministic SIM engine
                                                                     |-> independent invocation ledger (SIM-owned)
```

**Broker:** authenticates original requester, evaluates policy, issues/verifies receipts, persists receipt consumption and execution state, creates stable `exec_id`, dispatches authorized requests, reconciles by querying actuator observation interface. Broker does **not** directly write SIM actuator observation records.

**SIM actuator:** accepts connections only from authorized broker principal (peer credentials + trusted config), verifies broker dispatch authorization/signature, checks `action_digest`, requires `execution_backend == Sim`, rejects malformed/invalid dispatches, deduplicates by `exec_id` (no second invocation), performs deterministic simulation (no real HTTP/GPIO/serial/MQTT/shell/hardware/LIVE credentials), persists its own invocation observation, returns typed outcome, provides read-only observation/query interface.

**Independent observer:** test harness reads SIM ledger independently of broker logs (after actuator process or via read-only query) and verifies `exec_id, receipt_id, action_digest, execution_backend, invocation_count, execution_status, simulated_outcome`. Ledger has separate ownership/write path.

**OS isolation:** separate process boundaries, separate runtime directories, restrictive socket permissions, peer-credential verification, minimal env/capabilities, no unnecessary inherited FDs. Dedicated OS principals preferred; if unavailable, process/IPC boundary implemented but production-grade privilege separation not claimed.

## R1.4 ADR-04: Authority boot identity and monotonic expiry

**Decision:** All unconsumed authorization receipts are invalid when the Execution Broker restarts. Receipts bind to boot/session and monotonic expiry.

**Boot identity:** stable `authority_id` (tied to authorized signing identity/key fingerprint); new unpredictable `authority_boot_id` (UUID v4 from CSPRNG) generated on each successful broker initialization; persisted in broker-owned authority DB with boot metadata. Issued receipts and execution records associated with boot. On startup, broker invalidates all outstanding `ISSUED` receipts from previous boots (marks invalid/expired-by-restart in ledger; never executable). Consumed/completed execution records preserved. Consumed receipt never reopened.

**Receipt claims binding:** `authority_id`, `authority_boot_id`, `key_id`, `issued_at` (wall clock, audit), `expires_at` (wall clock, audit), plus persisted monotonic deadline bound to `authority_boot_id`.

**Expiry/validity:** monotonic time is the enforcement mechanism. On issue: capture `Instant`-derived deadline as `monotonic_deadline_nanos` relative to boot epoch recorded as (`boot_monotonic_anchor_nanos`, `boot_wall_time`) persisted with boot; store deadline as absolute boot-relative monotonic nanoseconds. On verify/consume: require same `authority_boot_id` and `now_monotonic_nanos <= monotonic_deadline_nanos` using the same system monotonic clock source (`CLOCK_MONOTONIC` semantics via Rust monotonic APIs). Reject expired, wrong boot, or if monotonic/boot identity cannot be established (fail closed). Wall-clock timestamps retained for audit but not sole expiry authority.

**Authority availability:** broker verifies authority subsystem health and key availability immediately before receipt consumption and dispatch. Simulated authority fault after approval but before dispatch => `DENY (AUTHORITY_UNAVAILABLE)` and zero SIM invocations. Stopped/unavailable broker cannot cause simulator to execute old outstanding dispatch (actuator requires valid broker-signed dispatch per current trust config and never replays). Tests must state which failure model is covered (fault injection vs process termination).

## R1.5 ADR-05: Canonical serialization and frozen contract

**Decision (v1): Option A — Canonical JSON (JCS-style deterministic encoding profile, RFC 8785 intent) as the IOCAFL v1 wire/canonical format.**

**Rationale:** `serde_json` is already present in Rust crates; Julia has `JSON`/`JSON3`; deterministic canonical JSON can be implemented with explicit rules and golden vectors in Rust immediately. Deterministic CBOR would add dependency/verification surface without existing workspace use. Numeric and string semantics are constrained by v1 profile below to enable cross-language verification.

**Library/versions (evidence):** Rust `serde_json = 1.0` (workspace/daemon), `sha2 = 0.10`, `ed25519-dalek = 2.0`, `hex = 0.4`. Julia `JSON`, `JSON3` available in adaptive-kernel deps (runtime cross-language execution not guaranteed in this environment).

**v1 canonicalization profile (normative):**
- UTF-8 encoding.
- JSON objects serialized with member names in lexicographic ascending order of UTF-8 byte sequences; arrays preserve order.
- No insignificant whitespace.
- Strings use standard JSON escaping; no alternative unicode escapes for characters not requiring escaping.
- Integers represented as JSON numbers without leading zeros, exponent, or fractional part. v1 contract fields requiring integers must fit signed 64-bit / unsigned 64-bit ranges as specified.
- Floating-point numbers are **forbidden** in signed/hashed v1 contract structures (use integers or decimal strings where needed). Timestamps use integer epoch milliseconds/nanoseconds as specified.
- `null` used only where field is explicitly optional; omitted optional fields and explicit `null` are not interchangeable unless specified per field.
- Booleans are `true`/`false`.
- Canonical bytes = UTF-8 bytes of the canonical JSON string.

**Domain separation:** ASCII prefix `ITHERIS_IOCAFL_CONTRACT_V1\0` prepended to canonical bytes before SHA-256 where digest/signing inputs require it (exact use defined in contract).

**Cross-language status:** Rust golden vectors are mandatory and frozen in-repo. Independent Julia/Python encoding verification is **required by target** but may be **environment-blocked** in this host; implementation must not claim full interoperability unless independently executed and matching. If unavailable, v1 is frozen for Rust implementation and cross-language verification recorded as blocker/limitation.

**Shared contract crate:** `itheris-execution-contract` (new crate) with pure types and deterministic serialization/digest/verification helpers only (no key custody, OS sockets, or actuator impl).

## R1.6 ADR-06: Enforceable SIM-only boundary

**Decision:** IOCAFL v1 is **SIM-only** by trusted broker configuration and explicit compile/runtime restriction. Client-supplied backend values are never trusted.

**Mandatory rules:** No `LiveActuatorAdapter` instantiated; no LIVE credentials in broker/SIM env; no real GPIO/serial/device handles; no physical hardware interfaces opened; no direct device HTTP invoked; no real MQTT used by SIM actuator; no subprocess/shell used to simulate agent actions; client cannot choose LIVE backend; unknown/missing backend config => DENY; SIM receipt cannot authorize LIVE adapter; LIVE/unknown backend values denied. Broker uses distinct `SimActuatorAdapter` interface; actuator process also enforces SIM-only.

**Filesystem/network posture:** SIM actuator has no real network/device-control dependencies and operates only on approved dedicated SIM storage with narrowly scoped writable dirs, no protected inherited device descriptors. Broker does not expose direct HTTP-to-device execution for this vertical slice. OS-level network isolation is deployment-dependent; if not enforced on host, record prerequisite and do not claim demonstrated.

## R1.7 Trust-boundary and call-path diagrams (v1 vertical slice)

### Diagram 1 — Authenticated requester-to-broker trust boundary

```text
[Untrusted caller: Julia/test client, same or different UID]
        |
        | Unix domain socket connect (request JSON: cycle/proposal/action only)
        v
+------------------------------- Execution Broker (trusted) -------------------------------+
| accept() -> peer_cred(uid,gid,pid) -> principal mapping -> entity binding                |
| reject: unknown principal / missing cred / entity mismatch / unsafe socket context        |
| derive envelope: requester_principal, entity_id, backend=Sim, policy_version, digest     |
+------------------------------------------------------------------------------------------+
        X no client-supplied entity_id authority, no receipt/key material exposed
```

### Diagram 2 — Broker-to-SIM actuator trust boundary

```text
+--------------------+  authenticated UDS + signed dispatch  +------------------------+
|  Execution Broker  | -----------------------------------> |  SIM Actuator Process  |
| (key custody, DB)  |  exec_id, receipt_id, digest, Sim    | (no LIVE, no network)  |
+--------------------+ <----------------------------------- +------------------------+
        |                         typed outcome                           |
        |                                                         (owns)
        v                                                            v
  broker SQLite ledger                                   independent SIM invocation ledger
(receipts, exec states)                                  (read-only to broker/observer)
```

### Diagram 3 — Receipt lifecycle and crash-recovery state machine

```text
[authorize ok] -> ISSUED --(atomic consume+reserve, exec_id)--> CONSUMED
                                                                   |
                                                           dispatch recorded
                                                                   v
                                                          EXECUTION_STARTED
                                                             /    |    \
                                                completed   /  failed  \  uncertain/crash
                                                           v     v      v
                                                 COMPLETED  FAILED  EXECUTION_UNKNOWN
                                                                           |
                                                                   reconciliation via
                                                                   SIM observation (exec_id)
                                                                      /            \
                                                             resolved terminal    remain blocked
                                                                     (no replay)

Restart: all prior-boot ISSUED => invalidated; CONSUMED/STARTED without proof => UNKNOWN; never auto-replay.
```

### Diagram 4 — Completed `cortex_action` vertical-slice call path

```text
ipc_server::handle_request(intent="cortex_action", params.action_id)
        |
        | (old path REMOVED for IOCAFL): veto_gate::process_cortex_action -> HTTP POST
        v
authenticated local request to Execution Broker submit_and_execute(cycle_id,proposal_id,action)
        |
        v
Broker: peer cred -> entity -> canonical envelope -> policy -> Ed25519 receipt
        -> SQLite atomic consume -> dispatch exec_id
        |
        v
SIM Actuator: verify dispatch/digest/backend/exec_id -> deterministic outcome -> SIM ledger(+1)
        |
        v
Broker: reconcile/persist terminal state -> ExecutionResult to ipc_server -> WardenResponse
```

## R1.8 Architecture decision summary (pre-implementation gate)

All six issues are resolved for v1 vertical slice: (1) peer-credential identity + trusted principal/entity binding, (2) single external `submit_and_execute`, (3) separate SIM actuator process with independent ledger/observer, (4) `authority_id`+`authority_boot_id`+monotonic expiry with restart invalidation, (5) canonical JSON (JCS-profile) frozen with Rust golden vectors and documented cross-lang status, (6) enforceable SIM-only backend/config/process restrictions. No unresolved "CBOR or JCS" alternative remains for v1.

---
