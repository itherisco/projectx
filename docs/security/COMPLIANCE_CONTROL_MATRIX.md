# Compliance Control Matrix (SOC2 + GDPR + HIPAA)

This matrix maps controls to implementation evidence and validation hooks.

| Control ID | Framework | Control Objective | Implementation Evidence | Validation Hook | Owner |
|---|---|---|---|---|---|
| CC-01 | SOC2 CC6 | Strong auth and role enforcement | `itheris-daemon/src/jwt_auth.rs`, `itheris-daemon/src/kernel.rs` | `scripts/test_startup_validation.sh` | Security |
| CC-02 | SOC2 CC7 | Immutable, searchable audit trail | `adaptive-kernel/src/Persistence/Persistence.jl` | `scripts/check_audit_chain.jl` | Security |
| CC-03 | SOC2 CC7 | Risk-gated approvals for dangerous actions | `adaptive-kernel/kernel/trust/SecureConfirmationGate.jl` | `adaptive-kernel/tests/test_trust_audit_integration.jl` | Security |
| CC-04 | GDPR Art.5 | Data minimization and retention controls | `adaptive-kernel/persistence/GoalJournal.jl`, `adaptive-kernel/memory/Memory.jl` | `scripts/validate_ai_readiness.sh` | Product + Security |
| CC-05 | GDPR Art.15-17 | User inspect/edit/delete support readiness | `docs/operations/AI_READINESS_SCORECARD.md` | `scripts/validate_ai_readiness.sh` | Product |
| CC-06 | HIPAA 164.312(a) | Access controls and least privilege | `itheris-daemon/src/scope.rs`, `itheris-daemon/src/kernel.rs` | `scripts/test_itheris_integration.sh` | Security |
| CC-07 | HIPAA 164.312(c) | Integrity controls for action authorization | `adaptive-kernel/kernel/trust/FlowIntegrity.jl` | `adaptive-kernel/tests/test_flow_integrity.jl` | Security |
| CC-08 | HIPAA 164.312(b) | Audit controls for sensitive operations | `adaptive-kernel/kernel/trust/SecureConfirmationGate.jl` | `scripts/release_hardening_validation.sh` | Security + Ops |
| CC-09 | Multi | Citation and timestamp transparency | `adaptive-kernel/kernel/ipc/ChatProtocol.jl`, `itheris-daemon/src/ipc_server.rs` | `scripts/validate_ai_readiness.sh` | AI Eng |
| CC-10 | Multi | Prompt-injection and policy defense | `adaptive-kernel/cognition/security/InputSanitizer.jl` | `adaptive-kernel/tests/test_c1_prompt_injection.jl` | AI Eng |

## Evidence Packaging

- Release gate artifacts are written under `release_validation/`.
- CI artifacts and test summaries are published by `.github/workflows/ci.yml`.
- Audit chain integrity must pass before production tagging.

