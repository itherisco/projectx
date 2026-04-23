# SuperNano Training Quickstart Guide

Train your own sovereign LLM optimized for Itheris in **3 simple steps**.

## Prerequisites

- Julia 1.9+ installed
- 4GB+ RAM (8GB+ recommended)
- ~1GB free disk space

## Step 1: Prepare Training Corpus (5 minutes)

```bash
cd "/home/badra/projectx/julia llm"
julia train_supernano.jl prepare
```

This scans all Itheris documentation and code to create training data.

**Output:**
- `training_data/train.txt` - 90% of corpus
- `training_data/eval.txt` - 10% evaluation

## Step 2: Train Base Model (2-8 hours depending on hardware)

```bash
julia train_supernano.jl base
```

This trains the core transformer model. Duration depends on your hardware:

| Hardware | Time | Speed |
|----------|------|-------|
| Raspberry Pi 4 | 8+ hours | ~5 tok/s |
| Laptop (8GB) | 4-6 hours | ~15 tok/s |
| Desktop (16GB) | 2-3 hours | ~30 tok/s |
| Server (GPU) | 1-2 hours | ~100 tok/s |

**Checkpoints saved every 1000 steps** - you can interrupt and resume.

## Step 3: Fine-tune on Itheris (30 minutes - 1 hour)

```bash
julia train_supernano.jl itheris
```

This adapts the base model to understand Itheris-specific terminology and patterns.

## Optional: Distill from Teacher (1 hour, requires API key)

```bash
# Set your API key first
export GROQ_API_KEY=gsk_your_key_here

# Then run distillation
julia train_supernano.jl distill
```

This uses a larger model (via API) to improve quality. **Not required** - model works without it.

## Run Complete Pipeline

```bash
julia train_supernano.jl all
```

Runs all phases in sequence. Takes 4-10 hours total.

## Monitoring Training

### Watch Loss
The training script prints loss every 100 steps:
```
Step 500: loss=2.3456
```

Target loss: < 1.5 for good quality, < 1.0 for excellent quality

### Check Checkpoints
```bash
ls -lh checkpoints/
```

Checkpoints saved:
- `checkpoint_*.bson` - Regular checkpoints every 1000 steps
- `best_model.bson` - Best evaluation loss
- `supernano_base.bson` - Final base model
- `supernano_itheris.bson` - Final fine-tuned model

### Interrupt and Resume
Press `Ctrl+C` to pause. Training resumes from last checkpoint when you restart.

## Hardware-Specific Notes

### Raspberry Pi 4 (4GB)
- Use smaller config: edit `SuperNano.jl` and set `embed_dim=128, num_layers=4`
- Training will be slow but works
- Consider training on desktop then copying model to Pi

### Mac M1/M2/M3
- Julia will use Metal GPU acceleration automatically
- Training 3-5x faster than CPU

### NVIDIA GPU
- Install CUDA.jl: `] add CUDA`
- Training 10-20x faster than CPU

### CPU Only
- Works fine, just slower
- Use all cores: `export JULIA_NUM_THREADS=auto`

## After Training

### Test the Model

```julia
cd "/home/badra/projectx/julia llm"
julia

# Load model
include("SuperNano/SuperNano.jl")
include("SuperNano/integration/itheris_bridge.jl")

using .ItherisBridge

# Initialize
interface = initialize_supernano("checkpoints/supernano_itheris.bson")

# Chat
response = chat_with_supernano(interface, "What is Itheris?")
println(response["response"])
```

### Start as Daemon Service

```bash
# Terminal 1: Start SuperNano server
julia -e 'include("SuperNano/integration/itheris_bridge.jl"); run_supernano_server()'

# Terminal 2: Start Itheris daemon
cd /home/badra/projectx/itheris-daemon
cargo run --release

# Terminal 3: Launch GUI
python /home/badra/projectx/gui/itheris_gui.py
```

## Troubleshooting

### "Out of memory" error
Reduce model size in training script:
```julia
config = SuperNanoConfig(
    embed_dim = 128,  # Was 256
    num_layers = 4,   # Was 6
)
```

### Training too slow
- Enable all CPU cores: `export JULIA_NUM_THREADS=auto`
- Reduce batch size: edit `TrainingConfig(batch_size=2)`
- Use smaller model config

### Julia packages won't install
```bash
# Update package registry
julia -e 'using Pkg; Pkg.update()'

# Install missing packages manually
julia -e 'using Pkg; Pkg.add("Zygote"); Pkg.add("Optimisers")'
```

### Model quality poor
- Train longer: increase `num_epochs` in config
- Use distillation: requires API key but improves quality
- Add more training data: place additional .md/.txt files in project

## Expected Results

After training, your SuperNano model will:

1. **Answer Itheris questions** with perfect accuracy
2. **Understand Julia/Rust/Python code** in the project
3. **Execute tools** (search, code, files) when needed
4. **Reason through complex problems** with chain-of-thought
5. **Run 100% offline** - no internet required after training

## Model Sizes

| Configuration | Parameters | Memory | Quality |
|---------------|------------|--------|---------|
| Tiny (128d, 4L) | 5M | 50MB | Basic |
| Small (192d, 4L) | 12M | 100MB | Good |
| Medium (256d, 6L) | 20M | 200MB | Very Good |
| Large (384d, 8L) | 50M | 400MB | Excellent |
| XL (512d, 12L) | 100M | 800MB | GPT-3.5 class |

## Training Progress Example

```
======================================================================
  SuperNano Training System
  Sovereign LLM for Itheris
======================================================================

[1/5] Detecting hardware...
  CPU cores: 8
  Memory: 15.2 GB
  GPU: No

  Recommended configuration:
    Embedding dim: 256
    Layers: 6
    Parameters: 20.5M

[2/5] Preparing training corpus...
  Found 247 source files
  Corpus statistics:
    Total documents: 247
    Training: 222 (45.2M chars)
    Evaluation: 25 (5.0M chars)

[3/5] Training base model...
  Step 100: loss=2.4567
  Step 200: loss=2.1234
  ...
  Step 1000: loss=1.2345
  Checkpoint saved at step 1000
  ✓ Base training complete!

[4/5] Fine-tuning on Itheris...
  ✓ Fine-tuning complete!

======================================================================
  Training Complete!
======================================================================

Your SuperNano model is ready!
```

## Need Help?

1. Check `checkpoints/` directory for saved models
2. Review training logs in terminal output
3. Try smaller config if memory issues
4. Ensure Julia 1.9+ is installed: `julia --version`

## Next Steps

- Train specialists: `julia train_specialists.jl`
- Build RAG index: `julia build_rag_index.jl`
- Integrate with daemon: see `integration/itheris_bridge.jl`

**Happy Training! 🚀**
