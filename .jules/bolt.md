## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-08-07 - [Warden Hot-Path Inlining]
**Learning:** Frequent call-stack frame setup for micro-level security checks like LEP scoring and path validation adds measurable latency spikes on edge hardware during high-frequency cognitive cycles.
**Action:** Apply `#[inline(always)]` to highly-frequently called non-recursive security gating primitives in the Rust Warden.
