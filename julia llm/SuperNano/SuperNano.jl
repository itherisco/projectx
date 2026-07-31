# SuperNano.jl — Sovereign LLM with SOTA Capabilities (PROTOTYPE)
#
# ⚠️ STATUS: Architecture complete, requires trained weights for production use
#
# Features:
# - Adaptive scaling (RPi to server)
# - Modern architecture (RoPE, SwiGLU, GQA)
# - KV-cache for fast inference
# - Runs fully local once trained (no cloud inference dependency)
#
# Deps: JLD2, NNlib, LinearAlgebra, Random, Statistics, StatsBase

module SuperNano

const _has_jld2 = Ref(false)
try
    using JLD2
    _has_jld2[] = true
catch
    @warn "JLD2 not available - model save/load will be disabled. Install with: ] add JLD2"
end

using NNlib, LinearAlgebra, Random, Statistics, StatsBase
import Base: show, size

# Local softmax fallback for cases where NNlib.softmax has issues
softmax(x; dims=1) = NNlib.softmax(x, dims=dims)

export SuperNanoConfig, init_params, forward, generate, count_params
export KVCache, generate_cached, clear_cache
export HardwareProfile, detect_hardware, adaptive_config
export Tokenizer, encode, decode, load_tokenizer, save_tokenizer
export save_params, load_params

# Include BPE tokenizer
include(joinpath(@__DIR__, "tokenizer", "bpe.jl"))
using .BPETokenizer

# Default max tokens for generation headroom
const DEFAULT_MAX_TOKENS = 256

# Define sigmoid as a scalar function for SwiGLU to enable broadcast fusion
sigmoid(x) = 1.0f0 / (1.0f0 + exp(-x))

# ══════════════════════════════════════════════════════════════════════════════
# 1. HARDWARE DETECTION & ADAPTIVE CONFIGURATION
# ══════════════════════════════════════════════════════════════════════════════

Base.@kwdef struct HardwareProfile
    total_memory_gb::Float64
    cpu_cores::Int
    has_gpu::Bool
    gpu_memory_gb::Float64
    recommended_threads::Int
end

function detect_hardware()::HardwareProfile
    # Detect total system memory
    mem_info = _get_system_memory()
    
    cpu_cores = Sys.CPU_THREADS
    has_gpu = false  # Will detect CUDA/Metal later
    gpu_mem = 0.0
    
    # Conservative memory estimate (leave headroom for OS/RAG/tools)
    usable_memory = mem_info * 0.6
    
    HardwareProfile(
        usable_memory,
        cpu_cores,
        has_gpu,
        gpu_mem,
        min(cpu_cores, 8)  # Cap threads at 8 for inference
    )
end

function _get_system_memory()::Float64
    # Linux
    @static if Sys.islinux()
        try
            meminfo = read("/proc/meminfo", String)
            for line in split(meminfo, '\n')
                if startswith(line, "MemTotal:")
                    parts = split(line)
                    if length(parts) >= 2
                        mem_kb = parse(Int, parts[2])
                        return Float64(mem_kb) / 1e6
                    end
                end
            end
        catch
        end
    end
    
    # macOS
    @static if Sys.isapple()
        try
            result = readchomp(`sysctl hw.memsize`)
            parts = split(result, ':')
            if length(parts) >= 2
                mem_bytes = parse(Int, strip(parts[2]))
                return Float64(mem_bytes) / 1e9
            end
        catch
        end
    end
    
    return 8.0  # Default assumption
end

function show(io::IO, profile::HardwareProfile)
    print(io, "HardwareProfile($(round(profile.total_memory_gb, digits=1))GB RAM, ")
    print(io, "$(profile.cpu_cores) cores")
    profile.has_gpu && print(io, ", GPU $(round(profile.gpu_memory_gb, digits=0))GB")
    print(io, ")")
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. ADAPTIVE MODEL CONFIGURATION
# ══════════════════════════════════════════════════════════════════════════════

Base.@kwdef struct SuperNanoConfig
    vocab_size::Int      = 32000
    max_seq_len::Int     = 1024
    embed_dim::Int       = 256
    num_heads::Int       = 8
    num_kv_heads::Int    = 2      # GQA: fewer KV heads than Q heads
    num_layers::Int      = 6
    ff_mult::Int         = 4
    
    # Modern architecture features
    use_rope::Bool       = true   # Rotary Position Embedding
    use_swiglu::Bool     = true   # SwiGLU activation
    use_rmsnorm::Bool    = true   # RMS normalization
    use_gqa::Bool        = true   # Grouped Query Attention
    
    # RoPE parameters
    rope_theta::Float64  = 10000.0
    rope_scaling::Float64 = 1.0
    
    # Training
    dropout::Float64     = 0.0    # Inference: 0, Training: 0.1
    
    # Hardware
    num_threads::Int     = 4
