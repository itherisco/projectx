# STARTUP ACT TECHNICAL FILE: ITHERIS SOVEREIGN OS
**Application ID:** 2026-TUN-ITH-001
**Founder:** Badreddine
**Category:** Artificial Intelligence / Cyber-Security / Sovereignty

## 1. INNOVATION: NEURO-SYMBOLIC SEPARATION
ITHERIS implements a unique Level 5 "Sovereign Intelligence" architecture. Unlike standard AI assistants that rely on centralized cloud APIs (OpenAI/Anthropic), ITHERIS operates with a hard-severed cognitive core.

- **The Cortex (Julia):** A neuro-symbolic reasoning engine that utilizes the 'SuperNano' model—a custom-trained transformer optimized for local inference. It handles intent classification, semantic triage, and autonomous planning using a dedicated JLD2-serialized brain state (`itheris_cortex.jld2`).
- **The Warden (Rust):** A high-performance "Nervous System" that manages process isolation, hardware-level security, and the Law Enforcement Point (LEP) Veto Gate.

This separation ensures that no high-risk action can be executed without passing the LEP equation: `score = priority * (reward - risk)`.

## 2. SCALABILITY: i3/4GB OPTIMIZATION
The entire ITHERIS stack is engineered for extreme metabolic efficiency, targeting low-cost, off-the-shelf hardware (Intel i3, 4GB RAM, or Raspberry Pi CM4).

- **Zero-Allocation IPC:** Communication between the Julia Brain and Rust Warden utilizes Unix Domain Sockets with binary framing, bypassing the overhead of the HTTP stack.
- **Cognitive Throttling:** Real-time hardware monitoring in `thermal.rs` and `memory.rs` allows the system to autonomously scale back inference frequency or enter "Heuristic Fallback" mode when RAM drops below 500MB, ensuring 99.9% uptime on constrained devices.
- **Quantized Reasoning:** The SuperNano model occupies < 200MB of storage, allowing for rapid deployment and high-speed execution without the need for discrete GPUs.

## 3. IMPACT: SOVEREIGN PRIVACY
By eliminating external dependencies, ITHERIS guarantees 100% data sovereignty. All user data, life contexts, and security telemetry remain on the local hardware, encrypted via AES-256-GCM. This positioning makes ITHERIS the primary choice for governmental and sensitive industrial sectors in Tunisia and the wider North African region.
