# ITHERIS Remediation Matrix

## IMMEDIATE — Runtime Survival (0-2 days)

### Priority 1: Fix Julia Initialization Sequencing (UndefVarError)
- **Files**: `adaptive-kernel/run.jl`
- **Actions**:
  - Ensure all `include()` calls occur before any runtime logic or function definitions that depend on them
  - Move `start_cortex_loop()` execution to pre-Phase 3 initialization phase (before main cognitive loop)
  - Hoist all internal module includes (like Evaluation.jl dependencies) above the main loop
  - Validate that SocketConnector is fully initialized before any attempt to use it
- **Impact**: Resolves UndefVarError and function ordering issues causing runtime instability

### Priority 2: IPC Socket Path Alignment (Critical IPC Disconnect)
- **Files**: 
  - `itheris-daemon/src/config.rs`
  - `adaptive-kernel/kernel/ipc/SocketConnector.jl`
  - `itheris-daemon/src/ipc_server.rs`
- **Actions**:
  - Standardize on `/home/badra/.itheris/run/itheris.sock` as the primary control socket for Julia Cortex
  - Ensure Julia SocketConnector respects ITHERIS_SOCKET_PATH environment variable
  - Verify Rust Warden creates socket in correct location with proper permissions (0600)
  - Add directory creation logic with error handling before socket binding (`std::fs::create_dir_all(...)`)
- **Impact**: Resolves Julia isolated mode entry due to socket handshake failure

### Priority 3: Optional Module Graceful Degradation
- **Files**: `adaptive-kernel/src/run.jl`
- **Actions**:
  - Wrap OneiricWardenIntegration import in try/catch block
  - Implement isfile() checks before loading optional cognitive modules
  - Add warning-level logging for missing modules (not fatal errors)
  - Ensure Cortex continues booting even if optional modules are absent
- **Impact**: Prevents LoadError crashes from missing cognitive modules

### Priority 4: Memory Pressure Threshold Adjustment
- **Files**: `itheris-daemon/src/hardware/memory.rs`
- **Actions**:
  - Verify ITHERIS_SWAP_THRESHOLD defaults to 80.0% (zram-appropriate, not 10%)
  - Ensure environment variable override works correctly for runtime tuning
  - Add hysteresis support (e.g., 5% buffer) to prevent thrashing near threshold
  - Implement anti-thrashing behavior with minimum cooldown periods between GC triggers
- **Impact**: Prevents compaction storms and JIT starvation under memory pressure

## SHORT-TERM — IPC & Integration (1-2 weeks)

### Priority 1: Multi-Socket IPC Architecture Implementation
- **Files**: `adaptive-kernel/kernel/ipc/SocketConnector.jl`
- **Actions**:
  - Refactor to support multi-socket connection registry pattern
  - Implement independent connection management for three channels:
    * Actions Channel: `itheris_actions.sock` (command execution)
    * Bridge Channel: `itheris_bridge.sock` (TUI/LIMS communication)
    * Sensor Channel: `itheris_sensor.sock` (real-time data streams)
  - Add per-socket health monitoring and individualized reconnection logic
  - Implement message routing based on intent/target fields to appropriate socket
  - Preserve backward compatibility through fallback mechanisms during transition
- **Impact**: Resolves IPC desynchronization and connection ambiguity between Warden and Cortex

### Priority 2: LIMS Orchestration Recovery Assessment
- **Files**: Investigate `cognition/` directory and potential LIMS remnants
- **Actions**:
  - Determine current status of Python-based Language-Intent Modeling System (LIMS)
  - Evaluate three scenarios: 
    1) LIMS remains Python-based (requires restoration/reconnection)
    2) LIMS fully ported to Julia (assess JIT/memory trade-offs)
    3) LIMS functionality replaced by Julia-native alternatives
  - If Python LIMS is to be restored: implement lazy-spawning pattern
  - Add memory-aware lifecycle management (automatic shutdown during pressure)
  - Preserve IPC reconnect capability for on-demand LIMS availability
- **Impact**: Resolves cognition layer identity crisis and enables proper LIMS/Warden/Cortex interaction

### Priority 3: Subsystem Synchronization Enhancements
- **Files**: Throughout codebase (focus on IPC interfaces)
- **Actions**:
  - Implement structured heartbeat mechanism with sequence numbers between Warden and Cortex
  - Add message acknowledgment system for critical IPC exchanges
  - Create explicit connection state tracking with clear ownership boundaries
  - Add configurable timeouts and retry logic with exponential backoff for IPC requests
  - Implement circuit breaker pattern for temporarily failing subsystems
- **Impact**: Improves IPC integrity, cognitive continuity, and failure isolation

## LONG-TERM — Structural Refactoring (3-8 weeks)

