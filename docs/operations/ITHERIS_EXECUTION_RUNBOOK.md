# ITHERIS Execution Runbook (A1 -> D6)

Last updated: 2026-04-10
Source of truth:
- `docs/operations/ITHERIS_MASTER_COMPLETION_CHECKLIST.md`
- `docs/operations/ITHERIS_MERGED_EXECUTION_BACKLOG.md`
- `docs/operations/AI_READINESS_SCORECARD.md`
- `docs/operations/PILOT_EXECUTION_AND_GO_NO_GO.md`
- `docs/operations/ROLLBACK_CHECKLIST.md`
- `docs/operations/SLO_AND_ALERTING.md`

Format per line:
**Task | Code snippet / command | Artifact | Pass-Fail rule**

---

## A) Phase 7 Critical Remediation

| ID | Task | Code snippet / command | Artifact | Pass-Fail rule |
|---|---|---|---|---|
| A1 | Restore Julia-Rust integration (`jlrs`, embed path, async-safe callbacks, no manual `dlsym`) + prove IPC | Verify code in `itheris-daemon/Cargo.toml` and FFI runtime files; run: `julia --project=adaptive-kernel adaptive-kernel/tests/test_libitheris_resolver_shim.jl` and `julia --project=adaptive-kernel adaptive-kernel/tests/test_runtime_isolation_verification.jl` | `test_results/` logs, `release_validation/libitheris_resolver_shim.log` | PASS if integration tests are green and no privileged fallback path remains; FAIL otherwise |
| A2 | Close hypervisor/isolation gap with software isolation + production decision record | `julia --project=adaptive-kernel adaptive-kernel/tests/test_runtime_isolation_verification.jl` | `release_validation/runtime_isolation_verification.log` + isolation decision note | PASS if isolation verification passes and SGX/SEV decision is documented; FAIL otherwise |
| A3 | Hardware fail-closed architecture spec | Document includes watchdog, GPIO emergency shutdown, panic response protocol, PCB integration, kernel panic behavior | Hardware design artifact linked in operations docs | PASS if all required sections are present and signed off; FAIL if any section is missing |
| A4 | Policy-gradient learning (REINFORCE/PPO + baseline + trajectories) | Run policy/learning convergence tests in Julia project | Test report in `test_results/` | PASS if policy improvement over baseline is demonstrated; FAIL otherwise |
| A5 | Semantic memory compression (VAE + prioritization + integration) | Run memory benchmark tests (footprint + recall quality) | Benchmark artifact in `test_results/` | PASS if footprint reduction >50% with acceptable recall retention; FAIL otherwise |
| A6 | Replace `CodeAgent.execute_code_safely` stub with hardened sandbox | Validate `adaptive-kernel/sandbox/ExecutionSandbox.jl`; run: `julia --project=adaptive-kernel adaptive-kernel/tests/test_execution_sandbox_shell_routing.jl` | Test log in `test_results/` or `release_validation/` | PASS if timeout/resource/fs/network controls are enforced and tests pass; FAIL on bypass or missing controls |
| A7 | IPC cryptographic signing end-to-end | Validate signing path + run: `julia --project=adaptive-kernel adaptive-kernel/tests/test_trust_audit_integration.jl` | `release_validation/trust_audit_integration.log` | PASS if tampered messages are rejected and valid messages verify; FAIL otherwise |
| A8 | Native `/dev/shm` IPC mode + latency benchmark | Startup + IPC benchmark command set via release scripts | Benchmark + startup logs | PASS if shared-memory mode works as required and latency target is met/justified; FAIL otherwise |
| A9 | Full `SecureConfirmationGate` migration | Validate `adaptive-kernel/kernel/trust/SecureConfirmationGate.jl` and `itheris-daemon/src/secure_confirmation.rs`; run secure confirmation tests in release suite | `release_validation/rust_secure_confirmation_tests.log` + audit evidence | PASS if confirmations are secure, expire fail-closed, and are audited; FAIL otherwise |

---

## B) Sovereign Audit Fixes

