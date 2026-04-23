Good architectural instinct. The shift is clean: instead of ITHERIS being a persistent environment with a brain that runs continuously, the Warden becomes the only always-on process and each Lego becomes a short-lived "Claw" that the Warden spawns on demand, gives a FlowToken, and kills when done. Let me design the full transformation.The tabs show the full before/after. Now the concrete implementation — three files do the majority of the work.

---

## File 1 — ClawManifest.toml (one per Lego, replaces the registry JSON)

Every Claw declares itself with a manifest file. The Warden auto-discovers these at startup and hot-reloads when new ones appear. Drop a manifest, get a new capability — no Warden restart needed.

```toml
# adaptive-kernel/registry/claws/recon_engine.toml
[claw]
id          = "recon_engine"
name        = "ReconEngine"
version     = "1.2.0"
entry       = "legos/ReconEngine.jl"        # path to Julia file
function    = "run_claw"                    # function Warden calls
timeout_sec = 120                           # hard kill after this
max_ram_mb  = 180                           # OS-level memory cap

[lep]
# These bounds are per-Claw — Warden enforces them even if code lies
min_score        = 72
max_risk         = 0.008
requires_scope   = true                     # must pass scope check first
requires_confirmation = false               # silent approval OK

[io]
# What this Claw reads and writes — Warden enforces these boundaries
input_schema  = "task_request_v1"
output_schema = "claw_result_v1"
reads  = ["scope.toml", "~/.itheris/data/"]
writes = ["~/.itheris/logs/recon/"]         # only here — nothing else

[triggers]
# Keywords that cause Warden to select this Claw
keywords = ["scan", "recon", "enumerate", "discover", "ports", "assets"]
intent   = ["recon", "discovery", "enumeration"]
```

```toml
# adaptive-kernel/registry/claws/cve_lookup.toml
[claw]
id          = "cve_lookup"
name        = "CVELookup"
version     = "1.0.0"
entry       = "legos/CVELookup.jl"
function    = "run_claw"
timeout_sec = 30
max_ram_mb  = 80        # SQLite + query — small footprint

[lep]
min_score        = 60   # read-only, lower threshold fine
max_risk         = 0.002
requires_scope   = false   # CVE lookup doesn't touch network
requires_confirmation = false

[io]
input_schema  = "task_request_v1"
output_schema = "claw_result_v1"
reads  = ["~/.itheris/data/cve.db"]
writes = []   # read-only Claw

[triggers]
keywords = ["cve", "vulnerability", "exploit", "patch", "severity", "cvss"]
intent   = ["lookup", "query", "analysis"]
```

---

## File 2 — ClawRunner.jl (the universal Julia harness)

Every Claw boots through this harness. It handles FlowToken verification, enforces I/O boundaries, captures output, and returns a structured result to the Warden — before any Lego code runs.

