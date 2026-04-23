# Citation and Confidence Response Contract

This contract is required for all user-visible assistant responses.

## Required Fields

- `content`: final response text
- `confidence`: float in `[0,1]`
- `uncertainty`: float in `[0,1]`
- `fallback_used`: boolean
- `fallback_reason`: string (empty when `fallback_used=false`)
- `sources`: array of objects with:
  - `source_id`: stable source identifier
  - `uri`: canonical source URI/path
  - `retrieved_at`: RFC3339 timestamp
- `timestamp`: RFC3339 response timestamp

## Policy

- Knowledge-grounded answers MUST include at least one source.
- High-risk actions MUST include explicit uncertainty language in `content`.
- If confidence is below `0.5`, a deterministic fallback path MUST be used.
- If fallback is used, `fallback_reason` MUST be set.

## Implementation Pointers

- Julia response frame: `adaptive-kernel/kernel/ipc/ChatProtocol.jl`
- Rust IPC response frame: `itheris-daemon/src/ipc_server.rs`

