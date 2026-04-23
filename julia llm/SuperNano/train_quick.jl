#!/usr/bin/env julia

# Quick Training Script for SuperNano
# Uses smaller corpus for faster iteration

println("="^70)
println("SuperNano Quick Training")
println("="^70)

using Random, Statistics, LinearAlgebra, JSON
using NNlib, Zygote, Optimisers, StatsBase

# Include modules
println("\n[1/5] Loading modules...")
include("SuperNano.jl")
using .SuperNano
include("training/pipeline.jl")
using .TrainingPipeline
println("  ✓ Modules loaded")

# Hardware detection and config
println("\n[2/5] Configuring model...")
hw = detect_hardware()
println("  Hardware: $hw")

# Small config for quick training
config = TrainingPipeline.TrainingConfig(
    vocab_size = 1000,      # Small vocab
    max_seq_len = 64,       # Short sequences
    embed_dim = 64,         # Small embeddings
    num_heads = 4,
    num_layers = 2,         # Fewer layers
    ff_mult = 2,
    
    # Training
    batch_size = 2,
    learning_rate = 0.001,
    weight_decay = 0.01,
    num_epochs = 1,
    warmup_steps = 10,
    max_steps = 50,         # Just 50 steps
    eval_every = 25,
    save_every = 50,
    
    # Data paths
    train_data_path = "training_data/train.txt",
    eval_data_path = "training_data/eval.txt",
    output_dir = "checkpoints_quick",
    log_dir = "logs_quick"
)

println("  Config: embed=$(config.embed_dim), layers=$(config.num_layers), vocab=$(config.vocab_size)")

# Create a simple tokenizer
println("\n[3/5] Creating tokenizer...")
tokenizer_path = "tokenizer_quick.json"
if isfile(tokenizer_path)
    tokenizer = BPETokenizer.load_tokenizer(tokenizer_path)
    println("  ✓ Loaded existing tokenizer ($(length(tokenizer.vocab)) tokens)")
else
    # Create from small sample
    sample_texts = [
        "Hello world this is a test",
        "SuperNano is a language model",
        "The Itheris system provides AI capabilities",
        "Machine learning transforms data into knowledge",
        "Julia is a fast programming language",
        "Neural networks learn patterns from data",
        "Training models requires compute resources",
        "Tokenization splits text into pieces",
        "Attention mechanisms focus on relevant parts",
        "Transformers revolutionized NLP"
    ]
    tokenizer = BPETokenizer.train_bpe(sample_texts, config.vocab_size)
    BPETokenizer.save_tokenizer(tokenizer, tokenizer_path)
    println("  ✓ Created tokenizer ($(length(tokenizer.vocab)) tokens)")
end

# Load small amount of training data
println("\n[4/5] Loading training data...")
train_texts = String[]
eval_texts = String[]

if isfile(config.train_data_path)
    content = read(config.train_data_path, String)
    docs = String.(strip.(split(content, "===DOCUMENT_BOUNDARY===")[1:min(10, end)]))
    append!(train_texts, docs)
    println("  ✓ Loaded $(length(docs)) training documents")
end

if isfile(config.eval_data_path)
    content = read(config.eval_data_path, String)
    docs = String.(strip.(split(content, "===DOCUMENT_BOUNDARY===")[1:min(5, end)]))
    append!(eval_texts, docs)
    println("  ✓ Loaded $(length(docs)) eval documents")
end

# Create datasets
tokenizer_fn = text -> BPETokenizer.encode(tokenizer, text; add_special=false)

train_dataset = TrainingPipeline.TextDataset(
    train_texts,
    tokenizer_fn,
    config.max_seq_len,
    config.vocab_size
)

eval_dataset = TrainingPipeline.TextDataset(
    eval_texts,
    tokenizer_fn,
    config.max_seq_len,
    config.vocab_size
)

println("  ✓ Datasets created")

# Initialize model
println("\n[5/5] Initializing model...")
rng = MersenneTwister(42)

sn_config = SuperNano.SuperNanoConfig(
    vocab_size = config.vocab_size,
    max_seq_len = config.max_seq_len,
    embed_dim = config.embed_dim,
    num_heads = config.num_heads,
    num_kv_heads = 2,
    num_layers = config.num_layers,
    ff_mult = config.ff_mult,
    use_rope = true,
    use_swiglu = true,
    use_rmsnorm = true,
    use_gqa = true
)

model = SuperNano.init_params(rng, sn_config)
param_count = SuperNano.count_params(sn_config)
println("  ✓ Model initialized: $(round(param_count/1e3, digits=1))K parameters")

# Start training
println("\n" * "="^70)
println("Starting Training")
println("="^70)

# Create data channels
train_batches = TrainingPipeline.create_dataloader(train_dataset, config.batch_size, true)
eval_batches = TrainingPipeline.create_dataloader(eval_dataset, config.batch_size, false)

# Train
try
    trained_model = TrainingPipeline.train_base_model(config, model, train_batches, eval_batches)
    
    println("\n" * "="^70)
    println("Training Complete!")
    println("="^70)
    
    # Test generation
    println("\nTesting generation...")
    test_prompts = ["The system", "Hello", "Training"]
    for prompt in test_prompts
        try
            generated = SuperNano.generate(trained_model, sn_config, prompt;
                                           max_tokens=10, temperature=0.8f0, tokenizer=tokenizer)
            println("  \"$prompt\" -> \"$generated\"")
        catch e
            println("  \"$prompt\" -> Error: $e")
        end
    end
    
    println("\n✓ Quick training complete!")
    println("  Model saved to $(config.output_dir)/")
    println("  Tokenizer saved to $tokenizer_path")
    
catch e
    println("\n✗ Training failed: $e")
    println("\nStacktrace:")
    showerror(stdout, e, catch_backtrace())
end
