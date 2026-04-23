# NanoLLM.jl — Sovereign LLM Core
# Deps: NNlib, Random, Statistics
# No Lux dependency — avoids API version churn.
# All weights live in plain Julia NamedTuples (Zygote-differentiable).

module NanoLLM

using NNlib, Random, Statistics

export LLMConfig, init_params, forward, cross_entropy_loss, count_params

# ══════════════════════════════════════════════════════════════════════════════
# 1. CONFIGURATION
#    Tuned for ≤4 GB RAM. Character-level tokenizer keeps vocab tiny.
#    embed_dim must be divisible by num_heads (64 ÷ 4 = 16 per head).
# ══════════════════════════════════════════════════════════════════════════════
Base.@kwdef struct LLMConfig
    vocab_size::Int  = 256   # ASCII char-level — covers any UTF-8 byte stream
    max_seq_len::Int = 128   # Short context: limits KV memory during backprop
    embed_dim::Int   = 64    # 64-dim residual stream
    num_heads::Int   = 4     # head_dim = 64 ÷ 4 = 16
    num_layers::Int  = 2     # Shallow = less activation memory during training
    ff_mult::Int     = 4     # FFN hidden dim = 4 × 64 = 256
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. PARAMETER INITIALISATION
#    Returns a nested NamedTuple of Float32 arrays — no boxing, no GC pressure.
#    Glorot uniform for weight matrices; ones for norm scales; zeros for biases.
# ══════════════════════════════════════════════════════════════════════════════
function _glorot(rng, out, inp)
    lim = sqrt(6f0 / Float32(out + inp))
    return (rand(rng, Float32, out, inp) .* 2lim) .- lim
end

function _init_block(rng, config::LLMConfig)
    d, dff = config.embed_dim, config.embed_dim * config.ff_mult
    return (
        attn = (
            q = _glorot(rng, d, d),
            k = _glorot(rng, d, d),
            v = _glorot(rng, d, d),
            o = _glorot(rng, d, d),
        ),
        ff = (
            w1 = _glorot(rng, dff, d),
            b1 = zeros(Float32, dff, 1, 1),   # broadcast over (seq, batch)
            w2 = _glorot(rng, d, dff),
            b2 = zeros(Float32, d, 1, 1),
        ),
        rn1 = ones(Float32, d, 1, 1),          # pre-attn RMSNorm scale
        rn2 = ones(Float32, d, 1, 1),          # pre-FFN  RMSNorm scale
    )
end

function init_params(rng::AbstractRNG, config::LLMConfig)
    d, V, L = config.embed_dim, config.vocab_size, config.num_layers
    return (
        embed    = randn(rng, Float32, d, V) .* 0.02f0,
        blocks   = Tuple(_init_block(rng, config) for _ in 1:L),
        rn_final = ones(Float32, d, 1, 1),
        lm_head  = randn(rng, Float32, V, d) .* 0.02f0,
    )
end

# Quick parameter count for sanity-checking memory footprint
function count_params(ps)
    _count(x::AbstractArray)              = length(x)
    _count(x::Union{NamedTuple, Tuple})   = sum(_count(v) for v in values(x))
    _count(::Any)                         = 0
    return _count(ps)
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. PRIMITIVES
# ══════════════════════════════════════════════════════════════════════════════

# RMSNorm — cheaper than LayerNorm (no mean subtraction), Zygote-friendly.
# x: (d, seq, batch)   scale: (d, 1, 1)
function _rms_norm(x::AbstractArray, scale::AbstractArray; ε=1f-6)
    rms = sqrt.(mean(x .^ 2; dims=1) .+ ε)
    return scale .* (x ./ rms)
end

