# Frozen-Weight Ingestion Utility for SuperNano
# Maps pre-trained embedding weights into the LM head for bias initialization

module FrozenWeightBridge

using JSON, LinearAlgebra

export extract_and_map_weights, load_frozen_weights

"""
    extract_and_map_weights(source_path::String, target_config)

Extract frozen weights from a JSON/GGUF source and map to SuperNano params.
Supports sources with:
- entity_embeddings: Matrix of entity vectors
- token_embeddings: Optional embedding matrix  
- lm_head_weights: Optional output projection
"""
function load_frozen_weights(source_path::String)
    if !isfile(source_path)
        error("Source file not found: $source_path")
    end
    
    data = JSON.parsefile(source_path)
    
    # Extract available weight matrices
    entity_embeddings = get(data, "entity_embeddings", nothing)
    token_embeddings = get(data, "token_embeddings", nothing)
    lm_head_weights = get(data, "lm_head", nothing)
    
    return Dict(
        "entities" => entity_embeddings,
        "embeddings" => token_embeddings,
        "lm_head" => lm_head_weights,
    )
end

"""
    map_to_lm_head_bias(frozen_weights::Dict, embed_dim::Int, vocab_size::Int)

Create an LM head bias matrix from frozen weights using PCA projection
to match target dimensions.
"""
function map_to_lm_head_bias(frozen_weights::Dict, embed_dim::Int, vocab_size::Int)
    entities = frozen_weights["entities"]
    embeddings = frozen_weights["embeddings"]
    
    if entities === nothing && embeddings === nothing
        return zeros(Float32, vocab_size, embed_dim)
    end
    
    # Use entity embeddings as primary source
    if entities !== nothing
        entity_matrix = reduce(hcat, [Float32.(e) for e in entities])  # (source_dim, n_entities)
        
        # If source_dim > target embed_dim, use PCA to project down
        source_dim = size(entity_matrix, 1)
        
        if source_dim > embed_dim
            # Simple average pooling projection
            stride = source_dim ÷ embed_dim
            projected = zeros(Float32, embed_dim)
            for i in 1:embed_dim
                start_idx = (i-1) * stride + 1
                end_idx = min(i * stride, source_dim)
                projected[i] = mean(entity_matrix[start_idx:end_idx, :])
            end
        else
            # Just take first embed_dim elements
            projected = mean(entity_matrix[1:min(source_dim, embed_dim), :], dims=2)[:]
        end
        
        # Broadcast to vocab_size
        bias_matrix = repeat(projected, 1, vocab_size)'
        return bias_matrix
    end
    
    # Fallback: use token embeddings mean
    if embeddings !== nothing
        emb_matrix = Float32.(embeddings)  # Assume (source_vocab, source_dim)
        mean_vec = mean(emb_matrix, dims=1)[:]  # Average across vocab
        projected = mean_vec[1:min(length(mean_vec), embed_dim)]
        padded = vcat(projected, zeros(Float32, embed_dim - length(projected)))
        bias_matrix = repeat(padded, 1, vocab_size)'
        return bias_matrix
    end
    
    return zeros(Float32, vocab_size, embed_dim)
end

end # module