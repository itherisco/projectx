## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-07-03 - [Zero-Allocation Perception & Claw Dispatch]
**Learning:** Instantiating dynamic array literals (`Float32[...]`) inside high-frequency cognitive loops or `String`/`CString` conversions during IPC notifications creates significant heap churn on edge hardware. Pre-allocating vector fields in state structs and streaming JSON directly into byte writers eliminates dynamic allocations and reduces IPC latency.
**Action:** Always pre-allocate vector buffers in `RuntimeState` for cognitive ticks and stream JSON directly via `serde_json::to_writer` to raw byte slices.