# Causal mask: block key positions i > j (future tokens).
# Returns (seq, seq, 1) — broadcasts over the head-batch dimension.
# FIXED: Use non-mutating construction for Zygote compatibility.
function _causal_mask(seq_len::Int)
    # Create upper triangular mask (excluding diagonal) using broadcasting
    i = reshape(1:seq_len, :, 1)
    j = reshape(1:seq_len, 1, :)
    mask = ifelse.(i .> j, -Inf32, Float32(0))
    return reshape(mask, seq_len, seq_len, 1)
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. MULTI-HEAD CAUSAL SELF-ATTENTION
#    BUG FIX vs original: original projected Q/K/V but never split into heads,
#    so it was really single-head attention despite claiming num_heads > 1.
#    This version properly reshapes into (head_dim, seq, h*batch) before scoring.
# ══════════════════════════════════════════════════════════════════════════════
function _attention(x::AbstractArray, ps_attn, config::LLMConfig)
    d, h   = config.embed_dim, config.num_heads
    dh     = d ÷ h
    S, B   = size(x, 2), size(x, 3)

    # Linear projections: W is (d,d), x reshaped to (d, S*B)
    proj = W -> reshape(W * reshape(x, d, S * B), d, S, B)
    q, k, v = proj(ps_attn.q), proj(ps_attn.k), proj(ps_attn.v)

    # Split into heads: (d, S, B) → (dh, S, h*B)
    split = t -> reshape(permutedims(reshape(t, dh, h, S, B), (1, 3, 2, 4)), dh, S, h * B)
    q, k, v = split(q), split(k), split(v)

    # Scaled dot-product attention + causal mask
    scale  = Float32(1 / sqrt(dh))
    scores = batched_mul(batched_adjoint(k), q) .* scale   # (S, S, h*B)
    scores = scores .+ _causal_mask(S)
    attn_w = softmax(scores; dims=1)

    # Weighted sum → merge heads back: (dh, S, h*B) → (d, S, B)
    ctx = batched_mul(v, attn_w)
    ctx = reshape(permutedims(reshape(ctx, dh, S, h, B), (1, 3, 2, 4)), d, S, B)

    # Output projection
    return reshape(ps_attn.o * reshape(ctx, d, S * B), d, S, B)
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. FEED-FORWARD NETWORK
# ══════════════════════════════════════════════════════════════════════════════
function _ffn(x::AbstractArray, ps_ff, config::LLMConfig)
    d, dff = config.embed_dim, config.embed_dim * config.ff_mult
    S, B   = size(x, 2), size(x, 3)

    h   = gelu.(reshape(ps_ff.w1 * reshape(x, d, S * B), dff, S, B) .+ ps_ff.b1)
    out = reshape(ps_ff.w2 * reshape(h, dff, S * B), d, S, B) .+ ps_ff.b2
    return out
end

# ══════════════════════════════════════════════════════════════════════════════
# 6. TRANSFORMER BLOCK  (pre-norm: norm → sublayer → residual)
# ══════════════════════════════════════════════════════════════════════════════
function _transformer_block(x::AbstractArray, ps_block, config::LLMConfig)
    x = x .+ _attention(_rms_norm(x, ps_block.rn1), ps_block.attn, config)
    x = x .+ _ffn(_rms_norm(x, ps_block.rn2), ps_block.ff, config)
    return x
end

# ══════════════════════════════════════════════════════════════════════════════
# 7. FULL FORWARD PASS
#    token_ids: (seq_len, batch_size)  — Integer matrix
#    returns logits: (vocab_size, seq_len, batch_size)
#
#    foldl over ps.blocks is idiomatic for Zygote — it unrolls the loop into
#    a static computation graph with no dynamic control flow surprises.
# ══════════════════════════════════════════════════════════════════════════════
function forward(token_ids::AbstractMatrix{<:Integer}, ps, config::LLMConfig)
    d, S, B = config.embed_dim, size(token_ids, 1), size(token_ids, 2)

    # Embedding lookup: gather columns from (d, V) embed table
    x = reshape(ps.embed[:, vec(token_ids)], d, S, B)

    # Stack of transformer blocks — foldl is Zygote-safe
    x = foldl((acc, blk) -> _transformer_block(acc, blk, config), ps.blocks; init=x)

    # Final norm + unembedding
    x_n    = _rms_norm(x, ps.rn_final)
    logits = reshape(ps.lm_head * reshape(x_n, d, S * B), config.vocab_size, S, B)
    return logits
end

# ══════════════════════════════════════════════════════════════════════════════
# 8. LOSS FUNCTION  (cross-entropy, Zygote-differentiable)
#    logits:  (V, seq_len, batch)
#    targets: (seq_len, batch)  — Integer matrix of next-token IDs
# ══════════════════════════════════════════════════════════════════════════════
function cross_entropy_loss(logits::AbstractArray, targets::AbstractMatrix{<:Integer})
    V, S, B = size(logits)
    
    # Clamp targets to valid range [1, vocab_size]
    targets_clamped = clamp.(targets, 1, V)

    # Numerically stable log-sum-exp along vocab dim
    m   = maximum(logits; dims=1)                    # (1, S, B)
    lse = m .+ log.(sum(exp.(logits .- m); dims=1))  # (1, S, B)

    # Accumulate NLL over all (t, b) positions
    nll = zero(eltype(logits))
    for b in 1:B, t in 1:S
        nll = nll + lse[1, t, b] - logits[targets_clamped[t, b], t, b]
    end
    return nll / Float32(S * B)
end

end # module NanoLLM
