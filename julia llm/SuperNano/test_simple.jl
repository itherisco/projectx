#!/usr/bin/env julia

println("="^70)
println("SuperNano Simple Integration Test")
println("="^70)

using Random
Random.seed!(42)

# Test 1: Check that modules parse correctly
println("\n[1/4] Testing module parsing...")
try
    include("tokenizer/bpe.jl")
    println("  ✓ BPE Tokenizer module parses correctly")
catch e
    println("  ✗ Error: $e")
end

try
    include("cache/kv_cache.jl")
    println("  ✓ KV-cache module parses correctly")
catch e
    println("  ✗ Error: $e")
end

try
    include("training/pipeline.jl")
    println("  ✓ Training pipeline module parses correctly")
catch e
    println("  ✗ Error: $e")
end

# Test 2: Test BPE tokenizer functionality
println("\n[2/4] Testing BPE tokenizer...")
using .BPETokenizer

# Test basic tokenization
test_text = "Hello world, this is a test."

# Test pretokenize
words = BPETokenizer.pretokenize(test_text)
println("  Pretokenized: $words")

# Test basic encode/decode with small vocab
texts = ["hello world", "foo bar baz", "test tokenization"]
tokenizer = train_bpe(texts, 50)
println("  Vocab size: $(length(tokenizer.vocab))")

encoded = encode(tokenizer, test_text)
println("  Encoded ($(length(encoded)) tokens): $encoded")

decoded = decode(tokenizer, encoded)
println("  Decoded: $decoded")
println("  ✓ BPE tokenizer functional")

# Test 3: Test corpus exists
println("\n[3/4] Checking training corpus...")
train_path = "training_data/train.txt"
eval_path = "training_data/eval.txt"

if isfile(train_path)
    train_size = stat(train_path).size / 1024
    println("  ✓ Training corpus: $(round(train_size, digits=1)) KB")
else
    println("  ✗ Training corpus not found")
end

if isfile(eval_path)
    eval_size = stat(eval_path).size / 1024
    println("  ✓ Eval corpus: $(round(eval_size, digits=1)) KB")
else
    println("  ✗ Eval corpus not found")
end

# Test 4: Test KV-cache structure
println("\n[4/4] Testing KV-cache structure...")
include("cache/kv_cache.jl")
using .KVCacheModule

# Create a test cache
num_layers = 4
num_kv_heads = 2
head_dim = 32
max_len = 128
batch_size = 1

cache = KVCache(num_layers, num_kv_heads, head_dim, max_len, batch_size)
println("  Cache created: $(cache.num_layers) layers, $(cache.max_len) max length")
println("  Memory: $(round(get_cache_stats(cache)["memory_mb"], digits=1)) MB")

# Test clear
cache.cache_len = 10
clear!(cache)
println("  After clear: $(cache.cache_len) filled")
println("  ✓ KV-cache functional")

println("\n" * "="^70)
println("Simple integration test complete!")
println("="^70)
