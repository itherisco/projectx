## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-07-17 - [Zero-Allocation IPC Response Serialization & Sled DB Zero-Flush]
**Learning:** Allocating new vectors and strings via `serde_json::to_vec` inside high-frequency, hot IPC loop connections caused heap churn on 4GB edge hardware. Additionally, synchronous `self.db.flush()` on embedded databases blocked execution loops with heavy disk I/O.
**Action:** Pre-allocate a persistent buffer per connection, utilize `serde_json::to_writer` to perform in-place zero-allocation serialization, and let embedded databases flush asynchronously in background threads.
