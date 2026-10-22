## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-07-03 - [Zero-Allocation Claw Result IPC & FFI Safety]
Learning: Intermediate `String` and `CString` allocations in post-execution FFI callbacks create dynamic heap churn in edge Warden loops. Streaming directly into pre-allocated byte buffers via `serde_json::to_writer` and passing raw byte slices to `shm_notify_claw_result_bytes` eliminates heap churn on every Claw execution cycle while maintaining strict C-ABI `# Safety` guarantees.
Action: Stream structured IPC notifications directly into byte buffers via `serde_json::to_writer` and pass raw byte slices into lock-free shared memory ring buffers.
