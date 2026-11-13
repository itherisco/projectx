# IOCAFL-001 REGRESSION CLOSURE REPORT

**Task:** IOCAFL-001 regression closure (verification only) for existing SIM-only `cortex_action` vertical slice  
**Repository:** `/home/badra/Documents/bob/projectx`  
**Date:** 2026-11-12 (UTC session)  
**Scope:** Regression verification and evidence capture only. No architecture redesign, no new capabilities, no bypass migration, no production source modifications.

## A. Baseline and preservation

| Item | Value |
|---|---|
| Commit | `e0e851259d70488bb0fb0c8f64e6c4b5c7e05141` |
| Branch | `main` |
| Initial Git status (captured at start) | `M itheris-daemon/Cargo.toml`, `M itheris-daemon/src/ipc_server.rs`, `M itheris-daemon/src/veto_gate.rs`, `?? "IOCAFL-001 EXECUTION BOUNDARY ARCHITECTURE DECISION RECORD.md"`, `?? crates/`, `?? docs/IOCAFL-001_DAEMON_INTEGRATION_CLOSURE_REPORT.md`, `?? docs/IOCAFL-001_VERTICAL_SLICE_IMPLEMENTATION_REPORT.md`, `?? docs/IOCAFL_EXECUTION_BOUNDARY_ADR.md`, `?? docs/IOCAFL_EXECUTION_CONTRACT_V1.md`, `?? itheris-daemon/src/bin/`, `?? itheris-daemon/tests/iocafl_cortex_integration.rs` |
| Final Git status | Same preserved modified/untracked set. No tracked files added/removed beyond pre-existing modifications; no resets/clean/checkout/restore/branch switch/commits performed. |
| Final diff stat | `itheris-daemon/Cargo.toml | 4 ++`, `itheris-daemon/src/ipc_server.rs | 98 +++++++++++++++++++++++++++++++++-------`, `itheris-daemon/src/veto_gate.rs | 70 ++++++----------------------` (3 files changed, 100 insertions, 72 deletions) |
| Untracked artifacts present (preserved) | 28 paths including `crates/itheris-execution-contract/**`, `crates/itheris-execution-broker/**`, IOCAFL docs/reports, `itheris-daemon/src/bin/iocafl_ipc_harness.rs`, `itheris-daemon/tests/iocafl_cortex_integration.rs`, and regression logs created in this task under `docs/regression_logs/` (evidence only). |

**Preserved existing implementation/docs:** `itheris-daemon/Cargo.toml`, `itheris-daemon/src/ipc_server.rs`, `itheris-daemon/src/veto_gate.rs`, `itheris-daemon/src/bin/iocafl_ipc_harness.rs`, `itheris-daemon/tests/iocafl_cortex_integration.rs`, `crates/`, `docs/IOCAFL_EXECUTION_BOUNDARY_ADR.md`, `docs/IOCAFL_EXECUTION_CONTRACT_V1.md`, `docs/IOCAFL-001_VERTICAL_SLICE_IMPLEMENTATION_REPORT.md`, `docs/IOCAFL-001_DAEMON_INTEGRATION_CLOSURE_REPORT.md`, `IOCAFL-001 EXECUTION BOUNDARY ARCHITECTURE DECISION RECORD.md`, and additional pre-existing untracked artifacts.

### Files changed during regression closure (this task)

| File | Type | Justification |
|---|---|---|
| `docs/regression_logs/*` | New evidence logs (untracked) | Captured command outputs/exit codes for contract, broker, daemon compilation/integration/regression attempts and supporting checks. No production behavior changed. |
| `docs/IOCAFL-001_REGRESSION_CLOSURE_REPORT.md` | New report (untracked) | Required regression closure deliverable. |

**Production source modifications:** **NONE** (no production source files modified in this regression-closure task).

**Toolchain versions:** `cargo 1.95.0 (f2d3ce0bd 2026-03-21)`, `rustc 1.95.0 (59807616e 2026-04-14)`, Linux `debian 6.12.116+deb13-amd64` x86_64.

---