end

function adaptive_config(hw::HardwareProfile)::SuperNanoConfig
    # Scale model based on available memory
    if hw.total_memory_gb >= 16
        # Server-class: Large model
        SuperNanoConfig(
            embed_dim = 512,
            num_layers = 12,
            num_heads = 16,
            num_kv_heads = 4,
            num_threads = hw.recommended_threads
        )
    elseif hw.total_memory_gb >= 8
        # Desktop: Medium model
        SuperNanoConfig(
            embed_dim = 384,
            num_layers = 8,
            num_heads = 12,
            num_kv_heads = 3,
            num_threads = hw.recommended_threads
        )
    elseif hw.total_memory_gb >= 4
        # Raspberry Pi 4/5 or older desktop
        SuperNanoConfig()  # Default 256-dim, 6 layers
    else
        # Very constrained (RPi 3, embedded)
        SuperNanoConfig(
            embed_dim = 128,
            num_layers = 4,
            num_heads = 4,
            num_kv_heads = 2,
            max_seq_len = 512,
            num_threads = 2
        )
    end
end

function count_params(config)::Int
    d, dff = config.embed_dim, config.embed_dim * config.ff_mult
    V, L = config.vocab_size, config.num_layers
    h, h_kv = config.num_heads, config.num_kv_heads
    
    # Embeddings
    embed_params = d * V
    
    # Per layer
    # Attention: Q (d×d), K (d×d×h_kv/h), V (d×d×h_kv/h), O (d×d)
    head_dim = d ÷ h
    attn_params = d*d + 2*(d*head_dim*h_kv) + d*d
    
    # FFN: SwiGLU has 3 matrices (w1, w2, w3)
    if true  # SwiGLU
        ff_params = dff * d * 3  # w1, w2, v in SwiGLU
    else
        ff_params = dff * d * 2  # Standard FFN
    end
    
    # Norms (negligible)
    norm_params = 3 * d  # 2 layer norms + 1 pre-final norm
    
    # LM head (tied with embed, so 0)
    lm_head_params = 0
    
    total = embed_params + L * (attn_params + ff_params + norm_params) + lm_head_params
    return total
end

function show(io::IO, config)
    params = count_params(config)
    params_m = params / 1e6
    print(io, "SuperNanoConfig($(round(params_m, digits=1))M params, ")
    print(io, "$(config.embed_dim)d, $(config.num_layers)L, ")
    print(io, "$(config.max_seq_len)ctx, ")
    print(io, "$(config.num_heads)h/$(config.num_kv_heads)kv)")
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. PARAMETER INITIALIZATION
# ══════════════════════════════════════════════════════════════════════════════

function _glorot(rng::AbstractRNG, out::Int, inp::Int)::Matrix{Float32}
    scale = sqrt(6.0f0 / Float32(out + inp))
    w = (rand(rng, Float32, out, inp) .- 0.5f0) .* 2.0f0 .* scale
    # Clamp extreme values to prevent NaN/Inf propagation in untrained models
    return clamp.(w, -10.0f0, 10.0f0)
end

function _init_attention(rng::AbstractRNG, config)
    d, h, h_kv = config.embed_dim, config.num_heads, config.num_kv_heads
    head_dim = d ÷ h
    
    # GQA: Q projects to full dimension, K/V project to h_kv heads
    return (
        q = _glorot(rng, d, d),
        k = _glorot(rng, h_kv * head_dim, d),
        v = _glorot(rng, h_kv * head_dim, d),
        o = _glorot(rng, d, d),
    )
end

function _init_ffn(rng::AbstractRNG, config)
    d, dff = config.embed_dim, config.embed_dim * config.ff_mult
    
    if config.use_swiglu
        # SwiGLU: two gates (w1, v) + one output (w2)
        return (
            w1 = _glorot(rng, dff, d),
            v  = _glorot(rng, dff, d),
            w2 = _glorot(rng, d, dff),
        )
    else
        # Standard FFN
        return (
            w1 = _glorot(rng, dff, d),
            w2 = _glorot(rng, d, dff),
        )
    end
