# Tool Action Safety Contract

## Scope

This contract applies to all assistant tool and action paths that can read, write, execute, or trigger side effects.

## Required Tool Schema Controls

- Every tool must publish a versioned request/response schema.
- Inputs must be strictly typed and validated before execution.
- Outputs must be strictly typed and include status and error envelope fields.
- Unknown fields must be rejected by default.

## Idempotency and Retry Requirements

- Every write/destructive action must include an idempotency key.
- Retries are only allowed for known transient errors.
- Retry policy must use bounded attempts and exponential backoff.
- Non-idempotent actions must never be retried automatically.

## Approval and Risk Gating

- High and critical risk classes require user approval before execution.
- Approval state machine must support `Approve`, `Reject`, and `Edit`.
- Approval payload must display risk class, intent, and expected side effect.
- Expired approvals must fail closed with actionable next-step guidance.

## Low-Confidence and Failure Handoff

- If confidence is below threshold, action execution is blocked and human handoff is offered.
- Repeated tool failures trigger human escalation with conversation context.
- Handoff payload must include confidence, rationale, cited sources, and failed step details.

## Error Message Contract

- Tool errors must include:
  - stable `error_code`,
  - plain-language `message`,
  - `next_step` guidance,
  - optional `retryable` flag.
- Errors must not leak secrets, keys, or sensitive infrastructure internals.

## Evidence and Validation Hooks

- Runtime enforcement evidence:
  - `adaptive-kernel/kernel/trust/SecureConfirmationGate.jl`
  - `itheris-daemon/src/secure_confirmation.rs`
  - `itheris-daemon/src/ipc_server.rs`
- Release validation:
  - `scripts/test_itheris_integration.sh`
  - `scripts/release_hardening_validation.sh`
  - `scripts/validate_ai_readiness.sh`
