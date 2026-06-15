# KV-Cache Module for Fast Autoregressive Generation
#
# Key-Value caching avoids recomputing past attention for each new token.
# Critical for fast inference: O(1) per token vs O(n²).

module KVCacheModule

export KVCache, CachedModel, prefill_cache, generate_cached, get_cache_stats

using LinearAlgebra, Statistics, StatsBase

const HAS_NNLIB = try
    using NNlib
    true
catch
    false
end

if !HAS_NNLIB
    println("Warning: NNlib not available - using fallback implementations")
end

# Fallback implementations if NNlib not available
if !HAS_NNLIB
    softmax(x; dims=1) = exp.(x) ./ sum(exp.(x), dims=dims)
    sigmoid(x) = 1.0 ./ (1.0 .+ exp.(-x))
    gelu(x) = 0.5 .* x .* (1.0 .+ tanh.(sqrt(2.0/π) .* (x .+ 0.044715 .* x.^3)))
    batched_mul(a, b) = reshape(reshape(a, size(a,1), size(a,2)*size(a,3)) * reshape(b, size(b,1), size(b,2)*size(b,3)), size(a,1), size(b,2), size(a,3))
    batched_adjoint(a) = permutedims(a, (2, 1, 3))
end

# ══════════════════════════════════════════════════════════════════════════════
# 1. KV-CACHE DATA STRUCTURE
# ══════════════════════════════════════════════════════════════════════════════

mutable struct KVCache
    # Per layer: (head_dim, num_kv_heads, max_seq_len, batch_size)
    k_cache::Vector{Array{Float32,4}}
    v_cache::Vector{Array{Float32,4}}
    
    # Current filled length
    cache_len::Int
    
    # Configuration
    max_len::Int
    batch_size::Int
    num_layers::Int
    num_kv_heads::Int
    head_dim::Int
end

function KVCache(num_layers::Int, num_kv_heads::Int, head_dim::Int,
                 max_len::Int, batch_size::Int=1)
    
    # Pre-allocate cache for all layers
    k_cache = [zeros(Float32, head_dim, num_kv_heads, max_len, batch_size) 
               for _ in 1:num_layers]
    v_cache = [zeros(Float32, head_dim, num_kv_heads, max_len, batch_size) 
               for _ in 1:num_layers]
    
    return KVCache(k_cache, v_cache, 0, max_len, batch_size, num_layers, 
                   num_kv_heads, head_dim)
end

function Base.show(io::IO, cache::KVCache)
    mem_mb = (2 * cache.num_layers * cache.head_dim * cache.num_kv_heads * 
              cache.max_len * cache.batch_size * 4) / 1e6
    print(io, "KVCache($(cache.cache_len)/$(cache.max_len) filled, ")
    print(io, "$(cache.num_layers) layers, $(round(mem_mb, digits=1))MB)")
end

function clear!(cache::KVCache)
    cache.cache_len = 0
    # Optionally zero out for determinism (not strictly necessary)
    for l in 1:cache.num_layers
        fill!(cache.k_cache[l], 0.0f0)
        fill!(cache.v_cache[l], 0.0f0)
    end
end

function get_cache_stats(cache::KVCache)
    return Dict(
        "filled" => cache.cache_len,
        "max_len" => cache.max_len,
        "utilization" => cache.cache_len / cache.max_len,
        "memory_mb" => (2 * cache.num_layers * cache.head_dim * cache.num_kv_heads * 
                       cache.max_len * cache.batch_size * 4) / 1e6
    )
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. CACHE-AWARE ATTENTION
# ══════════════════════════════════════════════════════════════════════════════