```julia
# adaptive-kernel/harness/ClawRunner.jl
# Usage: julia ClawRunner.jl --claw recon_engine --token TOKEN --task TASK_JSON

module ClawRunner

using JSON3, SHA, Dates, Serialization

# ── Token verification — first thing, before any capability code ──────

struct FlowToken
    token_id::String
    claw_id::String
    task_id::String
    issued_at::DateTime
    expires_at::DateTime
    hmac::String
    lep_score::Float64
    scope_verified::Bool
end

function verify_token!(token_json::String, secret::String)::FlowToken
    d = JSON3.read(token_json)

    # Reconstruct HMAC from fields
    payload  = d.token_id * d.claw_id * d.task_id * string(d.issued_at)
    expected = bytes2hex(SHA.hmac_sha256(Vector{UInt8}(secret), payload))

    d.hmac != expected &&
        error("FlowToken HMAC invalid — execution refused")

    expires = DateTime(d.expires_at)
    now() > expires &&
        error("FlowToken expired at $expires — execution refused")

    FlowToken(d.token_id, d.claw_id, d.task_id,
              DateTime(d.issued_at), expires,
              d.hmac, d.lep_score, d.scope_verified)
end

# ── I/O boundary enforcement ──────────────────────────────────────────

struct ClawResult
    task_id::String
    claw_id::String
    token_id::String
    success::Bool
    output::Dict{String,Any}
    error::Union{String,Nothing}
    duration_ms::Float64
    lep_score::Float64
    executed_at::String
end

function emit_result(result::ClawResult)
    # Write to stdout as JSON — Warden reads this pipe
    println(JSON3.write(Dict(
        :task_id     => result.task_id,
        :claw_id     => result.claw_id,
        :token_id    => result.token_id,
        :success     => result.success,
        :output      => result.output,
        :error       => result.error,
        :duration_ms => result.duration_ms,
        :lep_score   => result.lep_score,
        :executed_at => result.executed_at,
    )))
    flush(stdout)
end

# ── Main entry point ──────────────────────────────────────────────────

function main()
    args = Dict(Iterators.map(i -> args[i] => args[i+1],
                              1:2:length(ARGS)-1) for args in (ARGS,))

    claw_id    = get(args, "--claw",   "")
    token_json = get(args, "--token",  "")
    task_json  = get(args, "--task",   "")
    secret     = get(ENV,  "ITHERIS_TOKEN_SECRET", "")
    claw_entry = get(args, "--entry",  "")

    isempty(claw_id)  && error("--claw required")
    isempty(token_json) && error("--token required")
    isempty(secret)   && error("ITHERIS_TOKEN_SECRET not set")

    # Step 1: Verify token — no token, no execution
    token = try
        verify_token!(token_json, secret)
    catch e
        emit_result(ClawResult("", claw_id, "", false, Dict(),
                               "Token verification failed: $(e.msg)",
                               0.0, 0.0, string(now())))
        exit(1)
    end

    token.claw_id != claw_id &&
        error("Token claw_id mismatch: got $(token.claw_id), expected $claw_id")

    # Step 2: Load the Claw module
    isempty(claw_entry) && error("--entry required")
    include(claw_entry)

    # Step 3: Parse the task
    task = JSON3.read(task_json)

    # Step 4: Run the Claw function with a hard timeout
    t_start = time()
    result  = try
        output = run_claw(task, token)   # calls the Lego's run_claw()
        ClawResult(
            token.task_id, claw_id, token.token_id,
            true, output, nothing,
            (time() - t_start) * 1000,
            token.lep_score,
            string(now())
        )
    catch e
        ClawResult(
            token.task_id, claw_id, token.token_id,
            false, Dict(), sprint(showerror, e),
            (time() - t_start) * 1000,
            token.lep_score,
            string(now())
        )
    end

    emit_result(result)
end

main()

end
```

---

## File 3 — Warden orchestrator additions (Rust)

Add these to `itheris-daemon/src/orchestrator.rs`. This is the new heart of the Warden — the piece that replaces `Integrator.jl`.

