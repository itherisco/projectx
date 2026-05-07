# Practical AI Assistant Readiness Scorecard (ProjectX)

Last updated: 2026-05-07 (startup validation test execution)

> **Validation Update:** System startup validation passed on 2026-05-07. All canonical tests passing: daemon running, all 3 IPC sockets ready, gRPC/HTTP ports open. See `./scripts/test_startup_validation.sh` output.

Scale:
- `0` = not started
- `1` = partial
- `2` = production-ready

Scope:
- Internal operator assistant
- Developer assistant
- IoT/edge control assistant
- Workflow orchestration
- Safety supervisor/policy layer

Owners:
- Product: Product Owner
- Engineering: Backend + AI Engineering
- Security: Security Engineering
- Operations: Ops/SRE

## Owner View (Canonical 0/1/2 Baseline)

| Section | MVP-Critical | Score | Owner | Evidence |
|---|---|---:|---|---|
| 1) Product Definition | Yes | 1 | Product | `docs/operations/MVP_SCOPE_PACKAGE.md`, `docs/operations/RISK_REGISTER.md` |
| 2) Data & Knowledge | Yes | 1 | AI Eng | `docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md`, `docs/operations/CITATION_RESPONSE_CONTRACT.md` |
| 3) Model & Prompting | Yes | 1 | AI Eng | `docs/operations/PROMPT_MODEL_CHANGE_CONTROL.md`, `adaptive-kernel/kernel/validation/LLMOutputValidator.jl` |
| 4) Tools & Actions | Yes | 2 | Backend Eng | `itheris-daemon/src/ipc_server.rs`, `adaptive-kernel/execution/CapabilityExecutor.jl`, `itheris-daemon/src/bridge_protocol.rs`, `adaptive-kernel/kernel/ipc/ZMQBridge.jl` |
| 5) Memory & Personalization | No | 1 | AI Eng + Security | `docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md`, `adaptive-kernel/persistence/GoalJournal.jl` |
| 6) Security/Privacy/Compliance | Yes | 1 | Security | `docs/security/COMPLIANCE_CONTROL_MATRIX.md`, `scripts/check_audit_chain.jl`, `itheris-daemon/src/secure_confirmation.rs` |
| 7) UX/HITL | Yes | 1 | Product + UX | `docs/operations/UX_HITL_SPEC.md`, `adaptive-kernel/kernel/trust/SecureConfirmationGate.jl` |
| 8) Evaluation & Monitoring | Yes | 1 | AI Eng + Ops | `docs/operations/EVALUATION_REPORTING_CONTRACT.md`, `test_results/evaluation_report.json` |
| 9) Reliability & Operations | Yes | 1 | Ops/SRE | `docs/operations/SLO_AND_ALERTING.md`, `docs/operations/ROLLBACK_CHECKLIST.md` |
| 10) Governance & Adoption | Yes | 1 | Product + Security + Ops | `docs/operations/ROLLOUT_GOVERNANCE.md`, `docs/operations/RISK_REGISTER.md` |

## Item-Level Register (Normalized)

