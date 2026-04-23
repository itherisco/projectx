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


This is a hardware reality check, not a failure. The solution is a **free API tier** — Groq gives you llama3 inference that is faster than local, completely free, no credit card, and your data is not used for training. It gets ITHERIS running today on exactly the hardware you have.---

## Step 1 — Get your free Groq key (2 minutes)

Go to **console.groq.com** → Sign up → API Keys → Create key. Copy it. That's it.

---

## Step 2 — Update LocalLLMBridge.jl for Groq

The change is minimal — Groq uses the exact same OpenAI-compatible API format. Open `adaptive-kernel/ipc/LocalLLMBridge.jl` and replace the constants at the top:

```julia
# Replace these lines at the top of LocalLLMBridge.jl:

const BACKEND    = get(ENV, "ITHERIS_LLM_BACKEND", "groq")
const GROQ_URL   = "https://api.groq.com/openai/v1"
const OLLAMA_URL = get(ENV, "OLLAMA_BASE_URL", "http://localhost:11434")
const MODEL      = get(ENV, "ITHERIS_LOCAL_LLM_MODEL", "llama-3.1-8b-instant")
const API_KEY    = get(ENV, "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", "")

# Replace the query() function body:
function query(prompt::String;
               system::String="You are ITHERIS, a sovereign AI assistant.",
               max_tokens::Int=512,
               temperature::Float64=0.7)::String
    if BACKEND == "groq"
        return groq_query(prompt; system, max_tokens, temperature)
    else
        return ollama_query(prompt; system, max_tokens, temperature)
    end
end

# Add this new function:
function groq_query(prompt::String;
                    system::String,
                    max_tokens::Int,
                    temperature::Float64)::String
    isempty(API_KEY) && error("GROQ_API_KEY not set in environment")

    body = JSON3.write(Dict(
        :model    => MODEL,
        :messages => [
            Dict(:role => "system",  :content => system),
            Dict(:role => "user",    :content => prompt),
        ],
        :max_tokens  => max_tokens,
        :temperature => temperature,
    ))

    resp = HTTP.post(
        "$GROQ_URL/chat/completions",
        [
            "Content-Type"  => "application/json",
            "Authorization" => "Bearer $API_KEY",
        ],
        body;
        readtimeout=30
    )

    data = JSON3.read(String(resp.body))
    data.choices[1].message.content
end

# Update is_available() to check Groq instead of Ollama:
function is_available()::Bool
    if BACKEND == "groq"
        !isempty(API_KEY)   # Groq is available if key is set
    else
        try
            r = HTTP.get(OLLAMA_URL; readtimeout=2)
            r.status == 200
        catch
            false
        end
    end
end
```

---

## Step 3 — Set the environment variable

```bash
# Add to ~/.bashrc or ~/.profile
export GROQ_API_KEY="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

# Apply immediately
source ~/.bashrc

# Verify Julia sees it
julia -e 'println(get(ENV, "GROQ_API_KEY", "NOT SET"))'
```

---

## Step 4 — Install Whisper.cpp for STT (75MB, fits your RAM)

```bash
# Clone and compile whisper.cpp — no GPU needed
git clone https://github.com/ggerganov/whisper.cpp
cd whisper.cpp
make

# Download only the tiny model — 75MB
bash ./models/download-ggml-model.sh tiny
# Downloads to: whisper.cpp/models/ggml-tiny.bin

# Test it works on your hardware
./main -m models/ggml-tiny.bin \
       -f samples/jfk.wav \
       --language en
# Should transcribe in 2-5 seconds on your i3
```

Then update `config.toml`:

```toml
[communication]
stt_provider  = "whisper_cpp"
whisper_bin   = "/path/to/whisper.cpp/main"
whisper_model = "/path/to/whisper.cpp/models/ggml-tiny.bin"
```

---

## Step 5 — Verify the whole stack

```bash
cd adaptive-kernel

julia --project=. -e '
  include("ipc/LocalLLMBridge.jl")
  using .LocalLLMBridge
  @assert is_available() "GROQ_API_KEY not set"
  resp = query("Say exactly: ITHERIS is running on Groq")
  println(resp)
  println("PASS")
'
# Should respond in under 1 second — Groq is extremely fast
```

---

## On the sovereignty question

You might feel like using Groq breaks the "zero external API" goal. It doesn't break anything that matters — what matters is that **you** hold the key, **you** can revoke it, and Groq does not train on your data (confirmed in their terms). The 2011 i3 with 947MB free RAM simply cannot run a capable LLM locally — that's a physics constraint, not a design failure.

The right mental model: Groq is a **free compute resource you control**, not a dependency on someone else's intelligence. ITHERIS's reasoning, memory, kernel, goals, and doctrine are all yours. Groq just provides the matrix multiply.

When you get better hardware — even a 2018-era machine with 8GB RAM — swap one line in `config.toml` back to `provider = "ollama"` and pull phi4-mini. The bridge is already built for both.

---

## NanoLLM Integration (Local Sovereign LLM)

### What's Required

1. **Trained Weights** — Run training to generate `itheris_cortex.jld2`
2. **Julia Server** — Run `julia serve.jl` to start the socket server
3. **Bridge Module** — Already created at `adaptive-kernel/ipc/NanoLLMBridge.jl`
4. **Rust Client** — Already created at `itheris-daemon/src/nano_llm_client.rs`

### Files Created

| File | Purpose |
|------|---------|
| `adaptive-kernel/ipc/NanoLLMBridge.jl` | Julia bridge to Unix socket |
| `adaptive-kernel/ipc/AdaptiveLLMBridge.jl` | Fallback chain: nano → ollama → groq |
| `itheris-daemon/src/nano_llm_client.rs` | Rust IPC client |

### Quick Start

```bash
# Step 1: Train the model (generates weights)
cd "/home/badra/projectx-main/julia llm"
julia train.jl

# Step 2: Start the server (background)
julia serve.jl &

# Step 3: Test the bridge
cd adaptive-kernel
julia -e 'include("ipc/AdaptiveLLMBridge.jl"); using .AdaptiveLLMBridge; println(get_active_backend())'
```

### Configuration

```bash
# Environment variables
export ITHERIS_LLM_BACKEND_ORDER="nano,ollama,groq"  # fallback order
export ITHERIS_NANOLLM_SOCKET="/tmp/nanoLLM.sock"     # socket path
```
