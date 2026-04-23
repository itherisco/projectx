# ITHERIS Merged Execution Backlog

Last updated: 2026-04-10

This backlog merges all active and legacy implementation plans into one execution map.

## Scope Sources

Authoritative:
- `docs/operations/ITHERIS_MASTER_COMPLETION_CHECKLIST.md`
- `docs/operations/ITHERIS_IMPLEMENTATION_PLANS_AND_COMPLETION.md`
- `plans/PHASE7_CRITICAL_REMEDIATION_PLAN.md`
- `plans/SOVEREIGN_AUDIT_FIXES_IMPLEMENTATION_PLAN.md`

Legacy streams included by operator directive:
- `implementation_plan.md`
- `finl plan.md`
- `fixes plan.md`
- `ITHERIS_Production_Deployment_Plan.md`

## Canonical Workstream Mapping

| Backlog ID | Workstream | Primary Tasks | Source Plans | Dependencies | Evidence Artifact | Acceptance Test / Gate |
|---|---|---|---|---|---|---|
| W0-PLAN-MERGE | Program governance | Merge and deduplicate all plan tasks; record conflict resolutions | ops + legacy plans | None | `docs/operations/ITHERIS_IMPLEMENTATION_PLANS_AND_COMPLETION.md` | Gate D tracker updated |
| W1-RUNTIME-PATH | Runtime/daemon | Enforce canonical Rust sovereign action path and remove bypass routes | Phase 7, Sovereign audit, fixes plan | W0 | `test_results/summary.txt` | Gate A + Gate B |
| W2-TRUST-CONSISTENCY | Trust/security | Align confirmation, auth, and fail-shut semantics across Rust/Julia | Phase 7, Sovereign audit | W1 | `test_results/evaluation_report.json` | Gate B + C2 checks |
| W3-COGNITIVE-RUNTIME | Cognitive orchestration | Finalize runtime loop behavior and fallback policy contracts | Phase 7, implementation plan | W1 | `test_results/test_report.json` | Gate C1 checks |
| W4-CI-HARDENING | Validation/release | Expand CI matrix; hard-fail required security/reliability checks | ops rollout docs + Phase 7 | W1,W2,W3 | `release_validation/summary.txt` | Gate C |
| W5-OPS-READINESS | Rollout governance | Synchronize status, scorecard, pilot go/no-go and risk artifacts | ops docs + legacy status files | W4 | `docs/operations/AI_READINESS_SCORECARD.md` | Gate D |

## Conflict Resolution Ledger

| Conflict | Resolution Rule | Selected Basis |
|---|---|---|
| Readiness mismatch (`STATUS*.md` vs scorecard/go-no-go docs) | Operations docs over legacy status narratives | `docs/operations/AI_READINESS_SCORECARD.md` + `docs/operations/PILOT_EXECUTION_AND_GO_NO_GO.md` |
| IPC route ambiguity (legacy socket paths and mixed transports) | Single canonical route for privileged actions via sovereign Rust mediation | `itheris-daemon/src/ipc_server.rs` and `adaptive-kernel/kernel/ipc/SocketConnector.jl` |
| Placeholder implementation marked as complete in legacy plans | Code and test evidence override plan claims | Current repository code + `test_results/` + `release_validation/` artifacts |

## Definition of Backlog Completion

Each backlog item is complete only when all are true:
- Implementation is landed in code.
- A verifiable test or validation command has passed.
- Evidence artifact path is updated.
- Related checklist gate item is marked complete in `docs/operations/ITHERIS_MASTER_COMPLETION_CHECKLIST.md`.
