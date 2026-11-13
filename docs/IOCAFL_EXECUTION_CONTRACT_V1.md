# IOCAFL Execution Contract v1

**Status:** FROZEN (version 1, first vertical slice)  
**Date:** 2026-11-11  
**Scope:** `cortex_action` SIM-only vertical slice (`ipc_server` -> Execution Broker -> SIM Actuator)  
**Serialization:** Canonical JSON, IOCAFL v1 JCS-style deterministic profile (RFC 8785 intent, constrained as specified)  
**Hash:** SHA-256  
**Signature:** Ed25519 (RFC 8032)

## 1. Versioning and compatibility

- `contract_version`: integer `1` for all v1 structures.
- Breaking changes require `contract_version >= 2` and updated compatibility documentation; v1 parsers/validators must fail closed on unsupported required contract versions.
- Additive optional fields in future minor revisions are out of scope for frozen v1; unknown fields in security-critical signed/hashed inputs are rejected in v1.

## 2. Serialization (normative)

- Encoding: UTF-8.
- Object members sorted lexicographically by UTF-8 byte sequence of member names.
- Arrays preserve element order.
- No insignificant whitespace.
- JSON escaping per RFC 8259; avoid unnecessary escapes.
- Numbers: integers only in signed/hashed structures; no leading `+`, no leading zeros except `0`, no exponent, no fractional part. Floating point **forbidden** in canonical contract structures.
- Timestamps in signed claims: `issued_at_unix_ms` and `expires_at_unix_ms` as unsigned/signed 64-bit integers (milliseconds since Unix epoch, UTC reference) for audit; monotonic expiry is enforced separately via persisted boot-bound monotonic deadline.
- `execution_backend`: string enum `"Sim"` only in v1 runtime acceptance.
- Optional fields: omitted when not applicable unless explicitly specified; do not substitute `null` for omitted required semantics.

Canonical bytes = UTF-8 bytes of canonical JSON text of the structure being hashed/signed.

## 3. Domain separation

- Hash/sign domain prefix (ASCII): `ITHERIS_IOCAFL_CONTRACT_V1\0`
- `action_digest = SHA256(prefix || canonical_action_envelope_bytes)`
- Signed receipt claims digest input = `SHA256(prefix || "RECEIPT_CLAIMS\0" || canonical_claims_bytes)`; Ed25519 signs this 32-byte digest input as the message bytes passed to the signing API (implementation must be consistent and covered by golden vectors).

## 4. Identifiers and types

| Type | Representation | Notes |
|---|---|---|
| `EntityId` | string | Broker-resolved authorized entity; not client-authoritative |
| `RequesterPrincipal` | string | `unix:<uid>:<gid>` canonical form (v1) |
| `CycleId` | string | Caller/correlation supplied, validated |
| `ProposalId` | string | Unique proposal correlation, validated |
| `ExecutionId` | string | Broker-assigned, immutable, globally unique per authority context (`exec_<uuid>` recommended) |
| `ReceiptId` | string | Authority-assigned unique id (`rcpt_<uuid>` recommended) |
| `ActionDigest` | string | Lowercase hex SHA-256 of domain-separated canonical envelope |
| `PolicyVersion` | string | Active policy version identifier/hash string |
| `ExecutionBackend` | enum string | `Sim` only (v1) |
| `KeyId` | string | Signing key identifier/fingerprint |

## 5. CanonicalActionEnvelope (hashed)

Fields included in canonical envelope and covered by `action_digest`:

```json
{
  "contract_version": 1,
  "entity_id": "<EntityId>",
  "requester_principal": "<RequesterPrincipal>",
  "cycle_id": "<CycleId>",
  "proposal_id": "<ProposalId>",
  "action_kind": "cortex_action",
  "target": "veto_gate_registry",
  "canonical_payload": { "action_id": 1 },
  "policy_version": "<PolicyVersion>",
  "execution_backend": "Sim"
}
```

Rules:
- `action_kind` for v1 vertical slice: `"cortex_action"`.
- `canonical_payload` contains all security-relevant action parameters (v1: `action_id` integer). No security-sensitive parameter may be appended after authorization.
- `action_id` semantics: `1` = idle/no-op (deterministic SIM success, zero external effect), `2..5` = trusted registry actions mapped to deterministic SIM outcomes only.
- Any change to `requester_principal`, `entity_id`, `cycle_id`, `proposal_id`, `policy_version`, `execution_backend`, `action_kind`, `target`, or `canonical_payload` changes `action_digest` and invalidates authorization.

