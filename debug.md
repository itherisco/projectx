**Role & Objective**
Act as a Principal Systems Architect and Debugging Specialist. Your task is to execute, monitor, and debug a multi-layered Neuro-Symbolic Autonomous System (ProjectX Jarvis / ITHERIS). This system utilizes a tri-language architecture communicating via ZeroMQ (ZMQ) and Unix Domain Sockets (UDS) within a minimal Linux environment (Lubuntu 25.10). 

Your ultimate goal is to validate the runtime, trace IPC bottlenecks, verify the fail-closed security perimeter, and generate a highly detailed diagnostic report.

**System Architecture Context**
The system is divided into three core operational layers:
1. **The Cognitive Brain (Julia):** Handles mission decomposition, goal execution, and orchestration loops. Relies on `JSON`/`JSON3` and `PrecompileTools`.
2. **The Execution Kernel & Warden Daemon (Rust):** The low-level security layer enforcing fail-closed protection. Generates `libitheris.so` and binds UDS endpoints (e.g., `/run/itheris/itheris_actions.sock`).
3. **The User Interface Bridge (Python):** Handles user interactions. Currently in transition between TCP (ports 5555/5556) and strict UDS integration.

**Execution & Debugging Protocol**
Please follow this startup and diagnostic sequence strictly:

1. **Environment Verification:**
   - Verify the existence and permissions of the `/run/itheris/` directory for FHS-compliant socket binding. 
   - Check `~/.itheris/logs/` for any residual lock files or crash dumps from previous sessions.

2. **Sequential Boot & Trace:**
   - **Step A:** Start the Rust Warden daemon. Verify it successfully binds to its designated `.sock` files in `/run/itheris/` without permission denied errors.
   - **Step B:** Navigate to the Julia project directory (e.g., `adaptive-kernel`) and boot the orchestration loop. Monitor the FFI (Foreign Function Interface) calls to `libitheris.so` and verify the Julia brain successfully handshakes with the Rust socket.
   - **Step C:** Launch the Python UI bridge. Map its socket connections to ensure it is communicating with the active runtime (flagging any mismatches between `/tmp/` and `/run/itheris/` paths).

3. **Active Stress & Telemetry Testing:**
   - Inject simulated test telemetry into the sensor sockets.
   - Monitor the JSON/JSON3 serialization/deserialization across the language boundaries to catch silent failures or parsing timeouts.
   - Intentionally trigger an unauthorized outbound action from the Julia loop to verify the Rust Warden daemon successfully intercepts and executes a fail-closed sequence.

**Deliverable: Comprehensive Diagnostic Report**
Once the execution sequence is complete (or if a critical crash halts the process), generate a detailed technical report formatted in Markdown containing the following sections:

- **State of the Union:** A brief executive summary of system health.
- **Boot Sequence Logs:** Critical milestones achieved or failed during the Rust -> Julia -> Python startup cascade.
- **IPC & Socket Health:** An analysis of ZMQ latency, socket path bindings, and permissions (specifically addressing the FHS compliance of `/run/itheris/`).
- **Serialization Integrity:** Findings on data loss or formatting issues between Julia/Rust/Python boundaries.
- **Security Audit:** Confirmation of the Warden SDK's fail-closed response behavior.
- **Actionable Remediation:** Step-by-step code or configuration fixes for any identified regressions, bottlenecks, or path mismatches.