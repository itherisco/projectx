#!/usr/bin/env julia
println("="^70)
println("SuperNano Minimal Training (No RoPE)")
println("="^70)

using Random, Statistics, LinearAlgebra, JSON, JLD2
using Zygote
using NNlib

include("SuperNano/SuperNano.jl")
using .SuperNano
include("SuperNano/tokenizer/bpe.jl")
using .BPETokenizer

tokenizer_path = "tokenizer_simple.json"
tokenizer = if isfile(tokenizer_path)
    BPETokenizer.load_tokenizer(tokenizer_path)
else
    sample_texts = ["Hello world", "SuperNano model", "Language processing"]
    t = BPETokenizer.train_bpe(sample_texts, 300)
    BPETokenizer.save_tokenizer(t, tokenizer_path)
    t
end

config = SuperNano.SuperNanoConfig(
    vocab_size = length(tokenizer.vocab),
    max_seq_len = 32,
    embed_dim = 64,
    num_heads = 4,
    num_kv_heads = 2,
    num_layers = 2,
    ff_mult = 2,
    use_rope = false,
    use_swiglu = false,
    use_rmsnorm = true,
    use_gqa = true
)

rng = MersenneTwister(42)
model = init_params(rng, config)
println("Model: $(round(count_params(config)/1e3, digits=1))K parameters")

train_texts = ["System status: OK", "Memory usage: low", "CPU load: normal",
               "Action: log_status", "Action: optimize_disk", "Error: check output"]

function encode_tokens(text::String)
    tokens = BPETokenizer.encode(tokenizer, text)
    while length(tokens) < config.max_seq_len
        push!(tokens, 0)
    end
    return tokens[1:config.max_seq_len]
end

function loss_fn(m, x, y)
    logits = SuperNano.forward(x, m, config)
    log_probs = log.(NNlib.softmax(logits, dims=1) .+ 1e-10)
    loss = 0.0f0
    for s in 1:size(logits, 2)
        t = y[s]
        if 1 <= t <= size(logits, 1)
            loss -= log_probs[t, s, 1]
        end
    end
    return loss / config.max_seq_len
end

println("\nTraining...")
model_state = Ref(model)
for step in 1:200
    text = rand(train_texts)
    tokens = encode_tokens(text)
    x = reshape(Int.(tokens[1:end-1]), length(tokens)-1, 1)
    y_val = reshape(Int.(tokens[2:end]), length(tokens)-1, 1)
    try
        loss, grads = Zygote.withgradient(m -> loss_fn(m, x, y_val), model_state[])
        g = grads[1]  # Extract the NamedTuple gradient
        lr = 0.01f0
        
        # Reconstruct model with gradients - note embed is nothing because of indexing
        model_state[] = (
            embed = model_state[].embed,  # No grad for embed due to indexing
            blocks = Tuple(
                (
                    attn = (
                        q = b.attn.q .- lr .* g_block.attn.q,
                        k = b.attn.k .- lr .* g_block.attn.k,
                        v = b.attn.v .- lr .* g_block.attn.v,
                        o = b.attn.o .- lr .* g_block.attn.o,
                    ),
                    ffn = (
                        w1 = b.ffn.w1 .- lr .* g_block.ffn.w1,
                        w2 = b.ffn.w2 .- lr .* g_block.ffn.w2,
                    ),
                    norm1 = b.norm1 .- lr .* g_block.norm1,
                    norm2 = b.norm2 .- lr .* g_block.norm2,
                )
                for (b, g_block) in zip(model_state[].blocks, g.blocks)
            ),
            norm_final = model_state[].norm_final .- lr .* g.norm_final,
            lm_head = model_state[].lm_head .- lr .* g.lm_head,
            rope_cos = model_state[].rope_cos,
            rope_sin = model_state[].rope_sin,
        )
        if step % 50 == 0
            println("  Step $step: loss = $(round(loss, digits=4))")
        end
    catch e
        println("  Step $step: error - $e")
    end
end
model = model_state[]

println("\nSaving model...")
JLD2.jldsave("itheris_cortex_trained.jld2"; ps=model, config)

println("\nTesting generation...")
for prompt in ["System", "Action:", "JSON"]
    tokens = encode_tokens(prompt)
    x = reshape(Int.(tokens), length(tokens), 1)
    try
        logits = SuperNano.forward(x, model, config)
        probs = NNlib.softmax(logits, dims=1)
        next_token = argmax(probs[:, end, 1])
        output = BPETokenizer.decode(tokenizer, [next_token])
        println("  \"$prompt\" -> \"$output\"")
    catch e
        println("  \"$prompt\" -> Error: $e")
    end
end

println("\nDone. Model saved to: itheris_cortex_trained.jld2")
