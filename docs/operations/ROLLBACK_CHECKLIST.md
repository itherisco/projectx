# Rollback and Recovery Checklist

Use this checklist before any release tag is created and during rollback drills.

## Phase Exit Gates (P0/P1/P2)

- P0 gate: `adaptive-kernel/tests/test_p0_p2_hardening.jl` and startup validation must pass.
- P1 gate: secure confirmation bypass suite must remain green:
  - `julia adaptive-kernel/tests/test_c4_confirmation_bypass.jl`
- P2 gate: audit chain verification and release hardening suite must pass:
  - `julia scripts/check_audit_chain.jl`
  - `./scripts/release_hardening_validation.sh`

## Pre-release Gate

- Confirm `required-checks` is green.
- Confirm 5 consecutive green `CI` runs on `main`:
  - `scripts/check_consecutive_green.sh 5 main CI`
- Confirm canonical startup and IPC validation passed:
  - `./run_itheris.sh --no-tui`
  - `./scripts/test_startup_validation.sh`
- Confirm release hardening suite passed:
  - `./scripts/release_hardening_validation.sh`

## Rollback Trigger Conditions

- Any startup validation failure on production rollout.
- IPC heartbeat not sanctioned.
- Critical security/regression test failure post-deploy.
- Provider health checks fail in `stage`/`prod`.

## Rollback Procedure

1. Stop current runtime:
   - `pkill -f itheris-daemon || true`
2. Redeploy previous known-good artifact/revision.
3. Start canonical runtime:
   - `./run_itheris.sh --no-tui`
4. Re-run startup validation:
   - `./scripts/test_startup_validation.sh`
5. Verify provider health and IPC readiness.
6. Capture incident timeline and MTTR.

## Phase-specific Rollback Notes

- P0 rollback: revert language/journal/trust bootstrap changes if runtime boot regresses.
- P1 rollback: keep compatibility reader/writer for legacy confirmation audit format.
- P2 rollback: if audit hash-chain verification fails, freeze writes, export logs, then restore previous known-good persistence revision.

## Recovery Evidence

- Link to failed and restored CI runs.
- Startup/IPC validation logs.
- Security/regression validation logs.
- MTTR and root-cause notes.