end

function _init_block(rng::AbstractRNG, config)
    d = config.embed_dim
    
    return (
        attn = _init_attention(rng, config),
        ffn  = _init_ffn(rng, config),
        norm1 = ones(Float32, d),  # RMSNorm scale
        norm2 = ones(Float32, d),
    )
end

function init_params(rng::AbstractRNG, config)
    d, V, L = config.embed_dim, config.vocab_size, config.num_layers
    
    # Metabolic Optimization: Hoist RoPE frequencies to parameter initialization
    # Add headroom for max_tokens generation (typically 256) to prevent BoundsError
    head_dim = d ÷ config.num_heads
    rope_max_len = config.max_seq_len + DEFAULT_MAX_TOKENS  # Extra space for generation
    rope_cos, rope_sin = _rope_frequencies(head_dim, config.rope_theta, rope_max_len)
    
    params = (
        embed = _glorot(rng, d, V) .* 0.02f0,  # Smaller init for embed
        blocks = Tuple(_init_block(rng, config) for _ in 1:L),
        norm_final = ones(Float32, d),
        lm_head = _glorot(rng, V, d) .* 0.02f0,
        rope_cos = rope_cos,
        rope_sin = rope_sin,
    )
    
    # Diagnostic: check initialization scale
    @info "Model init: embed norm=$(maximum(abs, params.embed)), lm_head norm=$(maximum(abs, params.lm_head))"
    
    return params
 end

# ══════════════════════════════════════════════════════════════════════════════
# 4. MODERN ARCHITECTURE PRIMITIVES
# ══════════════════════════════════════════════════════════════════════════════

# RoPE (Rotary Position Embedding)
function _rope_frequencies(head_dim::Int, theta::Float64, max_len::Int=2048)
    # Prevent division by zero for edge case configurations
    head_dim_safe = max(1, head_dim)
    # Metabolic RoPE: Pre-calculate frequencies in Float32 to eliminate runtime conversion
    freqs = 1.0f0 ./ (Float32(theta) .^ (Float32.(0:2:head_dim_safe-1) ./ Float32(head_dim_safe)))
    t = reshape(Float32.(0:max_len-1), :, 1)
    angles = t * freqs'  # (max_len, head_dim/2)
    @debug "RoPE frequencies: head_dim=$head_dim, freqs_shape=$(size(freqs)), angles_shape=$(size(angles))"
    return cos.(angles), sin.(angles)
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. ROTARY POSITION EMBEDDING
# ══════════════════════════════════════════════════════════════════════════════

# Non-mutating version (for clean isolation / Zygote compatibility)
# Applies RoPE to all positions at once: x is (head_dim, heads, seq_len, batch)
function _apply_rope_batch(x::AbstractArray, cos_θ::AbstractArray, sin_θ::AbstractArray, cache_offset::Int=0)
    head_dim, heads, S, B = size(x)
    half_dim = head_dim ÷ 2
    
    # Bounds check
    max_pos = min(size(cos_θ, 1), size(sin_θ, 1))
    
    # Initialize output array
    out = similar(x)
    
    # Apply rotation for each position by directly assigning (no mutation in Zygote sense)
    for pos in 1:S
        actual_pos = cache_offset + pos
        if actual_pos <= max_pos
            out[:, :, pos, :] = _apply_rope(x[:, :, pos, :], cos_θ, sin_θ, actual_pos)
        else
            out[:, :, pos, :] = copy(x[:, :, pos, :])
        end
    end
    
    return out
end

"""
    _apply_rope_batch!(x, cos_θ, sin_θ, cache_offset)

Metabolic in-place batch Rotary Position Embedding.
Modifies the input tensor `x` directly, completely avoiding heap allocations.
"""
function _apply_rope_batch!(x::AbstractArray, cos_θ::AbstractArray, sin_θ::AbstractArray, cache_offset::Int=0)
    head_dim, heads, S, B = size(x)
    half_dim = head_dim ÷ 2

    max_pos = size(cos_θ, 1)

    for pos in 1:S
        seq_pos = cache_offset + pos
        if seq_pos > max_pos
            seq_pos = ((seq_pos - 1) % max_pos) + 1
        end

        # In-place rotation for position `pos`
        for b in 1:B, h in 1:heads, i in 1:half_dim
            idx1, idx2 = i, i + half_dim
            v1, v2 = x[idx1, h, pos, b], x[idx2, h, pos, b]
            c, s = cos_θ[seq_pos, i], sin_θ[seq_pos, i]
            x[idx1, h, pos, b] = v1 * c - v2 * s
            x[idx2, h, pos, b] = v1 * s + v2 * c
        end
    end
    return x
end

# Single-position version (for compatibility)
function _apply_rope(x::AbstractArray, cos_θ::AbstractArray, sin_θ::AbstractArray, seq_pos::Int)
    head_dim, heads, B = size(x)  # x is (head_dim, heads, batch)
    half_dim = head_dim ÷ 2
    
    # Bounds check
    if seq_pos > size(cos_θ, 1) || seq_pos > size(sin_θ, 1)
        @warn "RoPE: seq_pos=$seq_pos exceeds frequency table size=$(size(cos_θ, 1))"
        return copy(x)
    end
    
    # Create output array using functional operations
    # Reshape cos/sin to broadcast with x slices (head_dim, 1, 1)
    cos_vals = reshape(cos_θ[seq_pos, 1:half_dim], half_dim, 1, 1)
    sin_vals = reshape(sin_θ[seq_pos, 1:half_dim], half_dim, 1, 1)
    
    out = similar(x)
    out[1:half_dim, :, :] = x[1:half_dim, :, :] .* cos_vals .- x[(half_dim+1):head_dim, :, :] .* sin_vals
    out[(half_dim+1):head_dim, :, :] = x[1:half_dim, :, :] .* sin_vals .+ x[(half_dim+1):head_dim, :, :] .* cos_vals
    
    return out
end

"""
    _apply_rope!(x, cos_θ, sin_θ, seq_pos)

Metabolic in-place Rotary Position Embedding.
Eliminates heap churn by mutating the tensor directly.
Preserves "split-half" layout for architectural weight compatibility.
"""
function _apply_rope!(x::AbstractArray, cos_θ::AbstractArray, sin_θ::AbstractArray, seq_pos::Int)
    head_dim = size(x, 1)
    half_dim = head_dim ÷ 2
    
    # Bounds check - use modulo to wrap around if exceeded
    max_pos = size(cos_θ, 1)
    if seq_pos > max_pos
        seq_pos = ((seq_pos - 1) % max_pos) + 1
    end
    
    for b in 1:size(x, 3), h in 1:size(x, 2), i in 1:half_dim
        idx1, idx2 = i, i + half_dim
        v1, v2 = x[idx1, h, b], x[idx2, h, b]
        c, s = cos_θ[seq_pos, i], sin_θ[seq_pos, i]
        x[idx1, h, b] = v1 * c - v2 * s
        x[idx2, h, b] = v1 * s + v2 * c
    end
    return x
 end

# SwiGLU activation
@views function _swiglu(x::AbstractArray)
    # SwiGLU(x) = swish(x) * gating(x)
    # where swish(x) = x * sigmoid(x)
    return x .* sigmoid.(x)
end

# RMSNorm - Optimized to eliminate redundant copy
 function _rms_norm(x::AbstractArray, scale::AbstractArray; eps::Float32=1.0f-6)
    # Using mean(abs2, ...) and broadcasting eliminates heap churn
    rms = sqrt.(mean(abs2, x, dims=1) .+ eps)
    return x .* (reshape(scale, :, 1, 1) ./ rms)
 end

# ══════════════════════════════════════════════════════════════════════════════
# 5. GROUPED QUERY ATTENTION WITH ROPE
# ══════════════════════════════════════════════════════════════════════════════