| ID | Task | Code snippet / command | Artifact | Pass-Fail rule |
|---|---|---|---|---|
| B1 | Rust Warden hardening (payload limits, strict schema, fail-closed bind, watchdog) | Validate `itheris-daemon/src/action_listener.rs`; run: `./scripts/test_itheris_integration.sh` | `test_results/test_report.json`, `release_validation/security_regression.log` | PASS if oversized/invalid payloads are rejected and daemon remains stable; FAIL otherwise |
| B2 | Julia brain hardening (`Sockets` removals, `Base.run` replacement, `SocketConnector`, thought-action buffer) | Validate `adaptive-kernel/kernel/ipc/SocketConnector.jl`, `adaptive-kernel/kernel/ipc/RustIPC.jl`, `adaptive-kernel/sandbox/ExecutionSandbox.jl`; run hardening tests | `release_validation/hardening_regression.log` | PASS if all remaining follow-ups are validated; FAIL if still partial/unproven |
| B3 | Bridge consolidation and fail-shut behavior (Rust + Julia) | `./scripts/test_startup_validation.sh` | `release_validation/startup_validation.log` | PASS if canonical sockets are present and sanctioned heartbeat succeeds; FAIL otherwise |
| B4 | Remove fallback bypass + verify fail-closed if Rust unavailable | Validate `adaptive-kernel/kernel/ipc/RustIPC.jl`; run fail-closed integration tests | `test_results/summary.txt` + logs | PASS if unavailable Rust path blocks actions safely; FAIL if any permissive fallback remains |

---

## C) Verification and Evidence Pack

| ID | Task | Code snippet / command | Artifact | Pass-Fail rule |
|---|---|---|---|---|
| C1 | Functional/integration validation | `./scripts/release_hardening_validation.sh` | `release_validation/summary.txt` + stage logs | PASS if all required stages pass; FAIL on any failed stage |
| C2 | Security validation | `julia scripts/check_audit_chain.jl` + `./scripts/release_hardening_validation.sh` | `release_validation/audit_chain.log`, `security_regression.log` | PASS if all required controls are green with no critical findings; FAIL otherwise |
| C3 | Operations/release hardening evidence | `./scripts/validate_ai_readiness.sh && python3 scripts/check_readiness_gates.py && scripts/check_consecutive_green.sh 5 main CI` | `release_validation/`, CI run evidence, updated `test_results/summary.txt` | PASS if readiness validators pass, CI consecutive-green gate passes, and rollback evidence exists; FAIL otherwise |

---

## D) Readiness Promotion Checklist

| ID | Task | Code snippet / command | Artifact | Pass-Fail rule |
|---|---|---|---|---|
| D1 | Update scorecard with evidence-backed scores | Validate via: `./scripts/validate_ai_readiness.sh` | `docs/operations/AI_READINESS_SCORECARD.md` | PASS if each score change has linked evidence; FAIL otherwise |
| D2 | Confirm no MVP-critical section below `1` | `python3 scripts/check_readiness_gates.py` | Readiness gate output | PASS if no MVP-critical `0` exists; FAIL otherwise |
| D3 | Confirm broad rollout criteria met or residual risk accepted | Compare checklist/risk/go-no-go docs | Signed decision record | PASS if criteria met or residual risks explicitly accepted by owners; FAIL otherwise |
| D4 | Update pilot go/no-go with live cohort KPI evidence | Weekly KPI consolidation into pilot doc | `docs/operations/PILOT_EXECUTION_AND_GO_NO_GO.md` | PASS if KPI rows are populated with real values and decision rationale; FAIL otherwise |
| D5 | Update rollout governance sign-off status | Governance review and owner confirmation | `docs/operations/ROLLOUT_GOVERNANCE.md` | PASS if Product/Security/Ops sign-offs are recorded; FAIL otherwise |
| D6 | Publish final completion summary | Final synthesis from A/B/C/D evidence | `docs/operations/ITHERIS_IMPLEMENTATION_PLANS_AND_COMPLETION.md` | PASS if all gates closed with verifiable evidence links; FAIL otherwise |

---

## Standard Execution Sequence (per cycle)

```bash
./scripts/test_startup_validation.sh
./scripts/test_itheris_integration.sh
./scripts/release_hardening_validation.sh
./scripts/validate_ai_readiness.sh
python3 scripts/check_readiness_gates.py
scripts/check_consecutive_green.sh 5 main CI
```

Rule:
- If any command fails, stop readiness promotion.
- Fix only failing checklist items.
- Rerun full sequence.
- Record all artifacts before marking checklist items complete.

---

## Code Verification Checklist (quick audit points)

- `itheris-daemon/src/action_listener.rs`: payload bounds, strict schema, fail-closed error handling.
- `adaptive-kernel/kernel/ipc/RustIPC.jl`: no permissive fallback for privileged actions.
- `adaptive-kernel/kernel/trust/SecureConfirmationGate.jl`: secure token generation, timeout, audit integration.
- `itheris-daemon/src/secure_confirmation.rs`: approve/reject/edit flow with expiry fail-closed.
- `adaptive-kernel/sandbox/ExecutionSandbox.jl`: timeout/resource/filesystem/network controls.
- `adaptive-kernel/kernel/trust/FlowIntegrity.jl`: signing/verification and flow-token enforcement.

---

## Operator Sign-off Block

- Run ID:
- Date:
- Operator:
- Gate A status:
- Gate B status:
- Gate C status:
- Gate D status:
- Residual risks accepted by:
- Final go/no-go decision:
