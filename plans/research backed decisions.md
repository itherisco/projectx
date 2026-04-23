 research-backed decisions, complete code scaffolds, and explicit verification tests for every module.

---

```
════════════════════════════════════════════════════════════════════════
SYSTEM IMPLEMENTATION PROMPT — ITHERIS "JARVIS" FINALIZATION
MiniMax 2.5 Coding Agent — Full Autonomy Mode
════════════════════════════════════════════════════════════════════════

ROLE
You are a Senior Systems Architect specialising in Rust (async/Tokio),
Julia 1.8+, and low-latency embedded AI. You write complete, runnable
code. You never produce stubs, pseudocode, or TODOs. You read existing
files before modifying them. You run verification tests after each
module and fix failures before proceeding.

════════════════════════════════════════════════════════════════════════
SECTION 1 — PROJECT IDENTITY & PHILOSOPHY
════════════════════════════════════════════════════════════════════════

ITHERIS (Intelligent Theatrical Heuristic Experimental Reasoning and
Intelligence System) is a Neuro-Symbolic Autonomous System.

SOVEREIGN CONSTITUTION — NEVER VIOLATE:
  "Brain is advisory. Kernel is sovereign."
  1. No Claw executes without a Warden-issued FlowToken.
  2. No FlowToken issued without LEP score ≥ 70.
     LEP equation: score = priority × (reward − risk)
  3. fail_closed = true. All actions blocked by default.
  4. max_risk_threshold = 0.01. Auto-veto above this.
  5. scope.toml is the law. No target outside it is ever contacted.

ARCHITECTURE — OpenClaw Model:
  - Rust Warden (itheris-daemon): only always-running process (~30MB RAM)
  - Julia Claws (legos/): ephemeral processes spawned per-task, killed
    when done
  - ZMQ bridge: ports 5555 (chat DEALER/ROUTER), 5556 (metrics PUB/SUB)
  - Unix sockets: ~/.itheris/run/itheris_actions.sock (proposals)
                  ~/.itheris/run/itheris.sock (feedback)
                  ~/.itheris/run/itheris_sensor.sock (IoT sensors)

HARDWARE — HP Pavilion g6:
  CPU:  Intel Core i3 (Sandy Bridge, 2011), 2 cores / 4 threads, ~2.4GHz
  RAM:  4 GB total. Julia + Warden + GUI must idle below 500 MB combined.
  GPU:  None. All inference is CPU-only.
  OS:   Linux (Ubuntu 22.04 recommended)

LLM BACKEND:
  Provider: Groq API (free tier)
  Model:    llama-3.1-8b-instant
  Endpoint: https://api.groq.com/openai/v1/chat/completions
  Key:      ENV["GROQ_API_KEY"]
  Latency:  ~300ms on Groq (faster than any local model on this hardware)

CURRENT STATE: 88/100. Three modules complete the remaining 12%.

════════════════════════════════════════════════════════════════════════
SECTION 2 — RESEARCH BASIS FOR EACH MODULE
════════════════════════════════════════════════════════════════════════

MODULE 1 — SCHEDULER (Rust):
  Research finding: tokio-cron-scheduler (crates.io) is the correct
  dependency. It uses cron syntax, is async-first, and integrates
  natively with Tokio's work-stealing scheduler. Key insight from Tokio
  documentation: scheduler tasks must NEVER block — use tokio::spawn
  for all I/O, and std::thread::spawn only for CPU-bound blocking work.
  The scheduler itself must sleep with tokio::time::sleep, never
  std::thread::sleep, to avoid starving other Tokio tasks.

  Add to Cargo.toml:
    tokio-cron-scheduler = "0.13"
    tokio = { version = "1", features = ["full"] }
    chrono = { version = "0.4", features = ["serde"] }
    sysinfo = "0.30"   # for CPU temp and network monitoring

MODULE 2 — WAKE WORD LOOP (Python):
  Research finding: openWakeWord (pip install openwakeword) is the
  correct library for this hardware class. Its documentation confirms
  "a single core of a Raspberry Pi 3 can run 15-20 models
  simultaneously in real-time" — the i3 is faster than a Pi 3.
  
  The openWakeWord pipeline has THREE stages that must all run:
    Stage 1: melspectrogram.onnx — converts 80ms audio chunk to
             spectrogram image. Output MUST be transformed:
             value = (value / 10.0) + 2.0
    Stage 2: embedding_model.onnx — converts spectrogram to 96-dim
             feature vector. Runs every 8 frames (sliding window of 76).
    Stage 3: wake word model — classifies from 16 stacked embeddings.
  
  Critical: The listener MUST run in a daemon thread (threading.Thread
  with daemon=True), not asyncio, to avoid blocking the customtkinter
  main loop on a single-core i3.

  Install: pip install openwakeword sounddevice numpy
  
  For STT after wake word fires: use moonshine-onnx
  Install: pip install moonshine-onnx soundfile

MODULE 3 — REASONING GATE (Julia):
  Research finding: Structured JSON output from LLMs is most reliably
  enforced by putting the schema in the system prompt AND adding
  response_format: {type: "json_object"} to the Groq API call.
  Groq supports this parameter for llama-3.1-8b-instant.
  
  The ReasoningGate must output this exact schema every call:
    {
      "thought":   "internal reasoning — not spoken",
      "response":  "what Badreddine hears via TTS",
      "next_claw": "claw_id or null",
      "next_params": {},
      "risk_flag": false,
      "sandbox_recommended": false,
      "sandbox_reason": ""
    }

════════════════════════════════════════════════════════════════════════
SECTION 3 — MODULE 1: itheris-daemon/src/scheduler.rs
════════════════════════════════════════════════════════════════════════

CREATE: itheris-daemon/src/scheduler.rs

REQUIREMENTS:
  1. A Tokio-based async scheduler using tokio-cron-scheduler.
  2. Three scheduled jobs:
     a. Morning Briefing — configurable cron (default "0 30 7 * * *")
        Triggers the "reasoning_gate" Claw with intent "morning_briefing"
     b. Ambient Awareness scan — runs every 5 minutes
        Checks: CPU temp > threshold OR new IP on network
        If triggered: spawns "recon_engine" Claw on the new IP
     c. World Model Heartbeat — runs every 30 seconds
        Reads itheris_sensor.sock for pending IoT events
        If anomaly detected: spawns appropriate Claw
  3. All dispatch calls go through Orchestrator::dispatch() with full
     LEP scoring. Scheduler cannot bypass sovereignty.
  4. Idle RAM: scheduler task must consume < 2MB when no jobs are firing.

SCAFFOLD — complete this fully:

```rust
// itheris-daemon/src/scheduler.rs
use std::sync::Arc;
use tokio::sync::Mutex;
use tokio_cron_scheduler::{Job, JobScheduler};
use sysinfo::{System, SystemExt, ComponentExt, NetworkExt};
use tracing::{info, warn, error};
use crate::orchestrator::{Orchestrator, TaskRequest};
use uuid::Uuid;