@views function _gqa_attention(x::AbstractArray, ps_attn, config,
                         rope_cos, rope_sin, kv_cache=nothing, cache_offset::Int=0, layer_idx::Int=1)
    d, h, h_kv = config.embed_dim, config.num_heads, config.num_kv_heads
    head_dim = d ÷ h
    S, B = size(x, 2), size(x, 3)
    
    # Metabolic Optimization: Removed copy(x) during projections
    q = ps_attn.q * reshape(x, d, S*B)           # (d, S*B)
    k = ps_attn.k * reshape(x, d, S*B)           # (h_kv*head_dim, S*B)
    v = ps_attn.v * reshape(x, d, S*B)           # (h_kv*head_dim, S*B)

    @debug "After projection: Q min=$(minimum(q)), max=$(maximum(q))"

    # Reshape to heads
    q = reshape(q, head_dim, h, S, B)           # (head_dim, h, S, B)
    k = reshape(k, head_dim, h_kv, S, B)        # (head_dim, h_kv, S, B)
    v = reshape(v, head_dim, h_kv, S, B)

    # Apply RoPE only if enabled - using in-place _apply_rope_batch! to eliminate heap allocations
    if config.use_rope
        q = _apply_rope_batch!(q, rope_cos, rope_sin, cache_offset)
        k = _apply_rope_batch!(k, rope_cos, rope_sin, cache_offset)
    end
    
    # If using KV cache for autoregressive decoding
    if kv_cache !== nothing
        start_idx = cache_offset + 1
        end_idx = cache_offset + S
        if end_idx <= kv_cache.max_len
            kv_cache.k_cache[layer_idx][:, :, start_idx:end_idx, :] = k
            kv_cache.v_cache[layer_idx][:, :, start_idx:end_idx, :] = v
        end

        # Retrieve the entire active cache up to end_idx
        k_full = kv_cache.k_cache[layer_idx][:, :, 1:end_idx, :]
        v_full = kv_cache.v_cache[layer_idx][:, :, 1:end_idx, :]
        S_full = end_idx
    else
        k_full = k
        v_full = v
        S_full = S
    end

    # Expand K, V to match Q heads (GQA: repeat KV heads)
    k_rep = repeat(k_full, inner=(1, h ÷ h_kv, 1, 1))   # (head_dim, h, S_full, B)
    v_rep = repeat(v_full, inner=(1, h ÷ h_kv, 1, 1))   # (head_dim, h, S_full, B)

    # Reshape for attention: (head_dim, S, h*B)
    q_attn = reshape(permutedims(q, (1, 3, 2, 4)), head_dim, S, h*B)
    k_attn = reshape(permutedims(k_rep, (1, 3, 2, 4)), head_dim, S_full, h*B)
    v_attn = reshape(permutedims(v_rep, (1, 3, 2, 4)), head_dim, S_full, h*B)

    # Attention scores
    scale = Float32(1 / sqrt(head_dim))
    scores = batched_mul(batched_adjoint(k_attn), q_attn) .* scale  # (S_full, S, h*B)
    
    attn_weights = NNlib.softmax(scores, dims=1)
    out = batched_mul(v_attn, attn_weights)  # (head_dim, S, h*B)

    # Diagnostic: Check attention scores (suppressed - anomaly only)
    scores_min, scores_max = minimum(scores), maximum(scores)
    if scores_min < -10.0 || scores_max > 10.0
        @warn "Attention scores anomaly: min=$scores_min, max=$scores_max"
    end

    # Reshape back: (head_dim, S, h*B) -> (d, S, B)
    out = reshape(out, head_dim, h, S, B)
    out = permutedims(out, (1, 3, 2, 4))  # (head_dim, S, h, B)
    out = reshape(out, d, S, B)

    # Output projection
    return reshape(ps_attn.o * reshape(out, d, S*B), d, S, B)
end

function _causal_mask(seq_len::Int)
    # Create causal mask (upper triangular with -Inf)
    mask = Matrix{Float32}(undef, seq_len, seq_len)
    for i in 1:seq_len, j in 1:seq_len
        mask[i, j] = i > j ? -Inf32 : 0.0f0
    end
    return reshape(mask, seq_len, seq_len, 1)
end

# ══════════════════════════════════════════════════════════════════════════════
# 6. FEED-FORWARD WITH SWIGLU
# ══════════════════════════════════════════════════════════════════════════════

@views function _ffn_swiglu(x::AbstractArray, ps_ff, config)
    # Optimized: Removed copy(x) and enabled broadcast fusion for sigmoid
    x_flat = reshape(x, size(x, 1), size(x, 2) * size(x, 3))
    
    # Gate branch
    gate = ps_ff.w1 * x_flat
    gate = gate .* sigmoid.(gate)  # silu with broadcast fusion
    
    # Value branch
    value = ps_ff.v * x_flat
    
# Multiply and project
    hidden = gate .* value
    out = ps_ff.w2 * hidden
    
    return reshape(out, size(x, 1), size(x, 2), size(x, 3))
 end

@views function _ffn_standard(x::AbstractArray, ps_ff, config)
    d, dff = config.embed_dim, config.embed_dim * config.ff_mult
    S, B = size(x, 2), size(x, 3)
    
    x_flat = reshape(x, d, S*B)  # Removed copy
    hidden = gelu.(ps_ff.w1 * x_flat)
    out = ps_ff.w2 * hidden
    
    return reshape(out, d, S, B)
 end