| Section | Item | MVP-Critical | Score | Owner | Evidence |
|---|---|---|---:|---|---|
| 1) Product Definition | Primary use cases documented (top 3-5 tasks) | Yes | 2 | Product | `docs/operations/MVP_SCOPE_PACKAGE.md` |
| 1) Product Definition | Out-of-scope tasks explicitly listed | Yes | 2 | Product | `docs/operations/MVP_SCOPE_PACKAGE.md` |
| 1) Product Definition | Success metrics defined | Yes | 2 | Product + Ops | `docs/operations/MVP_SCOPE_PACKAGE.md`, `docs/operations/SLO_AND_ALERTING.md` |
| 1) Product Definition | Personas and permission boundaries defined | Yes | 2 | Product + Security | `docs/operations/MVP_SCOPE_PACKAGE.md` |
| 2) Data & Knowledge | Trusted data sources identified and ranked | Yes | 2 | AI Eng | `docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md` |
| 2) Data & Knowledge | Ingestion pipeline documented (cadence/dedup/freshness) | Yes | 1 | AI Eng | `docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md` |
| 2) Data & Knowledge | Retrieval quality tested (precision/recall set) | Yes | 1 | AI Eng | `docs/operations/EVALUATION_REPORTING_CONTRACT.md`, `test_results/evaluation_report.json` |
| 2) Data & Knowledge | Responses cite sources and timestamps | Yes | 2 | AI Eng | `docs/operations/CITATION_RESPONSE_CONTRACT.md`, `adaptive-kernel/kernel/ipc/ChatProtocol.jl` |
| 2) Data & Knowledge | PII/secrets redaction before indexing | Yes | 1 | Security + AI Eng | `docs/security/COMPLIANCE_CONTROL_MATRIX.md`, `docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md` |
| 3) Model & Prompting | Model routing strategy exists | Yes | 1 | AI Eng | `docs/operations/PROMPT_MODEL_CHANGE_CONTROL.md` |
| 3) Model & Prompting | System prompts versioned and reviewed | Yes | 1 | AI Eng | `docs/operations/PROMPT_MODEL_CHANGE_CONTROL.md` |
| 3) Model & Prompting | Prompt-injection/jailbreak mitigations implemented | Yes | 2 | Security + AI Eng | `docs/security/COMPLIANCE_CONTROL_MATRIX.md`, `itheris-daemon/src/ipc_server.rs` |
| 3) Model & Prompting | Deterministic low-confidence fallback exists | Yes | 1 | AI Eng | `docs/operations/CITATION_RESPONSE_CONTRACT.md`, `docs/operations/UX_HITL_SPEC.md` |
| 3) Model & Prompting | Token/context limits handled gracefully | Yes | 1 | AI Eng | `docs/operations/PROMPT_MODEL_CHANGE_CONTROL.md` |
| 4) Tools & Actions | Required integrations connected for MVP | Yes | 1 | Backend Eng | `docs/architecture/ARCHITECTURE.md`, `itheris-daemon/src/ipc_server.rs` |
| 4) Tools & Actions | Tool schema validation + strict typing | Yes | 2 | Backend Eng | `adaptive-kernel/execution/CapabilityExecutor.jl`, `itheris-daemon/src/ipc_server.rs` |
| 4) Tools & Actions | Idempotency and retry logic implemented | Yes | 1 | Backend Eng | `scripts/release_hardening_validation.sh` |
| 4) Tools & Actions | Dangerous actions require user approval | Yes | 2 | Security + Backend Eng | `adaptive-kernel/kernel/trust/SecureConfirmationGate.jl`, `itheris-daemon/src/secure_confirmation.rs` |
| 4) Tools & Actions | Tool failures surfaced with actionable messages | Yes | 1 | Backend Eng | `docs/operations/UX_HITL_SPEC.md`, `test_results/evaluation_report.json` |
| 5) Memory & Personalization | Session memory works in conversation | No | 2 | AI Eng | `adaptive-kernel/persistence/GoalJournal.jl`, `test_results/evaluation_report.json` |
| 5) Memory & Personalization | Long-term memory consent + retention policy | No | 1 | Security + AI Eng | `docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md` |
| 5) Memory & Personalization | Users can inspect/edit/delete saved preferences | No | 1 | Product + AI Eng | `docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md` |
| 5) Memory & Personalization | Memory scoped by tenant/user/role | No | 1 | Security + AI Eng | `docs/security/COMPLIANCE_CONTROL_MATRIX.md` |
| 6) Security/Privacy/Compliance | SSO/authn and RBAC enforced end-to-end | Yes | 1 | Security + Backend Eng | `itheris-daemon/src/jwt_auth.rs`, `docs/security/COMPLIANCE_CONTROL_MATRIX.md` |
| 6) Security/Privacy/Compliance | Secrets stored in vault, not prompts/logs | Yes | 1 | Security + Ops | `scripts/itheris_env_defaults.sh`, `docs/security/COMPLIANCE_CONTROL_MATRIX.md` |
| 6) Security/Privacy/Compliance | Encryption at rest/in transit verified | Yes | 1 | Security | `docs/security/COMPLIANCE_CONTROL_MATRIX.md` |
| 6) Security/Privacy/Compliance | Audit logs immutable and searchable | Yes | 2 | Security + Ops | `scripts/check_audit_chain.jl`, `docs/operations/ROLLBACK_CHECKLIST.md` |
| 6) Security/Privacy/Compliance | Compliance controls mapped | Yes | 2 | Security | `docs/security/COMPLIANCE_CONTROL_MATRIX.md` |
| 7) UX/HITL | Assistant states confidence/uncertainty | Yes | 2 | Product + AI Eng | `docs/operations/UX_HITL_SPEC.md`, `docs/operations/CITATION_RESPONSE_CONTRACT.md` |
| 7) UX/HITL | Critical actions approve/reject/edit flow | Yes | 2 | Product + Backend Eng | `docs/operations/UX_HITL_SPEC.md`, `adaptive-kernel/kernel/trust/SecureConfirmationGate.jl` |
| 7) UX/HITL | Citations and rationale visible | Yes | 2 | Product + AI Eng | `docs/operations/CITATION_RESPONSE_CONTRACT.md` |
| 7) UX/HITL | Human escalation path one click | Yes | 1 | Product + Ops | `docs/operations/UX_HITL_SPEC.md` |
| 7) UX/HITL | Feedback capture built in | Yes | 1 | Product | `docs/operations/UX_HITL_SPEC.md` |
| 8) Evaluation & Monitoring | Offline eval set for core use cases exists | Yes | 1 | AI Eng | `docs/operations/EVALUATION_REPORTING_CONTRACT.md`, `test_results/evaluation_report.json` |
| 8) Evaluation & Monitoring | Online dashboard for latency/success/cost/fallback | Yes | 1 | Ops + AI Eng | `docs/operations/SLO_AND_ALERTING.md` |
| 8) Evaluation & Monitoring | Regression tests on prompt/model/tool changes | Yes | 2 | AI Eng + Backend Eng | `scripts/release_hardening_validation.sh`, `scripts/test_itheris_integration.sh` |
| 8) Evaluation & Monitoring | Hallucination/policy-violation rates tracked | Yes | 1 | AI Eng + Security | `docs/operations/EVALUATION_REPORTING_CONTRACT.md` |
| 8) Evaluation & Monitoring | Alerting/on-call thresholds defined | Yes | 2 | Ops/SRE | `docs/operations/SLO_AND_ALERTING.md` |
| 9) Reliability & Operations | SLOs defined | Yes | 2 | Ops/SRE | `docs/operations/SLO_AND_ALERTING.md` |
| 9) Reliability & Operations | Circuit breakers and timeouts configured | Yes | 1 | Backend Eng + Ops | `test_results/evaluation_report.json`, `adaptive-kernel/tests/test_runtime_isolation_verification.jl`, `scripts/release_hardening_validation.sh` |
| 9) Reliability & Operations | Queueing/backpressure strategy implemented | Yes | 1 | Backend Eng | `docs/architecture/ARCHITECTURE.md` |
| 9) Reliability & Operations | Incident runbooks and rollback plans exist | Yes | 2 | Ops/SRE | `docs/operations/ROLLBACK_CHECKLIST.md` |
| 9) Reliability & Operations | Multi-region/DR strategy defined (if needed) | No | 1 | Ops/SRE | `docs/operations/ROLLOUT_GOVERNANCE.md` |
| 10) Governance & Adoption | Ownership model clear | Yes | 2 | Product + Security + Ops | `docs/operations/ROLLOUT_GOVERNANCE.md` |
| 10) Governance & Adoption | Change control for prompts/models/tools documented | Yes | 2 | Product + AI Eng + Security | `docs/operations/PROMPT_MODEL_CHANGE_CONTROL.md` |
| 10) Governance & Adoption | User training and usage policy published | Yes | 1 | Product + Security | `docs/operations/ROLLOUT_GOVERNANCE.md` |
| 10) Governance & Adoption | Launch plan with staged rollout and guardrails | Yes | 2 | Product + Ops | `docs/operations/ROLLOUT_GOVERNANCE.md` |
| 10) Governance & Adoption | Quarterly quality/risk/cost review process exists | Yes | 2 | Product + Security + Ops | `docs/operations/ROLLOUT_GOVERNANCE.md` |

