## 2026-07-16 - Zero-Allocation IPC Serialization in Warden & Bridge Protocols
Learning: Serializing JSON via `serde_json::to_string` or `serde_json::to_vec` creates ephemeral heap allocations for every message across IPC streams.
Action: Pre-allocate a `response_buf: Vec<u8>` per stream connection and write directly using `serde_json::to_writer(&mut response_buf, &response)` followed by `.push(b'\n')`.
