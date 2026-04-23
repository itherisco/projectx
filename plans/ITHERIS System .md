ITHERIS System - Complete Technical Overview
What is ITHERIS?
ITHERIS (Intelligent Theatrical Heuristic Experimental Reasoning and Intelligence System) is a Neuro-Symbolic Autonomous System that merges high-level LLM reasoning with low-level deterministic security enforcement. The core principle is:

"Brain is advisory. Kernel is sovereign."

The Julia-based cognitive brain generates proposals, but the Rust security kernel has absolute authority over action execution.

System Status: Production-ready (88/100 stability score)

Architecture
┌─────────────────────────────────────────────────────────────────────┐
│                         JULIA COGNITIVE BRAIN                       │
│  ┌─────────────┐ ┌─────────────┐ ┌──────────────┐ ┌──────────────┐ │
│  │  Cognition  │ │   Agents    │ │    Memory    │ │  World Model│ │
│  └─────────────┘ └─────────────┘ └──────────────┘ └──────────────┘ │
│  ┌─────────────────────────────────────────────────────────────┐   │
│  │                    LEGOS (Capability Modules)                │   │
│  │  ReconEngine │ CVELookup │ SocketClient │ ReasoningGate     │   │
│  └─────────────────────────────────────────────────────────────┘   │
└───────────────────────────────┬─────────────────────────────────────┘
                                │ IPC Bridge
                          ┌─────┴─────┐
                          │ Unix Socket│
                          │ Shared Mem │
                          └─────┬─────┘
                                ▼
┌─────────────────────────────────────────────────────────────────────┐
│                        RUST SECURITY KERNEL                          │
│  ┌──────────────┐ ┌────────────┐ ┌─────────────┐ ┌─────────────┐  │
│  │   Warden     │ │  Scope      │ │  Capability │ │   Event     │  │
│  │  (LEP)       │ │ Enforcement │ │  Registry   │ │   Audit     │  │
│  └──────────────┘ └────────────┘ └─────────────┘ └─────────────┘  │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │              Sensor Ingestion (IoT)                           │  │
│  │  /home/badra/.itheris/run/itheris_sensor.sock                │  │
│  └──────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────┘
Key Components
1. Rust Security Kernel (itheris-daemon)
Component	Path	Function
Warden/LEP	itheris-daemon/src/	Law Enforcement Point - scores actions: score = priority × (reward - risk)
Scope Enforcement	itheris-daemon/src/scope.rs	Rules of Engagement (RoE) enforcing allowed/blacklisted targets
Sensor Ingestion	itheris-daemon/src/sensor_ingestion.rs	Unix socket for IoT data (temperature, humidity, motion, GPIO)
Capability Registry	adaptive-kernel/registry/	Defines allowed actions and their constraints
Key Security Parameters (from config.toml):

fail_closed = true - All actions blocked by default
score_threshold = 70 - Minimum LEP score to approve
veto_threshold = 0.0 - Fail-closed LEP veto
max_risk_threshold = 0.01 - Auto-veto for high-risk actions
entropy_threshold = 0.90 - Context poisoning defense
2. Julia Cognitive Brain (adaptive-kernel/)
Module	Function
ActionEmitter	Sends action payloads to Rust kernel via Unix socket with FlowToken enforcement
EnumerationEmitter	Autonomous HTTP enumeration - fetches headers, robots.txt, favicons, tech stack
ConsciousnessTelemetry	Broadcasts consciousness metrics (Φ, MCAI, GWS, WMC, BCI, TCS)
BrainReconIntegration	Bridge between brain and ReconEngine for active asset discovery
IoTBridge	MQTT IoT integration via IPC bridge to Rust
3. Legos (Capability Modules)
Module	Capability
ReconEngine.jl	Active asset discovery - scans 21 common ports, integrates with GoalJournal
CVELookup.jl	Local CVE database (SQLite ~700MB), ~0.002s query time
SocketClient.jl	Unix Domain Socket client for proposing actions to Rust Warden
HeuristicEngine.jl	Vulnerability prioritization and analysis
ReasoningGate.jl	LLM-powered tactical decision making
ActionEmitter.jl	Emits autonomous actions with FlowToken security
4. GUI (Python/TUI)
Interface	Protocol	Port/Socket
Chat Interface	ZeroMQ	5555
Metrics Display	ZeroMQ	5556
TUI (Rust)	stdin/stdout	-
Data Flow
User Input → GUI (Python) → ZeroMQ → Julia Brain
                                           │
                                           ▼
                                  LLM Processing (Groq API - llama3.1-8b-instant)
                                           │
                                           ▼
                            ActionProposal → Unix Socket → Rust Kernel
                                                    │
                          ┌─────────────────────────┼─────────────────────────┐
                          ▼                         ▼                         ▼
                    Scope Check              Trust Scoring            LEP Scoring
                          │                         │                         │
                          └─────────────────────────┼─────────────────────────┘
                                                    ▼
                                          ┌─────────┴─────────┐
                                          ▼                   ▼
                                    APPROVED              DENIED
                                    (execute)          (block + log)