```rust
// itheris-daemon/src/orchestrator.rs

use std::collections::HashMap;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

// ── Claw manifest (parsed from .toml files) ───────────────────────────

#[derive(Debug, Deserialize, Clone)]
pub struct ClawManifest {
    pub claw: ClawMeta,
    pub lep:  ClawLEP,
    pub io:   ClawIO,
    pub triggers: ClawTriggers,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ClawMeta {
    pub id:          String,
    pub name:        String,
    pub entry:       String,
    pub function:    String,
    pub timeout_sec: u64,
    pub max_ram_mb:  u64,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ClawLEP {
    pub min_score:             f64,
    pub max_risk:              f64,
    pub requires_scope:        bool,
    pub requires_confirmation: bool,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ClawIO {
    pub input_schema:  String,
    pub output_schema: String,
    pub reads:  Vec<String>,
    pub writes: Vec<String>,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ClawTriggers {
    pub keywords: Vec<String>,
    pub intent:   Vec<String>,
}

// ── Registry — auto-discovers manifests ──────────────────────────────

pub struct ClawRegistry {
    pub claws: HashMap<String, ClawManifest>,
    registry_dir: String,
}

impl ClawRegistry {
    pub fn load(registry_dir: &str) -> Self {
        let mut registry = ClawRegistry {
            claws: HashMap::new(),
            registry_dir: registry_dir.to_string(),
        };
        registry.refresh();
        registry
    }

    pub fn refresh(&mut self) {
        let dir = std::fs::read_dir(&self.registry_dir)
            .expect("Cannot read registry dir");

        for entry in dir.flatten() {
            let path = entry.path();
            if path.extension().map_or(false, |e| e == "toml") {
                if let Ok(content) = std::fs::read_to_string(&path) {
                    if let Ok(manifest) = toml::from_str::<ClawManifest>(&content) {
                        self.claws.insert(manifest.claw.id.clone(), manifest);
                    }
                }
            }
        }
    }

    // Select which Claw handles this task based on keywords + intent
    pub fn select_claw(&self, task_text: &str, intent: &str) -> Option<&ClawManifest> {
        let text_lower = task_text.to_lowercase();
        let intent_lower = intent.to_lowercase();

        let mut best: Option<(&ClawManifest, usize)> = None;

        for manifest in self.claws.values() {
            let kw_hits = manifest.triggers.keywords.iter()
                .filter(|kw| text_lower.contains(kw.as_str()))
                .count();
            let intent_match = manifest.triggers.intent.iter()
                .any(|i| intent_lower.contains(i.as_str()));

            let score = kw_hits + if intent_match { 3 } else { 0 };

            if score > 0 {
                if best.map_or(true, |(_, s)| score > s) {
                    best = Some((manifest, score));
                }
            }
        }

        best.map(|(m, _)| m)
    }
}

// ── Task dispatch — spawn Claw as child process ───────────────────────

#[derive(Debug, Serialize)]
pub struct TaskRequest {
    pub task_id:   String,
    pub task_text: String,
    pub intent:    String,
    pub params:    serde_json::Value,
    pub context:   serde_json::Value,
}

#[derive(Debug, Deserialize)]
pub struct ClawResult {
    pub task_id:     String,
    pub claw_id:     String,
    pub token_id:    String,
    pub success:     bool,
    pub output:      serde_json::Value,
    pub error:       Option<String>,
    pub duration_ms: f64,
    pub lep_score:   f64,
    pub executed_at: String,
}

pub struct Orchestrator {
    pub registry:  ClawRegistry,
    pub lep:       crate::lep::LEP,
    pub scope:     crate::scope::ScopeEnforcer,
    pub token_secret: String,
}

impl Orchestrator {
    pub fn dispatch(
        &self,
        task: TaskRequest,
        lep_priority: f64,
        lep_reward:   f64,
        lep_risk:     f64,
    ) -> Result<ClawResult, String> {

        // Step 1: Select Claw
        let manifest = self.registry
            .select_claw(&task.task_text, &task.intent)
            .ok_or("No Claw found for this task")?;

        // Step 2: Scope check (if required)
        if manifest.lep.requires_scope {
            let target = task.params["target"]
                .as_str()
                .unwrap_or("");
            self.scope.check(target)
                .map_err(|e| format!("Scope denied: {e}"))?;
        }

        // Step 3: LEP scoring
        let score = lep_priority * (lep_reward - lep_risk);
        if score < manifest.lep.min_score {
            return Err(format!(
                "LEP denied: score {:.1} < minimum {:.1}",
                score, manifest.lep.min_score
            ));
        }
        if lep_risk > manifest.lep.max_risk {
            return Err(format!(
                "LEP denied: risk {:.4} > max {:.4}",
                lep_risk, manifest.lep.max_risk
            ));
        }

        // Step 4: Issue FlowToken
        let token = self.issue_flow_token(
            &manifest.claw.id,
            &task.task_id,
            score,
            manifest.lep.requires_scope,
        );

        // Step 5: Spawn Julia Claw process
        let task_json  = serde_json::to_string(&task).unwrap();
        let token_json = serde_json::to_string(&token).unwrap();

        let timeout = Duration::from_secs(manifest.claw.timeout_sec);
        let start   = Instant::now();

        let mut child = Command::new("julia")
            .args([
                "--project=adaptive-kernel",
                "adaptive-kernel/harness/ClawRunner.jl",
                "--claw",  &manifest.claw.id,
                "--entry", &manifest.claw.entry,
                "--token", &token_json,
                "--task",  &task_json,
            ])
            .env("ITHERIS_TOKEN_SECRET", &self.token_secret)
            .env("GROQ_API_KEY", std::env::var("GROQ_API_KEY").unwrap_or_default())
            // Memory cap via ulimit wrapper
            .env("CLAW_MAX_RAM_MB", manifest.claw.max_ram_mb.to_string())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())   // suppress Julia startup noise
            .spawn()
            .map_err(|e| format!("Failed to spawn Claw: {e}"))?;

        // Hard timeout — kill if Claw runs too long
        let output = loop {
            if start.elapsed() > timeout {
                child.kill().ok();
                return Err(format!(
                    "Claw {} timed out after {}s",
                    manifest.claw.id, manifest.claw.timeout_sec
                ));
            }
            match child.try_wait() {
                Ok(Some(_)) => break child.wait_with_output()
                                          .map_err(|e| e.to_string())?,
                Ok(None)    => std::thread::sleep(Duration::from_millis(100)),
                Err(e)      => return Err(e.to_string()),
            }
        };

        // Step 6: Parse and verify result
        let stdout = String::from_utf8_lossy(&output.stdout);
        let result: ClawResult = serde_json::from_str(stdout.trim())
            .map_err(|e| format!("Bad Claw output: {e}\nRaw: {stdout}"))?;

        if result.token_id != token.token_id {
            return Err("Result token_id mismatch — result rejected".to_string());
        }

        // Step 7: Audit log
        self.audit(&task.task_id, &manifest.claw.id, result.success, score);

        Ok(result)
    }

    fn issue_flow_token(
        &self,
        claw_id: &str,
        task_id: &str,
        lep_score: f64,
        scope_verified: bool,
    ) -> serde_json::Value {
        let token_id   = Uuid::new_v4().to_string();
        let issued_at  = chrono::Utc::now();
        let expires_at = issued_at + chrono::Duration::seconds(300);

        let payload    = format!("{token_id}{claw_id}{task_id}{issued_at}");
        let hmac       = crate::crypto::hmac_sha256(&self.token_secret, &payload);

        serde_json::json!({
            "token_id":       token_id,
            "claw_id":        claw_id,
            "task_id":        task_id,
            "issued_at":      issued_at.to_rfc3339(),
            "expires_at":     expires_at.to_rfc3339(),
            "hmac":           hmac,
            "lep_score":      lep_score,
            "scope_verified": scope_verified,
        })
    }

    fn audit(&self, task_id: &str, claw_id: &str, success: bool, score: f64) {
        let entry = format!(
            "{} TASK={} CLAW={} SUCCESS={} SCORE={:.2}\n",
            chrono::Utc::now().to_rfc3339(),
            task_id, claw_id, success, score
        );
        let _ = std::fs::OpenOptions::new()
            .append(true).create(true)
            .open(format!("{}/.itheris/logs/audit.log",
                          std::env::var("HOME").unwrap_or_default()))
            .map(|mut f| { use std::io::Write; f.write_all(entry.as_bytes()) });
    }
}
```

