# AI Rollout Risk Register

## Active Risks

| Risk ID | Area | Current Level | Owner | Mitigation | Target Close |
|---|---|---|---|---|---|
| R-001 | Data freshness/provenance drift | Medium | AI Eng | Freshness SLA + stale-source fallback + provenance checks | 2026-05-15 |
| R-002 | Prompt/model regression | Medium | AI Eng | Change-control checklist + regression gate + rollback runbook link | 2026-05-22 |
| R-003 | Approval UX confusion | Medium | Product/UX | UX/HITL spec + explicit confidence and escalation states | 2026-05-29 |
| R-004 | Eval report inconsistency | Medium | AI Eng + Ops | Evaluation reporting contract + schema checks in validation | 2026-05-10 |
| R-005 | Operational SLO drift under load | Medium | Ops/SRE | Alert tuning + load test and rollback drill cadence | 2026-06-01 |

## Residual Risk Acceptance Rules

- No residual `High` risk accepted for broad rollout.
- Residual `Medium` risk requires:
  - named owner,
  - documented mitigation,
  - target closure date,
  - governance sign-off in go/no-go review.

## Review Cadence

- Weekly: risk status update and blocker review.
- Monthly: trend review for reopened/aged risks.
- Quarterly: governance recertification and control matrix refresh.