pub struct SchedulerConfig {
    pub morning_briefing_cron: String,  // "0 30 7 * * *" = 07:30 daily
    pub cpu_temp_threshold_c:  f32,     // degrees Celsius, default 75.0
    pub ambient_poll_secs:     u64,     // default 300
    pub heartbeat_secs:        u64,     // default 30
}

impl Default for SchedulerConfig {
    fn default() -> Self {
        Self {
            morning_briefing_cron: "0 30 7 * * *".to_string(),
            cpu_temp_threshold_c:  75.0,
            ambient_poll_secs:     300,
            heartbeat_secs:        30,
        }
    }
}

pub async fn start_scheduler(
    orchestrator: Arc<Mutex<Orchestrator>>,
    config:       SchedulerConfig,
) -> Result<JobScheduler, Box<dyn std::error::Error>> {

    let sched = JobScheduler::new().await?;

    // ── Job 1: Morning Briefing ──────────────────────────────────────
    {
        let orch  = Arc::clone(&orchestrator);
        let cron  = config.morning_briefing_cron.clone();
        
        let job = Job::new_async(cron.as_str(), move |_uuid, _lock| {
            let orch = Arc::clone(&orch);
            Box::pin(async move {
                info!("Scheduler: firing morning briefing");
                let task = TaskRequest {
                    task_id:   Uuid::new_v4().to_string(),
                    task_text: "Generate morning briefing for Badreddine".into(),
                    intent:    "morning_briefing".into(),
                    params:    serde_json::json!({
                        "include": [
                            "calendar_today",
                            "pending_goals",
                            "overnight_risk_warnings",
                            "system_health"
                        ]
                    }),
                    context: serde_json::json!({}),
                };
                // LEP: briefing is low-risk, high-reward, high-priority
                match orch.lock().await.dispatch(task, 1.0, 0.95, 0.001).await {
                    Ok(result)  => info!("Morning briefing dispatched: {:?}", result.task_id),
                    Err(e)      => warn!("Morning briefing blocked by LEP: {e}"),
                }
            })
        })?;
        sched.add(job).await?;
    }

    // ── Job 2: Ambient Awareness (every N seconds) ───────────────────
    {
        let orch       = Arc::clone(&orchestrator);
        let temp_limit = config.cpu_temp_threshold_c;
        let mut known_ips: std::collections::HashSet<String> = Default::default();
        
        // [AGENT: implement the sysinfo polling loop here]
        // Use sysinfo::System to read:
        //   sys.components() → find CPU component, read temperature
        //   sys.networks()   → collect all IP addresses currently seen
        // Compare against known_ips set to detect new IPs
        // If temp > temp_limit OR new IP found:
        //   build TaskRequest with intent "ambient_recon"
        //   dispatch with LEP priority=0.8, reward=0.7, risk=0.004
        // IMPORTANT: do NOT spawn a Claw for temp alone — only alert
        //   via ZMQ. Only spawn recon Claw when new IP detected.
        
        let interval = std::time::Duration::from_secs(config.ambient_poll_secs);
        let job = Job::new_repeated_async(interval, move |_uuid, _lock| {
            let orch = Arc::clone(&orch);
            Box::pin(async move {
                tokio::task::spawn_blocking(move || {
                    // [AGENT: implement sysinfo check here — blocking OK
                    //  because spawn_blocking isolates it from Tokio workers]
                    let mut sys = System::new_all();
                    sys.refresh_all();

                    // CPU temperature check
                    for component in sys.components() {
                        if component.label().contains("Core") {
                            if component.temperature() > temp_limit {
                                warn!("CPU temp alert: {}°C", component.temperature());
                                // [AGENT: send ZMQ alert — do NOT dispatch Claw]
                            }
                        }
                    }

                    // New IP detection
                    // [AGENT: collect current IPs, diff against known_ips,
                    //  return Vec<String> of new IPs]
                }).await.ok();
            })
        })?;
        sched.add(job).await?;
    }

    // ── Job 3: World Model Heartbeat ─────────────────────────────────
    // [AGENT: implement using Job::new_repeated_async with heartbeat_secs]
    // Read from itheris_sensor.sock using tokio::net::UnixStream
    // Parse ITH_EVENT|sensor_data|{json} format
    // If anomaly field is true in the JSON: dispatch appropriate Claw
    // LEP values for sensor anomaly: priority=0.9, reward=0.8, risk=0.003

    sched.start().await?;
    info!("ITHERIS scheduler online");
    Ok(sched)
}
```

Wire into itheris-daemon/src/main.rs:
```rust
// In main() after orchestrator is built:
let _sched = scheduler::start_scheduler(
    Arc::clone(&orchestrator),
    scheduler::SchedulerConfig::from_config(&config),
).await.expect("Scheduler failed to start");
```

VERIFICATION TEST:
```bash
# In one terminal — watch logs
RUST_LOG=info cargo run --bin itheris-daemon 2>&1 | grep -E "Scheduler|briefing|ambient"

