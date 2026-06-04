#!/usr/bin/env julia

# Full Training Script for SuperNano
# Trains the model on the Itheris corpus

println("="^70)
println("SuperNano Full Training")
println("="^70)

# Check dependencies
println("\n[1/6] Checking dependencies...")
try
    using NNlib, Zygote, Optimisers, StatsBase, JSON
    println("  ✓ All required packages available")
catch e
    println("  ✗ Missing packages. Please install:")
    println("    using Pkg; Pkg.add([\"NNlib\", \"Zygote\", \"Optimisers\", \"StatsBase\", \"JSON\"])")
    println("\nError: $e")
    exit(1)
end

# Include modules
println("\n[2/6] Loading modules...")
include("SuperNano.jl")
using .SuperNano
include("tokenizer/bpe_fixed.jl")
using .BPETokenizer
include("training/pipeline.jl")
using .TrainingPipeline
println("  ✓ Modules loaded")

# Hardware detection and config
println("\n[3/6] Configuring model...")
hw = detect_hardware()
println("  Hardware: $hw")

# Use medium config for faster training
config = TrainingPipeline.TrainingConfig(
    vocab_size = 32000,
    max_seq_len = 512,      # Reduced for faster training
    embed_dim = 256,        # Medium size
    num_heads = 8,
    num_layers = 6,
    ff_mult = 4,
    
    # Training
    batch_size = 2,         # Small for memory
    learning_rate = 0.0003,
    weight_decay = 0.1,
    num_epochs = 1,         # Start with 1 epoch
    warmup_steps = 100,
    max_steps = 1000,       # Limit steps for demo
    eval_every = 100,
    save_every = 500,
    
    # Data paths
    train_data_path = "training_data/train.txt",
    eval_data_path = "training_data/eval.txt",
    output_dir = "checkpoints",
    log_dir = "logs"
)

println("  Config: $config")

# Load tokenizer
println("\n[4/6] Loading/creating tokenizer...")
tokenizer_path = "tokenizer.json"
if isfile(tokenizer_path)
    tokenizer = BPETokenizer.load_tokenizer(tokenizer_path)
    println("  ✓ Loaded existing tokenizer ($(length(tokenizer.vocab)) tokens)")
else
    println("  Training new tokenizer from corpus...")
    corpus_text = read(config.train_data_path, String)
    docs = String.(split(corpus_text, "===DOCUMENT_BOUNDARY===")[1:min(50, end)])
    tokenizer = BPETokenizer.train_bpe(docs, 8000)  # 8K vocab for speed
    BPETokenizer.save_tokenizer(tokenizer, tokenizer_path)
    println("  ✓ Created tokenizer ($(length(tokenizer.vocab)) tokens)")
end

# Create data loaders
println("\n[5/6] Loading training data...")
train_texts = String[]
eval_texts = String[]

if isfile(config.train_data_path)
    content = read(config.train_data_path, String)
    docs = String.(strip.(split(content, "===DOCUMENT_BOUNDARY===")))
    append!(train_texts, docs)
    println("  ✓ Loaded $(length(docs)) training documents")
end

if isfile(config.eval_data_path)
    content = read(config.eval_data_path, String)
    docs = String.(strip.(split(content, "===DOCUMENT_BOUNDARY===")))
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
println("\n[6/6] Initializing model...")
using Random
rng = MersenneTwister(42)

# Create config for SuperNano init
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
println("  ✓ Model initialized: $(round(param_count/1e6, digits=1))M parameters")
println("  ✓ Layers: $(length(model.blocks))")
println("  ✓ Embedding dim: $(sn_config.embed_dim)")

# Start training
println("\n" * "="^70)
println("Starting Training")
println("="^70)

# Create data channels
train_batches = TrainingPipeline.create_dataloader(train_dataset, config.batch_size, true)
eval_batches = TrainingPipeline.create_dataloader(eval_dataset, config.batch_size, false)

# Train
trained_model = TrainingPipeline.train_base_model(config, model, train_batches, eval_batches)

println("\n" * "="^70)
println("Training Complete!")
println("="^70)

# Test generation
println("\nTesting generation...")
test_prompt = "The Itheris system"
generated = SuperNano.generate(trained_model, sn_config, test_prompt;
                               max_tokens=50, temperature=0.8f0, tokenizer=tokenizer)
println("  Prompt: $test_prompt")
println("  Generated: $generated")

println("\n✓ Training complete. Model saved to $(config.output_dir)/")