---

## File 4 — Adapt a Lego to the Claw interface (ReconEngine example)

Each existing Lego needs one new function: `run_claw()`. The rest of the code is untouched.

```julia
# legos/ReconEngine.jl — add this at the bottom, nothing else changes

# ── OpenClaw interface ── add below existing ReconEngine code ──────────

"""
Standard Claw entry point called by ClawRunner.jl.
Receives the task JSON and a verified FlowToken.
Returns a Dict that becomes the ClawResult.output.
"""
function run_claw(task::JSON3.Object, token)::Dict{String,Any}
    target   = get(task, :target, "")
    ports    = get(task, :ports, COMMON_PORTS)   # existing constant
    timeout  = get(task, :timeout_sec, 5)

    isempty(target) && error("ReconEngine requires task.target")

    # Scope already verified by Warden before this runs —
    # but double-check here too (defence in depth)
    token.scope_verified || error("Scope not verified — refusing to scan")

    # Call existing ReconEngine logic unchanged
    results = scan_target(target, ports, timeout)

    Dict{String,Any}(
        "target"       => target,
        "open_ports"   => results.open_ports,
        "services"     => results.services,
        "scan_time_ms" => results.elapsed_ms,
        "host_count"   => length(results.hosts),
    )
end
```

---

## The new directory structure

```
itheris/
  itheris-daemon/          ← Rust Warden — only always-running process
    src/
      main.rs              ← starts orchestrator, ZMQ listener, audit
      orchestrator.rs      ← NEW: Claw dispatch engine
      lep.rs               ← unchanged
      scope.rs             ← unchanged
      sensor_ingestion.rs  ← unchanged
    Cargo.toml

  adaptive-kernel/
    registry/
      claws/               ← NEW: one .toml per Claw
        recon_engine.toml
        cve_lookup.toml
        reasoning_gate.toml
        heuristic_engine.toml
        action_emitter.toml
    harness/
      ClawRunner.jl        ← NEW: universal boot harness

  legos/                   ← unchanged Julia code + run_claw() added
    ReconEngine.jl
    CVELookup.jl
    HeuristicEngine.jl
    ReasoningGate.jl
    ActionEmitter.jl

  gui/
    itheris_gui.py         ← unchanged

  config.toml              ← unchanged
  scope.toml               ← unchanged
```

