# Refactoring Blueprint: ITHERIS Subsystem Optimization

## 1. isolation.rs Decomposition Strategy

### Current State Analysis
- File: `itheris-daemon/src/isolation.rs` (~2942 lines)
- Primary issues:
  - Excessive Seccomp constants (many unused)
  - Syscall duplication
  - Oversized isolation policies
  - Dead security abstractions

### Recommended Decomposition

#### Module Structure:
```
itheris-daemon/src/isolation/
├── mod.rs                 # Public re-exports and coordination
├── seccomp/               # Syscall filtering logic
│   ├── constants.rs       # Essential syscall constants only
│   ├── filter_builder.rs  # BPF program construction
│   └── policy.rs          # Seccomp profiles
├── cgroup/                # Resource constraint management
│   ├── manager.rs         # Cgroup creation and application
│   ├── limits.rs          # Resource limit definitions
│   └── monitor.rs         # Usage tracking
└── memory/                # Memory boundary protection
    ├── guards.rs          # Ring buffer implementation
    └── validator.rs       # Access validation
```

#### Dead Code Elimination Plan:
1. **Seccomp Constants**: Reduce from ~50+ constants to only essential syscalls:
   - Keep: `read`, `write`, `open`, `close`, `socket`, `connect`, `bind`, `listen`, `accept`
   - Keep: `mmap`, `munmap`, `brk`, `exit`, `exit_group`
   - Keep: `futex` (for threading primitives)
   - Remove: All architecture-specific, obsolete, and rarely-used syscalls

2. **Policy Minimization**: Create tiered isolation profiles:
   - `MINIMAL`: Only syscalls for ZeroMQ + Unix sockets + file I/O + logging
   - `STANDARD`: Adds process management and basic syscalls
   - `FULL`: Current functionality (for debugging only)

#### Implementation Approach:
- Replace monolithic `IsolationConfig` with builder pattern
- Implement lazy initialization of BPF filters
- Add runtime validation of seccomp compatibility
- Create automated syscall necessity testing

## 2. run.jl Initialization Sequencing Fix

### Current Issues:
- Undefined variable errors from premature function invocation
- Dynamic module loading inside critical loops
- Race conditions in dependency initialization

### Required Refactor:

#### Deterministic Initialization Architecture:
```julia
# Phase 1: Environment & Dependencies (PREFORMALLY)
using Pkg
Pkg.activate(".")
# ... package verification ...

# Phase 2: Core Infrastructure Loading (BEFORE any runtime logic)
include("kernel/ipc/RustIPC.jl")
include("kernel/ipc/SocketConnector.jl")
# ... other core modules ...

# Phase 3: State Initialization (PRE-RUNTIME)
kernel_state = Kernel.init_kernel(initial_config)
socket_state = SocketConnector.SocketState()
# ... initialize all state objects ...

# Phase 4: Runtime Activation (ONCE, at startup)
if ENABLE_WARDEN
    send_warden_kick(kernel_state, socket_state)
end

# Phase 5: Main Event Loop (PURE PROCESSING, no loading)
while true
    # Process events using pre-initialized state only
    # NO include() or dynamic loading allowed here
    process_cognitive_cycle!(kernel_state, socket_state)
    manage_resources()
end
```

#### Key Constraints:
- ALL `include()` calls must occur before first cognitive cycle
- NO dynamic runtime loading in `while true` loops
- Dependency injection through parameters, not global state
- Clear separation between initialization and processing phases

## 3. IPC Connector Architecture Refactor

### SocketConnector.jl Improvements:

#### Multi-Socket Registry Pattern:
```julia
mutable struct MultiSocketManager
    actions::Union{Sockets.Socket, Nothing}
    bridge::Union{Sockets.Socket, Nothing}
    sensor::Union{Sockets.Socket, Nothing}
    state::SocketState
    
    function MultiSocketManager()
        new(nothing, nothing, nothing, SocketState())
    end
end

function connect_all_channels!(manager::MultiSocketManager)
    # Connect each channel independently with individualized retry logic
    manager.actions = connect_with_retry(actions_path; max_retries=3)
    manager.bridge = connect_with_retry(bridge_path; max_retries=3)
    manager.sensor = connect_with_retry(sensor_path; max_retries=3)
end

function send_action(manager::MultiSocketManager, action::Dict)
    # Route action to appropriate socket based on intent/target
    intent = get(action, "intent", "")
    
    if intent in ["execute_capability", "query_status"]
        return send_via_socket(manager.actions, action)
    elseif intent in ["perception_update", "sensor_command"]
        return send_via_socket(manager.sensor, action)
    else
        return send_via_socket(manager.bridge, action)
    end
end
```

#### Enhanced Robustness Features:
- Per-socket connection state tracking
- Independent reconnection with exponential backoff
- Socket health monitoring and heartbeat per channel
- Graceful degradation when individual channels fail
- Structured logging for each socket's connection status

## 4. Subsystem Lifecycle Management

### Cognitive Module On-Demand Loading:
#### For LIMS/Python Layer Restoration:
```julia
# Lazy loading pattern for optional cognitive modules
mutable struct CognitiveModuleManager
    lims::Union{PythonCall.PyObject, Nothing}
    lims_initialized::Bool
    
    function CognitiveModuleManager()
        new(nothing, false)
    end
end

function ensure_lims_available!(manager::CognitiveModuleManager)
    if !manager.lims_initialized
        try
            # Attempt to initialize Python LIMS only when needed
            py"""
            import sys
            sys.path.insert(0, '/path/to/lims')
            from lims.core import LanguageModelOrchestrator
            """
            manager.lims = py"LanguageModelOrchestrator"()
            manager.lims_initialized = true
        catch e
            @warn "LIMS initialization failed, running in degraded mode" exception=e
            manager.lims = nothing
            manager.lims_initialized = true  # Prevent retry loops
        end
    end
    return manager.lims
end

# Usage in cognitive processing:
lims = ensure_lims_available!(lims_manager)
if lims !== nothing
    # Process with LIMS
else
    # Fallback to Julia-native processing
end
```

### Resource-Aware Lifecycle:
- Monitor memory pressure before spawning LIMS
- Implement automatic LIMS shutdown during high memory usage
- Preserve IPC reconnection capability through lightweight keep-alive
- Use process groups for clean termination of LIMS subprocesses

## 5. Memory Optimization Strategy

### Critical Improvements:
1. **Replace eager loading with mmap/julia-native lazy loading**
   - Synaptic weights: Already using mmap, verify correct implementation
   - Large datasets: Implement streaming/chunked processing
   - Cache frequently accessed data in LRU buffers with size limits

2. **Garbage Collection Tuning**
   - Reduce frequency of `GC.gc()` calls
   - Use incremental GC where available (`GC.gc(false)`)
   - Profile memory allocation hotspots

3. **Object Pooling**
   - Implement pools for frequently allocated objects (Synapse, Dict buffers)
   - Reuse message buffers in IPC communication
   - Pre-allocate arrays for known workloads

4. **Memory Mapping for Large Assets**
   - Experience databases: Consider memory-mapped storage
   - Model files: Use mmap where random access patterns exist
   - Log files: Implement ring-buffer logging to prevent unbounded growth

### Validation Approach:
- Continuous memory monitoring during validation scripts
- Memory usage thresholds:
  - Warning: >70% of available RAM
  - Critical: >85% triggers garbage collection and potential LIMS hibernation
  - Emergency: >95% triggers graceful subsystem degradation

## Implementation Priority Order:

### Immediate (Runtime Survival):
1. Fix `run.jl` initialization sequencing
2. Ensure IPC socket path consistency
3. Add basic error handling for missing optional modules

### Short-Term (IPC & Integration):
1. Implement multi-socket SocketConnector.jl
2. Refactor isolation.rs dead code elimination (Phase 1: constants)
3. Add resource-aware LIMS loading pattern

### Long-Term (Structural):
1. Complete isolation.rs modular decomposition
2. Implement comprehensive memory optimization
3. Add structured observability and tracing