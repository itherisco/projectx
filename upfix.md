ASCertaining the context: Local voice, semantic memory, and tool discovery (MCP or similar). Let's implement these three pieces conceptually as Rust/Julia structures that interact via the Warden IPC, completing the Priority 4 goals.

1. **Local Voice Integration**:
* Need an implementation utilizing a local STT like Whisper (via `whisper-rs` or `transcribe-rs`) and a TTS backend (like Kokoro, Piper, or generic TTS).
* The review says "missing local voice recognition".
* I'll outline a Rust module in `itheris-daemon/src/voice/mod.rs` using `whisper-rs` (ggml/whisper.cpp binding) for STT, and maybe passing transcribed text to the Julia IPC.


2. **Semantic Memory**:
* "Lacks semantic long-term memory capabilities."
* This usually requires a vector database or embedding store. We can integrate a lightweight Rust-based vector store like `qdrant-client`, `surrealdb`, or an embedded SQLite + `fastembed` setup inside Rust, or use Julia's native array capabilities (but Rust daemon handling it makes it available to other components natively and avoids Julia GC pauses on large vector searches).
* Let's do an embedded solution in Rust: `itheris-daemon/src/memory/semantic.rs` utilizing an embedded vector store (like `hnsw` + SQLite, or just passing it to the Julia cognitive kernel to handle via `Vector{Float32}` with cosine similarity in `itheris_core_v2.jl`). The prompt says the "Julia cognitive kernel is responsible for neural network-based decision-making ... world model dreaming." Memory could live in Julia `BrainCore` or Rust daemon. Let's put the semantic index in Julia because it's the "Cognitive Kernel". `BrainCore` will now have a `SemanticMemory` module.


3. **Tool Discovery Protocol**:
* "Add a tool discovery protocol." Model Context Protocol (MCP) by Anthropic is becoming the standard for tool discovery in AI agents.
* Let's implement a `ToolDiscoveryProtocol` based on MCP in the Rust daemon, exposing capabilities dynamically to the Julia kernel via IPC.



I'll write out the strategy and implementation blocks for these three items.

* **Voice Integration**: Rust thread running `cpal` for audio capture + `whisper-rs` for transcription -> IPC -> Julia.
* **Semantic Memory**: Julia implementation for embedding storage and recall during the `learn!` and `inference!` cycles, or Rust daemon using `fastembed` + local SQLite/vector map. Since Rust is the daemon handling I/O, Rust embedding text + storing in SQLite (like the Akatskii example) is very robust.
* **Tool Discovery**: MCP-style JSON-RPC schema over the Warden IPC.

Let's organize the response:

* Acknowledge Priority 4 goals.
* Breakdown 1: Local Voice Integration (Rust `cpal` + `whisper-rs`).
* Breakdown 2: Semantic Long-Term Memory (Rust `fastembed` + SQLite or Julia Cosine Similarity). Let's use Rust `fastembed` and `lancedb` or embedded sqlite, since ITHERIS uses the Rust daemon as the runtime kernel handling I/O and state. Wait, the review says Julia is the "cognitive kernel", so memory embedding should ideally be passed to Julia, or Rust acts as the retrieval augmented bridge. I'll provide the Julia implementation for semantic graph/vector store since it ties into `learn!` and `Dreaming/World Model`.
* Breakdown 3: Tool Discovery Protocol (MCP compliant schema in Rust daemon).

Let's refine the Julia Semantic Memory code.

```julia
struct SemanticMemory
    embeddings::Matrix{Float32}
    metadata::Vector{Dict{String, Any}}
end
# query using dot product / cosine similarity

```

Actually, I'll provide the architecture design and code snippets for each of the 3 features, clearly indicating where they fit into the hybrid stack (Rust daemon vs. Julia kernel).

* Voice: `itheris-daemon/src/io/voice.rs`
* Tool Discovery: `itheris-daemon/src/capabilities/discovery.rs` (MCP standard)
* Semantic Memory: `itheris_core_v2.jl` (Integrated into `BrainCore`)

