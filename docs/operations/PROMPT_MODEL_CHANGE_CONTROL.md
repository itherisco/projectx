# Prompt and Model Change Control

## Change Types

- Prompt template update
- Model/provider routing change
- Tool-calling policy change
- Safety threshold or fallback behavior change

## Required Change Package

Each change must include:

1. Change summary and rationale.
2. Linked test evidence (regression + failure-path coverage).
3. Security impact note for risky-action flows.
4. Rollback steps linked to `docs/operations/ROLLBACK_CHECKLIST.md`.
5. Owner and approver sign-off.

## Release Gates

- No prompt/model change may ship without regression artifacts.
- High-risk changes require explicit review by Security and Ops.
- Any production degradation triggers rollback to last known-good config.

## Auditability

- Every change is tracked in release notes with evidence links.
- Governance review samples recent changes monthly for policy conformance.