## B. Test target inventory

### Daemon crate (`itheris-daemon/Cargo.toml`, package `itheris-daemon`, lib `itheris`)

| Target | Kind / source | Safety classification | Isolation / notes | Executed in this closure task | Result |
|---|---|---|---|---:|---|
| `itheris` | lib tests (`src/lib.rs` modules) | **REQUIRES_ISOLATION / PARTIALLY UNKNOWN** | Large suite across many modules; may include filesystem/env/time/network-sensitive or hardware-adjacent unit tests depending on module. Must be run sequentially, isolated from production runtime, no LIVE/physical/device/network actuators. Full safety of every case not exhaustively audited in this pass. | **No (not completed)** | Not completed/recorded |
| `ipc_server` unit tests | `src/ipc_server.rs` `mod tests` (8 tests: entry size/offsets, security context auth env handling, client registry async flow) | **SAFE_TO_RUN** | In-memory/async channel/env-var tests; no external services/hardware/network/devices/production sockets. Sequential recommended. | **No (not completed)** | Not recorded (cargo regression attempts did not complete) |
| `veto_gate` unit tests | `src/veto_gate.rs` `mod tests` (5 tests: trusted registry, unknown/idle action, LAN IP validation, public IP blocked) | **SAFE_TO_RUN** | Pure logic/registry checks; fail-closed contract compatible (no physical HTTP/device execution). | **No (not completed)** | Not recorded |
| `iocafl_cortex_integration` | integration test (`tests/iocafl_cortex_integration.rs`, 9 tests DAEMON-IPC-001..009) | **SAFE_TO_RUN** | Uses isolated temp dirs/sockets/DBs/keys/configs; spawns separate harness/broker/SIM processes; SIM-only; no LIVE/physical/network/GPIO/serial/MQTT/devices; independent SIM ledger assertions. Requires built harness/broker/SIM binaries. | **Yes (binary)** / **Cargo-driven not completed** | **9 passed, 0 failed** via compiled test binary (multiple recorded runs, exit 0). Cargo `--test iocafl_cortex_integration -- --test-threads=1` not completed/recorded. |
| `ipc_integration` | integration test (`tests/ipc_integration.rs`) | **SAFE_TO_RUN** | Placeholder/comment-only (tests moved to lib modules); no runtime tests. | **Attempted/queued in incomplete cargo runs** | Not completed/recorded |
| `security_boundaries` | integration test (`tests/security_boundaries.rs`) | **SAFE_TO_RUN** | Placeholder/comment-only (tests moved to lib isolation modules); no runtime tests. | **Attempted/queued in incomplete cargo runs** | Not completed/recorded |
| `memory_circuit` | integration test (`tests/memory_circuit.rs`) | **SAFE_TO_RUN** | Placeholder/comment-only (tests moved to lib isolation memory modules); no runtime tests. | **Attempted/queued in incomplete cargo runs** | Not completed/recorded |
| `chaos_engineering` | integration test (`tests/chaos_engineering.rs`, 6 tests in `chaos_tests`) | **REQUIRES_ISOLATION** | In-process kernel/LEP chaos logic, latency sleeps (~500ms+), rapid approval loop (100 actions), no external services/hardware/network/devices/production sockets observed; uses `/tmp/test` targets in action payloads but kernel approval path is logic-level. Should run sequentially in isolated environment; no production daemon started. | **Attempted/queued in incomplete cargo runs** | Not completed/recorded |
| `iocafl_ipc_harness` | bin (`src/bin/iocafl_ipc_harness.rs`) | **SAFE_TO_RUN** (test-only, isolated env) | Starts production `ipc_server::start_ipc_server` with isolated env socket paths; no full `main.rs` startup, no unrelated/LIVE-capable services when configured for tests. | **Built/verified** | Build/availability verified |
| `itheris-daemon` | bin (`src/main.rs`) | **UNSAFE_TO_RUN** in this regression context | Full production daemon startup path; must not be launched for regression closure. | **No** | Not executed |

### Contract crate (`crates/itheris-execution-contract`)

