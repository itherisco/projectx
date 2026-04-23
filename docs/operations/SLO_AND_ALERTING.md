# SLOs and Alerting Policy

## Service Level Objectives

- Availability SLO: `99.9%` monthly for IPC and action approval paths.
- Latency SLO: P95 response latency `< 5s` for standard assistant requests.
- Safety SLO: `100%` of high/critical actions require approval token.
- Audit SLO: `100%` of high/critical actions have immutable audit entries.

## Error Budget

- Monthly availability error budget: `43m 49s`.
- Safety/audit objectives have zero tolerated misses in production.

## Alerts

- **P1**: approval bypass, audit-chain break, or unauthorized high-risk action.
- **P2**: P95 latency breach for 30 minutes, repeated IPC timeouts.
- **P3**: non-critical tooling degradation or provider preflight failures in dev/stage.

## On-Call Routing

- Primary: Ops/SRE
- Secondary: Backend Engineering
- Security escalation: Security Engineering (for P1/P2 security incidents)

## Validation Hooks

- `scripts/release_hardening_validation.sh`
- `scripts/test_startup_validation.sh`
- `.github/workflows/ci.yml`

