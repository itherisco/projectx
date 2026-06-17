# Frozen-Weight Ingestion Script for SuperNano
# Extracts weights from quantized models and maps to SuperNano parameter structure
#
# Usage: julia frozen_weight_extractor.jl <model_path> <output_path>
# Supports: GGUF files, JSON weight dumps, or HuggingFace safetensors

using JSON
using LinearAlgebra

"""
    extract_gguf_embedding(gguf_path::String, target_vocab::Int, target_dim::Int)
    
Extract embedding weights from GGUF file and project to target dimensions.
"""
function extract_gguf_embedding(gguf_path::String, target_vocab::Int, target_dim::Int)
    # GGUF parsing requires ggml or custom loader
    # For now, expect a JSON-extracted weight file
    if !isfile(gguf_path)
        error("Model file not found: $gguf_path")
    end
    
    if endswith(gguf_path, ".json")
        return extract_json_weights(gguf_path, target_vocab, target_dim)
    end
    
    error("Unsupported format. Use GGUF-extracted JSON or safetensors-extracted JSON")
end

"""
    extract_json_weights(json_path::String, target_vocab::Int, target_dim::Int)
    
Extract and map weights from JSON format.
Expected format: {"embed_tokens.weight": [[...], ...], "lm_head.weight": [[...], ...]}
"""
function extract_json_weights(json_path::String, target_vocab::Int, target_dim::Int)
    data = JSON.parsefile(json_path)
    
    # Extract embedding matrix
    if haskey(data, "embed_tokens.weight")
        emb_data = data["embed_tokens.weight"]
        source_dim = length(emb_data[1])
        source_vocab = length(emb_data)
        
        # Create projected embedding matrix
        embed_matrix = _project_matrix(emb_data, target_vocab, target_dim, source_vocab, source_dim)
        return embed_matrix
    end
    
    if haskey(data, "tok_embeddings.weight")
        emb_data = data["tok_embeddings.weight"]
        return _project_matrix(emb_data, target_vocab, target_dim, length(emb_data), length(emb_data[1]))
    end
    
    error("No embedding found in JSON. Expected 'embed_tokens.weight' or 'tok_embeddings.weight'")
end

"""
    _project_matrix(data::Vector, target_vocab::Int, target_dim::Int, source_vocab::Int, source_dim::Int)
    
Project source weight matrix to target dimensions using PCA-like projection.
"""
function _project_matrix(data::Vector, target_vocab::Int, target_dim::Int, source_vocab::Int, source_dim::Int)
    # Build source matrix
    source_matrix = reduce(hcat, [Float32.(row) for row in data])  # (source_dim, source_vocab)
    
    # PCA projection to reduce dimension
    if target_dim < source_dim
        # Use SVD-based projection (simplified: mean pooling of principal components)
        U = source_matrix  # (source_dim, source_vocab)
        projected = zeros(Float32, target_dim, source_vocab)
        
        stride = source_dim ÷ target_dim
        for i in 1:target_dim
            start_idx = (i-1) * stride + 1
            end_idx = min(i * stride, source_dim)
            projected[i, :] = mean(U[start_idx:end_idx, :], dims=1)'
        end
        return projected
    else
        # Pad with zeros
        padded = vcat(source_matrix, zeros(Float32, target_dim - source_dim, source_vocab))
        return padded
    end
end

"""
    create_supernano_weights(embed_matrix::Matrix{Float32}, config_json::String, output_path::String)
    
Create SuperNano parameter file from extracted weights.
"""
function create_supernano_weights(embed_matrix::Matrix{Float32}, config_json::String, output_path::String)
    # Load model config
    config_data = JSON.parsefile(config_json)
    
    # Extract config values
    vocab_size = get(config_data, "vocab_size", 32000)
    embed_dim = get(config_data, "hidden_size", 256)
    num_layers = get(config_data, "num_hidden_layers", 6)
    num_heads = get(config_data, "num_attention_heads", 8)
    
    # Project embedding to target vocab size if needed
    if size(embed_matrix, 2) < vocab_size
        # Pad with random weights
        padding = rand(Float32, embed_dim, vocab_size - size(embed_matrix, 2)) .* 0.02f0
        embed_matrix = hcat(embed_matrix, padding)
    end
    
    # Save as JSON-compatible structure
    weights = Dict(
        "embed" => embed_matrix[:, 1:vocab_size],
        "config" => Dict(
            "vocab_size" => vocab_size,
            "embed_dim" => embed_dim,
            "num_layers" => num_layers,
            "num_heads" => num_heads,
        )
    )
    
    open(output_path, "w") do io
        JSON.print(io, weights)
    end
    
    println("✅ Saved projected weights to $output_path")
    return weights
end

# =============================================================================
# Main entry point
# =============================================================================

function main(args)
    if length(args) < 2
        println("Usage: julia frozen_weight_extractor.jl <model_weights.json> <output_path>")
        println("  Extracts and projects weights to SuperNano format")
        return
    end
    
    input_path = args[1]
    output_path = args[2]
    config_path = get(args, 3, joinpath(dirname(input_path), "config.json"))
    
    # Default SuperNano config
    default_config = Dict(
        "vocab_size" => 32000,
        "hidden_size" => 256,
        "num_hidden_layers" => 6,
        "num_attention_heads" => 8,
    )
    
    # Extract weights
    try
        embed_matrix = extract_json_weights(input_path, 32000, 256)
        create_supernano_weights(embed_matrix, config_path, output_path)
    catch e
        println("Error extracting weights: $e")
    end
end

# Run if executed directly
if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS)
end