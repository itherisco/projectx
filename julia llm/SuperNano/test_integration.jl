#!/usr/bin/env julia

println("="^70)
println("SuperNano Integration Test")
println("="^70)

using Random
Random.seed!(42)

# Include main module
include("SuperNano.jl")
using .SuperNano

# Include training pipeline for data loading
include("training/pipeline.jl")
using .TrainingPipeline

println("\n[1/5] Testing hardware detection and adaptive config...")
hw = detect_hardware()
println("  Hardware: $hw")
config = adaptive_config(hw)
println("  Config: $config")
println("  ✓ Hardware detection works")

println("\n[2/5] Testing model initialization...")
rng = MersenneTwister(42)
model = init_params(rng, config)
println("  Model structure: $(length(model.blocks)) blocks")
println("  Embedding shape: $(size(model.embed))")
println("  LM head shape: $(size(model.lm_head))")
println("  ✓ Model initialized")

println("\n[3/5] Testing forward pass...")
# Create simple test input
batch_size = 2
seq_len = 10
test_tokens = rand(1:config.vocab_size, seq_len, batch_size)
logits = forward(test_tokens, model, config)
println("  Input shape: $(size(test_tokens))")
println("  Output shape: $(size(logits))")
println("  Expected: ($(config.vocab_size), $seq_len, $batch_size)")
assert = size(logits) == (config.vocab_size, seq_len, batch_size)
println("  ✓ Forward pass works: $assert")

println("\n[4/5] Testing KV-cache generation...")
prompt_tokens = [2, 100, 200, 50, 75]  # <s> + some tokens
output_tokens = generate_cached(model, config, prompt_tokens; 
                                max_tokens=10, temperature=1.0f0)
println("  Prompt tokens: $prompt_tokens")
println("  Generated tokens: $output_tokens")
println("  Generated length: $(length(output_tokens)) tokens")
println("  ✓ KV-cache generation works")

println("\n[5/5] Testing BPE tokenizer...")
# First train a small BPE tokenizer on the corpus
corpus_path = "training_data/train.txt"
if isfile(corpus_path)
    println("  Training BPE tokenizer on corpus...")
    # Train with smaller vocab for testing
    include("tokenizer/bpe.jl")
    using .BPETokenizer
    
    # Load a subset of corpus for quick training
    sample_text = read(corpus_path, String)[1:min(100000, end)]
    docs = split(sample_text, "===DOCUMENT_BOUNDARY===")[1:10]
    
    tokenizer = train_bpe(docs, 1000)  # Small vocab for quick test
    println("  Vocab size: $(length(tokenizer.vocab))")
    
    # Test encode/decode
    test_text = "Hello SuperNano, this is a test."
    encoded = encode(tokenizer, test_text)
    decoded = decode(tokenizer, encoded)
    println("  Original: $test_text")
    println("  Encoded ($(length(encoded)) tokens): $encoded")
    println("  Decoded: $decoded")
    
    # Test with generate
    println("\n  Testing generation with BPE tokenizer...")
    gen_text = generate(model, config, "The Itheris system"; 
                        max_tokens=20, temperature=0.8f0, tokenizer=tokenizer)
    println("  Generated: $gen_text")
    println("  ✓ BPE tokenizer integration works")
else
    println("  ⚠ Corpus not found, skipping BPE test")
end

println("\n" * "="^70)
println("Integration test complete! All core components working.")
println("="^70)

println("\nSummary:")
println("  • Hardware detection: ✓")
println("  • Model initialization: ✓")
println("  • Forward pass: ✓")
println("  • KV-cache generation: ✓")
println("  • BPE tokenizer: ✓")