| Target | Safety | Executed | Result |
|---|---|---:|---|
| lib + integration/unit tests (`tests/golden_and_basic.rs`, `tests/golden_vectors_v1.rs`, doctests as applicable) | **SAFE_TO_RUN** | Yes | **PASS** (exit 0). `cargo test -q`: 0+3+1+0 tests passed (filtered summaries), no failures. Logs: `docs/regression_logs/contract_tests*.log`. |

### Broker/SIM crate (`crates/itheris-execution-broker`)

| Target | Safety | Executed | Result |
|---|---|---:|---|
| lib + `tests/vertical_slice.rs` (22 tests) | **SAFE_TO_RUN** | Yes (`--test-threads=1`) | **PASS** (exit 0). 22 passed, 0 failed, 0 ignored. Logs: `docs/regression_logs/broker_tests*.log`. |

**Not invented:** all daemon targets above discovered from `Cargo.toml`, `cargo metadata`, and `tests/`/`src/` inspection.

---

## C. Compilation evidence

| Check | Exact command | Exit code | Result / notes |
|---|---|---:|---|
| Daemon cargo check | `cargo check --manifest-path itheris-daemon/Cargo.toml` | **0** | **PASS** (recorded). `Finished dev profile [unoptimized + debuginfo] target(s)` (e.g. 1m 17s in `docs/regression_logs/stage2_cargo_check.log`; 27.44s in `stage2_daemon_check.log`). Warnings only (`mcp_client` unused variable/fields; protoc note). |
| Harness build | `cargo build --manifest-path itheris-daemon/Cargo.toml --bin iocafl_ipc_harness` | **0 (artifact verified)** | Harness binary present/executable: `itheris-daemon/target/debug/iocafl_ipc_harness` (178,201,560 bytes, ELF x86-64, debug_info). Prior successful build recorded in session; harness starts and exposes isolated Unix socket (`IOCAFL_HARNESS_READY`, socket created in smoke test). A later logged rebuild attempt (`docs/regression_logs/stage2_harness_build.log`) ended without a recorded `---EXIT:` line after compiler timeout/interruption in logging, but binary remained valid/present and integration tests passed. |
| Integration test compile (`--no-run`) | `cargo test --manifest-path itheris-daemon/Cargo.toml --test iocafl_cortex_integration --no-run` | **NOT COMPLETED/RECORDED** | Cargo-driven `--no-run` compilation did not produce a completed recorded exit in final closure attempts (`docs/regression_logs/stage2_integration_norun.log`, `final_stage2_iocafl_norun.log`, `cargo_regression_closure.log` show compilation started/blocked then no final exit; no active cargo/rustc at end). Compiled integration test executable exists and is runnable: `target/debug/deps/iocafl_cortex_integration-b1d4f356e9d5d095` (lists 9 tests, passes 9/9). |
| Other compilation checks | Contract/broker crate builds/tests via cargo | **0** | Both crates compile and pass tests as recorded. |

**Environment/lock handling:** Cargo commands were run sequentially per stage where possible; no active cargo/rustc processes observed at end; build artifacts reused; no compiler processes killed. Several long daemon cargo operations terminated without recorded completion/exit in captured logs in this environment (compilation-heavy crate), preventing full cargo-driven regression evidence.

---

## D. Integration results (DAEMON-IPC-001..009)

**Cargo-driven suite (`cargo test --test iocafl_cortex_integration -- --test-threads=1`):** **NOT COMPLETED/RECORDED** (no final `test result`/exit captured).

**Compiled-binary execution evidence (actual end-to-end, separate processes, production daemon harness path):** command `itheris-daemon/target/debug/deps/iocafl_cortex_integration-b1d4f356e9d5d095 --test-threads=1` (and prior runs) — **exit 0**, `test result: ok. 9 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 3.59s` (final run). Log: `docs/regression_logs/iocafl_binary_final.log`.