# ══════════════════════════════════════════════════════════════════════════════
 # 7. TRANSFORMER BLOCK
 # ══════════════════════════════════════════════════════════════════════════════
 
 function _transformer_block(x::AbstractArray, ps_block, config,
                           rope_cos, rope_sin, kv_cache=nothing, cache_offset::Int=0, layer_idx::Int=1)
    # Pre-norm architecture
    normed = _rms_norm(x, ps_block.norm1)
    
    # Self-attention with optional KV cache
    attn_out = _gqa_attention(normed, ps_block.attn, config, rope_cos, rope_sin, kv_cache, cache_offset, layer_idx)
    x = x .+ attn_out
    
    # FFN
    normed = _rms_norm(x, ps_block.norm2)
    
    if config.use_swiglu && haskey(ps_block.ffn, :v)
        ff_out = _ffn_swiglu(normed, ps_block.ffn, config)
    else
        ff_out = _ffn_standard(normed, ps_block.ffn, config)
    end
    
    return x .+ ff_out
 end

# ══════════════════════════════════════════════════════════════════════════════
# 8. FULL FORWARD PASS
# ══════════════════════════════════════════════════════════════════════════════

# ══════════════════════════════════════════════════════════════════════════════
 # 8. FULL FORWARD PASS
 # ══════════════════════════════════════════════════════════════════════════════
  
function forward(token_ids::AbstractMatrix{<:Integer}, ps, config;
                   kv_cache=nothing, cache_offset::Int=0)
    d, S, B = config.embed_dim, size(token_ids, 1), size(token_ids, 2)
    
    # Validate embedding matrix dimensions
    embed_d, embed_V = size(ps.embed)
    if embed_d != d
        @error "Embedding dimension mismatch: embed has $embed_d rows, config expects $d"
        error("Embedding dimension mismatch - model may be incompatible")
    end
    
    # Validate RoPE frequency dimensions (allow headroom for generation)
    head_dim = d ÷ config.num_heads
    rope_max_len, rope_half_dim = size(ps.rope_cos)
    expected_min_len = config.max_seq_len
    expected_half_dim = head_dim ÷ 2
    if rope_half_dim != expected_half_dim
        @error "RoPE dimension mismatch: rope_cos has ($rope_max_len, $rope_half_dim), expected min ($expected_min_len, $expected_half_dim)"
        error("RoPE frequency dimensions incompatible - model may be from different config")
    end
    
    # Embedding lookup: (vocab_size, d)' * onehot -> (d, S, B)
    # Note: Indexing creates a new array in Julia, so copy() is redundant
    token_ids_clamped = clamp.(vec(token_ids), 1, config.vocab_size)
    x = reshape(ps.embed[:, token_ids_clamped], d, S, B)
    
@debug "After embedding: min=$(minimum(x)), max=$(maximum(x))"

        # Transformer blocks with optional KV caching (RoPE applied inside)
        # RoPE frequencies are extracted from the hoisted parameter set once per forward pass
        for (l, blk) in enumerate(ps.blocks)
            x = _transformer_block(x, blk, config, ps.rope_cos, ps.rope_sin, kv_cache, cache_offset, l)
        end
     
        @debug "After transformer blocks: min=$(minimum(x)), max=$(maximum(x))"
    
    # Final norm and LM head
    x_normed = _rms_norm(x, ps.norm_final)
    
    # Validate LM head dimensions
    lm_V, lm_d = size(ps.lm_head)
    if lm_d != d
        @error "LM head dimension mismatch: lm_head has $lm_d cols, expected $d"
        error("LM head dimension mismatch - model may be incompatible")
    end
    
    logits = reshape(ps.lm_head * reshape(x_normed, d, S*B), config.vocab_size, S, B)
    
    @debug "After LM head: min=$(minimum(logits)), max=$(maximum(logits))"
    
    # NaN/Inf diagnostic probe (Noise Suppression: Only warn on anomalies)
    min_logit = minimum(logits)
    max_logit = maximum(logits)
    if any(isnan, logits)
        @error "💥 CRITICAL: NaNs detected in logits!"
    elseif any(isinf, logits)
        @error "💥 CRITICAL: Infinities detected in logits!"
    elseif min_logit < -5.0 || max_logit > 5.0
        @warn "⚠️ [ANOMALY] Logits drifting dangerously! Min: $min_logit, Max: $max_logit"
    else
        @debug "Numerical Sanity clean."
    end
    
    return logits
 end

