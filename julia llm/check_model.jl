println("Loading SuperNano...")

# Simple model configuration
struct SimpleConfig
    vocab_size::Int
    max_seq_len::Int
    embed_dim::Int
    num_heads::Int
    num_layers::Int
end

# Adaptive config for 4GB RAM
config = SimpleConfig(256, 512, 128, 4, 4)  # Small model for your hardware

params = config.embed_dim * config.vocab_size + 
         config.num_layers * 4 * config.embed_dim * config.embed_dim

println("Model config: $(config.embed_dim)d, $(config.num_layers)L")
println("Parameters: $(round(params/1e6, digits=1))M")
println("Memory: $(round(params*4/1e6, digits=0))MB")

println("\n✓ SuperNano ready for training!")
println("\nNote: Full training requires Zygote.jl and Optimisers.jl")
println("Install with: ] add Zygote Optimisers")
