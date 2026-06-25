## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-06-15 - [Zero-Copy Transformer Primitives]
**Learning:** Redundant `copy(x)` calls in transformer layers (RMSNorm, Attention, FFN) were causing significant heap churn. In Julia, operations like matrix multiplication (`*`) and broadcasting (`.*`) already produce new result arrays, making explicit copies at the start of functions redundant metabolic waste. Utilizing `@views` for slicing and reshaping further eliminates ephemeral array allocations.
**Action:** Enforce `@views` and in-place operations (`mul!`, `_apply_rope!`) across all tensor-manipulation hot loops. Avoid `copy()` unless the original array MUST be preserved AND the subsequent operation is an in-place mutation.
