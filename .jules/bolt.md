## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-06-21 - [Metabolic Transformer & Memory Parity]
Learning: Redundant `copy()` calls in the SuperNano hot loop were causing significant heap churn (~800KB/cycle). Transitioning to in-place RoPE via `@views` and `_apply_rope!` dropped allocations by ~40%. Additionally, a unit mismatch in the Rust Warden (`sysinfo` bytes vs system KB) was causing memory pressure thresholding to check for <500KB instead of <500MB, rendering the memory guardrail ineffective.
Action: Enforce zero-allocation views in Julia transformer blocks and always verify library return units (bytes vs KB) when bridging telemetry across runtimes.
