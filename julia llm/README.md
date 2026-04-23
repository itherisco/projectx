# NanoLLM — Julia Sovereign LLM
## Setup, Bug Index & Rust Integration Guide

---

## 1. Package Installation

Open Julia REPL, press `]` to enter Pkg mode:

```
pkg> add NNlib Zygote Optimisers ComponentArrays JLD2
```

> **No Lux.jl needed.** The original code depended on Lux's unstable
> `AbstractExplicitLayer` API which changed across versions. This rewrite
> uses NNlib for math ops only — zero API surface to break.

---

## 2. Bugs Fixed (vs your original files)

| # | Bug | Impact | Fix |
|---|-----|--------|-----|
| 1 | `AbstractExplicitLayer` missing `initialparameters`/`initialstates` | `Lux.setup` crashes at runtime | Dropped Lux; explicit `init_params()` |
| 2 | No causal mask in attention | Model sees future tokens — trains on leaked info | Added `_causal_mask(seq_len)` |
| 3 | Multi-head attention didn't split heads | 4 "heads" were actually 1 head — wasted params | Proper `reshape + permutedims` head split |
| 4 | `vocab_size=32000` default | 32k embedding table = ~8 MB just for embeddings; OOM during backprop on ≤4 GB | Byte-level: `vocab_size=256` |
| 5 | Nested `Chain` inside `Chain` | Fragile parameter tree — breaks when Lux version changes | All layers explicit NamedTuples |
| 6 | No IPC bridge | No way to talk to Rust daemon | `serve.jl` with binary socket protocol |
| 7 | `UndefVarError: 'the' not defined` | Markdown text leaking into Julia source | All files are now clean `.jl` |

---

## 3. Running

### Train
```bash
# On built-in demo text
julia train.jl

# On your own corpus
julia train.jl /path/to/corpus.txt
```

Weights are saved to `itheris_cortex.jld2`.

### Serve
```bash
julia serve.jl
# or with custom paths:
julia serve.jl /tmp/nanoLLM.sock itheris_cortex.jld2
```

---

## 4. Rust Client Integration

The IPC protocol is raw binary over a Unix domain socket.

### Wire format

**Request (Rust → Julia):**
```
[seq_len: u32 LE] [token_id_0: i32 LE] [token_id_1: i32 LE] ...
```

**Response (Julia → Rust):**
```
[vocab_size: u32 LE] [logit_0: f32 LE] [logit_1: f32 LE] ...
```

### Rust snippet

```rust
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;

const SOCKET_PATH: &str = "/tmp/nanoLLM.sock";
const VOCAB_SIZE: usize = 256;

pub struct LLMClient {
    stream: UnixStream,
}

impl LLMClient {
    pub fn connect() -> std::io::Result<Self> {
        Ok(Self { stream: UnixStream::connect(SOCKET_PATH)? })
    }

    /// Send token IDs, receive logits for the next token position.
    pub fn infer(&mut self, token_ids: &[i32]) -> std::io::Result<Vec<f32>> {
        // Send header: seq_len as u32 LE
        let seq_len = token_ids.len() as u32;
        self.stream.write_all(&seq_len.to_le_bytes())?;

        // Send token IDs as i32 LE
        for &id in token_ids {
            self.stream.write_all(&id.to_le_bytes())?;
        }

        // Receive vocab_size
        let mut hdr = [0u8; 4];
        self.stream.read_exact(&mut hdr)?;
        let vocab_size = u32::from_le_bytes(hdr) as usize;

        // Receive logits
        let mut logit_bytes = vec![0u8; vocab_size * 4];
        self.stream.read_exact(&mut logit_bytes)?;

        let logits: Vec<f32> = logit_bytes
            .chunks_exact(4)
            .map(|b| f32::from_le_bytes(b.try_into().unwrap()))
            .collect();

        Ok(logits)
    }

    /// Greedy argmax sampling
    pub fn greedy_next(&mut self, token_ids: &[i32]) -> std::io::Result<i32> {
        let logits = self.infer(token_ids)?;
        let next = logits
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.partial_cmp(b.1).unwrap())
            .map(|(i, _)| i as i32)
            .unwrap_or(0);
        Ok(next)
    }

    /// Temperature sampling
    pub fn sample_next(&mut self, token_ids: &[i32], temperature: f32) -> std::io::Result<i32> {
        let logits = self.infer(token_ids)?;

        // Apply temperature and softmax
        let max_l = logits.iter().cloned().fold(f32::NEG_INFINITY, f32::max);
        let exps: Vec<f32> = logits.iter().map(|&l| ((l - max_l) / temperature).exp()).collect();
        let sum: f32 = exps.iter().sum();
        let probs: Vec<f32> = exps.iter().map(|&e| e / sum).collect();

        // Categorical sample
        let r: f32 = rand::random();
        let mut cum = 0f32;
        for (i, &p) in probs.iter().enumerate() {
            cum += p;
            if cum >= r { return Ok(i as i32); }
        }
        Ok((probs.len() - 1) as i32)
    }
}
```

---

## 5. Memory Footprint (≤4 GB target)

With default config (`embed_dim=64, num_layers=2, vocab_size=256`):

| Component | Size |
|-----------|------|
| Embedding table | 256 × 64 × 4B = **65 KB** |
| Per block (attn+FFN+norms) | ~200 KB |
| 2 blocks | ~400 KB |
| LM head | 256 × 64 × 4B = **65 KB** |
| **Total params** | **~530 KB** |
| Zygote tape (training) | ~10–30× params = **5–15 MB** |

Training on ≤4 GB RAM is safe. The `GC.gc(false)` call after each batch drops
the Zygote tape immediately.

---

## 6. Scaling Up (when you have more RAM)

Increase config in `train.jl` → `LLMConfig(...)`:

| Target | embed_dim | num_layers | num_heads | Approx params |
|--------|-----------|------------|-----------|---------------|
| Tiny (now) | 64 | 2 | 4 | ~530 KB |
| Small | 128 | 4 | 4 | ~4 MB |
| Medium | 256 | 6 | 8 | ~30 MB |
| GPT-2 scale | 768 | 12 | 12 | ~117 MB |