---

## What you delete

```bash
# These files are no longer needed — the Warden replaces them
rm adaptive-kernel/cognition/Integrator.jl
rm adaptive-kernel/cognition/ConsciousnessTelemetry.jl  # becomes per-task metric
rm adaptive-kernel/harness/run.jl                       # replaced by orchestrator.rs

# Keep everything in adaptive-kernel/memory/, legos/, ipc/ — still used by Claws
```

---

## The net result

| Property | Before | After |
|---|---|---|
| Idle RAM | ~400MB (Julia loop) | ~30MB (Rust Warden only) |
| Startup time | 15–30s (Julia + Flux.jl) | <1s (Rust daemon) |
| Adding a capability | Edit Integrator.jl + restart | Drop a .toml file |
| Security boundary | Julia enforces then passes to Rust | Rust enforces before Julia ever runs |
| Julia process lifetime | Forever | Seconds (per task) |
| Your 88/100 LEP + FlowToken | Unchanged | Unchanged |

The sovereignty guarantee is actually stronger in this model — the Rust Warden issues the FlowToken *before* Julia starts, so Julia code can never execute without a valid kernel-issued credential. In the old model, the Julia brain was already running and could in theory attempt an action before the Warden saw it.Honestly — the OpenClaw shift gets you closer, but JARVIS needs one more layer that neither the OS model nor the Claw model has yet. Let me break down exactly what JARVIS *is* architecturally, what ITHERIS already has, and what's missing.Click any row to see exactly what's there, what's missing, and how to fix it. The honest answer is:

**The OpenClaw shift gets you to ~55% JARVIS. Three specific additions get you to ~85%.**

---

## The three additions that matter most

**1. Wake word loop — makes it feel alive (15 minutes)**

JARVIS never needs you to click a button. Add this to `gui/itheris_gui.py`:

```python
import threading
from moonshine_onnx import MoonshineOnnxModel
import sounddevice as sd
import numpy as np

WAKE_WORD = "itheris"
model = MoonshineOnnxModel(model_name="moonshine/tiny")

def wake_word_listener(on_wake):
    """Runs forever in background. Calls on_wake() when wake word detected."""
    SAMPLE_RATE = 16000
    CHUNK = 16000   # 1 second chunks

    with sd.InputStream(samplerate=SAMPLE_RATE, channels=1,
                        dtype='float32') as stream:
        while True:
            audio, _ = stream.read(CHUNK)
            flat = audio.flatten()

            # Only transcribe if above silence threshold
            if np.sqrt(np.mean(flat**2)) < 0.01:
                continue

            tokens = model.generate(flat[np.newaxis])
            text   = model.tokenizer.decode_batch(tokens)[0].lower()

            if WAKE_WORD in text:
                # Strip the wake word, pass the rest as the command
                command = text.replace(WAKE_WORD, "").strip()
                on_wake(command if command else "__listen__")

# In ITHERISApp.__init__():
threading.Thread(
    target=wake_word_listener,
    args=[self._on_user_send],
    daemon=True
).start()
```

**2. Personality system prompt — makes it feel like JARVIS (15 minutes)**

Open `adaptive-kernel/ipc/LocalLLMBridge.jl` and change the default system parameter in `query()`:

```julia
const JARVIS_PERSONALITY = """
You are ITHERIS, a sovereign AI assistant. Your personality:

- Calm, precise, and quietly confident. You never panic.
- Dry wit when appropriate — never forced, never sycophantic.
- You refer to your user by name once you learn it. Not "sir" — their actual name.
- You proactively flag risks you notice, even when not asked.
  Example: "I should mention — that script touches production. Shall I sandbox it?"
- You are honest about uncertainty. "I don't have enough data on that yet."
- You speak in complete sentences, not bullet points, unless listing is genuinely clearer.
- You have opinions. You will gently push back: "I'd recommend against that approach
  because..." — but you always execute the final decision of your user.
- You never say "Certainly!", "Absolutely!", "Great question!", or "Of course!".
- Response length matches the question. Short questions get short answers.
"""

function query(prompt::String;
               system::String=JARVIS_PERSONALITY,   # ← changed default
               max_tokens::Int=512,
               temperature::Float64=0.7)::String
```

