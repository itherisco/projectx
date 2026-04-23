# train.jl — NanoLLM Training Engine with Zygote (Memory-Optimized)
# Usage:
#   julia train.jl path/to/corpus.txt

include("NanoLLM.jl")
using .NanoLLM
using JLD2, Random, Printf, Zygote

function build_vocab(text::String)
    chars     = sort(unique(collect(text)))
    char2id   = Dict(c => Int(c) for c in chars)
    id2char   = Dict(Int(c) => c for c in chars)
    vocab_size = 256
    return vocab_size, char2id, id2char
end

encode(text::String, char2id::Dict) = [get(char2id, c, 0) for c in text]
decode(ids, id2char::Dict)          = join(get(id2char, id, '?') for id in ids if haskey(id2char, id))

function generate(prompt::String, ps, config::LLMConfig, char2id, id2char; max_new_tokens=50)
    tokens = encode(prompt, char2id)
    for _ in 1:max_new_tokens
        ctx    = tokens[max(1, end - config.max_seq_len + 1):end]
        xb     = reshape(Int32.(ctx), :, 1)
        logits = forward(xb, ps, config)
        last_l = logits[:, end, 1]
        next_id = argmax(last_l)
        push!(tokens, next_id)
    end
    return decode(tokens[length(encode(prompt, char2id)) + 1:end], id2char)
end

if abspath(PROGRAM_FILE) == @__FILE__
    corpus_path = length(ARGS) > 0 ? ARGS[1] : "/tmp/train_corpus.txt"
    
    if !isfile(corpus_path)
        println("Corpus not found: $corpus_path")
        exit(1)
    end
    
    println("Loading corpus: $corpus_path")
    text = read(corpus_path, String)
    
    # Use tiny text
    text = text[1:min(1000, length(text))]
    println("Using $(length(text)) chars for training")
    
    vocab_size, char2id, id2char = build_vocab(text)
    tokens = encode(text, char2id)
    println("Tokens: $(length(tokens)) | Vocab: $vocab_size")
    
    # Tiny model config
    config = LLMConfig(
        vocab_size  = vocab_size,
        max_seq_len = 8,
        embed_dim   = 16,
        num_heads   = 2,
        num_layers  = 1,
    )
    
    rng = Random.MersenneTwister(42)
    ps = init_params(rng, config)
    n_params = count_params(ps)
    println("Parameters: $n_params (~$(round(n_params*4/1024^2, digits=2)) MB)")
    
    # Create single batch
    seq_len = 8
    batch_size = 2
    
    x_batch = Matrix{Int32}(undef, seq_len, batch_size)
    y_batch = Matrix{Int32}(undef, seq_len, batch_size)
    
    x_batch[:, 1] .= Int32.(tokens[1:seq_len])
    y_batch[:, 1] .= Int32.(tokens[2:seq_len+1])
    x_batch[:, 2] .= Int32.(tokens[seq_len+1:2*seq_len])
    y_batch[:, 2] .= Int32.(tokens[seq_len+2:2*seq_len+1])
    
    # Test forward pass
    println("\n=== Testing forward pass ===")
    logits = forward(x_batch, ps, config)
    loss = cross_entropy_loss(logits, y_batch)
    println("Initial loss: $loss")
    
    # Training loop with single batch
    println("\n=== Training (single batch) ===")
    
    # Precompile
    println("Precompiling...")
    loss_fn(p) = cross_entropy_loss(forward(x_batch, p, config), y_batch)
    Zygote.gradient(loss_fn, ps)
    println("Compiled!")
    
    lr = 0.01f0
    for i in 1:50
        loss_fn(p) = cross_entropy_loss(forward(x_batch, p, config), y_batch)
        grads = Zygote.gradient(loss_fn, ps)[1]
        
        # Simple gradient descent
        for field in fieldnames(typeof(ps))
            p = getfield(ps, field)
            g = getfield(grads, field)
            if p isa AbstractArray && g isa AbstractArray
                p_new = p - lr * g
                ps = setfield(ps, field, p_new)
            end
        end
        
        if i % 10 == 0
            current_loss = loss_fn(ps)
            @printf("  batch=%d loss=%.4f\n", i, current_loss)
        end
    end
    
    final_loss = loss_fn(ps)
    println("\nFinal loss: $final_loss")
    
    save_path = "itheris_cortex.jld2"
    @save save_path ps config char2id id2char
    println("\nWeights saved → $save_path")
    
    println("\n── Sample generation (trained) ──")
    out = generate("The", ps, config, char2id, id2char; max_new_tokens=50)
    println(out)
end