Topology evidence captured in prior recorded run (nocapture): `DAEMON-IPC-001 test_runner_pid=144037 daemon_harness_pid=144064 broker_pid=Some(144059) sim_actuator_pid=Some(144052) principal=unix:1000:1000`; `DAEMON-IPC-002 ... broker_pid=None sim_actuator_pid=Some(144135)` (broker unavailable case). Same UID/GID environment — OS-level privilege separation not claimed.

| Test | Scenario | Recorded outcome (binary run) | Independent SIM ledger evidence |
|---|---|---|---|
| DAEMON-IPC-001 | Valid action | **PASS** (sanctioned/completed, `EXECUTION_COMPLETED`, `executed_via_iocafl_sim`) | Exactly 1 invocation for returned `exec_id`, total 1 (SQLite ledger queried independently by test). |
| DAEMON-IPC-002 | Broker unavailable | **PASS** (explicit denial `IOCAFL_DENY`/`BROKER_UNAVAILABLE|BROKER_IO`) | Zero additional invocations. |
| DAEMON-IPC-003 | Malformed/unsupported request | **PASS** (denial/error paths) | Zero additional invocations. |
| DAEMON-IPC-004 | Entity mismatch | **PASS** (`ENTITY_BINDING_MISMATCH` denial) | Zero invocations. |
| DAEMON-IPC-005 | Unauthorized requester | **PASS** (`REQUESTER_NOT_AUTHORIZED` denial) | Zero invocations. |
| DAEMON-IPC-006 | Duplicate/replay | **PASS** (not sanctioned on duplicate, no additional invocation) | Same `exec_id` invocation count remains 1, total remains 1. |
| DAEMON-IPC-007 | SIM actuator unavailable | **PASS** (error/denial, no LIVE fallback) | Zero invocations in isolated SIM DB. |
| DAEMON-IPC-008 | Shutdown/restart | **PASS** (clean stop/restart/rebind, no duplicate execution) | Prior execution preserved, new execution adds exactly one new invocation. |
| DAEMON-IPC-009 | Response mapping | **PASS** (completed/denied/unavailable/uncertain mapped correctly; non-terminal never sanctioned) | No physical indication; ledger consistent with assertions. |

**Note:** Compiled-binary execution demonstrates the actual process-level path but does not substitute for the required cargo-driven integration test execution/recording.

---

## E. IPC regression results

| Target | Command (attempted/planned) | Result |
|---|---|---|
| `ipc_server` lib unit tests (`src/ipc_server.rs::tests`, 8 tests) | `cargo test --manifest-path itheris-daemon/Cargo.toml --lib ipc_server` | **NOT COMPLETED/RECORDED** — cargo regression attempts did not complete with a recorded `test result`/exit in this session. Tests inspected as SAFE_TO_RUN (no external services/hardware; env/channel/async logic). |

---

## F. Veto-gate regression results

| Target | Command (attempted/planned) | Result |
|---|---|---|
| `veto_gate` lib unit tests (`src/veto_gate.rs::tests`, 5 tests) | `cargo test --manifest-path itheris-daemon/Cargo.toml --lib veto_gate` | **NOT COMPLETED/RECORDED** — no recorded cargo completion/exit. |

**Intentional fail-closed contract (preserved):** `execute_physical_action` and `process_cortex_action` must fail closed and must not perform physical HTTP/device execution for the remediated `cortex_action` slice. Existing inspected tests validate trusted registry, unknown/idle handling, LAN IP validation, and public IP blocking — compatible with fail-closed behavior. **No test assertions modified; no test expectations weakened/removed; no production source modified.**

---

## G. Security regression results

| Discovered target | Files | Safety | Executed | Result |
|---|---|---|---:|---|
| `security_boundaries` integration target | `tests/security_boundaries.rs` (placeholder/comment-only; indicates tests moved to `src/isolation/mod.rs` lib tests) | **SAFE_TO_RUN** (no tests in file) | Not completed/recorded | Not recorded |
| Security-relevant lib modules (e.g. `isolation`, `security/whitelist`, `risk_classifier`, `secrets`, `secure_*`, flow/capability-related units) | `src/**` (per `mod tests` inventory) | **REQUIRES_ISOLATION / PARTIALLY UNKNOWN** without per-case audit | Not completed | Not recorded (daemon lib suite not completed) |
| Broker delegation/receipt/replay/isolation-relevant checks | `crates/itheris-execution-broker/tests/vertical_slice.rs` | **SAFE_TO_RUN** | Yes | **PASS** (22/22, exit 0) |