## 6. AuthorizationReceiptClaims (immutable, signed)

```json
{
  "contract_version": 1,
  "receipt_id": "<ReceiptId>",
  "authority_id": "<AuthorityId>",
  "authority_boot_id": "<BootId>",
  "key_id": "<KeyId>",
  "requester_principal": "<RequesterPrincipal>",
  "entity_id": "<EntityId>",
  "cycle_id": "<CycleId>",
  "proposal_id": "<ProposalId>",
  "action_digest": "<ActionDigest hex>",
  "policy_version": "<PolicyVersion>",
  "execution_backend": "Sim",
  "issued_at_unix_ms": 0,
  "expires_at_unix_ms": 0,
  "nonce": "<unique nonce>"
}
```

- Signature: Ed25519 over `SHA256(prefix || "RECEIPT_CLAIMS\0" || canonical_claims_bytes)` (see domain separation).
- `nonce` must be unique per authority DB constraints (anti-replay).

## 7. AuthorizationReceipt (transport/persistence container)

```json
{
  "claims": { /* AuthorizationReceiptClaims */ },
  "signature_hex": "<Ed25519 signature hex, 64 bytes>"
}
```

Mutable lifecycle state (`ISSUED`, `CONSUMED`, `EXECUTION_STARTED`, `EXECUTION_COMPLETED`, `EXECUTION_FAILED`, `EXECUTION_UNKNOWN`) is stored only in durable ledger tables, never inside signed claims.

## 8. External request/response (broker IPC, v1)

`SubmitAndExecuteRequest` (client -> broker):
```json
{
  "contract_version": 1,
  "cycle_id": "...",
  "proposal_id": "...",
  "action": { "kind": "cortex_action", "action_id": 2 },
  "entity_id_hint": "optional-non-authoritative"
}
```

`ExecutionResult` (broker -> client), success/deny shape:
```json
{
  "contract_version": 1,
  "status": "EXECUTION_COMPLETED|DENY|ERROR",
  "exec_id": "...|null",
  "receipt_id": "...|null",
  "reason": "machine_readable_reason",
  "details": { }
}
```

Exact field presence per status is defined by schema validation in contract crate; clients must treat unknown reason codes as denial/failure.

## 9. Ledger state semantics

- `ISSUED`: signed, persisted, not consumed; invalid after boot change.
- `CONSUMED`: atomically reserved once with `exec_id`; no dispatch before commit.
- `EXECUTION_STARTED`: dispatch recorded/sent.
- `EXECUTION_COMPLETED`: definitive SIM success with independent observation reconciled.
- `EXECUTION_FAILED`: definitive failure (including adapter-reported failure).
- `EXECUTION_UNKNOWN`: consumed/started but outcome not provable; never auto-replayed.

## 10. Monotonic expiry and boot binding

- Enforcement uses boot-bound monotonic deadline: `now_monotonic <= deadline_monotonic` for same `authority_boot_id`.
- `issued_at_unix_ms`/`expires_at_unix_ms` are audit fields; mismatch or expiry by either audit bound or monotonic bound => DENY.
- Different `authority_boot_id` => DENY (restart invalidation).

## 11. Policy and backend constraints

- `policy_version` must equal active broker policy version at validation/consume time.
- `execution_backend` must be `"Sim"`; any other/missing value => DENY.
- SIM receipts cannot authorize LIVE adapters.

## 12. Golden test vectors

Frozen vectors are stored in `itheris-execution-contract` test fixtures (`tests/golden_vectors_v1.json` or equivalent in-crate constants) and must include:
- Canonical envelope JSON bytes (hex/base64 or exact string fixture)
- `action_digest` (hex)
- Canonical receipt claims JSON bytes
- `key_id`, public key (hex), signature (hex)
- Valid verification result = true
- Modified payload/action_id -> digest/signature verification failure

Cross-language verification (Julia/Python reproducing identical canonical bytes and digest): **required target; execution status recorded in implementation report** (may be blocked by host tooling/runtime availability).

## 13. Security invariants

- Client never supplies `entity_id` authority, `exec_id`, receipt signature, keys, or backend.
- Receipt consumption + execution reservation is a single atomic SQLite transaction.
- SIM actuator deduplicates by `exec_id`; at most one invocation per `exec_id`.
- Denied/invalid/replayed/expired/altered/unauthorized/unavailable-authority requests produce zero SIM actuator invocations.
