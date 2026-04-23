# UX and Human-in-the-Loop Specification

## User-Facing Response Requirements

- Show `confidence` and uncertainty language on every material answer.
- Show source citation and retrieval timestamp for grounded answers.
- If fallback is used, display fallback reason and escalation path.

## Approval Workflow Requirements

- High/critical actions require one-step `Approve`, `Reject`, or `Edit` flow.
- Approval UI must show action risk class and audit impact before confirmation.
- Denied or expired approvals return actionable next-step guidance.

## Human Escalation Path

- Escalate to human reviewer when:
  - confidence below threshold,
  - tool/action failure is repeated,
  - policy ambiguity or conflict is detected.
- Escalation must preserve conversation context and cited evidence.
- Escalation affordance must be available in the same action panel (single click/tap).

## Feedback Capture Requirements

- Provide `thumbs_up` and `thumbs_down` controls on assistant responses.
- When `thumbs_down` is selected, require a reason category:
  - incorrect answer,
  - missing citation/evidence,
  - unsafe recommendation,
  - poor action outcome,
  - other.
- Persist feedback with response id, confidence, and action context for monthly review.

## UX Acceptance Metrics

- Approval completion rate `>=80%` for intended tasks in pilot.
- Escalation handoff completeness `>=95%` (context + rationale + evidence).
- User-rated clarity for confidence and risk messaging `>=4.0/5`.