Consciousness Metrics
The system tracks these metrics (from ConsciousnessTelemetry.jl):

Metric	Full Name	Description
Φ (phi)	Integrated Information	Measure of integrated information
MCAI	Machine Consciousness Artificial Index	Overall consciousness level
GWS	Global Workspace	Information broadcast capacity
WMC	Working Memory Capacity	Short-term memory size
BCI	Brain Consciousness Index	Brain activity index
TCS	Temporal Continuity Score	Temporal stability
SMA	Semantic Memory Access	Long-term memory access
CCS	Cognitive Coherence Score	Thought coherence
CDI	Cognitive Diversity Index	Idea diversity
KBA	Knowledge Base Access	Knowledge retrieval rate
IFE	Integrated Functional Entanglement	Functional integration
Security Model
┌─────────────────────────────────────────────────────────────┐
│                    SOVEREIGN SECURITY                       │
├─────────────────────────────────────────────────────────────┤
│  FAIL-CLOSED: All actions blocked unless kernel approves   │
│                                                             │
│  LEP Equation: score = priority × (reward - risk)          │
│  - LEP Veto Threshold: 0.0 (fail-closed)                   │
│  - Max Risk Threshold: 0.01 (auto-veto high risk)          │
│                                                             │
│  FLOWTOKEN: Actions cannot be emitted without valid token   │
│                                                             │
│  SCOPE: Only allowed targets can be scanned                │
│  - strict_mode = true                                      │
│  - allowed: example.com, test-target.org, *.internal.local │
│  - blocked: *.gov, *.mil, localhost, RFC1918 ranges         │
│                                                             │
│  ENCRYPTION: AES-256-GCM                                    │
│                                                             │
│  AUDIT: 100% of decisions logged immutably                  │
└─────────────────────────────────────────────────────────────┘
Configuration (config.toml)
[security]
fail_closed = true
score_threshold = 70
entropy_threshold = 0.90

[llm]
provider = "groq"
model = "llama-3.1-8b-instant"
temperature = 0.7

[ipc]
mode = "shared_memory"
shm_path = "/dev/shm/itheris_ipc"
shm_size = 67108864  # 64MB

[iot]
mqtt_broker = "localhost"
mqtt_port = 1883
allowed_devices = ["sensor-", "device-", "actuator-", ...]

[recon]
common_ports = [21, 22, 80, 443, 3306, 6379, ...]
System Integration Points
Interface	Path
Action Proposals	/run/itheris/itheris_actions.sock (or ~/.itheris/run/)
Feedback/Telemetry	/run/itheris/itheris.sock
Sensor Data	/home/badra/.itheris/run/itheris_sensor.sock
Shared Memory IPC	/dev/shm/itheris_ipc (64MB ring buffer)
ZeroMQ (GUI)	Ports 5555 (chat), 5556 (metrics)
MQTT (IoT)	localhost:1883
Scope Configuration (scope.toml)
[rules_of_engagement]
strict_mode = true  # ONLY scan allowed targets

[allowed_targets]
domains = ["example.com", "test-target.org", "*.internal.local"]
ip_ranges = ["192.168.1.0/24", "10.0.0.0/8"]

[blacklisted_targets]
domains = ["*.gov", "*.mil", "localhost", "*.gov.*", "*.mil.*"]
ip_ranges = [
    "127.0.0.0/8",      # Loopback
    "169.254.0.0/16",   # Link-local
    "100.64.0.0/10",    # CGNAT
    "224.0.0.0/4",      # Multicast
    "240.0.0.0/4"       # Reserved
]
Key Files Summary
File	Purpose
config.toml	Main configuration
itheris.service	Systemd service for GUI
itheris-daemon.service	Systemd service for Rust kernel
itheris-daemon/scope.toml	Rules of engagement
gui/itheris_gui.py	Python GUI with ZeroMQ
adaptive-kernel/	Julia cognitive brain
legos/	Capability modules
scripts/	Setup scripts for CVE DB, ReasoningGate



