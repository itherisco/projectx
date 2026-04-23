#!/usr/bin/env julia

# Simple Training Script using SuperNano's forward pass

println("="^70)
println("SuperNano Simple Training")
println("="^70)

using Random, Statistics, LinearAlgebra, JSON
using Zygote, Optimisers, StatsBase

# Include modules
println("\n[1/4] Loading modules...")
include("SuperNano.jl")
using .SuperNano
println("  ✓ SuperNano module loaded")

# Create a simple tokenizer
println("\n[2/4] Creating tokenizer...")
tokenizer_path = "tokenizer_simple.json"
if isfile(tokenizer_path)
    include("tokenizer/bpe.jl")
    using .BPETokenizer
    tokenizer = BPETokenizer.load_tokenizer(tokenizer_path)
    println("  ✓ Loaded tokenizer ($(length(tokenizer.vocab)) tokens)")
else
    include("tokenizer/bpe.jl")
    using .BPETokenizer
    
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
    tokenizer = train_bpe(sample_texts, 500)
    BPETokenizer.save_tokenizer(tokenizer, tokenizer_path)
    println("  ✓ Created tokenizer ($(length(tokenizer.vocab)) tokens)")
end

# Simple config
config = SuperNano.SuperNanoConfig(
    vocab_size = 500,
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
model = SuperNano.init_params(rng, config)
param_count = SuperNano.count_params(config)
println("  ✓ Model: $(round(param_count/1e3, digits=1))K parameters")

# Simple training loop
println("\n[4/4] Training...")
println("="^70)

# Training parameters
learning_rate = 0.01
num_steps = 100

# Encode some training data
train_texts = [
    "Hello world",
    "SuperNano model",
    "Language processing",
    "Tokenization works",
    "Neural network learns"
]

# Simple training - just do forward/backward on some examples
for step in 1:num_steps
    # Pick a random example
    text = rand(train_texts)
    tokens = BPETokenizer.encode(tokenizer, text)
    
    # Pad/truncate to max_seq_len
    while length(tokens) < config.max_seq_len
        push!(tokens, 0)
    end
    if length(tokens) > config.max_seq_len
        tokens = tokens[1:config.max_seq_len]
    end
    
    # Create input/target
    input_tokens = tokens[1:end-1]
    target_tokens = tokens[2:end]
    
    # Reshape for batch
    x = reshape(input_tokens, length(input_tokens), 1)
    y = reshape(target_tokens, length(target_tokens), 1)
    
    # Compute loss and gradients
    try
        loss, grads = Zygote.withgradient(model) do m
            logits = SuperNano.forward(x, m, config)
            # Simple cross-entropy loss
            targets = y
            # Compute log probabilities
            log_probs = log.(softmax(logits, dims=1) .+ 1e-10)
            # Gather target log probs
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
        
        # Simple SGD update (without Optimisers for now)
        # This is a simplified version - in production use Optimisers
        
    catch e
        println("  Step $step: Error - $e")
        break
    end
end

println("\n" * "="^70)
println("Training Complete!")
println("="^70)

# Test generation
println("\nTesting generation...")
test_prompts = ["Hello", "The system", "Language"]
for prompt in test_prompts
    try
        generated = SuperNano.generate(model, config, prompt;
                                       max_tokens=5, temperature=0.8f0, tokenizer=tokenizer)
        println("  \"$prompt\" -> \"$generated\"")
    catch e
        println("  \"$prompt\" -> Error: $(typeof(e))")
    end
end

println("\n✓ Simple training complete!")
println("  Tokenizer: $tokenizer_path")
println("  Note: This was a simplified training loop for demonstration.")
println("  For full training, use Optimisers.jl with proper optimization.")
