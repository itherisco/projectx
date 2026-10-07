## 2026-05-18 - [sysinfo::System Reuse Optimization]
**Learning:** Initializing `sysinfo::System` in every iteration of a polling loop is an expensive anti-pattern. The `System::new()` call performs significant heap allocations and initial system scans. Reusing a single instance and calling granular refresh methods like `refresh_memory()` provides a measurable performance boost (approx. 1.35x speedup for the specific telemetry call) and reduces heap fragmentation in long-running background tasks.
**Action:** Always maintain a persistent `sysinfo::System` instance (protected by a Mutex in async contexts) for background monitoring loops.

## 2026-07-02 - [Julia Cortex SQLite Persistence Optimization]
**Learning:** Calling database initialization functions like `init_database()` (which perform `SQLite.DB(...)` connection creations, PRAGMA setup, and DDL `CREATE TABLE / INDEX` executions) inside high-frequency cognitive loops (136.1 Hz = ~7.35ms) causes massive disk I/O, file descriptor churn, and dynamic memory allocations (~136 DB opens and 1,224 DDL checks per second).
**Action:** Cache database connections via a singleton accessor function (`get_database()`) and throttle non-critical telemetry/experience logging in hot cognitive loops.
