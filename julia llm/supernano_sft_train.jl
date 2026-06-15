#!/usr/bin/env julia
# supernano_sft_train.jl — Supervised Fine-Tuning Pipeline for SuperNano
# Usage: julia julia llm/supernano_sft_train.jl [corpus_path]

# Activate the project environment
if isfile("Project.toml")
    using Pkg
    Pkg.activate(".")
end

println("="^70)
println("  SuperNano Supervised Fine-Tuning Pipeline")
println("="^70)

using Random, Statistics, LinearAlgebra
using Zygote
using Optimisers

# Include SuperNano
supernano_path = abspath(@__DIR__, "SuperNano", "SuperNano.jl")
include(supernano_path)
using .SuperNano

# Include training utilities (cross_entropy_loss, get_batch)
include(abspath(@__DIR__, "train_loop.jl"))

# ============================================================================
# STEP 1: LOAD TRAINED TOKENIZER
# ============================================================================
println("\n[1/4] Loading tokenizer...")
tokenizer = nothing
tokenizer_paths = [
    abspath(@__DIR__, "tokenizer_trained.json"),
    abspath(@__DIR__, "SuperNano", "tokenizer.json"),
]

for tokenizer_path in tokenizer_paths
    if isfile(tokenizer_path)
        try
            tokenizer = SuperNano.BPETokenizer.load_tokenizer(tokenizer_path)
            println("  ✓ Loaded tokenizer: $(length(tokenizer.vocab)) tokens")
            break
        catch e
            println("  ⚠ Failed to load $tokenizer_path: $e")
        end
    end
end

if tokenizer === nothing
    error("No tokenizer found! Please train one first with train_simple.jl")
end

# ============================================================================
# STEP 2: LOAD OR CREATE MODEL
# ============================================================================
println("\n[2/4] Initializing model...")

# Load existing checkpoint or create new
model_path = abspath(@__DIR__, "itheris_cortex.jld2")
config = nothing
ps = nothing

if isfile(model_path)
    try
        ps, config = SuperNano.load_params(model_path)
        println("  ✓ Loaded existing model checkpoint")
    catch e
        println("  ⚠ Failed to load checkpoint: $e")
        println("  Creating new model with tokenizer vocab size...")
    end
end

if ps === nothing
    # Create config matching tokenizer
    vocab_size = maximum(values(tokenizer.vocab)) + 1
    hw = SuperNano.detect_hardware()
    config = SuperNano.SuperNanoConfig(
        vocab_size = vocab_size,
        embed_dim = 256,
        num_layers = 6,
        num_heads = 8,
        num_kv_heads = 2,
    )
    
    rng = Random.MersenneTwister(42)
    ps = SuperNano.init_params(rng, config)
    println("  ✓ Initialized new model: $(SuperNano.count_params(config)/1e6)M parameters")
end

# ============================================================================
# STEP 3: LOAD TRAINING CORPUS
# ============================================================================
println("\n[3/4] Loading training corpus...")

corpus_path = length(ARGS) > 0 ? ARGS[1] : abspath(@__DIR__, "training_data", "train.txt")

if !isfile(corpus_path)
    # Create training data if it doesn't exist
    println("  Corpus not found, creating training data...")
    mkpath(dirname(corpus_path))
    
    # Create a small sample corpus from project files
    texts = String[]
    base_path = abspath(@__DIR__, "..", "..")
    
    for (root, dirs, files) in walkdir(base_path)
        # Skip certain directories
        if occursin(".git", root) || occursin("target", root) || occursin("__pycache__", root)
            continue
        end
        
        for file in files
            if endswith(file, ".md") || endswith(file, ".jl") || endswith(file, ".rs")
                try
                    content = read(joinpath(root, file), String)
                    push!(texts, content)
                catch
                end
            end
        end
    end
    
    write(corpus_path, join(texts, "\n\n"))
    println("  Created corpus with $(length(texts)) files")
