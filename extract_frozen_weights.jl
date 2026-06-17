#!/usr/bin/env julia
# extract_frozen_weights.jl - Extract and map frozen weights to SuperNano format
# Usage: julia extract_frozen_weights.jl <model_dir> <output_path>
#
# This script extracts embedding and output projection weights from:
# - GGUF files (via external gguf_extract)
# - HuggingFace safetensors (via Python interop or JSON export)
# - JSON weight dumps (from external extraction tools)

using JSON
using LinearAlgebra

# =============================================================================
# Configuration
# =============================================================================

const SUPER_NANO_VOCAB = 32000
const SUPER_NANO_DIM = 256
const SUPER_NANO_LAYERS = 6
const SUPER_NANO_HEADS = 8

# =============================================================================
# Weight Extraction Functions
# =============================================================================

function extract_from_json(json_path::String)
    data = JSON.parsefile(json_path)
    
    # Look for standard embedding keys
    embed_keys = ["embed_tokens.weight", "tok_embeddings.weight", "wte.weight", "word_embeddings.weight"]
    lm_keys = ["lm_head.weight", "output.weight", "lm_head", "output"]
    
    embed_weight = nothing
    lm_weight = nothing
    
    for key in embed_keys
        if hasproperty(data, Symbol(key))
            embed_weight = getproperty(data, Symbol(key))
            println("✓ Found embedding weights: $key")
            break
        end
    end
    
    for key in lm_keys
        if hasproperty(data, Symbol(key))
            lm_weight = getproperty(data, Symbol(key))
            println("✓ Found LM head weights: $key")
            break
        end
    end
    
    return embed_weight, lm_weight
end

function project_embedding(embed::Vector{Vector{Float32}}, target_vocab::Int, target_dim::Int)
    source_vocab = length(embed)
    source_dim = length(embed[1])
    
    println("Projecting embedding: ($source_vocab, $source_dim) → ($target_vocab, $target_dim)")
    
    # Build source matrix: (source_dim, source_vocab)
    source_matrix = reduce(hcat, [Float32.(row) for row in embed])
    
    # Dimension projection via PCA-like stride pooling
    if target_dim < source_dim
        # Reduce: average adjacent rows
        stride = source_dim ÷ target_dim
        target_matrix = zeros(Float32, target_dim, source_vocab)
        for i in 1:target_dim
            start_idx = (i-1) * stride + 1
            end_idx = min(i * stride, source_dim)
            target_matrix[i, :] = mean(source_matrix[start_idx:end_idx, :], dims=1)'
        end
    else
        # Pad: append zeros
        padding = zeros(Float32, target_dim - source_dim, source_vocab)
        target_matrix = vcat(source_matrix, padding)
    end
    
    # Vocab expansion: duplicate existing tokens or pad with small random weights
    if target_vocab > source_vocab
        expanded = zeros(Float32, target_dim, target_vocab)
        expanded[:, 1:source_vocab] = target_matrix
        # Fill remaining with projected patterns
        for i in source_vocab+1:target_vocab
            base_idx = ((i-1) % source_vocab) + 1
            noise = rand(Float32, target_dim) .* 0.01f0
            expanded[:, i] = target_matrix[:, base_idx] .+ noise
        end
        target_matrix = expanded
    end
    
    return target_matrix
end

function create_supernano_checkpoint(embed_matrix::Matrix{Float32}, lm_head_matrix::Matrix{Float32}, output_path::String)
    # Build minimal SuperNano params structure
    params = Dict(
        "embed" => embed_matrix,
        "lm_head" => lm_head_matrix,
        "config" => Dict(
            "vocab_size" => SUPER_NANO_VOCAB,
            "embed_dim" => SUPER_NANO_DIM,
            "num_layers" => SUPER_NANO_LAYERS,
            "num_heads" => SUPER_NANO_HEADS,
        )
    )
    
    # Save as JLD2-compatible JSON structure
    open(output_path, "w") do io
        JSON.print(io, params)
    end
    println("✅ Saved SuperNano checkpoint to $output_path")
end

# =============================================================================
# Main
# =============================================================================

function main()
    if length(ARGS) < 2
        println("Usage: julia extract_frozen_weights.jl <weights.json> <output_path>")
        println("\nSupported formats:")
        println("  - JSON weight dumps (embed_tokens.weight, lm_head.weight)")
        println("  - Extract GGUF with: python3 -c \"import gguf; print(gguf.dump(<model.gguf>))\"")
        return
    end
    
    input_path = ARGS[1]
    output_path = ARGS[2]
    
    embed, lm = extract_from_json(input_path)
    
    if embed === nothing
        println("❌ No embedding weights found in $input_path")
        return
    end
    
    embed_matrix = project_embedding(embed, SUPER_NANO_VOCAB, SUPER_NANO_DIM)
    
    # If no LM head, tie it to embeddings
    if lm === nothing
        println("Using tied embeddings for LM head")
        lm_head_matrix = embed_matrix'  # Transpose to (vocab_size, embed_dim)
    else
        lm_head_matrix = project_embedding(lm, SUPER_NANO_VOCAB, SUPER_NANO_DIM)
    end
    
    create_supernano_checkpoint(embed_matrix, lm_head_matrix, output_path)
end

main()