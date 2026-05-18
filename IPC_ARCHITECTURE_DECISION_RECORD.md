# Architectural Decision Record: IPC Socket Strategy for ITHERIS

## Status
Proposed

## Context
The ITHERIS system currently exhibits IPC desynchronization where:
- Julia Cortex expects a monolithic IPC endpoint at `/home/badra/.itheris/run/itheris.sock`
- Rust Warden operates using a distributed Multi-Channel IPC topology with separate sockets:
  - `itheris_actions.sock`
  - `itheris_bridge.sock` 
  - `itheris_sensor.sock`

This has created IPC desynchronization, connection ambiguity, fragmented message ownership, unstable initialization sequencing, and runtime isolation failures.

## Decision
We will adopt **OPTION B: Distributed Multi-Channel IPC** with a refactored SocketConnector.jl that implements a multi-socket connection registry.

## Rationale
### Why Distributed Multi-Channel IPC is Preferred:

1. **Concurrent Throughput**: Separate sockets allow parallel processing of different message types (actions, bridge/law, sensor streams) without queue head-of-line blocking.

2. **Latency Reduction**: Time-critical sensor data doesn't get blocked behind heavier action or bridge protocol messages.

3. **Message Segregation**: Different subsystems can operate on their dedicated channels, reducing cognitive load in message routing and filtering.

4. **Subsystem Isolation**: Failures in one channel (e.g., sensor stream corruption) don't necessarily incapacitate other IPC functions.

5. **ZeroMQ Scaling Behavior**: Multi-channel approach aligns better with ZeroMQ patterns (PUB/SUB, PUSH/PULL) that may be beneficial for future scaling.

6. **Reconnection Resilience**: Each socket can be managed independently with its own reconnection logic and backoff strategies.

7. **Cognitive Event Prioritization**: High-priority cognitive commands can be routed through dedicated channels with QoS guarantees.

### Trade-offs Accepted:
- **Implementation Complexity**: Moderate increase in SocketConnector.jl complexity to manage multiple sockets
- **Resource Usage**: Slightly higher file descriptor count (3 vs 1) but negligible on target hardware
- **Initialization Sequencing**: Requires careful orchestration of socket connection sequences

## Migration Complexity
- **SocketConnector.jl**: High impact - requires complete rewrite to manage socket registry
- **Julia Cortex**: Medium impact - update IPC initialization to use new multi-socket API
- **Rust Warden**: Low impact - existing multi-socket implementation mostly compatible
- **Configuration**: Low impact - may need to document multiple socket paths
- **Testing**: Medium impact - need to validate all three socket channels function correctly

## Performance Implications
- **Latency**: Expected reduction for time-sensitive messages (sensor data, urgent commands)
- **Throughput**: Increased concurrent message processing capacity
- **Memory Footprint**: Negligible increase (few KB for socket state tracking)
- **CPU Usage**: Potentially reduced due to less queue contention and blocking

## Impact on Julia ↔ Rust Synchronization
- **Positive**: More deterministic messaging as each subsystem communicates over its intended channel
- **Neutral**: Semantic meaning of messages unchanged, only transport mechanism altered
- **Requires**: Updated documentation and potentially versioned IPC contracts

## Maintainability Considerations
- **Pros**: Clear separation of concerns, easier to debug specific subsystem communication
- **Cons**: More moving parts to monitor and document
- **Mitigation**: Implement unified monitoring facade that aggregates status from all sockets

## Low-Resource Hardware Implications
- **File Descriptors**: 3 additional FDs (well within limits for target system)
- **Memory**: Minimal increase for socket state tracking (<5KB estimated)
- **CPU**: Potential reduction due to less blocking and contention
- **Startup Time**: Slight increase due to multiple socket connections, but parallelizable

## Implementation Plan
1. Refactor SocketConnector.jl to maintain a registry of socket connections
2. Implement connection management for each channel type (actions, bridge, sensor)
3. Update Julia Cortex initialization to establish all required connections
4. Add health monitoring and reconnection logic per socket
5. Preserve backward compatibility where possible through fallback mechanisms
6. Update documentation and IPC schema definitions