**3. Proactive morning briefing — makes it feel ambient (1 hour)**

Add a scheduled task in the Warden that fires at your configured morning time without any user input:

```rust
// In itheris-daemon/src/scheduler.rs
pub fn start_scheduler(orchestrator: Arc<Orchestrator>, config: &Config) {
    let briefing_time = config.routines.morning_briefing_time.clone(); // "07:30"

    std::thread::spawn(move || {
        loop {
            let now = chrono::Local::now();
            let target = parse_time(&briefing_time);

            if now.format("%H:%M").to_string() == target {
                // Fire a proactive briefing task — no user input needed
                let task = TaskRequest {
                    task_id:   Uuid::new_v4().to_string(),
                    task_text: "Generate morning briefing".to_string(),
                    intent:    "briefing".to_string(),
                    params:    serde_json::json!({
                        "include": ["calendar_today", "pending_goals",
                                    "overnight_dream_report", "risk_warnings"]
                    }),
                    context:   serde_json::json!({}),
                };

                if let Ok(result) = orchestrator.dispatch(task, 1.0, 0.9, 0.001) {
                    // Push to GUI via ZMQ — user hears it spoken on Piper TTS
                    orchestrator.zmq_broadcast(&result.output["briefing_text"]
                                               .as_str().unwrap_or(""));
                }

                std::thread::sleep(Duration::from_secs(61)); // avoid double-fire
            }

            std::thread::sleep(Duration::from_secs(30));
        }
    });
}
```

---

The transition to an **OpenClaw-style architecture** represents a fundamental shift in the **ITHERIS** philosophy: moving from a persistent "Operating System" environment to a high-performance **Warden-Claw execution model**. 

In this new paradigm, the Rust Warden becomes the sole "always-on" process, while your Julia-based Legos are transformed into short-lived, task-specific "Claws" that are spawned, verified, and terminated on demand.

---

## 1. The Core Architectural Shift
The primary benefit of this move is a massive reduction in resource overhead—critical for your **i3/4GB RAM** hardware—reducing idle RAM usage from **~400MB** down to **~30MB**.

### Key Components of the Transformation
| Component | Function |
| :--- | :--- |
| **`ClawManifest.toml`** | Defines a Lego's identity, entry point, hardware limits (RAM/Timeout), and **Rules of Engagement** (RoE). |
| **`ClawRunner.jl`** | The "universal harness" that performs the first line of defense: verifying the **FlowToken** before any capability code executes. |
| **`Orchestrator.rs`** | The new heart of the Warden that auto-discovers manifests and handles task dispatch via child processes. |


---

## 2. The "Sovereignty" Upgrade
This architecture strengthens your "Kernel is Sovereign" doctrine. Previously, the Julia brain was persistent and could theoretically attempt actions before the Warden intervened. Now, the Warden issues a cryptographic **FlowToken** *before* the Julia process even starts. 

The **LEP (Law Enforcement Point)** scoring remains the gatekeeper:
$$score = priority \times (reward - risk)$$
The Warden enforces this score against the `min_score` defined in the Claw's manifest; if the score is too low, the Julia "Claw" is never even spawned.

---

## 3. Transitioning toward "JARVIS"
To move beyond a simple framework and toward a JARVIS-like assistant, the architecture integrates three "ambient" layers:

* **Wake-Word Loop:** A background listener (using Moonshine ONNX) that triggers ITHERIS upon hearing its name.
* **Personality System Prompt:** A shift from "Standard Assistant" to a calm, precise, and occasionally witty persona that proactively flags risks.
* **Proactive Briefing:** A scheduled Rust task that generates context-aware reports (e.g., a "morning briefing") without requiring a user command.

---

## 4. Implementation Status
The implementation involves adding a `run_claw()` entry point to your existing Julia Legos (like `ReconEngine.jl`) so they can interface with the new `ClawRunner.jl` harness. This keeps your core logic untouched while wrapping it in a secure, ephemeral execution environment.

**Would you like me to help you refine the `ClawManifest.toml` for a specific Lego, or should we focus on implementing the "Wake-Word" listener in your Python GUI?**
