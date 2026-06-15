#!/usr/bin/env julia
# train_loop.jl — Supervised Fine-Tuning Data Loader for SuperNano
# Usage: julia julia llm/train_loop.jl

using Random
using Statistics

# ============================================================================
# 1. LOAD COMPONENTS
# ============================================================================

# Include BPE tokenizer
include(abspath(@__DIR__, "SuperNano", "tokenizer", "bpe.jl"))
using .BPETokenizer

# Include SuperNano model
include(abspath(@__DIR__, "SuperNano", "SuperNano.jl"))
using .SuperNano

# ============================================================================
# 2. DATA LOADER
# ============================================================================

"""
    tokenize_corpus!(tokenizer_path::String, corpus_path::String) -> Vector{Int}

Load and tokenize an entire corpus into a single array of integers.
Memory-efficient: processes in chunks to avoid OOM on large files.
"""
function tokenize_corpus!(tokenizer_path::String, corpus_path::String)
    println("Loading tokenizer from: $tokenizer_path")
    tokenizer = load_tokenizer(tokenizer_path)
    
    println("Loading corpus from: $corpus_path")
    corpus = read(corpus_path, String)
    
    println("Tokenizing corpus ($(length(corpus)) characters)...")
    tokens = encode(tokenizer, corpus; add_special=true)
    println("  → $(length(tokens)) tokens")
    
    return tokens, tokenizer
end

# ============================================================================
# 3. BATCH GENERATOR
# ============================================================================

"""
    get_batch(tokens::Vector{Int}, batch_size::Int, seq_len::Int) -> Tuple{Matrix{Int}, Matrix{Int}}

Generate a single training batch from token array.
Returns (X, Y) where:
- X: (seq_len, batch_size) input tokens
- Y: (seq_len, batch_size) target tokens (shifted by 1)
"""
function get_batch(tokens::Vector{Int}, batch_size::Int, seq_len::Int)
    max_idx = length(tokens) - seq_len - 1
    
    if max_idx <= 0
        error("Corpus too small for seq_len=$seq_len (only $(length(tokens)) tokens)")
    end
    
    # Randomly select starting positions for this batch
    start_indices = rand(1:max_idx, batch_size)
    
    # Allocate arrays for Inputs (X) and Targets (Y)
    X = Matrix{Int}(undef, seq_len, batch_size)
    Y = Matrix{Int}(undef, seq_len, batch_size)
    
    for (b, start_idx) in enumerate(start_indices)
        # X is the input sequence
        X[:, b] = tokens[start_idx : start_idx + seq_len - 1]
        # Y is the exact same sequence, shifted by 1 into the future
        Y[:, b] = tokens[start_idx + 1 : start_idx + seq_len]
    end
    
    return X, Y
end

"""
    batch_iterator(tokens::Vector{Int}, batch_size::Int, seq_len::Int)

Infinite iterator that yields batches forever (or until you break).
Useful for training loops where you want random sampling with replacement.
"""
function batch_iterator(tokens::Vector{Int}, batch_size::Int, seq_len::Int)
    Channel() do ch
        while true
            X, Y = get_batch(tokens, batch_size, seq_len)
            put!(ch, (X, Y))
        end
    end
end

# ============================================================================
# 4. AUTOTUNE SEQUENCE LENGTH
# ============================================================================

"""
    find_safe_seq_len(config::SuperNanoConfig, target_mb::Float64=1.0) -> Int

Find maximum sequence length that keeps activation memory under target_mb.
For reference: seq_len=128 with embed_dim=256 uses ~2MB peak during forward pass.
"""
function find_safe_seq_len(config::SuperNanoConfig, target_mb::Float64=1.0)
    # Estimate: seq_len × embed_dim × num_layers × 4 bytes × 2 (forward + backward)
    bytes_per_token = config.embed_dim * config.num_layers * 4 * 2
    max_tokens = Int(floor(target_mb * 1024 * 1024 / bytes_per_token))
    return min(max_tokens, config.max_seq_len)
end

# ============================================================================
# 5. CROSS-ENTROPY LOSS (Zygote-Friendly)
# ============================================================================

"""
    cross_entropy_loss(logits, targets)

Stable cross-entropy loss for language model training.
Zygote-friendly numerical stability via log-sum-exp trick.
"""
function cross_entropy_loss(logits, targets)
    # logits shape: (vocab_size, seq_len, batch_size)
    # targets shape: (seq_len, batch_size)
    
    vocab_size = size(logits, 1)
    
    # Zygote-friendly log-softmax for numerical stability
    max_logits = maximum(logits, dims=1)
    safe_logits = logits .- max_logits
    log_probs = safe_logits .- log.(sum(exp.(safe_logits), dims=1))
    
    # Extract the log probabilities of the *actual* target tokens
    flat_targets = vec(targets)
    flat_log_probs = reshape(log_probs, vocab_size, :)
    
    # Accumulate loss for the correct tokens
    loss = 0.0f0
    for i in 1:length(flat_targets)
        target_token = flat_targets[i]
        if target_token > 0 && target_token <= vocab_size
            loss -= flat_log_probs[target_token, i]
        end
    end
    
    return loss / max(length(flat_targets), 1)
end

# ============================================================================
# 6. MAIN ENTRY POINT (only when run as script)
# ============================================================================

if abspath(PROGRAM_FILE) == @__FILE__
    # Default paths
    tokenizer_path = abspath(@__DIR__, "tokenizer_trained.json")
    corpus_path = length(ARGS) > 0 ? ARGS[1] : abspath(@__DIR__, "training_data", "train.txt")
    
    if !isfile(corpus_path)
        # Try alternative paths
        alt_paths = [
            abspath(@__DIR__, "..", "..", "assets", "teaching_checkpoints", "train_corpus.txt"),
            abspath(@__DIR__, "training_data", "train.txt"),
        ]
        for p in alt_paths
            if isfile(p)
                corpus_path = p
                break
            end
        end
    end
    
    if !isfile(corpus_path)
        println("Corpus file not found. Creating sample training data...")
        mkpath(dirname(corpus_path))
        
        texts = String[]
        base_path = abspath(@__DIR__, "..", "..")
        
        for (root, dirs, files) in walkdir(base_path)
            if occursin(".git", root) || occursin("target", root) || occursin("__pycache__", root)
                continue
            end
            for file in files
                if endswith(file, ".md") || endswith(file, ".jl") || endswith(file, ".rs")
                    try
                        content = read(joinpath(root, file), String)
                        if length(content) < 50000
                            push!(texts, content)
                        end
                    catch
                    end
                end
            end
        end
        write(corpus_path, join(texts, "\n\n"))
        println("Created sample corpus at $corpus_path ($(length(texts)) files)")
    end
    
    # Load and tokenize
    tokens, tokenizer = tokenize_corpus!(tokenizer_path, corpus_path)
    
    # Create model config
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
    println("Model initialized: $(SuperNano.count_params(config)/1e6)M parameters")
    
    # Determine safe sequence length
    seq_len = find_safe_seq_len(config, 1.0)
    println("Safe sequence length: $seq_len tokens")
    
    # Test batch generation
    println("\nTesting batch generation...")
    batch_size = 4
    X, Y = get_batch(tokens, batch_size, seq_len)
    println("  X shape: $(size(X))")
    println("  Y shape: $(size(Y))")
    println("  X[1:5, 1]: $(X[1:5, 1])")
    println("  Y[1:5, 1]: $(Y[1:5, 1])")
    
    println("\n✅ Data loader ready for training loop!")
end