end

corpus = read(corpus_path, String)
println("  ✓ Loaded corpus: $(length(corpus)) characters")

# ============================================================================
# STEP 4: TRANING LOOP
# ============================================================================
println("\n[4/4] Running Supervised Fine-Tuning...")

# Encode corpus to tokens
all_tokens = SuperNano.encode(tokenizer, corpus; add_special=true)
println("  Total tokens: $(length(all_tokens))")

# Training parameters
batch_size = 4
seq_len = min(128, config.max_seq_len)
learning_rate = 0.0003
max_steps = 1000
warmup_steps = 100

# Create optimizer state
opt_state = Optimisers.setup(
    Optimisers.AdamW(learning_rate, (0.9, 0.95), 0.1),
    ps
)

# Learning rate scheduler
function lr_schedule(step)
    if step < warmup_steps
        return learning_rate * step / warmup_steps
    else
        progress = (step - warmup_steps) / (max_steps - warmup_steps)
        return learning_rate * (1 + cos(π * progress)) / 2
    end
end

# Training loop
step = 0
nll_history = Float32[]

println("\n  Starting training...")
println("  Config: batch_size=$batch_size, seq_len=$seq_len, lr=$learning_rate")

mkpath(abspath(@__DIR__, "checkpoints"))

while step < max_steps
    max_start = max(1, length(all_tokens) - seq_len - 1)
    start_idx = rand(1:max_start)
    
    x = all_tokens[start_idx:start_idx + seq_len - 1]
    y = all_tokens[start_idx + 1:start_idx + seq_len]
    
    grads = nothing
    current_lr = learning_rate
    
    try
        loss, grads = Zygote.withgradient(ps) do p
            logits = SuperNano.forward(reshape(x, :, 1), p, config)
            targets = reshape(y, :, 1)
            cross_entropy_loss(logits, targets)
        end
        
        current_lr = lr_schedule(step)
        Optimisers.adjust!(opt_state, current_lr)
        
        if grads isa NamedTuple
            ps, opt_state = Optimisers.update(opt_state, ps, grads[1])
        end
    catch e
        @warn "Training step $step failed: $e"
        continue
    end
    
    push!(nll_history, loss)
    
    if step % 50 == 0
        println("  Step $step: loss=$(round(loss, digits=4)), lr=$(round(current_lr, digits=6))")
    end
    
    # Save checkpoint every 200 steps
    if step > 0 && step % 200 == 0
        ckpt_path = abspath(@__DIR__, "checkpoints", "step_$step.jld2")
        SuperNano.save_params(ps, config, ckpt_path)
        println("  Checkpoint saved: $ckpt_path")
    end
    
    step += 1
    
    if step % 100 == 0
        GC.gc()
    end
end

println("\n  ✓ Training complete!")

# ============================================================================
# STEP 5: SAVE CHECKPOINT
# ============================================================================
println("\n[5/5] Saving model checkpoint...")

# Final checkpoint
save_path = abspath(@__DIR__, "itheris_cortex_sft.jld2")
SuperNano.save_params(ps, config, save_path)
println("  ✓ Saved final model to $save_path")

# Also save epoch checkpoint
epoch_ckpt_path = abspath(@__DIR__, "checkpoints", "supernano_epoch_1.jld2")
SuperNano.save_params(ps, config, epoch_ckpt_path)
println("  ✓ Saved epoch checkpoint to $epoch_ckpt_path")

# Test generation
println("\n── Testing generation ---")
for prompt in ["The system", "Memory usage", "CPU load"]
    try
        output = SuperNano.generate_with_tokenizer(
            ps, config, tokenizer, prompt;
            max_tokens=32, temperature=0.7f0
        )
        println("  \"$prompt\" → \"$output\"")
    catch e
        println("  \"$prompt\" → ERROR: $e")
    end
end

println("\n" * "="^70)
println("  SFT Pipeline Complete!")
println("="^70)