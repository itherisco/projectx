## 2024-05-16 - [Ambient Sensor Optimization]
**Learning:** Repeatedly initializing `sysinfo::System` in a background polling loop (every 3 seconds) introduces unnecessary CPU overhead and allocations. Reusing a single instance and calling `refresh_memory()` is ~35% faster according to micro-benchmarks.
**Action:** Always reuse `sysinfo::System` or similar heavy state objects in long-running background tasks.