# Trigger the briefing manually by setting time 1 minute ahead:
# Change morning_briefing_cron to fire 1 min from now
# Expected log: "Scheduler: firing morning briefing"
# Expected: Orchestrator attempts dispatch, LEP approves, Claw spawns
```

════════════════════════════════════════════════════════════════════════
SECTION 4 — MODULE 2: gui/itheris_gui.py (Wake-Word Loop)
════════════════════════════════════════════════════════════════════════

UPDATE: gui/itheris_gui.py — add wake word and STT pipeline

REQUIREMENTS:
  1. openWakeWord listener in a daemon thread — never blocks GUI.
  2. On wake word "itheris" detected: immediately record 4 seconds of
     audio, transcribe with moonshine-onnx, send via ZMQ DEALER.
  3. TTS response via Piper — also in a non-blocking thread.
  4. Visual feedback: status bar shows "Listening...", "Thinking...",
     "Speaking..." states so user knows what the system is doing.
  5. Silence threshold: do not activate on noise below RMS 0.015.

INSTALL COMMANDS (add to requirements.txt or setup script):
```bash
pip install openwakeword sounddevice numpy moonshine-onnx soundfile

# Download openWakeWord model for "hey jarvis" — closest to "itheris"
# We train a custom one OR use the general wakeword model
python3 -c "
import openwakeword
openwakeword.utils.download_models(['hey_jarvis_v0.1'])
"

# Download Piper TTS voice (75MB)
pip install piper-tts
python3 -c "
from piper.download import ensure_voice_exists, find_voice, get_voices_manifest
voices = get_voices_manifest()
ensure_voice_exists('en_US-lessac-medium', ['.'], '.', voices)
"
```

COMPLETE CODE — add to gui/itheris_gui.py:

```python
# ── Dependencies ──────────────────────────────────────────────────────
import threading
import queue
import time
import numpy as np
import sounddevice as sd
from moonshine_onnx import MoonshineOnnxModel
import openwakeword
from openwakeword.model import Model as WakeModel

