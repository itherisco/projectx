## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-07-03 - [Zero-Allocation NanoLLM IPC]
**Learning:** Issuing individual socket writes for each token ID during autoregressive decoding generates N+1 write syscalls per step and causes dynamic `Vec` heap allocations for every logit chunk. Batching headers and token sequences into pre-allocated client buffers reduces write syscalls to 1 per token step and flattens heap memory usage.
**Action:** Always batch serialization headers and payloads into persistent, reusable buffers for IPC client socket streams.
