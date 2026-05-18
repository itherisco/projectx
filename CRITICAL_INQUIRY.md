# Critical Inquiry Section: ITHERIS Architecture Assessment

## Focused Technical Questions to Identify Hidden Coupling and Subsystem Dependencies

### Python LIMS Location and Status
1. **Current Location**: Where exactly is the Python-based Language-Intent Modeling System (LIMS) currently located in the codebase? Is it:
   - Completely removed/deleted from alpha/projectx?
   - Present but disconnected (wrong paths, missing imports)?
   - Externalized to another repository or system?
   - Partially ported to Julia with remnants in Python?

2. **Orchestration Ownership**: If Python LIMS exists, what process or service is responsible for:
   - Spawning and managing its lifecycle?
   - Handling its IPC connections to Warden/Cortex?
   - Monitoring its health and resource usage?
   - Gracefully terminating it during shutdown or memory pressure?

3. **Runtime Authority**: Who has ultimate authority over LIMS execution?
   - Does Warden directly spawn and control LIMS processes?
   - Does Cortex request LIMS services on-demand through IPC?
   - Is there a separate orchestrator or supervisor managing LIMS?
   - How is LIMS startup sequenced relative to Warden and Cortex?

### IPC Message Ownership and Routing
4. **Message Ownership**: For each IPC message type (Proposal, Verdict, Command, WorldState), which subsystem:
   - Creates/originates the message?
   - Owns the message during transmission?
   - Consumes/processes the message?
   - Is responsible for error handling if message processing fails?

5. **Routing Logic**: How does the system determine which IPC socket/actions to use for different message types?
   - Is routing based on message content (intent/type)?
   - Is routing based on subsystem of origin/destination?
   - Are there hardcoded paths or dynamic discovery mechanisms?
   - What happens when routing logic fails or is ambiguous?

6. **Message Contracts**: Are IPC message schemas:
   - Strictly versioned and enforced?
   - Subject to evolution without breaking changes?
   - Validated at both ends of the connection?
   - Documented in a single source of truth?

### Julia/Python Synchronization Strategy
7. **State Synchronization**: How is cognitive state synchronized between Julia Cortex and Python LIMS?
   - Is state shared through IPC messages only?
   - Is there shared memory or database persistence?
   - How are conflicts resolved when both subsystems attempt to update the same state?
   - What mechanisms prevent race conditions during state transfer?

8. **Execution Model**: What is the execution relationship between Julia and Python components?
   - Does Julia block waiting for LIMS responses (synchronous)?
   - Does Julia continue processing while LIMS works asynchronously?
   - Are there timeout mechanisms for LIMS responses?
   - How are partial failures handled (Julia up, LIMS down)?

### Hidden Subsystem Dependencies
9. **Implicit Dependencies**: What subsystems or services does each layer implicitly rely on?
   - Does Cortex assume certain files/directories exist from LIMS?
   - Does Warden expect specific environment variables set by LIMS?
   - Are there shared configuration files or resources with unclear ownership?

10. **Initialization Order**: What is the actual (not presumed) initialization sequence?
    - Which subsystem starts first and waits for others?
    - Are there circular dependencies that create race conditions?
    - What happens if a subsystem fails to initialize - do others continue in degraded mode?

### Abandoned Architecture Fragments
11. **Dead Code Identification**: Beyond the obvious constants in isolation.rs, what other abandoned architecture exists?
    - Are there unused message types in IPC schemas?
    - Are there subsystem initialization paths that are never triggered?
    - Are there configuration options that have no effect?
    - Are there fallback mechanisms that are never tested?

12. **Feature Toggles**: What feature flags or toggles exist that represent abandoned or incomplete work?
    - Are there environment variables that change behavior in unpredictable ways?
    - Are there compile-time features that are half-implemented?
    - Are there runtime switches that create inconsistent states?

### Technical Risk Questions
13. **Failure Modes**: What are the specific failure modes that could cause:
    - Permanent IPC desynchronization requiring manual intervention?
    - Memory leaks that accumulate over days/weeks of operation?
    - Cognitive state corruption that leads to incorrect inferences?
    - Subsystem deadlocks under resource pressure?

14. **Recovery Mechanisms**: What automatic recovery exists for:
    - IPC connection failures?
    - Subprocess crashes (Julia or Python)?
    - Memory exhaustion scenarios?
    - Corrupted persistent state (synaptic weights, hippocampus data)?

These questions are designed to expose the hidden assumptions, implicit contracts, and potential failure points in the ITHERIS architecture that may not be apparent from casual code inspection but are critical for production stability.