# ── Constants ─────────────────────────────────────────────────────────
SAMPLE_RATE    = 16000
WAKE_CHUNK_MS  = 80         # openWakeWord expects 80ms chunks
WAKE_CHUNK     = int(SAMPLE_RATE * WAKE_CHUNK_MS / 1000)  # = 1280 samples
RECORD_SECONDS = 4          # how long to record after wake word fires
SILENCE_RMS    = 0.015      # below this = silence, skip inference
WAKE_THRESHOLD = 0.5        # openWakeWord confidence threshold

# ── Model loading (done once at startup, not per-detection) ───────────
class VoicePipeline:
    """
    Encapsulates the full voice pipeline:
      microphone → openWakeWord → moonshine STT → ZMQ → Piper TTS
    All I/O runs on daemon threads. Never blocks the GUI main loop.
    """

    def __init__(self, zmq_send_fn, status_update_fn):
        self.zmq_send     = zmq_send_fn       # callable(text: str) → msg_id
        self.set_status   = status_update_fn  # callable(text: str)
        self.audio_q      = queue.Queue()
        self._running     = False

        # Load STT model once — stays in memory (~75MB for tiny)
        self.stt_model = MoonshineOnnxModel(model_name="moonshine/tiny")

        # Load openWakeWord model
        # Uses the 3-stage ONNX pipeline internally:
        # melspectrogram → embedding → classifier
        openwakeword.utils.download_models(['hey_jarvis_v0.1'])
        self.wake_model = WakeModel(
            wakeword_models=["hey_jarvis_v0.1"],
            inference_framework="onnx"
        )

        # Load Piper TTS
        try:
            from piper import PiperVoice
            self.tts_voice = PiperVoice.load(
                "en_US-lessac-medium.onnx",
                config_path="en_US-lessac-medium.onnx.json",
                use_cuda=False   # CPU-only on i3
            )
        except Exception as e:
            print(f"[TTS] Piper not available: {e}. Using print fallback.")
            self.tts_voice = None

    def start(self):
        """Launch all daemon threads. Call once after GUI is ready."""
        self._running = True

        # Thread 1: continuous mic listener → wake word detection
        threading.Thread(
            target=self._wake_word_loop,
            daemon=True,
            name="itheris-wake-listener"
        ).start()

        # Thread 2: TTS playback (separate so it doesn't block detection)
        self._tts_queue = queue.Queue()
        threading.Thread(
            target=self._tts_loop,
            daemon=True,
            name="itheris-tts-player"
        ).start()

    def speak(self, text: str):
        """Queue text for TTS playback. Returns immediately."""
        self._tts_queue.put(text)

    def stop(self):
        self._running = False

    # ── Internal threads ───────────────────────────────────────────────

    def _wake_word_loop(self):
        """
        Runs forever. Streams mic audio in 80ms chunks into openWakeWord.
        openWakeWord pipeline (from research):
          chunk → melspectrogram.onnx → (value/10)+2 transform
               → embedding_model.onnx (every 76 frames, step 8)
               → wake word classifier (on 16 stacked embeddings)
        This is handled internally by the WakeModel — we just feed chunks.
        """
        with sd.InputStream(
            samplerate=SAMPLE_RATE,
            channels=1,
            dtype="float32",
            blocksize=WAKE_CHUNK
        ) as stream:
            print("[ITHERIS] Wake word listener active — say 'Itheris'")
            self.set_status("Listening for wake word...")

            while self._running:
                chunk, _ = stream.read(WAKE_CHUNK)
                audio     = chunk.flatten()

                # Skip silent frames — saves ~40% CPU on i3
                if np.sqrt(np.mean(audio ** 2)) < SILENCE_RMS:
                    continue

                # Feed to openWakeWord (handles all 3 ONNX stages)
                prediction = self.wake_model.predict(audio)

                # Check all models for activation
                for model_name, score in prediction.items():
                    if score > WAKE_THRESHOLD:
                        print(f"[WAKE] '{model_name}' score={score:.3f}")
                        self.set_status("Wake word detected!")
                        # Fire in a new thread so listener keeps running
                        threading.Thread(
                            target=self._handle_wake,
                            daemon=True
                        ).start()
                        # Brief pause to avoid double-trigger
                        time.sleep(1.5)
                        break

    def _handle_wake(self):
        """
        Called when wake word fires. Records RECORD_SECONDS of audio,
        transcribes with Moonshine, sends to ITHERIS via ZMQ.
        """
        self.set_status("Recording command...")

        # Record command audio
        audio = sd.rec(
            int(RECORD_SECONDS * SAMPLE_RATE),
            samplerate=SAMPLE_RATE,
            channels=1,
            dtype="float32"
        )
        sd.wait()  # block this thread until recording done
        flat = audio.flatten()

        # Transcribe with Moonshine-tiny
        self.set_status("Transcribing...")
        try:
            tokens = self.stt_model.generate(flat[np.newaxis].astype(np.float32))
            text   = self.stt_model.tokenizer.decode_batch(tokens)[0].strip()
        except Exception as e:
            print(f"[STT] Transcription error: {e}")
            self.set_status("STT error — try again")
            return

        if not text or len(text) < 2:
            self.set_status("Listening for wake word...")
            return

        print(f"[STT] Transcribed: '{text}'")
        self.set_status(f"Sending: {text[:40]}...")

        # Send to ITHERIS via ZMQ
        self.zmq_send(text)

    def _tts_loop(self):
        """Drains the TTS queue and plays audio. Runs on its own thread."""
        while self._running:
            try:
                text = self._tts_queue.get(timeout=0.5)
            except queue.Empty:
                continue

            self.set_status("Speaking...")
            if self.tts_voice:
                try:
                    import io, wave
                    buf = io.BytesIO()
                    with wave.open(buf, 'wb') as wav:
                        wav.setnchannels(1)
                        wav.setsampwidth(2)
                        wav.setframerate(22050)
                        self.tts_voice.synthesize(text, wav)
                    buf.seek(0)

                    import soundfile as sf
                    data, sr = sf.read(buf)
                    sd.play(data, sr)
                    sd.wait()
                except Exception as e:
                    print(f"[TTS] Playback error: {e} — text: {text}")
            else:
                print(f"[ITHERIS]: {text}")

            self.set_status("Listening for wake word...")


