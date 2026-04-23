# Rollout and Governance Cadence

## Ownership (RACI-lite)

- Product Owner: scope, KPIs, rollout criteria
- AI Engineering: prompts, evals, confidence/fallback behavior
- Backend Engineering: tool/action reliability and integration safety
- Security Engineering: controls, audits, compliance evidence
- Ops/SRE: observability, incident response, release gates

## Canonical Policy Sources

- `docs/operations/AI_READINESS_SCORECARD.md`
- `docs/operations/MVP_SCOPE_PACKAGE.md`
- `docs/operations/RISK_REGISTER.md`
- `docs/operations/PROMPT_MODEL_CHANGE_CONTROL.md`
- `docs/operations/UX_HITL_SPEC.md`
- `docs/operations/EVALUATION_REPORTING_CONTRACT.md`
- `docs/operations/TOOL_ACTION_SAFETY_CONTRACT.md`
- `docs/operations/PILOT_EXECUTION_AND_GO_NO_GO.md`

## Stage Gates

- **Gate 1 (Day 14)**: Scope, non-goals, role boundaries complete.
- **Gate 2 (Day 35)**: Citation contract and retrieval quality baseline pass.
- **Gate 3 (Day 60)**: Approval and immutable audit enforcement verified.
- **Gate 4 (Day 80)**: SLO/alerts/on-call and compliance evidence complete.
- **Gate 5 (Day 90)**: Pilot outcomes reviewed; go/no-go for broad rollout.

## Rollout Policy

- Cohort 1: Internal ops users
- Cohort 2: Developer assistant users
- Cohort 3: IoT/edge workflows with strict approval gate
- Expansion requires no P1 incidents for 2 consecutive weeks.

## Change Control

- Prompt/model/tool changes require:
  - linked test evidence
  - security impact review for risky actions
  - rollback procedure in release notes
  - owner + approver sign-off
  - regression evidence before release

## Go/No-Go Decision Rules

- Pilot launch allowed only when all MVP-critical scorecard sections are `>=1`.
- Broad rollout requires:
  - mostly `2` scores,
  - sustained SLO compliance for at least 2 weeks,
  - explicit residual risk acceptance for any remaining `1` scores.

## Review Cadence

- Weekly: failure pattern triage and mitigation priorities.
- Monthly: quality/risk/cost review.
- Quarterly: governance review and control matrix refresh.

## Current Promotion Status

- Verification pass date: 2026-04-10
- Gate posture: pilot hardening in progress, broad rollout not approved
- Blocking reasons: chat-plane dependent integration coverage still partial, gRPC readiness not yet consistently demonstrated

## A1-D6 Governance Sign-off Snapshot (2026-04-10T15:10:00Z)

- Product sign-off: Pending (pilot KPI evidence not yet populated)
- Security sign-off: Conditional/Pending (fail-closed verification and audit-chain gate unresolved)
- Ops sign-off: Conditional/Pending (release hardening run incomplete and CI consecutive-green gate blocked by missing token)
- Promotion decision: `No-Go` for broad rollout, continue controlled pilot hardening and remediation

