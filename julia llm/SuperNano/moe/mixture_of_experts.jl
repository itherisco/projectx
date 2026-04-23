"""
# Mixture of Experts (MoE) for SuperNano
#
# 8 experts, 2 active per token = 4x model capacity
# Total params: ~80M, Active params: ~20M (same memory as dense 20M)

module MixtureOfExperts

export MoEConfig, MoELayer, MoEModel, moe_forward, load_balancing_loss
export ExpertRouter, Expert, create_moe_model, get_expert_usage_stats

using NNlib, LinearAlgebra, Statistics

# ══════════════════════════════════════════════════════════════════════════════
# 1. MOE CONFIGURATION
# ══════════════════════════════════════════════════════════════════════════════

Base.@kwdef struct MoEConfig
    # Expert configuration
    num_experts::Int        = 8        # Total experts
    experts_per_token::Int  = 2        # Active per token (top-k)
    
    # Model dimensions (same as base model)
    embed_dim::Int          = 256
    num_heads::Int          = 8
    num_layers::Int         = 6
    ff_mult::Int            = 4
    vocab_size::Int         = 32000
    max_seq_len::Int        = 1024
    
    # Router configuration
    router_noise::Float64   = 0.1      # Gumbel noise for exploration
    load_balance_coef::Float64 = 0.01  # Load balancing loss weight
    
    # Expert capacity (prevent overflow)
    capacity_factor::Float64 = 1.25    # 25% buffer
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. EXPERT DEFINITION
# ══════════════════════════════════════════════════════════════════════════════

struct Expert
    id::Int
    # FFN parameters (each expert is a complete FFN)
    w1::Matrix{Float32}    # (dff, d)
    w2::Matrix{Float32}    # (d, dff)
    # Optional: expert-specific bias
    usage_count::Vector{Int}  # Track which tokens use this expert
end

function Expert(id::Int, d::Int, dff::Int)
    # Xavier initialization
    scale1 = sqrt(2.0f0 / (dff + d))
    scale2 = sqrt(2.0f0 / (d + dff))
    
    w1 = randn(Float32, dff, d) .* scale1
    w2 = randn(Float32, d, dff) .* scale2
    
    return Expert(id, w1, w2, Int[])
end

function expert_forward(expert::Expert, x::AbstractArray)
    """
    Forward through single expert.
    x: (d, seq, batch)
    """
    d, S, B = size(x)
    dff = size(expert.w1, 1)
    
    # Flatten for matmul
    x_flat = reshape(x, d, S * B)
    
    # SwiGLU: silu(x @ W1) * (x @ V) @ W2
    # Simplified: just GELU for now
    h = gelu.(expert.w1 * x_flat)
    out = expert.w2 * h
    
    return reshape(out, d, S, B)
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. EXPERT ROUTER
# ══════════════════════════════════════════════════════════════════════════════

mutable struct ExpertRouter
    num_experts::Int
    experts_per_token::Int
    
    # Router weights
    gate::Matrix{Float32}    # (num_experts, embed_dim)
    
    # Noise parameters (for load balancing exploration)
    noise_epsilon::Float64
    
    # Statistics
    routing_history::Vector{Vector{Int}}
    expert_usage::Vector{Int}
end

function ExpertRouter(num_experts::Int, experts_per_token::Int, embed_dim::Int;
                      noise::Float64=0.1)
    # Initialize gate (small random values)
    gate = randn(Float32, num_experts, embed_dim) .* 0.02f0
    
    return ExpertRouter(
        num_experts,
        experts_per_token,
        gate,
        noise,
        Vector{Int}[],
        zeros(Int, num_experts),
    )
end

function route(router::ExpertRouter, x::AbstractArray; training::Bool=false)
    """
    Route tokens to experts.
    
    x: (d, seq, batch)
    Returns:
    - expert_indices: (experts_per_token, seq, batch) - which experts
    - expert_weights: (experts_per_token, seq, batch) - routing weights
    - router_probs: (num_experts, seq, batch) - full routing distribution
    """
    d, S, B = size(x)
    
    # Compute routing scores
    x_flat = reshape(x, d, S * B)
    router_logits = router.gate * x_flat  # (num_experts, seq*batch)
    
    # Add noise during training for exploration
    if training && router.noise_epsilon > 0
        noise = randn(Float32, size(router_logits)) .* router.noise_epsilon
        router_logits .+= noise
    end
    
    # Softmax to get probabilities
    router_probs = softmax(router_logits, dims=1)
    
    # Select top-k experts per token
    probs_reshaped = reshape(router_probs, router.num_experts, S, B)
    
    # Get top-k (would use proper topk function)
    # Simplified: just take top 2
    expert_indices = zeros(Int, router.experts_per_token, S, B)
    expert_weights = zeros(Float32, router.experts_per_token, S, B)
    
    for s in 1:S, b in 1:B
        probs = probs_reshaped[:, s, b]
        sorted_idx = sortperm(probs, rev=true)
        
        for k in 1:router.experts_per_token
            idx = sorted_idx[k]
            expert_indices[k, s, b] = idx
            expert_weights[k, s, b] = probs[idx]
        end
    end
    
    # Normalize weights to sum to 1
    weight_sums = sum(expert_weights, dims=1)
    expert_weights ./= weight_sums
    
    # Track usage
    for k in 1:router.experts_per_token, s in 1:S, b in 1:B
        router.expert_usage[expert_indices[k, s, b]] += 1
    end
    
    return expert_indices, expert_weights, probs_reshaped
end

function load_balancing_loss(router_probs::AbstractArray)
    """
    Auxiliary loss to encourage balanced expert usage.
    
    router_probs: (num_experts, seq, batch)
    Returns: scalar loss
    """
    num_experts = size(router_probs, 1)
    
    # Fraction of router probability assigned to each expert
    # avg(fraction assigned to expert i)
    frac = mean(router_probs, dims=(2, 3))  # (num_experts, 1, 1)
    
    # Coefficient of variation squared
    # We want all experts to have equal fraction (1/num_experts)
    target = 1.0f0 / num_experts
    
    # Loss is sum of squared deviations from uniform
    loss = sum((frac .- target).^2) * num_experts
    
    return loss
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. MOE LAYER
# ══════════════════════════════════════════════════════════════════════════════

struct MoELayer
    router::ExpertRouter
    experts::Vector{Expert}
    num_experts::Int
    experts_per_token::Int
end

function MoELayer(config::MoEConfig)
    d = config.embed_dim
    dff = d * config.ff_mult
    
    router = ExpertRouter(
        config.num_experts,
        config.experts_per_token,
        d,
        noise=config.router_noise,
    )
    
    experts = [Expert(i, d, dff) for i in 1:config.num_experts]
    
    return MoELayer(router, experts, config.num_experts, config.experts_per_token)
end

function moe_forward(moe::MoELayer, x::AbstractArray; training::Bool=false)
    """
    Forward through MoE layer.
    
    x: (d, seq, batch)
    Returns: (d, seq, batch)
    """
    d, S, B = size(x)
    
    # Route tokens to experts
    expert_indices, expert_weights, router_probs = route(
        moe.router, x, training=training
    )
    
    # Initialize output
    output = zeros(Float32, d, S, B)
    
    # Process each token with its assigned experts
    for s in 1:S, b in 1:B
        for k in 1:moe.experts_per_token
            expert_idx = expert_indices[k, s, b]
            weight = expert_weights[k, s, b]
            
            # Get expert
            expert = moe.experts[expert_idx]
            
            # Forward single token through expert
            x_token = x[:, s:s, b:b]
            expert_out = expert_forward(expert, x_token)
            
            # Weighted sum
            output[:, s, b] .+= weight .* expert_out[:, 1, 1]
        end
    end
    
    # Compute load balancing loss
    aux_loss = load_balancing_loss(router_probs)
    
    return output, aux_loss
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. FULL MOE MODEL
# ══════════════════════════════════════════════════════════════════════════════

mutable struct MoEModel
    config::MoEConfig
    
    # Embeddings
    token_embed::Matrix{Float32}
    pos_embed::Matrix{Float32}
    
    # Transformer blocks (each has MoE FFN)
    attention_layers::Vector{NamedTuple}  # Q, K, V, O projections
    moe_layers::Vector{MoELayer}
    layer_norms::Vector{Vector{Float32}}
    
    # Output
    final_norm::Vector{Float32}
    lm_head::Matrix{Float32}
    
    # KV cache (for fast inference)
    kv_cache::Union{Nothing, NamedTuple}
end

function MoEModel(config::MoEConfig)
    d, V, L = config.embed_dim, config.vocab_size, config.num_layers
    max_len = config.max_seq_len
    
    # Embeddings
    token_embed = randn(Float32, d, V) .* 0.02f0
    pos_embed = randn(Float32, d, max_len) .* 0.01f0
    
    # Attention layers (shared across experts)
    attention_layers = [
        (
            q = randn(Float32, d, d) .* 0.02f0,
            k = randn(Float32, d, d) .* 0.02f0,
            v = randn(Float32, d, d) .* 0.02f0,
            o = randn(Float32, d, d) .* 0.02f0,
        )
        for _ in 1:L
    ]
    
    # MoE layers
    moe_layers = [MoELayer(config) for _ in 1:L]
    
    # Layer norms
    layer_norms = [ones(Float32, d) for _ in 1:L]
    
    # Output
    final_norm = ones(Float32, d)
    lm_head = randn(Float32, V, d) .* 0.02f0
    
    return MoEModel(
        config,
        token_embed,
        pos_embed,
        attention_layers,
        moe_layers,
        layer_norms,
        final_norm,
        lm_head,
        nothing,
    )
end

function moe_model_forward(model::MoEModel, token_ids::AbstractMatrix{<:Integer};
                           training::Bool=false)
    """
    Full forward pass through MoE model.
    """
    d, S, B = model.config.embed_dim, size(token_ids, 1), size(token_ids, 2)
    L = model.config.num_layers
    
    # Embeddings
    x = model.token_embed[:, vec(token_ids)]  # (d, S*B)
    x = reshape(x, d, S, B)
    
    # Add positional embeddings
    pos = model.pos_embed[:, 1:S]
    x = x .+ reshape(pos, d, S, 1)
    
    total_aux_loss = 0.0f0
    
    # Transformer blocks
    for l in 1:L
        # Attention (simplified - would use proper attention)
        normed = rms_norm(x, model.layer_norms[l])
        # attn_out = attention_forward(normed, model.attention_layers[l])
        attn_out = normed  # Placeholder
        x = x .+ attn_out
        
        # MoE FFN
        normed = rms_norm(x, model.layer_norms[l])
        moe_out, aux_loss = moe_forward(model.moe_layers[l], normed, training=training)
        x = x .+ moe_out
        
        total_aux_loss += aux_loss
    end
    
    # Final norm and LM head
    x_normed = rms_norm(x, model.final_norm)
    logits = model.lm_head * reshape(x_normed, d, S*B)
    logits = reshape(logits, model.config.vocab_size, S, B)
    
    return logits, total_aux_loss
end

function rms_norm(x::AbstractArray, scale::AbstractArray; eps::Float32=1.0f-6)
    rms = sqrt.(mean(x .^ 2, dims=1) .+ eps)
    return x ./ rms .* reshape(scale, :, 1, 1)
end

# ══════════════════════════════════════════════════════════════════════════════
# 6. MODEL CREATION & STATS
# ══════════════════════════════════════════════════════════════════════════════

function create_moe_model(embed_dim::Int=256, num_layers::Int=6;
                          num_experts::Int=8, experts_per_token::Int=2)
    """
    Create MoE model with specified configuration.
    """
    config = MoEConfig(
        num_experts = num_experts,
        experts_per_token = experts_per_token,
        embed_dim = embed_dim,
        num_layers = num_layers,
    )
    
    model = MoEModel(config)
    
    # Calculate parameter counts
    d = embed_dim
    dff = d * 4
    V = 32000
    
    # Dense params (embeddings, attention, norms)
    dense_params = d * V + d * 1024 + 4 * d * d * num_layers
    
    # Expert params (8 experts * 2 matrices each)
    expert_params_per = dff * d + d * dff
    expert_params_total = num_experts * expert_params_per * num_layers
    
    # Active params (2 experts per token)
    active_params = 2 * expert_params_per * num_layers
    
    total_params = dense_params + expert_params_total
    
    println("MoE Model Created:")
    println("  Total parameters: $(round(total_params / 1e6, digits=1))M")
    println("  Active per token: $(round((dense_params + active_params) / 1e6, digits=1))M")
    println("  Experts: $num_experts, Active: $experts_per_token")
    println("  Capacity multiplier: $(round(total_params / (dense_params + active_params), digits=1))x")
    
    return model
end

function get_expert_usage_stats(moe::MoELayer)
    """
    Get statistics on expert usage patterns.
    """
    usage = moe.router.expert_usage
    total = sum(usage)
    
    stats = Dict(
        "total_tokens_routed" => total,
        "expert_usage_counts" => usage,
        "expert_usage_percentages" => [
            round(100 * u / total, digits=1) for u in usage
        ],
        "balance_score" => 1.0 - std(usage) / mean(usage),  # 1.0 = perfect balance
    )
    
    return stats
end

function print_expert_routing_stats(model::MoEModel)
    """
    Print expert routing statistics for all layers.
    """
    println("\nExpert Routing Statistics:")
    println("="^60)
    
    for (i, moe_layer) in enumerate(model.moe_layers)
        stats = get_expert_usage_stats(moe_layer)
        
        println("\nLayer $i:")
        println("  Total tokens: $(stats["total_tokens_routed"])")
        println("  Usage distribution: $(stats["expert_usage_percentages"])%")
        println("  Balance score: $(round(stats["balance_score"], digits=2))")
    end
end

# ══════════════════════════════════════════════════════════════════════════════
# 7. CAPACITY MANAGEMENT
# ══════════════════════════════════════════════════════════════════════════════

struct ExpertCapacity
    capacity::Int
    expert_id::Int
    tokens_assigned::Vector{Tuple{Int, Int}}  # (seq_pos, batch_idx)
    overflow::Vector{Tuple{Int, Int}}
end

function compute_expert_capacity(config::MoEConfig, seq_len::Int, batch_size::Int)
    """
    Compute capacity per expert to prevent overflow.
    """
    # Expected tokens per expert (uniform distribution)
    expected = seq_len * batch_size * config.experts_per_token / config.num_experts
    
    # Add buffer
    capacity = Int(ceil(expected * config.capacity_factor))
    
    return capacity
end

end # module MixtureOfExperts