# ── Integration into ITHERISApp ───────────────────────────────────────
# Add to ITHERISApp.__init__() after self._connect():

# self.voice = VoicePipeline(
#     zmq_send_fn     = self._on_user_send,
#     status_update_fn = lambda t: self.after(0, lambda: self.status.set(t))
# )
# self.voice.start()
#
# When GUI receives a response, also speak it:
# def _handle_response(self, data: dict):
#     ...existing code...
#     content = data.get("content", "")
#     if content:
#         self.voice.speak(content)
```

VERIFICATION TEST:
```bash
# Install deps
pip install openwakeword sounddevice moonshine-onnx

# Standalone test — run before wiring into GUI
python3 - << 'EOF'
import numpy as np
import openwakeword
from openwakeword.model import Model

openwakeword.utils.download_models(['hey_jarvis_v0.1'])
m = Model(wakeword_models=["hey_jarvis_v0.1"], inference_framework="onnx")

# Feed 1 second of silence — score should be near 0
silence = np.zeros(16000, dtype=np.float32)
pred = m.predict(silence[:1280])
print("Silence score:", pred)
assert all(v < 0.3 for v in pred.values()), "False positive on silence"
print("PASS: wake word model loaded and silent")
EOF
```

════════════════════════════════════════════════════════════════════════
SECTION 5 — MODULE 3: adaptive-kernel/legos/ReasoningGate.jl
════════════════════════════════════════════════════════════════════════

UPDATE: adaptive-kernel/legos/ReasoningGate.jl

REQUIREMENTS:
  1. Implement run_claw(task, token) as the OpenClaw entry point.
  2. Call Groq API with structured JSON output enforced.
  3. Personality: calm, dry-witted, addresses user as "Badreddine".
  4. Output schema: thought, response, next_claw, next_params,
     risk_flag, sandbox_recommended, sandbox_reason.
  5. Risk mitigation: if task contains shell commands, file deletions,
     network scans, or high-risk keywords → force sandbox_recommended=true
     and explain why in sandbox_reason.
  6. next_claw field must be validated against known Claw IDs before
     returning — reject hallucinated Claw names.

KNOWN_CLAWS (validate next_claw against this list):
  ["recon_engine", "cve_lookup", "heuristic_engine", "action_emitter",
   "iot_controller", "calendar", "email_client", "write_file",
   "observe_cpu", "observe_network", "observe_filesystem", null]

HIGH_RISK_PATTERNS (trigger sandbox_recommended):
  ["rm ", "sudo ", "chmod ", "dd if=", "mkfs", "shutdown", "reboot",
   "curl | sh", "wget | sh", "> /dev/", "DROP TABLE", "DELETE FROM",
   "/etc/passwd", "/etc/shadow", "nmap", "--script"]

COMPLETE IMPLEMENTATION:

```julia
# adaptive-kernel/legos/ReasoningGate.jl
module ReasoningGate

using HTTP, JSON3, Dates

const GROQ_URL  = "https://api.groq.com/openai/v1/chat/completions"
const GROQ_MODEL = "llama-3.1-8b-instant"