### Priority 1: isolation.rs Decomposition and Bloat Reduction
- **Files**: `itheris-daemon/src/isolation.rs` (target: reduce from 2,942 lines to <800)
- **Actions**:
  - Split into modular components:
    * `seccomp/mod.rs` - Syscall filtering (keep only essential syscalls)
    * `cgroup/mod.rs` - Resource constraint management
    * `memory/mod.rs` - Memory boundary protection
  - Eliminate dead code: remove ~80% of Seccomp constants, keeping only those essential for:
    - ZeroMQ IPC (socket, bind, connect, accept, send, recv)
    - Unix socket operations
    - File I/O (open, read, write, close)
    - Basic process management (exit, wait, fork)
    - Memory management (mmap, munmap, brk)
    - Threading primitives (futex)
  - Implement runtime-configurable isolation policies
  - Add compile-time validation of seccomp compatibility with target kernel
- **Impact**: Reduces memory footprint, compile time, attack surface, and improves maintainability

### Priority 2: Process Lifecycle Redesign
- **Files**: `itheris-daemon/src/main.rs`, `adaptive-kernel/run.jl`
- **Actions**:
  - Implement explicit subprocess management for Julia Cortex (if using Julia process)
  - Add supervised restart with exponential backoff and failure counters
  - Create resource quotas (memory, CPU) per subsystem using cgroups
  - Implement graceful shutdown signaling between processes (SIGTERM → SIGKILL progression)
  - Add process group management for clean termination of entire process trees
  - Resource isolation: ensure Julia JIT processes don't starve Warden of resources
- **Impact**: Reduces unnecessary resident processes, improves stability under load, enables clean recovery

### Priority 3: Memory Optimization Comprehensive
- **Files**: Throughout codebase (focus on Julia and shared data structures)
- **Actions**:
  - Audit all large data structures for memory mapping opportunities (already doing well with synaptic weights)
  - Implement object pooling for frequently allocated objects (Synapse, message buffers)
  - Add streaming/chunked processing for large datasets (experience replay, etc.)
  - Optimize Julia garbage collection tuning: reduce frequency, use incremental GC where beneficial
  - Implement LRU caching with strict size limits for transient data (perception buffers, etc.)
  - Replace eager loading with lazy initialization patterns where appropriate
- **Impact**: Ensures system maintains <85% memory usage under sustained load, leaves headroom for JIT

### Priority 4: Observability and Diagnostics Enhancement
- **Files**: Throughout codebase
- **Actions**:
  - Add structured logging with severity levels (trace, debug, info, warn, error) and context
  - Implement Rust tracing macros (`tracing::info!`, etc.) and Julia `@info`/@`warn`/@`error`
  - Create minimal metrics collection (IPC latency, memory usage, GC frequency, message rates)
  - Add lightweight health check endpoints for each subsystem (over Unix sockets)
  - Implement distributed tracing for cross-runtime requests (trace IDs in IPC messages)
  - Ensure logging is asynchronous and non-blocking to avoid I/O stalls
- **Impact**: Transforms system from opaque to observable, enabling rapid issue resolution in production

## Validation Checkpoints and Success Criteria

### After Immediate Phase (Days 0-2):
- System boots without UndefVarError or LoadError exceptions
- IPC connection established logs visible in both Warden and Cortex
- Memory usage stable during initialization (<50% RAM)
- Julia Cortex enters active inference loop promptly (not remaining in isolated mode)
- Basic heartbeat mechanism functional between Warden and Cortex

### After Short-Term Phase (Weeks 1-2):
- All three IPC channels (actions, bridge, sensor) functional and monitored
- LIMS loads on-demand when needed and releases memory when idle (>60s inactive)
- Socket reconnection works correctly after simulated failures (network cable pull test)
- Memory pressure triggers appropriate responses: GC at 70%, LIMS hibernation at 80%, throttling at 85%
- System handles partial subsystem failures gracefully (e.g., sensor failure doesn't kill command channel)

### After Long-Term Phase (Weeks 3-8):
- isolation.rs <800 lines with clear, well-documented module boundaries
- System maintains <75% memory usage under 8-hour sustained load test
- Comprehensive logging provides actionable diagnostics for all failure modes
- Graceful degradation observed: lose non-critical subsystems but maintain core Warden-Cortex loop
- Startup sequence deterministic and repeatable across power cycles
- Julia JIT responsiveness preserved: no forced GC loops, <2s latency for routine cognitive operations

## Definition of Done
The ITHERIS system is considered successfully remediated when:
1. It can run continuously for 72+ hours under simulated load without human intervention
2. Memory usage never exceeds 85% of available RAM during sustained operation
3. IPC connectivity is maintained >99.9% of the time with automatic recovery from transient failures
4. Cognitive continuity is preserved across phase transitions (dreaming ↔ active inference)
5. All critical logs contain actionable information for troubleshooting
6. System gracefully degrades rather than catastrophically failing when individual components struggle