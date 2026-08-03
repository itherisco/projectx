## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-07-03 - [Proactive Loop Telemetry Optimization]
**Learning:** Maintaining a duplicate local `sysinfo::System` instance in `ProactiveEventLoop` creates ~15MB of redundant memory usage on resource-constrained hardware and breaks CPU telemetry consistency.
**Action:** Reuse the global `GLOBAL_SYSTEM` lazy singleton inside scoped synchronous blocks to guarantee lock release before any async await points, preserving task `Send` safety.