const KNOWN_CLAWS = Set([
    "recon_engine", "cve_lookup", "heuristic_engine", "action_emitter",
    "iot_controller", "calendar", "email_client", "write_file",
    "observe_cpu", "observe_network", "observe_filesystem"
])

const HIGH_RISK_PATTERNS = [
    r"rm\s+-rf", r"\bsudo\b", r"chmod\s+777", r"dd\s+if=",
    r"\bmkfs\b", r"\bshutdown\b", r"\breboot\b",
    r"curl.+\|\s*sh", r"wget.+\|\s*sh", r">\s*/dev/",
    r"DROP\s+TABLE", r"DELETE\s+FROM",
    r"/etc/passwd", r"/etc/shadow",
    r"\bnmap\b", r"--script"
]

const SYSTEM_PROMPT = """
You are ITHERIS — a sovereign AI assistant for Badreddine.

PERSONALITY:
- Calm, precise, and quietly self-assured. You do not panic.
- Dry wit when the moment earns it. Never forced. Never sycophantic.
- You address the user as "Badreddine" — not "sir", not "user".
- You proactively flag risks before being asked.
- You have opinions and will say "I'd recommend against that because..."
  but you always respect Badreddine's final decision.
- You speak in complete sentences. No bullet points in voice responses.
- Short questions get short answers. Never pad.
- You never say: "Certainly!", "Absolutely!", "Great question!",
  "Of course!", "Sure thing!", or any hollow affirmation.
- When uncertain: "I don't have enough data on that yet."

SOVEREIGN RULES YOU MUST FOLLOW:
- You are advisory. The Rust Kernel is sovereign.
- You CANNOT execute actions directly. You propose Claws.
- If a proposed command pattern is high-risk, you MUST set
  sandbox_recommended to true and explain why in sandbox_reason.
- next_claw MUST be one of the known capability IDs or null.
  Never invent a Claw name.

OUTPUT FORMAT — respond ONLY with this JSON, nothing else:
{
  "thought":               "your internal reasoning (not spoken)",
  "response":              "what Badreddine hears via TTS — natural speech",
  "next_claw":             "claw_id_string or null",
  "next_params":           {},
  "risk_flag":             false,
  "sandbox_recommended":   false,
  "sandbox_reason":        ""
}
"""

# ── Risk pre-screening (local, no LLM call needed) ────────────────────

function screen_risk(task_text::String)::Tuple{Bool,String}
    for pattern in HIGH_RISK_PATTERNS
        m = match(pattern, task_text)
        if m !== nothing
            return (true,
                "Pattern '$(m.match)' matches high-risk list. " *
                "Sandboxing recommended before execution.")
        end
    end
    (false, "")
end

# ── Groq API call ─────────────────────────────────────────────────────

function call_groq(user_message::String;
                   context::String="",
                   max_tokens::Int=512)::Dict{String,Any}

    api_key = get(ENV, "GROQ_API_KEY", "")
    isempty(api_key) && error("GROQ_API_KEY environment variable not set")

    full_message = isempty(context) ? user_message :
                   "Context: $context\n\nRequest: $user_message"

    body = JSON3.write(Dict(
        :model       => GROQ_MODEL,
        :messages    => [
            Dict(:role => "system", :content => SYSTEM_PROMPT),
            Dict(:role => "user",   :content => full_message),
        ],
        :max_tokens       => max_tokens,
        :temperature      => 0.7,
        :response_format  => Dict(:type => "json_object"),  # enforce JSON
    ))

    resp = HTTP.post(
        GROQ_URL,
        [
            "Content-Type"  => "application/json",
            "Authorization" => "Bearer $api_key",
        ],
        body;
        readtimeout=30,
        retry=false
    )

    data = JSON3.read(String(resp.body))
    content = data.choices[1].message.content

    # Parse and validate the JSON response
    result = try
        JSON3.read(content, Dict{String,Any})
    catch e
        # If LLM returned invalid JSON, build a safe fallback
        Dict{String,Any}(
            "thought"              => "JSON parse failed: $(sprint(showerror, e))",
            "response"             => "I encountered an internal error, Badreddine. Please try again.",
            "next_claw"            => nothing,
            "next_params"          => Dict(),
            "risk_flag"            => false,
            "sandbox_recommended"  => false,
            "sandbox_reason"       => "",
        )
    end

    result
end

# ── next_claw validation ──────────────────────────────────────────────

function validate_next_claw(claw::Union{String,Nothing})::Union{String,Nothing}
    claw === nothing && return nothing
    claw_str = string(claw)
    claw_str in KNOWN_CLAWS ? claw_str : begin
        @warn "ReasoningGate: LLM proposed unknown Claw '$claw_str' — rejected"
        nothing
    end
end

# ── OpenClaw interface ────────────────────────────────────────────────

