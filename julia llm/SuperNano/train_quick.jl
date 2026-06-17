#!/usr/bin/env julia

# Quick Training Script - trains 50 steps and saves model

println("SuperNano Quick Training")

using Random, Statistics, LinearAlgebra, JSON, JLD2
using Zygote, StatsBase

include("tokenizer/bpe.jl")
using .BPETokenizer

include("SuperNano.jl")
using .SuperNano

function run_training()
    # Load or create tokenizer
    tokenizer_path = "tokenizer_simple.json"
    tokenizer = if isfile(tokenizer_path)
        t = BPETokenizer.load_tokenizer(tokenizer_path)
        println("Loaded tokenizer ($(length(t.vocab)) tokens)")
        t
    else
        t = BPETokenizer.train_bpe(["Hello world test neural network learning"], 500)
        BPETokenizer.save_tokenizer(t, tokenizer_path)
        t
    end

    # Config matching tokenizer
    config = SuperNano.SuperNanoConfig(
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

    # Initialize
    rng = MersenneTwister(42)
    model = SuperNano.init_params(rng, config)
    println("Model: $(count_params(config)) params")

    # Train
    train_texts = ["Hello world", "Neural network learns", "Language processing"]
    for step in 1:50
        text = rand(train_texts)
        tokens = BPETokenizer.encode(tokenizer, text)
        while length(tokens) < config.max_seq_len
            push!(tokens, 0)
        end
        tokens = tokens[1:config.max_seq_len]
        x = reshape(tokens[1:end-1], :, 1)
        y = reshape(tokens[2:end], :, 1)
        
        loss, grads = Zygote.withgradient(model) do m
            logits = forward(x, m, config)
            log_probs = log.(softmax(logits, dims=1) .+ 1e-10)
            total_loss = 0.0f0
            for s in 1:size(logits, 2)
                ti = y[s, 1]
                if ti > 0 && ti <= size(logits, 1)
                    total_loss -= log_probs[ti, s, 1]
                end
            end
            return total_loss
        end
        
        if step % 10 == 0
            println("Step $step loss=$(round(loss, digits=4))")
        end
        
        model = (
            embed = model.embed .- 0.01f0 .* grads.embed,
            blocks = Tuple(
                (
                    attn = (q = b.attn.q .- 0.01f0 .* g.attn.q, k = b.attn.k .- 0.01f0 .* g.attn.k, v = b.attn.v .- 0.01f0 .* g.attn.v, o = b.attn.o .- 0.01f0 .* g.attn.o),
                    ffn = (w1 = b.ffn.w1 .- 0.01f0 .* g.ffn.w1, v = b.ffn.v .- 0.01f0 .* g.ffn.v, w2 = b.ffn.w2 .- 0.01f0 .* g.ffn.w2),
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
    end

    return model, config, tokenizer
end

model, config, tokenizer = run_training()

# Save
model_path = "model_trained.jld2"
JLD2.jldsave(model_path; model, config)
println("Saved trained model to $model_path")

# Test
println("\nGenerating with trained model:")
for prompt in ["Hello", "World"]
    try
        out = generate(model, config, prompt; max_tokens=10, temperature=0.5f0, tokenizer=tokenizer)
        println("  '$prompt' -> '$out'")
    catch e
        println("  '$prompt' -> ERROR: $(typeof(e))")
    end
end