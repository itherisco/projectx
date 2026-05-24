## 2024-05-18 - [Optimization of sysinfo::System usage]
**Learning:** Instantiating `sysinfo::System` via `new()` is an expensive operation that probes the system. In high-frequency polling loops (like the AmbientSensorManager's 3-second interval), this leads to unnecessary CPU overhead and heap allocations. Reusing a single instance and calling `refresh_memory()` is significantly more efficient.
**Action:** Always prefer reusing a single `sysinfo::System` instance for periodic system monitoring.