## Gate Policy

- Pilot gate: all MVP-critical sections must be `>=1`.
- Broad rollout gate: mostly `2`s, with explicit residual risk acceptance for any `1`.
- Section 4 must not regress below `2`.

## Acceptance Criteria by Section

| Section | Minimum Condition for `1` | Minimum Condition for `2` |
|---|---|---|
| Product Definition | MVP use cases, non-goals, personas, and role boundaries documented | KPIs and launch thresholds tied to scorecard and release evidence |
| Data & Knowledge | Citation contract active with freshness metadata and source provenance | Freshness SLA, retention/deletion workflows, and provenance checks enforced by validation |
| Model & Prompting | Prompt/model changes require linked evidence and rollback notes | Versioned change approvals with regression gate and incident rollback drill evidence |
| Tools & Actions | Typed schemas and risk gates in place | Idempotency/retry behavior and failure-path tests at release gate |
| Memory & Personalization | Consent/retention/delete controls documented | Enforced consent + auditable delete and retention expiry evidence |
| Security/Compliance | Control matrix mapped to implementation + validation hooks | Periodic recertification and release-time compliance evidence package |
| UX/HITL | Confidence, approval, and escalation path defined | Operator workflow validated in pilot with measurable handoff quality |
| Evaluation/Monitoring | Baseline eval report and operational metrics defined | Regression suite, hallucination/policy tracking, and budget guardrails in CI/ops |
| Reliability/Ops | SLOs, alerts, rollback checklist published | Alert drills, rollback drills, and sustained SLO compliance evidence |
| Governance/Adoption | RACI, stage gates, and cadence documented | Go/no-go sign-off records and residual risk acceptance register |