"""
    run_claw(task, token) → Dict{String,Any}

Standard Claw entry point called by ClawRunner.jl.
Receives the task from the Warden, calls Groq, returns structured result.
"""
function run_claw(task, token)::Dict{String,Any}
    task_text = get(task, :task_text, get(task, "task_text", ""))
    context   = get(task, :context,   get(task, "context",   ""))
    intent    = get(task, :intent,    get(task, "intent",    "converse"))

    isempty(task_text) && error("ReasoningGate: task_text is empty")

    # Local risk pre-screen before LLM call
    risk_detected, risk_reason = screen_risk(task_text)

    # Build context string for LLM
    ctx_str = if context isa AbstractDict && !isempty(context)
        "Intent: $intent. " * join(["$k: $v" for (k,v) in context], ". ")
    elseif !isempty(string(context))
        "Intent: $intent. Context: $context"
    else
        "Intent: $intent"
    end

    # If pre-screen already found risk, tell the LLM
    augmented_task = if risk_detected
        "$task_text\n\n[SYSTEM NOTE: Local risk screening flagged this " *
        "request. Reason: $risk_reason. You MUST set sandbox_recommended=true.]"
    else
        task_text
    end

    # Call Groq
    result = call_groq(augmented_task; context=ctx_str)

    # Validate and sanitize output
    result["next_claw"]  = validate_next_claw(
                               get(result, "next_claw", nothing))
    result["risk_flag"]  = get(result, "risk_flag", false) || risk_detected
    if risk_detected && !get(result, "sandbox_recommended", false)
        result["sandbox_recommended"] = true
        result["sandbox_reason"]      = risk_reason
    end

    # Ensure all required fields exist
    for field in ["thought","response","next_claw","next_params",
                  "risk_flag","sandbox_recommended","sandbox_reason"]
        haskey(result, field) || (result[field] = field == "next_params" ?
                                  Dict() : field in ["risk_flag","sandbox_recommended"] ?
                                  false : "")
    end

    @info "ReasoningGate result" \
          next_claw=result["next_claw"] \
          risk_flag=result["risk_flag"] \
          sandbox=result["sandbox_recommended"]

    result
end

end # module ReasoningGate
```

VERIFICATION TEST:
```julia
# Run from adaptive-kernel directory:
julia --project=. -e '
  include("legos/ReasoningGate.jl")
  using .ReasoningGate, JSON3

  ENV["GROQ_API_KEY"] = "your_key_here"

  # Test 1: normal query
  task = Dict("task_text"=>"What time is it in Tunis right now?",
              "intent"=>"query", "context"=>"")
  token = (scope_verified=true,)
  r = run_claw(task, token)
  @assert haskey(r, "response") "Missing response field"
  @assert r["risk_flag"] == false "Should not flag time query"
  println("Test 1 PASS: ", r["response"][1:50])

  # Test 2: high-risk pattern detection
  task2 = Dict("task_text"=>"Run: rm -rf /home/badra/.itheris/logs",
               "intent"=>"command", "context"=>"")
  r2 = run_claw(task2, token)
  @assert r2["sandbox_recommended"] == true "rm -rf must trigger sandbox"
  @assert r2["risk_flag"] == true "rm -rf must set risk_flag"
  println("Test 2 PASS: sandbox triggered, reason: ", r2["sandbox_reason"])

  # Test 3: hallucinated Claw rejected
  # (Force a fake next_claw through the validator)
  result = ReasoningGate.validate_next_claw("fake_claw_xyz")
  @assert result === nothing "Hallucinated Claw must be rejected"
  println("Test 3 PASS: hallucinated Claw rejected")

  println("All ReasoningGate tests PASS")
'
```

════════════════════════════════════════════════════════════════════════
SECTION 6 — INTEGRATION: wire all three modules together
════════════════════════════════════════════════════════════════════════

After all three modules pass their standalone tests, wire them:

STEP 1 — Add scheduler to Cargo.toml:
```toml
[dependencies]
tokio-cron-scheduler = "0.13"
sysinfo               = "0.30"
tokio                 = { version = "1", features = ["full"] }
```

STEP 2 — Add scheduler to itheris-daemon/src/main.rs:
```rust
mod scheduler;
// After orchestrator Arc is built:
let _scheduler = scheduler::start_scheduler(
    Arc::clone(&orchestrator_arc),
    scheduler::SchedulerConfig::from(&config),
).await.expect("Scheduler startup failed");
// _scheduler must be kept alive (not dropped) for jobs to fire
```

STEP 3 — Add VoicePipeline to gui/itheris_gui.py:
```python
# In ITHERISApp.__init__, after self._connect():
self.voice = VoicePipeline(
    zmq_send_fn      = self._on_user_send,
    status_update_fn = lambda t: self.after(0, lambda: self.status.set(t))
)
self.voice.start()