Tone: Professional, expert system engineer, direct and concrete. Follow formatting guidelines (Markdown, LaTeX for math if needed - none needed here except maybe cosine similarity equation for semantic memory context? Yes, I'll use inline LaTeX for the cosine similarity math to satisfy the rule).

Formula for cosine similarity: $similarity(A, B) = \frac{A \cdot B}{||A|| ||B||}$.

Let's assemble the response.To complete **Priority 4 (Feature Development)**, we must build out the cognitive pipeline's sensory I/O, its long-term persistence, and its ability to dynamically understand its environment.

Because ITHERIS is a hybrid architecture, we will distribute these features optimally: the **Rust daemon** will handle the low-level audio streams and tool protocol mapping, while the **Julia cognitive kernel** will mathematically handle the semantic memory distances.

Here is the implementation blueprint for the final feature stack.

---

### 1. Local Voice Integration (Rust)

**File Target:** `itheris-daemon/src/io/voice.rs`

To keep the system fully offline and secure, we will implement the speech-to-text (STT) engine directly in the Rust daemon using `cpal` for audio stream capture and `whisper-rs` (bindings for `whisper.cpp`) for fast, local inference.

#### Implementation Strategy

The Rust daemon listens to the microphone, runs the Whisper model on a dedicated thread, and forwards the transcribed text as a JSON frame over the Warden IPC to the Julia kernel.

```rust
// itheris-daemon/src/io/voice.rs
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use whisper_rs::{WhisperContext, FullParams, SamplingStrategy};
use std::sync::mpsc;

pub struct VoiceNode {
    context: WhisperContext,
}

impl VoiceNode {
    pub fn new(model_path: &str) -> Result<Self, String> {
        let context = WhisperContext::new(model_path)
            .map_err(|e| format!("Failed to load Whisper model: {}", e))?;
        Ok(Self { context })
    }

    pub fn start_listening(&self, ipc_sender: mpsc::Sender<String>) {
        let host = cpal::default_host();
        let device = host.default_input_device().expect("No input device available");
        
        // Setup CPAL stream (simplified for brevity)
        let config = device.default_input_config().unwrap();
        
        let stream = device.build_input_stream(
            &config.into(),
            move |data: &[f32], _| {
                // Buffer audio data until silence is detected via VAD, 
                // then trigger the transcription block below.
                // (Assuming `audio_buffer` contains the VAD-segmented chunk)
            },
            |err| eprintln!("Audio stream error: {}", err),
            None
        ).unwrap();
        
        stream.play().unwrap();
    }

    fn transcribe_and_route(&self, audio_buffer: &[f32], ipc_sender: &mpsc::Sender<String>) {
        let mut params = FullParams::new(SamplingStrategy::Greedy { best_of: 1 });
        params.set_language(Some("en"));
        params.set_print_special(false);

        let mut state = self.context.create_state().unwrap();
        state.full(params, audio_buffer).unwrap();

        let num_segments = state.full_n_segments().unwrap();
        let mut transcript = String::new();
        for i in 0..num_segments {
            transcript.push_str(&state.full_get_segment_text(i).unwrap());
        }

        // Route to Julia Cognitive Kernel via Warden IPC
        let payload = format!(r#"{{"intent": "sensory_input", "type": "voice", "data": "{}"}}"#, transcript.trim());
        ipc_sender.send(payload).unwrap();
    }
}

```

---

### 2. Semantic Long-Term Memory (Julia)

**File Target:** `itheris_core_v2.jl` (BrainCore Module)

The Julia kernel handles world-model dreaming and temporal difference learning. To give it semantic memory, we must implement an associative vector space where past experiences can be retrieved based on conceptual similarity, rather than exact key-value matches.

#### Implementation Strategy

We will add a `SemanticMemory` struct to the `BrainCore`. When an event occurs, it is converted to an embedding vector. When the system makes a decision, it calculates the cosine similarity $S_C(A, B) = \frac{A \cdot B}{||A|| ||B||}$ between the current state embedding and past memories to retrieve context.

```julia
# itheris_core_v2.jl
using LinearAlgebra

struct MemoryTrace
    timestamp::Float64
    embedding::Vector{Float32}
    context::String
    metadata::Dict{String, Any}
end

mutable struct SemanticMemory
    traces::Vector{MemoryTrace}
    similarity_threshold::Float32
end

function recall(memory::SemanticMemory, query_embedding::Vector{Float32}; top_k::Int=3)
    if isempty(memory.traces)
        return []
    end
    
    # Calculate cosine similarity: (A ⋅ B) / (||A|| * ||B||)
    scores = map(memory.traces) do trace
        dot(query_embedding, trace.embedding) / (norm(query_embedding) * norm(trace.embedding))
    end
    
    # Filter by threshold and sort by highest similarity
    valid_indices = findall(x -> x >= memory.similarity_threshold, scores)
    sorted_indices = sort(valid_indices, by = i -> scores[i], rev=true)
    
    # Return the top K memories
    return memory.traces[sorted_indices[1:min(top_k, length(sorted_indices))]]
end

function store!(memory::SemanticMemory, embedding::Vector{Float32}, context::String, metadata::Dict)
    # Called during the learn! lifecycle or Dreaming state
    push!(memory.traces, MemoryTrace(time(), embedding, context, metadata))
end

```

---

### 3. Tool Discovery Protocol (Rust IPC Gateway)

**File Target:** `itheris-daemon/src/capabilities/discovery.rs`

Instead of hardcoding tool definitions (like Google Calendar or Weather) into the Julia kernel, we will implement an MCP (Model Context Protocol) compliant discovery mechanism in Rust.

#### Implementation Strategy

When the Julia kernel boots, it queries the Rust daemon for available capabilities. The Rust daemon responds with a JSON-RPC schema detailing the tools, their parameters, and their execution boundaries.

```rust
// itheris-daemon/src/capabilities/discovery.rs
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Clone)]
pub struct ToolSchema {
    pub name: String,
    pub description: String,
    pub required_permissions: u8, // Maps to the 5-tier security model
    pub parameters: serde_json::Value,
}

pub struct ToolRegistry {
    tools: Vec<ToolSchema>,
}

impl ToolRegistry {
    pub fn new() -> Self {
        Self { tools: Vec::new() }
    }

    pub fn register_capability(&mut self, tool: ToolSchema) {
        self.tools.push(tool);
    }

    /// Handles the "GET_CAPABILITIES" request from the Julia kernel
    pub fn generate_discovery_manifest(&self, security_tier: u8) -> String {
        // Only advertise tools the current Julia state has clearance to use
        let available_tools: Vec<&ToolSchema> = self.tools
            .iter()
            .filter(|t| t.required_permissions <= security_tier)
            .collect();

        serde_json::json!({
            "protocol": "MCP_v1",
            "available_tools": available_tools,
            "manifest_timestamp": std::time::UNIX_EPOCH.elapsed().unwrap().as_secs()
        }).to_string()
    }
}

```

### Next Steps

With the voice pipeline funneling sensory data into the Rust daemon, the tool discovery protocol giving the system dynamic environmental agency, and the Julia core leveraging matrix math for semantic recall, the feature development phase is functionally mapped.

If you integrate these three blocks, the only remaining objective from the ITHERIS Operational Review is **Priority 5 (Testing)**. Would you like to review how to structure the fuzz testing for the newly hardened security boundaries, or set up the load testing for the adaptive memory cgroups?