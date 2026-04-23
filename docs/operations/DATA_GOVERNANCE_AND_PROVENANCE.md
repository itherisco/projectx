# Data Governance and Provenance Controls

## Trusted Sources and Scope

- Primary sources are repository-local controlled artifacts and approved internal telemetry.
- Untrusted external sources are excluded from default retrieval unless explicitly approved.
- All grounded answers must include source URI/path and retrieval timestamp.

## Trusted Source Ranking (MVP)

| Rank | Source Class | Examples | Use in Answers |
|---|---|---|---|
| 1 | Governance and safety policy | `docs/security/COMPLIANCE_CONTROL_MATRIX.md`, `docs/operations/AI_READINESS_SCORECARD.md` | Authoritative for policy/compliance and release decisions |
| 2 | Runtime interfaces/contracts | `adaptive-kernel/kernel/ipc/ChatProtocol.jl`, `itheris-daemon/src/ipc_server.rs` | Authoritative for behavior and field-level response requirements |
| 3 | Validation scripts and test evidence | `scripts/validate_ai_readiness.sh`, `scripts/release_hardening_validation.sh`, `test_results/*.json` | Authoritative for current observed status and gate outcomes |
| 4 | Architecture documentation | `docs/architecture/ARCHITECTURE.md` | Explanatory source when implementation-level evidence is also cited |

## Ingestion Pipeline (Cadence, Dedup, Freshness)

1. Enumerate allowlisted sources by path pattern and source rank.
2. Normalize each document to canonical metadata: `source_id`, `uri`, `retrieved_at`, `content_hash`, `source_rank`.
3. Deduplicate by `content_hash`; keep newest `retrieved_at` per `source_id`.
4. Reject stale records when freshness SLA is violated.
5. Store provenance tuple with each indexed chunk: `source_id`, `uri`, `retrieved_at`, `source_rank`.
6. Block promotion to retrieval index if redaction gate fails.

## Freshness SLA

- Operational and policy documents: refresh check within 24 hours.
- Runtime telemetry and health metrics: refresh check within 5 minutes.
- Evaluation artifacts: refresh check per CI run and before release tagging.
- Scorecard/governance documents: refresh check on every merge to `main`.

## Retention and Deletion

- Conversation and decision records follow documented retention windows.
- User-requested delete must be logged with actor, scope, and timestamp.
- Deletion workflows must keep compliance-safe audit metadata (who/when/what scope).

### Retention Policy (MVP)

- Conversation/session memory: 30 days default retention unless stricter policy applies.
- Evaluation and gate artifacts: 90 days minimum for rollout traceability.
- Audit event-chain metadata: retain per compliance baseline; do not allow silent deletion.

## Provenance Quality Checks

- Source entries must include stable `source_id`, canonical `uri`, and `retrieved_at`.
- Responses with confidence below threshold trigger deterministic fallback path.
- Validation scripts enforce presence of citation fields in IPC response contracts.

## Retrieval Quality Test Protocol

- Maintain a representative eval set of 50-100 real queries across top MVP use cases.
- Track precision@k and recall@k on each release candidate.
- Block broad rollout when retrieval precision@5 drops below agreed threshold.
- Record query-level misses in risk register for remediation.

## Redaction Gate (PII and Secrets)

- Scan candidate documents/chunks for secret and PII patterns before indexing.
- Secret classes include API keys, tokens, credentials, private keys, and `.env` payloads.
- PII classes include personal identifiers, contact details, and account numbers.
- On match: redact, quarantine, and log redaction decision with actor and timestamp.
- Validation gate fails if redaction scanner is disabled.

## Controls Mapping

- Citation format: `docs/operations/CITATION_RESPONSE_CONTRACT.md`
- Compliance evidence: `docs/security/COMPLIANCE_CONTROL_MATRIX.md`
- Validation hook: `scripts/validate_ai_readiness.sh`