function attention_with_cache(q::AbstractArray, k_new::AbstractArray, v_new::AbstractArray,
                              cache::KVCache, layer_idx::Int, cache_offset::Int)
    # q: (head_dim, num_heads, 1, batch) - single query position
    # k_new, v_new: (head_dim, num_kv_heads, 1, batch) - new KV to cache
    
    head_dim, h, _, batch = size(q)
    h_kv = cache.num_kv_heads
    
    # Expand K, V to match Q heads (GQA)
    head_group = h ÷ h_kv
    
    # Store new KV in cache
    if cache_offset < cache.max_len
        cache.k_cache[layer_idx][:, :, cache_offset+1, :] .= reshape(k_new, head_dim, h_kv, batch)
        cache.v_cache[layer_idx][:, :, cache_offset+1, :] .= reshape(v_new, head_dim, h_kv, batch)
    end
    
    # Retrieve all cached KV up to current position
    k_cached = cache.k_cache[layer_idx][:, :, 1:cache_offset+1, :]  # (hd, h_kv, cache_len+1, B)
    v_cached = cache.v_cache[layer_idx][:, :, 1:cache_offset+1, :]
    
    # Expand KV to match Q heads
    k_expanded = reshape(repeat(reshape(k_cached, head_dim, h_kv, cache_offset+1, batch), 
                                inner=(1, head_group, 1, 1)),
                        head_dim, h, cache_offset+1, batch)
    v_expanded = reshape(repeat(reshape(v_cached, head_dim, h_kv, cache_offset+1, batch), 
                                inner=(1, head_group, 1, 1)),
                        head_dim, h, cache_offset+1, batch)
    
    # Compute attention scores
    scale = Float32(1 / sqrt(head_dim))
    
    # q: (hd, h, 1, B), k: (hd, h, cache_len+1, B)
    # scores: (1, cache_len+1, h, B) via batched multiplication
    q_reshaped = reshape(q, head_dim, h, batch)
    k_reshaped = reshape(k_expanded, head_dim, h * (cache_offset+1) * batch)
    
    scores = zeros(Float32, 1, cache_offset+1, h, batch)
    for b in 1:batch
        for head in 1:h
            q_head = q_reshaped[:, head, b]
            k_head = k_expanded[:, head, :, b]
            scores[1, :, head, b] = (q_head' * k_head) .* scale
        end
    end
    
    # Softmax over sequence dimension
    attn_weights = softmax(scores, dims=2)  # (1, cache_len+1, h, B)
    
    # Weighted sum
    out = zeros(Float32, head_dim, h, 1, batch)
    for b in 1:batch
        for head in 1:h
            v_head = v_expanded[:, head, :, b]
            w_head = attn_weights[1, :, head, b]
            out[:, head, 1, b] = v_head * w_head
        end
    end
    
    return out
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. CACHED MODEL WRAPPER
# ══════════════════════════════════════════════════════════════════════════════

mutable struct CachedModel
    params::NamedTuple
    config::Any  # SuperNanoConfig
    cache::KVCache
end

function CachedModel(params, config)
    head_dim = config.embed_dim ÷ config.num_heads
    cache = KVCache(config.num_layers, config.num_kv_heads, head_dim, 
                    config.max_seq_len, 1)
    return CachedModel(params, config, cache)
end

function clear_cache!(model::CachedModel)
    clear!(model.cache)
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. PREFILL AND GENERATE
# ══════════════════════════════════════════════════════════════════════════════

function prefill_cache(model::CachedModel, token_ids::Vector{Int})
    """
    Process prompt tokens and fill KV cache.
    This is the expensive O(n²) operation done once.
    """
    config = model.config
    ps = model.params
    cache = model.cache
    
    S = length(token_ids)
    d = config.embed_dim
    h = config.num_heads
    h_kv = config.num_kv_heads
    head_dim = d ÷ h
    
# Embedding
     x = reshape(copy(ps.embed[:, token_ids]), d, S, 1)
    
    # Precompute RoPE frequencies
    cos_θ, sin_θ = _rope_frequencies(head_dim, config.rope_theta, config.max_seq_len)
    
    # Process through all layers, storing KV
    for (layer_idx, block) in enumerate(ps.blocks)
        # Pre-norm
        normed = _rms_norm(x, block.norm1)
        
        # Compute Q, K, V projections
        q = block.attn.q * reshape(normed, d, S)
        k = block.attn.k * reshape(normed, d, S)
        v = block.attn.v * reshape(normed, d, S)
        
        # Reshape to heads
        q = reshape(q, head_dim, h, S, 1)
        k = reshape(k, head_dim, h_kv, S, 1)
        v = reshape(v, head_dim, h_kv, S, 1)
        
        # Apply RoPE to Q and K
        for pos in 1:S
            q[:, :, pos, :] = _apply_rope(q[:, :, pos, :], cos_θ, sin_θ, pos)
            k[:, :, pos, :] = _apply_rope(k[:, :, pos, :], cos_θ, sin_θ, pos)
        end
        
        # Store K, V in cache for each position
        for pos in 1:S
            if pos <= cache.max_len
                cache.k_cache[layer_idx][:, :, pos, 1] .= k[:, :, pos, 1]
                cache.v_cache[layer_idx][:, :, pos, 1] .= v[:, :, pos, 1]
            end
        end
        
        # Expand K, V to match Q heads (GQA)
        k_expanded = repeat(k, inner=(1, h ÷ h_kv, 1, 1))
        v_expanded = repeat(v, inner=(1, h ÷ h_kv, 1, 1))
        
        # Reshape for attention computation
        q_reshaped = reshape(permutedims(q, (1, 3, 2, 4)), head_dim, S, h)
        k_reshaped = reshape(permutedims(k_expanded, (1, 3, 2, 4)), head_dim, S, h)
        v_reshaped = reshape(permutedims(v_expanded, (1, 3, 2, 4)), head_dim, S, h)
        
        # Compute attention scores
        scale = Float32(1 / sqrt(head_dim))
        scores = batched_mul(batched_adjoint(k_reshaped), q_reshaped) .* scale
        
        # Causal mask
        mask = _causal_mask(S)
        scores = scores .+ mask
        
        attn_weights = softmax(scores, dims=1)
        attn_out = batched_mul(v_reshaped, attn_weights)
        
        # Reshape back
        attn_out = reshape(attn_out, head_dim, h, S, 1)
        attn_out = permutedims(attn_out, (1, 3, 2, 4))
        attn_out = reshape(attn_out, d, S, 1)
        
        # Output projection
        attn_out = reshape(block.attn.o * reshape(attn_out, d, S), d, S, 1)
        x = x .+ attn_out
        
        # FFN
        normed = _rms_norm(x, block.norm2)
        x_flat = reshape(normed, d, S)
        
        if config.use_swiglu && haskey(block.ffn, :v)
            gate = block.ffn.w1 * x_flat
            gate = gate .* sigmoid.(gate)
            value = block.ffn.v * x_flat
            hidden = gate .* value
            ff_out = reshape(block.ffn.w2 * hidden, d, S, 1)
        else
            hidden = gelu.(block.ffn.w1 * x_flat)
            ff_out = reshape(block.ffn.w2 * hidden, d, S, 1)
        end
        
        x = x .+ ff_out
    end
    
    cache.cache_len = S
    
    # Final norm and LM head
    x_normed = _rms_norm(x, ps.norm_final)
    logits = ps.lm_head * reshape(x_normed, d, S)
    
    # Return logits for last position
    return logits[:, end]
end

function generate_cached(model::CachedModel, prompt_tokens::Vector{Int};
                         max_tokens::Int=128, temperature::Float32=1.0f0,
                         top_p::Float32=0.9f0, top_k::Int=50,
                         stop_tokens::Vector{Int}=[0, 2])
    """
    Fast autoregressive generation using KV cache.
    After prefill, each token is O(1) instead of O(n²).
    """
    config = model.config
    ps = model.params
    cache = model.cache

    # Clear cache and prefill
    clear_cache!(model)
    logits = prefill_cache(model, prompt_tokens)

    tokens = collect(Int, prompt_tokens)
    d = config.embed_dim
    h = config.num_heads
    h_kv = config.num_kv_heads
    head_dim = d ÷ h
    
    # Precompute RoPE frequencies
    cos_θ, sin_θ = _rope_frequencies(head_dim, config.rope_theta, config.max_seq_len)
    
    for i in 1:max_tokens
        # Sample next token
        next_token = sample_token(logits, temperature, top_p, top_k)
        push!(tokens, next_token)
        
        # Check stop conditions
        if next_token in stop_tokens
            break
        end
        
        # Stop if cache is full
        if cache.cache_len >= cache.max_len
            break
        end
        
        # Forward pass for single token using cache
        x = reshape(ps.embed[:, next_token], d, 1, 1)
        cache_offset = cache.cache_len
        
        for (layer_idx, block) in enumerate(ps.blocks)
            # Pre-norm
            normed = _rms_norm(x, block.norm1)
            
            # Compute Q, K, V for single token
            q = block.attn.q * reshape(normed, d, 1)
            k_new = block.attn.k * reshape(normed, d, 1)
            v_new = block.attn.v * reshape(normed, d, 1)
            
            # Reshape
            q = reshape(q, head_dim, h, 1, 1)
            k_new = reshape(k_new, head_dim, h_kv, 1, 1)
            v_new = reshape(v_new, head_dim, h_kv, 1, 1)
            
            # Apply RoPE
            q[:, :, 1, :] = _apply_rope(q[:, :, 1, :], cos_θ, sin_θ, cache_offset + 1)
            k_new[:, :, 1, :] = _apply_rope(k_new[:, :, 1, :], cos_θ, sin_θ, cache_offset + 1)
            
            # Store new K, V in cache
            cache.k_cache[layer_idx][:, :, cache_offset + 1, 1] .= k_new[:, :, 1, 1]
            cache.v_cache[layer_idx][:, :, cache_offset + 1, 1] .= v_new[:, :, 1, 1]
            
            # Retrieve all cached KV up to current position
            k_cached = cache.k_cache[layer_idx][:, :, 1:cache_offset+1, :]
            v_cached = cache.v_cache[layer_idx][:, :, 1:cache_offset+1, :]
            
            # Expand KV to match Q heads
            head_group = h ÷ h_kv
            k_expanded = reshape(repeat(reshape(k_cached, head_dim, h_kv, cache_offset+1, 1),
                                        inner=(1, head_group, 1, 1)),
                                head_dim, h, cache_offset+1, 1)
            v_expanded = reshape(repeat(reshape(v_cached, head_dim, h_kv, cache_offset+1, 1),
                                        inner=(1, head_group, 1, 1)),
                                head_dim, h, cache_offset+1, 1)
            
            # Compute attention: q (hd, h, 1, 1) @ k' (hd, h, cache_len+1, 1) -> scores (1, cache_len+1, h, 1)
            scale = Float32(1 / sqrt(head_dim))
            scores = zeros(Float32, 1, cache_offset+1, h, 1)
            for head in 1:h
                q_head = q[:, head, 1, 1]
                k_head = k_expanded[:, head, :, 1]
                scores[1, :, head, 1] = (q_head' * k_head) .* scale
            end
            
            # Softmax
            attn_weights = softmax(scores, dims=2)
            
            # Weighted sum: v (hd, h, cache_len+1, 1) @ scores' -> out (hd, h, 1, 1)
            out = zeros(Float32, head_dim, h, 1, 1)
            for head in 1:h
                v_head = v_expanded[:, head, :, 1]
                w_head = attn_weights[1, :, head, 1]
                out[:, head, 1, 1] = v_head * w_head
            end
            
            # Reshape and project
            out = reshape(out, d, 1, 1)
            attn_out = reshape(block.attn.o * reshape(out, d, 1), d, 1, 1)
            x = x .+ attn_out
            
            # FFN
            normed = _rms_norm(x, block.norm2)
            x_flat = reshape(normed, d, 1)
            
            if config.use_swiglu && haskey(block.ffn, :v)
                gate = block.ffn.w1 * x_flat
                gate = gate .* sigmoid.(gate)
                value = block.ffn.v * x_flat
                hidden = gate .* value
                ff_out = reshape(block.ffn.w2 * hidden, d, 1, 1)
            else
                hidden = gelu.(block.ffn.w1 * x_flat)
                ff_out = reshape(block.ffn.w2 * hidden, d, 1, 1)
            end
            
            x = x .+ ff_out
        end
        
        cache.cache_len += 1
        
        # Final norm and LM head
        x_normed = _rms_norm(x, ps.norm_final)
        logits = ps.lm_head * reshape(x_normed, d, 1)
        logits = logits[:, 1]
    end
    
    return tokens
end

function sample_token(logits::Vector{Float32}, temperature::Float32,
                      top_p::Float32, top_k::Int)
    # Temperature scaling
    if temperature != 1.0f0
        logits = logits ./ temperature
    end
    
    # Top-k filtering
    if top_k > 0
        kth_val = partialsort(logits, top_k, rev=true)
        logits[logits .< kth_val] .= -Inf32
    end
    
    # Top-p (nucleus) sampling
    if top_p < 1.0f0
        sorted_indices = sortperm(logits, rev=true)
        sorted_logits = logits[sorted_indices]
        probs = softmax(sorted_logits)
        cumsum_probs = cumsum(probs)
        
        cutoff_idx = findfirst(cumsum_probs .>= top_p)
        if cutoff_idx !== nothing
            cutoff_val = sorted_logits[cutoff_idx]
            logits[logits .< cutoff_val] .= -Inf32
        end
    end
    
    # Sample using StatsBase
    probs = softmax(logits)
    probs_vec = Vector(probs)
    return sample(1:length(probs_vec), Weights(probs_vec))
end

# Helper functions (mirrored from SuperNano module for standalone use)
function _rms_norm(x::AbstractArray, scale::AbstractArray; eps::Float32=1.0f-6)
    dims = 1
    rms = sqrt.(mean(x .^ 2, dims=dims) .+ eps)
    return x ./ rms .* reshape(scale, :, 1, 1)
end

function _rope_frequencies(head_dim::Int, theta::Float64, max_len::Int=2048)
    freqs = 1.0f0 ./ (Float32(theta) .^ (Float32.(0:2:head_dim-1) ./ Float32(head_dim)))
    t = reshape(Float32.(0:max_len-1), :, 1)
    angles = t * freqs'
    return cos.(angles), sin.(angles)
end

function _apply_rope(x::AbstractArray, cos_θ::AbstractArray, sin_θ::AbstractArray, seq_pos::Int)
    head_dim = size(x, 1)
    x1 = x[1:2:end, :, :]
    x2 = x[2:2:end, :, :]
    
    cos_t = cos_θ[seq_pos:seq_pos, :]
    sin_t = sin_θ[seq_pos:seq_pos, :]
    
    rotated1 = x1 .* cos_t' - x2 .* sin_t'
    rotated2 = x1 .* sin_t' + x2 .* cos_t'
    
    return vcat(rotated1, rotated2)
end

function _causal_mask(seq_len::Int)
    mask = Matrix{Float32}(undef, seq_len, seq_len)
    for i in 1:seq_len, j in 1:seq_len
        mask[i, j] = i > j ? -Inf32 : 0.0f0
    end
    return reshape(mask, seq_len, seq_len, 1)
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. PERFORMANCE COMPARISON
# ══════════════════════════════════════════════════════════════════════════════

function benchmark_generation(model::CachedModel, prompt_len::Int, 
                              gen_len::Int, num_runs::Int=5)
    """
    Compare cached vs uncached generation speed.
    """
    prompt = ones(Int, prompt_len)
    
    # With cache
    cached_times = Float64[]
    for _ in 1:num_runs
        clear_cache!(model)
        t0 = time()
        tokens = generate_cached(model, prompt, max_tokens=gen_len)
        t1 = time()
        push!(cached_times, t1 - t0)
    end
    
    println("Generation benchmark:")
    println("  Prompt length: $prompt_len tokens")
    println("  Generation length: $gen_len tokens")
    println("  With cache: $(round(mean(cached_times), digits=3))s ± ")
    println("              $(round(std(cached_times), digits=3))s")
    println("  Tokens/sec: $(round(gen_len / mean(cached_times), digits=1))")
    
    return Dict(
        "cached_time" => mean(cached_times),
        "tokens_per_sec" => gen_len / mean(cached_times)
    )
end

end # module KVCacheModule
