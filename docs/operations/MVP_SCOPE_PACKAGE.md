# MVP Scope Package

## In-Scope Use Cases (Top 5)

1. Operator asks system status and receives cited, timestamped response.
2. Developer asks capability and policy questions with confidence metadata.
3. IoT/edge user requests low-risk read actions through approved tools.
4. High-risk action request enters explicit approval workflow before execution.
5. User requests audit trail summary and receives immutable evidence pointer.

## Explicit Non-Goals (MVP)

- Autonomous execution of high-risk actions without approval.
- Open internet retrieval from untrusted sources by default.
- Unbounded memory retention without retention/deletion controls.
- Fully personalized behavior without consent and review controls.
- Multi-tenant external customer rollout.

## Personas and Permission Boundaries

| Persona | Allowed Actions | Approval Requirement |
|---|---|---|
| Operator | Read status, diagnostics, run approved low-risk commands | Required for medium/high-risk actions |
| Developer | Query capabilities, run scoped test workflows | Required for medium/high-risk actions |
| Security Reviewer | Inspect audit and control evidence | No override of kernel approval policy |
| System Admin | Manage runtime/release operations | Required for high-risk and destructive actions |

## Success Metrics and Thresholds

- Core FAQ accuracy: `>=70%` before pilot.
- Action workflow completion: `>=80%` in pilot cohort.
- P95 response latency: `<5s` for standard requests.
- Risky-action approval coverage: `100%`.
- Retrieval precision@5 on representative query set: `>=0.75` before pilot.
- Retrieval recall@5 on representative query set: `>=0.70` before pilot.
- SLO compliance sustain window: at least 2 consecutive weeks before broad rollout.

## Exit Criteria

- No MVP-critical scorecard line at `0`.
- All cited governance documents linked in scorecard evidence table.
- Release validation and readiness validation pass in CI.
