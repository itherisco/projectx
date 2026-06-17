# Standalone test for SuperNano with NLP bias
using Random
using Statistics
using JSON

# Load SuperNano
include("julia llm/SuperNano/SuperNano.jl")
using .SuperNano

# Test initialization
println("Initializing SuperNano...")
config = SuperNano.SuperNanoConfig(
    vocab_size = 32000,
    embed_dim = 256,
    num_layers = 6,
    num_heads = 8,
)

rng = Random.MersenneTwister(42)
params = SuperNano.init_params(rng, config)
println("Initial lm_head range: $(extrema(params.lm_head))")

# Load and apply NLP bias
nlp_data = JSON.parsefile("assets/models/itheris_nlp_trained.json")
entity_embeddings = get(nlp_data, "entity_embeddings", [])
vocab_size = config.vocab_size
embed_dim = config.embed_dim
entity_dim = length(entity_embeddings[1])

bias_vec = zeros(Float32, embed_dim)
entity_matrix = reduce(hcat, [Float32.(e) for e in entity_embeddings])
entity_mean = vec(mean(entity_matrix, dims=2))

for i in 1:min(entity_dim, embed_dim)
    bias_vec[i] = entity_mean[i] * 0.15f0
end
for i in entity_dim+1:embed_dim
    src_idx = i - entity_dim
    if src_idx <= entity_dim
        bias_vec[i] = -entity_mean[src_idx] * 0.15f0
    end
end

bias_matrix = repeat(bias_vec, 1, vocab_size)'
params = (
    embed = params.embed,
    blocks = params.blocks,
    norm_final = params.norm_final,
    lm_head = params.lm_head .+ bias_matrix,
    rope_cos = params.rope_cos,
    rope_sin = params.rope_sin,
)

println("Biased lm_head range: $(extrema(params.lm_head))")

# Test generation (will be garbage but at least check it runs)
println("\nTesting inference with biased weights...")
try
    result = SuperNano.generate(params, config, "Hello world"; max_tokens=5, temperature=0.5f0)
    println("Generated: $result")
catch e
    println("Generation error: $e")
end

println("✅ Test complete")