**No unexecuted coverage claimed as verified.** End-to-end daemon security proof is limited to what was exercised by passing DAEMON-IPC tests (peer-cred capture/delegated principal forwarding, broker proxy/entity validation, deny/fail-closed paths, independent ledger, no physical fallback) and broker/contract suites.

---

## H. Daemon library results

**Command:** `cargo test --manifest-path itheris-daemon/Cargo.toml --lib -- --test-threads=1` (planned/required)

| Metric | Value |
|---|---|
| Tests discovered | **Not recorded** (suite did not complete discovery/execution in this closure pass) |
| Tests executed | **Not completed** |
| Passed | **Not recorded** |
| Failed | **Not recorded** |
| Ignored | **Not recorded** |
| Exit code | **Not recorded** |
| Full error output for failures | N/A (no recorded failures) |

**Status:** `NOT COMPLETED` — blocked by daemon crate compilation/test runtime duration and incomplete cargo regression execution/recording in this environment.

---

## I. Other integration/chaos regression results

| Target | Safety | Executed | Result / reason |
|---|---|---:|---|
| `ipc_integration` (`tests/ipc_integration.rs`) | **SAFE_TO_RUN** (placeholder, 0 tests) | Not completed/recorded | Incomplete cargo regression run; no recorded result. |
| `memory_circuit` (`tests/memory_circuit.rs`) | **SAFE_TO_RUN** (placeholder, 0 tests) | Not completed/recorded | Incomplete cargo regression run; no recorded result. |
| `chaos_engineering` (`tests/chaos_engineering.rs`, 6 tests) | **REQUIRES_ISOLATION** (in-process kernel chaos, latency/loops, no external services/hardware/network observed) | Not completed/recorded | Incomplete cargo regression run; no recorded result. |
| `iocafl_cortex_integration` | **SAFE_TO_RUN** (isolated temp SIM-only E2E) | Binary runs: **Yes**; Cargo run: **No** | **PASS 9/9 (binary, exit 0)**; cargo-driven run not completed/recorded. |

No unsafe targets executed. No production daemon, real network, physical hardware, GPIO/serial/MQTT, or external actuator operations performed.

---

## J. Production-code modifications

`NONE`

No production source code was modified during this regression-closure task. No test-only source corrections were required/made.

---

## K. Remaining blockers

- **Cargo-driven integration not completed/recorded:** `cargo test --test iocafl_cortex_integration --no-run` and `cargo test --test iocafl_cortex_integration -- --test-threads=1` did not complete with recorded exit/result in final closure attempts (long daemon compilation; partial logs, no active cargo/rustc at end).
- **Daemon regression suites incomplete:** IPC unit tests, veto-gate unit tests, security-relevant targets (beyond executed broker/contract and IOCAFL binary evidence), daemon lib tests, and daemon integration/chaos targets not completed with recorded cargo results.
- **Environmental/resource limitation:** daemon crate is compile-heavy; command/log capture interruptions in this session prevented complete end-to-end cargo regression evidence despite sequential attempts and artifact reuse.
- **Same-UID privilege limitation:** all exercised processes/principals in this environment run as same user (`unix:1000:1000`); no OS-level privilege separation proven.
- **Production deployment limitations:** separate service principal configuration and production key provisioning lifecycle not verified here.
- **Cross-language serialization limitations:** Julia/Python canonical/serialization parity not verified in this regression pass.
- **Unremediated execution surfaces (out of scope):** FFI shell/filesystem/HTTP APIs, ZMQ execution branches, gRPC effectful operations, legacy Unix IPC execution/plugin loading, bridge protocol actions, action listener execution, orchestrator subprocess execution, general capability subprocesses, Julia `run`/`Cmd`/`pipeline` paths, Python GPIO bridge, hardware adapters, general plugin loading, and all other non-`cortex_action` paths.