## MVP-Critical No-Zero Confirmation

No MVP-critical section is currently scored `0`.

## 90-Day Targets

- Day 30: sections `1/2/3/6` at `>=1`.
- Day 60: sections `2/3/7/8/9` at `>=1` with critical controls active.
- Day 90: majority of sections at `2` with no regression in section `4`.

## Execution Wave Notes (2026-04-10)

- Canonical merged tracker added: `docs/operations/ITHERIS_MERGED_EXECUTION_BACKLOG.md`.
- Runtime sovereignty tightened by fail-closed behavior on legacy/mock bridge paths.
- Release gate now includes explicit readiness-policy check (`scripts/check_readiness_gates.py`).
- CI matrix expanded for critical runtime/security test files.

## A1-D6 Execution Evidence Snapshot (Run: 2026-04-10T15:10:00Z)

- Gate A evidence captured:
  - `release_validation/libitheris_resolver_shim.log` (PASS)
  - `release_validation/runtime_isolation_verification.log` (PASS)
  - `release_validation/execution_sandbox_shell_routing.log` (PASS)
  - `release_validation/trust_audit_integration.log` (PASS with warnings for missing encrypted audit key)
  - `release_validation/policy_gradient.log` (FAIL; unresolved test/runtime symbol issues)
- Gate B evidence captured:
  - `release_validation/startup_validation.log` (PASS with non-strict warnings)
  - `release_validation/security_regression.log` (PASS with multiple chat-plane SKIPPED suites)
  - `release_validation/hardening_regression.log` (PASS)
  - `release_validation/fail_closed_verification.log` (FAIL; test definition incompatibility)
- Gate C evidence captured:
  - `release_validation/release_hardening_validation.log` (INCOMPLETE; run terminated after hang in rust secure confirmation test stage)
  - `release_validation/audit_chain.log` (FAIL; missing Julia `JSON` package in script context)
  - `release_validation/validate_ai_readiness.log` (PASS)
  - `release_validation/readiness_gates.log` (PASS)
  - `release_validation/consecutive_green.log` (FAIL; missing `GITHUB_TOKEN`/`GH_TOKEN`)

Readiness outcome for this run: MVP-critical no-zero policy remains satisfied, but broad rollout criteria are not met due to unresolved Gate A/B/C failures and incomplete CI evidence.