# ══════════════════════════════════════════════════════════════════════════════
# 9. KV-CACHE FOR FAST INFERENCE
# ══════════════════════════════════════════════════════════════════════════════

mutable struct KVCache
    k_cache::Vector{Array{Float32,4}}  # Per layer: (head_dim, h_kv, max_len, batch)
    v_cache::Vector{Array{Float32,4}}
    cache_len::Int
    max_len::Int
    batch_size::Int
end

function KVCache(config, max_batch::Int=1)
    head_dim = config.embed_dim ÷ config.num_heads
    max_len = config.max_seq_len
    h_kv = config.num_kv_heads
    L = config.num_layers
    
    k_cache = [zeros(Float32, head_dim, h_kv, max_len, max_batch) for _ in 1:L]
    v_cache = [zeros(Float32, head_dim, h_kv, max_len, max_batch) for _ in 1:L]
    
    return KVCache(k_cache, v_cache, 0, max_len, max_batch)
end

function clear_cache(cache::KVCache)
    cache.cache_len = 0
end

function generate_cached(ps, config, prompt_tokens::Vector{Int};
                           max_tokens::Int=128, temperature::Float32=0.8f0,
                           top_k::Int=50, top_p::Float32=0.9f0, external_cache=nothing)

    if external_cache !== nothing
        cache = external_cache
        clear_cache(cache)
    else
        cache = KVCache(config, 1)
    end
    tokens = collect(Int, prompt_tokens)
    
    # Initial forward pass to fill cache
    logits = forward(reshape(copy(tokens), :, 1), ps, config; kv_cache=cache, cache_offset=0)
    cache.cache_len = length(tokens)
    
    for i in 1:max_tokens
        # Get next token logits (last position)
        next_logits = copy(logits[:, end, 1])
        
        # Temperature scaling
        if temperature > 0
            next_logits = next_logits ./ temperature
        end
        
# Top-k filtering
        if top_k > 0
            kth_val = partialsort(next_logits, top_k, rev=true)
            next_logits[next_logits .< kth_val] .= -Inf32
        end
        
        # Top-p (nucleus) sampling
        if top_p < 1.0f0
            sorted = sort(next_logits, rev=true)
            cumsum_probs = cumsum(softmax(sorted))
            cutoff_idx = findfirst(cumsum_probs .>= top_p)
            if cutoff_idx !== nothing
                cutoff_val = sorted[cutoff_idx]
                next_logits[next_logits .< cutoff_val] .= -Inf32
            end
        end
        
        # Sample with safe probability handling
        probs = softmax(next_logits)
        probs_vec = Vector(probs)
        
        # Diagnostic: Check probability distribution (Suppressed to debug - too noisy per token)
        # Top 10 tokens logged only on anomaly
        probs_sum = sum(probs_vec)
        if probs_sum < 0.5 || probs_sum > 1.5
            @warn "Prob sum anomaly: min=$(minimum(probs_vec)), max=$(maximum(probs_vec)), sum=$probs_sum"
        end
        
        # Replace any NaN/Inf with uniform distribution fallback
        if any(isnan.(probs_vec)) || any(isinf.(probs_vec))
            probs_vec = fill(1.0f0 / length(probs_vec), length(probs_vec))
        end

        next_token = sample(1:length(probs_vec), Weights(probs_vec))
        
        push!(tokens, next_token)
        
# Stop on EOS (assuming EOS token is 0 or 2)
        if next_token in [0, 2]
            break
        end

        # Forward only new token with cache
        new_token_matrix = reshape([next_token], :, 1)
        logits = forward(new_token_matrix, ps, config; kv_cache=cache, cache_offset=cache.cache_len)
        cache.cache_len += 1
    end
    
    return tokens
end

# ══════════════════════════════════════════════════════════════════════════════
# 10. HIGH-LEVEL GENERATION API
# ══════════════════════════════════════════════════════════════════════════════

