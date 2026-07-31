## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-07-03 - [In-Place Batch RoPE & GQA KV-Caching]
**Learning:** Autoregressive decoding in a prototype LLM was falling back to full attention because the KV cache wasn't stored/updated per layer. Furthermore, the batch RoPE transformation was allocating similar arrays.
**Action:** Implement in-place batch RoPE transformation and fully active, multi-layer KV caching to eliminate redundant attention scores computation and drop inference latency on edge-hardware.
