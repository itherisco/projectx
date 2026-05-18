# Architectural Decision Record: IPC Socket Strategy for ITHERIS

## ADR-001: Distributed Multi-Channel IPC Architecture Selection

## Status
Accepted

## Context
The ITHERIS system currently exhibits IPC desynchronization where:
- Julia Cortex expects a monolithic IPC endpoint at `/home/badra/.itheris/run/itheris.sock`
- Rust Warden operates using a distributed Multi-Channel IPC topology with separate sockets:
  - `itheris_actions.sock`
  - `itheris_bridge.sock` 
  - `itheris_sensor.sock`

This has created IPC desynchronization, connection ambiguity, fragmented message ownership, unstable initialization sequencing, and runtime isolation failures.

Two architectural options were evaluated:

### OPTION A — Unified Socket Architecture
Concept: Force the Rust Warden to expose a single monolithic socket for all IPC communication.

### OPTION B — Distributed Multi-Channel IPC
Concept: Refactor SocketConnector.jl into a multi-socket connection registry supporting Actions, Bridge/Law, and Sensor streams independently.

## Decision
We will adopt **OPTION B: Distributed Multi-Channel IPC** with a refactored SocketConnector.jl that implements a multi-socket connection registry.

## Rationale

### Why Distributed Multi-Channel IPC is Preferred for ITHERIS:

1. **Performance Characteristics Matching Workload**
   - Sensor data streams require low-latency, high-frequency delivery that would be blocked in a unified socket by heavier action or bridge protocol messages
   - Action commands are typically bursty and less time-sensitive than sensor streams
   - Bridge communications (TUI interactions) have variable latency requirements

2. **Resource Constraints Optimization**
   - On Intel i3 with 8GB RAM, minimizing blocking and contention is critical
   - Multiple sockets allow the OS scheduler to better distribute I/O workload
   - Reduced queue head-of-line blocking improves worst-case latency for time-critical messages

3. **Failure Isolation and Resilience**
   - Corruption or flooding in one channel (e.g., sensor stream) doesn't incapacitate command or monitoring functions
   - Independent reconnection logic per socket prevents total IPC failure when one subsystem experiences issues
   - Enables graceful degradation - e.g., lose sensor input but still maintain command and control

4. **Cognitive Architecture Alignment**
   - Matches the metabolic cognition model where different subsystems operate at different rates and priorities
   - Allows prioritization of cognitive commands over routine sensor updates
   - Supports the active inference -> dreaming state transition model with appropriate resource allocation

5. **Implementation Pragmatism**
   - Rust Warden already implements this topology - leveraging existing work
   - Requires evolution rather than replacement of SocketConnector.jl
   - Maintains semantic compatibility while improving transport characteristics

### Trade-offs Accepted:

- **Increased Implementation Complexity**: SocketConnector.jl must manage multiple connection states, but this is localized to one module
- **Slightly Higher Resource Usage**: 3 file descriptors vs 1, but negligible on target system (FD limits typically 1024+)
- **More Complex Initialization Sequencing**: Requires orchestrating multiple socket connections, but solvable with connection registry pattern
- **Potential for Inconsistent States**: Mitigated by implementing connection health monitoring and unified state reporting

## Consequences

### Positive Outcomes:
- Reduced latency for time-sensitive sensor data and urgent cognitive commands
- Increased concurrent message processing capacity
- Improved fault isolation between IPC channels
- Better alignment with ZeroMQ scaling patterns for future evolution
- More deterministic behavior under load due to reduced queue contention

### Negative Outcomes:
- Moderate increase in SocketConnector.jl complexity (~200-300 lines)
- Need to document and maintain three socket paths instead of one
- Slightly more complex connection monitoring and health reporting
- Potential for subtle bugs in connection state management (mitigated by comprehensive testing)

## Implementation Plan

### Phase 1: SocketConnector.jl Refactor (Estimated: 3-5 days)
1. Implement MultiSocketManager struct to track connections per channel
2. Add connection establishment logic with per-channel retry policies
3. Implement message routing based on intent/target fields
4. Add health monitoring and reconnection logic per socket
5. Preserve backward compatibility through fallback to unified socket when appropriate

### Phase 2: Julia Cortex Integration (Estimated: 2-3 days)
1. Update initialization to establish all required socket connections
2. Modify IPC sending/receiving to use multi-socket API
3. Add connection state reporting to cognitive telemetry
4. Implement graceful handling of partial socket failures

### Phase 3: Rust Warden Validation (Estimated: 1-2 days)
1. Verify existing multi-socket implementation meets performance requirements
2. Ensure proper permissions and directory creation for all socket paths
3. Add health monitoring and metrics collection for each socket channel
4. Validate backward compatibility with existing Julia clients

### Phase 4: Testing and Validation (Estimated: 3-5 days)
1. Unit test socket connection and reconnection logic
2. Integration test message routing and delivery guarantees
3. Load test concurrent message processing across channels
4. Failure injection test resilience to individual socket failures
5. Measure latency and throughput improvements

## Success Metrics
- IPC connection establishment time < 1s for all channels
- Message latency for sensor data < 10ms under normal load
- System maintains IPC connectivity during simulated subsystem failures
- Memory usage increase < 10KB for socket state tracking
- Zero IPC-related UndefVarError or connection refused errors in production runs

## Review Cycle
This decision should be revisited if:
- System evolves to require significantly different IPC patterns
- Performance testing shows unified socket performs better under actual workloads
- New subsystems are added that don't fit the three-channel model
- Resource constraints change significantly (e.g., moving to significantly more powerful hardware)