function generate(ps, config, prompt::String;
                   max_tokens::Int=128, temperature::Float32=0.8f0, top_p::Float32=0.9f0,
                   tokenizer::Union{Nothing, BPETokenizer.Tokenizer}=nothing)
    """
    Generate text from a prompt using BPE tokenization.
    
    If no tokenizer is provided, uses simple byte-level fallback.
    """
    # Tokenize prompt
    if tokenizer !== nothing
        tokens = encode(tokenizer, prompt; add_special=true)
    else
        # Fallback byte-level tokenization (limited to vocab_size)
        bytes = codeunits(prompt)
        tokens = Int[min(Int(b), config.vocab_size - 1) for b in bytes]
        # Add BOS token
        pushfirst!(tokens, 2)  # <s> token
    end
    
    # Generate new tokens
    output_tokens = generate_cached(ps, config, tokens;
                                   max_tokens=max_tokens, temperature=temperature, top_p=top_p)
    
    # Decode output
    new_tokens = output_tokens[length(tokens)+1:end]
    
    if tokenizer !== nothing
        return decode(tokenizer, new_tokens; skip_special=true)
    else
        # Byte fallback decoding
        valid_bytes = UInt8.(clamp.(new_tokens, 0, 255))
        return String(valid_bytes)
    end
end

function generate_with_tokenizer(ps, config, tokenizer,
                                   prompt::String; max_tokens::Int=128, 
                                   temperature::Float32=0.8f0, top_p::Float32=0.9f0,
                                   external_cache=nothing)
    """
    Convenience function that always uses the provided BPE tokenizer.
    Returns decoded string output.
    """
    # 1. Fallback to generate() if tokenizer is missing
    if tokenizer === nothing
        return generate(ps, config, prompt; max_tokens=max_tokens, temperature=temperature, top_p=top_p)
    end

    # 2. Encode
    tokens = encode(tokenizer, prompt; add_special=true)

    # 3. Generate (Returns full sequence: prompt + generated)
    output_tokens = generate_cached(ps, config, tokens; 
                                    max_tokens=max_tokens, temperature=temperature,
                                    top_p=top_p,
                                    external_cache=external_cache)

    # 4. Decode (The Fix: Isolate generated tokens and decode)
    new_tokens = output_tokens[length(tokens)+1:end]
    return decode(tokenizer, new_tokens; skip_special=true)
  end

# ══════════════════════════════════════════════════════════════════════════════
# 11. MODEL PERSISTENCE (save/load params)
# ══════════════════════════════════════════════════════════════════════════════

# Save requires JLD2
save_params(ps, config, path::String) = begin
    mkpath(dirname(path))
    if !_has_jld2[]
        @error "JLD2 not available. Install with: ] add JLD2"
        return false
    end
    try
        JLD2.@save path ps config
        println("✅ Model saved to $path")
        true
    catch e
        @error "Failed to save model: $e"
        false
    end
end

# Load requires JLD2 - returns (ps, config) tuple
load_params(path::String) = begin
    if !isfile(path)
        error("Model file not found: $path")
    end
    if !_has_jld2[]
        error("JLD2 not available. Install with: ] add JLD2")
    end
    data = JLD2.load(path)
    ps = get(data, "ps", get(data, "model", nothing))
    config = get(data, "config", nothing)
    if ps === nothing
        error("No model parameters found in $path (expected key 'ps' or 'model')")
    end
    println("✅ Model loaded from $path")
    ps, config
end

# ══════════════════════════════════════════════════════════════════════════════
# 12. TOKENIZER INTEGRATION HELPERS
# ══════════════════════════════════════════════════════════════════════════════

function load_or_train_tokenizer(corpus_path::String, vocab_size::Int=32000;
                                 tokenizer_path::String="tokenizer.json")
    """
    Load existing tokenizer or train new one from corpus.
    """
    if isfile(tokenizer_path)
        println("Loading existing tokenizer from $tokenizer_path")
        return load_tokenizer(tokenizer_path)
    else
        println("Training new BPE tokenizer from corpus...")
        tokenizer = train_on_corpus(corpus_path, vocab_size; output_path=tokenizer_path)
        return tokenizer
    end
end

function encode_text(tokenizer, text::String; max_length::Int=1024)
    """
    Encode text to token IDs with truncation.
    """
    tokens = encode(tokenizer, text; add_special=true)
    if length(tokens) > max_length
        tokens = tokens[1:max_length]
        # Ensure we end with EOS if truncated
        tokens[end] = 3  # </s>
    end
    return tokens
end

function decode_tokens(tokenizer, tokens::Vector{Int})
    """
    Decode token IDs to text.
    """
    return decode(tokenizer, tokens; skip_special=true)
end

end # module SuperNano
