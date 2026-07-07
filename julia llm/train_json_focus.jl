#!/usr/bin/env julia
println("Training SuperNano for JSON output...")

using Random, Statistics, LinearAlgebra, JLD2
using Zygote
using NNlib

include("SuperNano/SuperNano.jl")
using .SuperNano
include("SuperNano/tokenizer/bpe.jl")
using .BPETokenizer

tokenizer = BPETokenizer.load_tokenizer("SuperNano/tokenizer.json")

config = SuperNano.SuperNanoConfig(
    vocab_size = length(tokenizer.vocab),
    max_seq_len = 64,
    embed_dim = 128,
    num_heads = 4,
    num_kv_heads = 2,
    num_layers = 4,
    ff_mult = 4,
    use_rope = false,
    use_swiglu = false,
    use_rmsnorm = true,
    use_gqa = true
)

rng = MersenneTwister(42)
model = init_params(rng, config)
println("Model: $(round(count_params(config)/1e3, digits=1))K parameters")

train_file = "training_data/train.txt"
train_texts = String[]
if isfile(train_file)
    corpus = read(train_file, String)
    for line in split(corpus, '\n')
        line = strip(line)
        if startswith(line, "{") || startswith(line, "[") ||
           startswith(line, "System") || startswith(line, "Action:") ||
           startswith(line, "User:") || occursin("status", line) ||
           occursin("error", line) || occursin("action", line)
            push!(train_texts, line)
        end
    end
    println("Loaded $(length(train_texts)) structured examples from corpus")
else
    train_texts = ["{status: ok}", "{status: error}", "{action: log}"]
    println("Using fallback training data (corpus not found)")
end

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
    return loss / 10
end

println("Training...")
model_state = Ref(model)
for step in 1:500
    text = rand(train_texts)
    tokens = encode_tokens(text)
    x = reshape(Int.(tokens[1:end-1]), length(tokens)-1, 1)
    y_val = reshape(Int.(tokens[2:end]), length(tokens)-1, 1)

    loss, grads = Zygote.withgradient(m -> loss_fn(m, x, y_val), model_state[])
    g = grads[1]
    lr = 0.01f0

    model_state[] = (
        embed = model_state[].embed,
        blocks = Tuple(
            (attn = (q = b.attn.q .- lr .* g_block.attn.q,
                     k = b.attn.k .- lr .* g_block.attn.k,
                     v = b.attn.v .- lr .* g_block.attn.v,
                     o = b.attn.o .- lr .* g_block.attn.o),
             ffn = (w1 = b.ffn.w1 .- lr .* g_block.ffn.w1,
                    w2 = b.ffn.w2 .- lr .* g_block.ffn.w2),
             norm1 = b.norm1 .- lr .* g_block.norm1,
             norm2 = b.norm2 .- lr .* g_block.norm2)
            for (b, g_block) in zip(model_state[].blocks, g.blocks)
        ),
        norm_final = model_state[].norm_final .- lr .* g.norm_final,
        lm_head = model_state[].lm_head .- lr .* g.lm_head,
        rope_cos = model_state[].rope_cos,
        rope_sin = model_state[].rope_sin,
    )

    if step % 100 == 0
        println("  Step $step: loss = $(round(loss, digits=4))")
    end
end

model = model_state[]

JLD2.save("itheris_cortex.jld2", Dict("ps" => model, "config" => config))
println("Model saved to itheris_cortex.jld2")