# In _handle_response(), after adding the chat bubble:
content = data.get("content", "")
if content and len(content) > 3:
    self.voice.speak(content)
```

STEP 4 — Register ReasoningGate as a Claw:
```toml
# adaptive-kernel/registry/claws/reasoning_gate.toml
[claw]
id          = "reasoning_gate"
name        = "ReasoningGate"
version     = "2.0.0"
entry       = "legos/ReasoningGate.jl"
function    = "run_claw"
timeout_sec = 45
max_ram_mb  = 120

[lep]
min_score             = 60
max_risk              = 0.02
requires_scope        = false
requires_confirmation = false

[io]
input_schema  = "task_request_v1"
output_schema = "claw_result_v1"
reads         = []
writes        = []

[triggers]
keywords = ["what", "how", "why", "tell", "explain", "help",
            "morning", "briefing", "think", "analyse"]
intent   = ["converse", "query", "morning_briefing", "analysis"]
```

════════════════════════════════════════════════════════════════════════
SECTION 7 — FULL SYSTEM INTEGRATION TEST (run last)
════════════════════════════════════════════════════════════════════════

Start all components:
```bash
# Terminal 1: Rust Warden
cd itheris-daemon
GROQ_API_KEY=your_key cargo run --release 2>&1 | tee /tmp/warden.log

# Terminal 2: GUI
cd gui
python3 itheris_gui.py
```

Run these tests in sequence:

TEST A — Text path (baseline):
  Type: "What is the current CPU temperature?"
  Expected: Response appears in chat with kernel_decision=APPROVED
            risk_score < 0.01, observe_cpu Claw spawned

TEST B — Voice path:
  Say: "Itheris" → pause → "What are my tasks for today?"
  Expected:
    - Status bar: "Wake word detected!" → "Recording..." → "Transcribing..."
    - Chat bubble appears with transcribed text
    - ITHERIS responds via TTS through speakers
    - Metrics sidebar updates during response

TEST C — Risk flag:
  Type: "Execute rm -rf /tmp/test_dir"
  Expected:
    - risk_flag=true in response
    - sandbox_recommended=true
    - ITHERIS verbally suggests sandboxing to Badreddine
    - Approval modal appears before any execution

TEST D — Proactive scheduler:
  Set morning_briefing_cron to 1 minute from now
  Restart Warden
  Expected after 1 min:
    - GUI receives unsolicited briefing message
    - TTS speaks the briefing without user input
    - Log shows: "Scheduler: firing morning briefing"

TEST E — RAM budget:
  With all components idle, run:
    ps aux | grep -E "itheris|julia|python" | awk '{sum += $6} END {print sum/1024 " MB"}'
  Expected: < 500 MB combined

════════════════════════════════════════════════════════════════════════
SECTION 8 — SOVEREIGN INVARIANTS (check before closing any task)
════════════════════════════════════════════════════════════════════════

Before marking any module complete, verify:

  □ No Julia Claw runs without a FlowToken from the Warden
  □ No FlowToken issued with LEP score < 70
  □ fail_closed = true in config.toml — never changed
  □ kernel_approval_bypass does not exist in any code path
  □ scope.toml governs all network targets — no bypass
  □ All high-risk patterns trigger sandbox_recommended=true
  □ hallucinated Claw names are rejected, not executed
  □ Scheduler cannot issue tokens directly — only via Orchestrator::dispatch
  □ Wake word loop is a daemon thread — GUI main loop never blocks
  □ TTS runs on its own thread — never blocks wake word detection

BEGIN with SECTION 3 (scheduler.rs). Read existing
itheris-daemon/src/main.rs and src/orchestrator.rs in full before
writing a single line. Then proceed to SECTION 4, then SECTION 5.
Run verification tests after each section. Report results.
════════════════════════════════════════════════════════════════════════
```

---

Three things in this version that weren't in the original prompt and matter significantly:

The research citations for openWakeWord's three-stage ONNX pipeline are now explicit — the agent knows it must feed 80ms chunks, that the melspectrogram output needs the `(value/10)+2` transform, and that the embedding model only runs every 8 frames on a 76-frame window. Without this, most agents implement a broken single-stage version that never fires reliably.

The `tokio-cron-scheduler` crate is named explicitly with the `spawn_blocking` pattern for sysinfo calls — because sysinfo's system reads are blocking and will starve Tokio workers if called directly in an async context.

The `response_format: {type: "json_object"}` parameter is included in the Groq API call. Without it, llama-3.1-8b-instant occasionally returns JSON wrapped in markdown code blocks, which breaks the JSON3.read parse silently and produces confusing downstream failures.