---

## L. Final decision

**`PARTIALLY VERIFIED — BLOCKED`**

**Justification:** Contract and broker/SIM crate tests pass with recorded exits (4/4 and 22/22 respectively). Daemon `cargo check` passes with recorded exit 0, harness binary is present/usable, and the IOCAFL daemon integration suite (DAEMON-IPC-001..009) passes 9/9 in recorded compiled-binary executions exercising the separate-process production harness path with independent SIM ledger verification and no physical fallback. However, required cargo-driven daemon integration compilation/execution and the required affected daemon regression suites (IPC unit, veto-gate unit, relevant security, daemon lib, relevant daemon integration/chaos) did not complete with recorded results. Therefore regression closure cannot be declared complete.

---

## 14. Required final test summary

```text
REPOSITORY
Commit: e0e851259d70488bb0fb0c8f64e6c4b5c7e05141
Branch: main
Initial Git status: M itheris-daemon/Cargo.toml; M itheris-daemon/src/ipc_server.rs; M itheris-daemon/src/veto_gate.rs; ?? "IOCAFL-001 EXECUTION BOUNDARY ARCHITECTURE DECISION RECORD.md"; ?? crates/; ?? docs/IOCAFL-001_DAEMON_INTEGRATION_CLOSURE_REPORT.md; ?? docs/IOCAFL-001_VERTICAL_SLICE_IMPLEMENTATION_REPORT.md; ?? docs/IOCAFL_EXECUTION_BOUNDARY_ADR.md; ?? docs/IOCAFL_EXECUTION_CONTRACT_V1.md; ?? itheris-daemon/src/bin/; ?? itheris-daemon/tests/iocafl_cortex_integration.rs
Final Git status: Same preserved set (3 modified tracked files, 28 untracked paths incl. regression logs/report evidence added in this task). No reset/clean/commit/branch switch.

COMPILATION
Contract: PASS (cargo test -q, exit 0; 4 tests passed across targets as recorded)
Broker: PASS (cargo test -q -- --test-threads=1, exit 0; 22 passed, 0 failed)
Daemon: PASS (cargo check --manifest-path itheris-daemon/Cargo.toml, exit 0; docs/regression_logs/stage2_cargo_check.log, stage2_daemon_check.log)
Harness: VERIFIED (binary built/present: itheris-daemon/target/debug/iocafl_ipc_harness; prior build exit 0 recorded; smoke start/socket OK). Logged rebuild attempt not fully recorded but artifact valid.
Integration test: NOT COMPLETED via cargo --no-run (no recorded exit). Compiled test binary present and executable (9 tests listed, 9/9 passed in binary runs).

IOCAFL INTEGRATION
DAEMON-IPC-001: PASS (compiled-binary run, exit 0) — SANCTIONED/completed, 1 SIM invocation (independent ledger). Cargo-driven run: NOT COMPLETED/RECORDED.
DAEMON-IPC-002: PASS (binary) — explicit denial, 0 additional invocations. Cargo-driven: NOT COMPLETED/RECORDED.
DAEMON-IPC-003: PASS (binary) — denial/error, 0 additional invocations. Cargo-driven: NOT COMPLETED/RECORDED.
DAEMON-IPC-004: PASS (binary) — entity mismatch denial, 0 invocations. Cargo-driven: NOT COMPLETED/RECORDED.
DAEMON-IPC-005: PASS (binary) — unauthorized denial, 0 invocations. Cargo-driven: NOT COMPLETED/RECORDED.
DAEMON-IPC-006: PASS (binary) — duplicate/replay, no additional invocations. Cargo-driven: NOT COMPLETED/RECORDED.
DAEMON-IPC-007: PASS (binary) — SIM unavailable error/denial, no LIVE fallback, 0 invocations. Cargo-driven: NOT COMPLETED/RECORDED.
DAEMON-IPC-008: PASS (binary) — shutdown/restart clean, no duplicate execution. Cargo-driven: NOT COMPLETED/RECORDED.
DAEMON-IPC-009: PASS (binary) — response mapping correct incl. unavailable/non-terminal not sanctioned. Cargo-driven: NOT COMPLETED/RECORDED.

REGRESSIONS
IPC unit tests: NOT COMPLETED/RECORDED
Veto-gate unit tests: NOT COMPLETED/RECORDED
Security tests: NOT COMPLETED/RECORDED (broker delegation/receipt/replay suite in broker crate: PASS 22/22; daemon security targets not completed)
Daemon library tests: NOT COMPLETED
Daemon integration tests: iocafl_cortex_integration binary PASS 9/9 (cargo-driven incomplete); ipc_integration/security_boundaries/memory_circuit NOT COMPLETED/RECORDED
Chaos tests: NOT COMPLETED/RECORDED

TOTALS
Tests discovered: Contract 4; Broker 22; Daemon iocafl_cortex_integration 9; ipc_integration 0 (placeholder); security_boundaries 0 (placeholder); memory_circuit 0 (placeholder); chaos_engineering 6; ipc_server lib 8; veto_gate lib 5; full daemon lib suite count NOT RECORDED
Tests passed: 4 (contract) + 22 (broker) + 9 (IOCAFL compiled-binary) = 35 recorded passes
Tests failed: 0 recorded
Tests ignored: 0 recorded
Tests not run: Cargo-driven IOCAFL suite; daemon IPC/veto-gate/security-relevant lib/unit/integration/chaos suites (not executed to recorded completion)
Tests not completed: Cargo --no-run integration compile (recorded), cargo IOCAFL integration run, daemon lib suite, selected daemon integration/chaos/security/IPc/veto-gate targets

INDEPENDENT SIM LEDGER
Valid invocations: Exactly 1 per valid executed action in recorded DAEMON-IPC-001 runs (and corresponding new execution in restart case)
Denied-case additional invocations: 0
Replay additional invocations: 0 (DAEMON-IPC-006)
Unexpected invocations: 0 recorded

SAFETY
LIVE operations: None
Physical device operations: None
External network actuator operations: None
GPIO/serial/MQTT operations: None

PRODUCTION SOURCE CHANGES: NONE
REMAINING BLOCKERS: Cargo-driven daemon integration compile/run and required daemon regression suites not completed with recorded results (compilation/time/environment/log-capture limitations in this session); same-UID privilege limitation (unix:1000:1000); production key provisioning and separate service principal configuration unverified; cross-language serialization unverified; all non-cortex_action execution surfaces remain unremediated/out of scope.
FINAL DECISION: PARTIALLY VERIFIED — BLOCKED
```

