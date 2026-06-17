#!/usr/bin/env julia

# Simple Training Script using SuperNano's forward pass

println("="^70)
println("SuperNano Simple Training")
println("="^70)

using Random, Statistics, LinearAlgebra, JSON, JLD2
using Zygote, StatsBase

# Include tokenizer module first
include("tokenizer/bpe.jl")
using .BPETokenizer

# Include main module
println("\n[1/4] Loading modules...")
include("SuperNano.jl")
using .SuperNano
println("  ✓ SuperNano module loaded")

# Create a simple tokenizer
println("\n[2/4] Creating tokenizer...")
const tokenizer_path = "tokenizer_simple.json"
const tokenizer = let
    if isfile(tokenizer_path)
        t = BPETokenizer.load_tokenizer(tokenizer_path)
        println("  ✓ Loaded tokenizer ($(length(t.vocab)) tokens)")
        t
    else
        sample_texts = [
            "Hello world this is a test of the tokenizer",
            "SuperNano is a language model for Itheris",
            "The system provides AI capabilities",
            "Machine learning transforms data",
            "Julia is fast and efficient",
            "Neural networks learn patterns",
            "Training requires compute",
            "Tokenization splits text",
            "Attention focuses on parts",
            "Transformers revolutionized NLP",
            "Language models generate text",
            "Deep learning uses layers",
            "Optimization improves performance",
            "Gradients guide learning",
            "Weights store knowledge"
        ]
        t = BPETokenizer.train_bpe(sample_texts, 500)
        BPETokenizer.save_tokenizer(t, tokenizer_path)
        println("  ✓ Created tokenizer ($(length(t.vocab)) tokens)")
        t
    end
end

# Config matching the actual tokenizer vocab size
const config = SuperNano.SuperNanoConfig(
    vocab_size = length(tokenizer.vocab),
    max_seq_len = 32,
    embed_dim = 64,
    num_heads = 4,
    num_kv_heads = 2,
    num_layers = 2,
    ff_mult = 2,
    use_rope = true,
    use_swiglu = true,
    use_rmsnorm = true,
    use_gqa = true
)

# Initialize model
println("\n[3/4] Initializing model...")
rng = MersenneTwister(42)
const model = SuperNano.init_params(rng, config)
param_count = SuperNano.count_params(config)
println("  ✓ Model: $(round(param_count/1e3, digits=1))K parameters")

# Training data
const train_texts = [
    "Hello world",
    "SuperNano model",
    "Language processing",
    "Tokenization works",
    "Neural network learns"
]

println("\n[4/4] Training...")
println("="^70)

# Training loop with manual SGD updates
for step in 1:100
    try
        text = rand(train_texts)
        tokens = BPETokenizer.encode(tokenizer, text)
        
        while length(tokens) < config.max_seq_len
            push!(tokens, 0)
        end
        if length(tokens) > config.max_seq_len
            tokens = tokens[1:config.max_seq_len]
        end
        
        input_tokens = tokens[1:end-1]
        target_tokens = tokens[2:end]
        
        x = reshape(input_tokens, length(input_tokens), 1)
        y = reshape(target_tokens, length(target_tokens), 1)
        
        loss, grads = Zygote.withgradient(model) do m
            logits = SuperNano.forward(x, m, config)
            targets = y
            log_probs = log.(softmax(logits, dims=1) .+ 1e-10)
            batch_size = size(logits, 3)
            seq_len = size(logits, 2)
            total_loss = 0.0f0
            for b in 1:batch_size, s in 1:seq_len
                target_idx = targets[s, b]
                if target_idx > 0 && target_idx <= size(logits, 1)
                    total_loss -= log_probs[target_idx, s, b]
                end
            end
            return total_loss / (batch_size * seq_len)
        end
        
        if step % 10 == 0
            println("  Step $step: loss = $(round(loss, digits=4))")
        end
        
        # Manual SGD update
        global model
        model = (
            embed = model.embed .- 0.01f0 .* grads.embed,
            blocks = Tuple(
                (
                    attn = (
                        q = b.attn.q .- 0.01f0 .* g.attn.q,
                        k = b.attn.k .- 0.01f0 .* g.attn.k,
                        v = b.attn.v .- 0.01f0 .* g.attn.v,
                        o = b.attn.o .- 0.01f0 .* g.attn.o,
                    ),
                    ffn = (
                        w1 = b.ffn.w1 .- 0.01f0 .* g.ffn.w1,
                        v = b.ffn.v .- 0.01f0 .* g.ffn.v,
                        w2 = b.ffn.w2 .- 0.01f0 .* g.ffn.w2,
                    ),
                    norm1 = b.norm1 .- 0.01f0 .* g.norm1,
                    norm2 = b.norm2 .- 0.01f0 .* g.norm2,
                )
                for (b, g) in zip(model.blocks, grads.blocks)
            ),
            norm_final = model.norm_final .- 0.01f0 .* grads.norm_final,
            lm_head = model.lm_head .- 0.01f0 .* grads.lm_head,
            rope_cos = model.rope_cos,
            rope_sin = model.rope_sin,
        )
        
    catch e
        println("  Step $step: Error - $e")
        break
    end
end

println("\n" * "="^70)
println("Training Complete!")

# Save trained model
println("\nSaving trained model...")
model_path = "model_trained.jld2"
if isfile(model_path) rm(model_path) end
JLD2.jldsave(model_path; model, config)
println("  ✓ Model saved to $model_path (size: $(round(filesize(model_path)/1024, digits=1)) KB)")

# Test generation
println("\nTesting generation...")
test_prompts = ["Hello", "The system", "Language"]
for prompt in test_prompts
    try
        generated = SuperNano.generate(model, config, prompt;
                                       max_tokens=10, temperature=0.8f0, tokenizer=tokenizer)
        println("  \"$prompt\" -> \"$generated\"")
    catch e
        println("  \"$prompt\" -> Error: $(typeof(e))")
    end
end

println("\n✓ Simple training complete!")
println("  Tokenizer: $tokenizer_path")