## Evidence index (logs/artifacts)

- `docs/regression_logs/contract_tests.log`, `docs/regression_logs/contract_tests_final.log` — contract tests (exit 0)
- `docs/regression_logs/broker_tests.log`, `docs/regression_logs/broker_tests_final.log` — broker tests (exit 0, 22 passed)
- `docs/regression_logs/stage2_cargo_check.log`, `docs/regression_logs/stage2_daemon_check.log` — daemon cargo check (exit 0)
- `docs/regression_logs/iocafl_binary_final.log` — compiled-binary DAEMON-IPC-001..009 (exit 0, 9 passed)
- `docs/regression_logs/stage2_harness_build.log`, `docs/regression_logs/stage2_integration_norun.log`, `docs/regression_logs/cargo_regression_closure.log`, `docs/regression_logs/final_stage2_*`, `docs/regression_logs/final_stage3_iocafl_cargo.log` — incomplete/partial cargo-driven regression attempts (no completed recorded exits for required daemon regression sequence)
- Binaries verified: `itheris-daemon/target/debug/iocafl_ipc_harness`, `itheris-daemon/target/debug/deps/iocafl_cortex_integration-b1d4f356e9d5d095`, `crates/itheris-execution-broker/target/debug/itheris_exec_broker`, `crates/itheris-execution-broker/target/debug/itheris_sim_actuator`
