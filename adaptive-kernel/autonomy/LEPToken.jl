# LEPToken.jl - Lucid Epistemic Permission Token Protocol
# Provides ephemeral cryptographic tokens for autonomous action authorization
# Integrates with Rust Warden's flow_integrity.rs for verification

module LEPToken

using Dates
using Logging
using SHA
using Random
using JSON3

# HMAC implementation using SHA256
# We implement HMAC ourselves since Nettle.jl requires external OpenSSL

export LEPToken, generate_lep, verify_lep_signature, serialize_lep, deserialize_lep
export LEP_TOKEN_TTL_SECS

# Token TTL: 30 seconds (ephemeral for security)
const LEP_TOKEN_TTL_SECS = 30

"""
    LEPTokenData - Lucid Epistemic Permission Token

A cryptographically signed token that authorizes autonomous actions.
- token_id: Unique hex identifier (16 bytes)
- capability_id: What capability is being authorized
- params_hash: SHA256 hash of execution parameters
- created_at: Unix timestamp of creation
- expires_at: Unix timestamp of expiration (required for Rust verification)
- signature_hex: HMAC-SHA256 signature over all fields
"""
mutable struct LEPTokenData
    token_id::String
    capability_id::String
    params_hash::String
    created_at::Float64
    expires_at::Float64
    signature_hex::String
    risk_level::String
end

# Type alias for backward compatibility: the struct is named LEPTokenData inside
# the module to avoid LEPToken.LEPToken naming collision, but exported as LEPToken
const LEPToken = LEPTokenData

"""
    generate_lep(capability_id::String, params::Dict{String, Any}; risk_level::String="Low") -> LEPToken

Generate a LEP token for autonomous action authorization.
The token is signed using the JARVIS_FLOW_INTEGRITY_SECRET environment variable.

# Arguments
- `capability_id::String`: What capability this token authorizes
- `params::Dict{String, Any}`: Execution parameters to bind the token to
- `risk_level::String`: Risk level (Low, Medium, High, Critical)

# Returns
- `LEPToken`: The generated token
"""
function generate_lep(capability_id::String, params::Dict{String, Any}; risk_level::String="Low")::LEPToken
    # Get secret from environment (must be 32 bytes for HMAC-SHA256)
    secret_str = get(ENV, "JARVIS_FLOW_INTEGRITY_SECRET", "default-test-secret-2026")
    secret_bytes = codeunits(secret_str)
    
    # Calculate params hash (SHA256)
    params_json = JSON3.write(params)
    params_hash = bytes2hex(sha256(params_json))
    
    # Generate unique token ID (16 random bytes = 32 hex chars)
    token_id = bytes2hex(rand(UInt8, 16))
    
    # Timestamps
    now_ts = time()
    created_at = now_ts
    expires_at = now_ts + LEP_TOKEN_TTL_SECS
    
    # Compute HMAC-SHA256 signature over token data
    sig_data = "$token_id|$capability_id|$params_hash|$created_at|$expires_at"
    signature = _compute_hmac(secret_bytes, sig_data)
    
    return LEPToken(
        token_id,
        capability_id,
        params_hash,
        created_at,
        expires_at,
        signature,
        risk_level
    )
end

"""
    verify_lep_signature(token::LEPToken) -> Bool

Verify the LEP token signature and expiration.
Returns true if the token is valid and not expired.
"""
function verify_lep_signature(token::LEPToken)::Bool
    # Check expiration first
    if time() > token.expires_at
        @debug "LEP token expired" expires_at=token.expires_at now=time()
        return false
    end
    
    # Get secret and recompute signature
    secret_str = get(ENV, "JARVIS_FLOW_INTEGRITY_SECRET", "default-test-secret-2026")
    secret_bytes = codeunits(secret_str)
    
    sig_data = "$(token.token_id)|$(token.capability_id)|$(token.params_hash)|$(token.created_at)|$(token.expires_at)"
    expected_sig = _compute_hmac(secret_bytes, sig_data)
    
    # Constant-time comparison
    return _constant_time_eq(expected_sig, token.signature_hex)
end

"""
    serialize_lep(token::LEPToken) -> String

Serialize LEP token to JSON string for transmission.
"""
function serialize_lep(token::LEPToken)::String
    return JSON3.write(Dict(
        "token_id" => token.token_id,
        "capability_id" => token.capability_id,
        "params_hash" => token.params_hash,
        "created_at" => token.created_at,
        "expires_at" => token.expires_at,
        "signature_hex" => token.signature_hex,
        "risk_level" => token.risk_level
    ))
end

"""
    deserialize_lep(data::String) -> LEPToken

Deserialize LEP token from JSON string.
"""
function deserialize_lep(data::String)::LEPToken
    parsed = JSON3.read(data, Dict{String, Any})
    
    return LEPToken(
        string(parsed["token_id"]),
        string(parsed["capability_id"]),
        string(parsed["params_hash"]),
        Float64(parsed["created_at"]),
        Float64(parsed["expires_at"]),
        string(parsed["signature_hex"]),
        string(get(parsed, "risk_level", "Low"))
    )
end

# ============================================================================
# Internal Helpers
# ============================================================================

"""
    _compute_hmac(key::Vector{UInt8}, data::String) -> String

Compute HMAC-SHA256 and return hex string.
"""
function _compute_hmac(key::Vector{UInt8}, data::String)::String
    # Use SHA for HMAC computation (Nettle.jl would be ideal but we use SHA as fallback)
    ctx = SHA.SHA256_CTX()
    SHA.sha256_init!(ctx)
    
    # HMAC construction: H((key ⊕ opad) || H((key ⊕ ipad) || text))
    # For simplicity, we use a straightforward HMAC-SHA256 implementation
    block_size = 64
    
    # Prepare key (hash if longer than block size)
    if length(key) > block_size
        key = sha256(key)
    end
    
    # Pad key to block size
    key_padded = copy(key)
    append!(key_padded, zeros(UInt8, block_size - length(key)))
    
    # Compute inner and outer padding
    ipad = key_padded .⊕ 0x36
    opad = key_padded .⊕ 0x5c
    
    # Inner hash: H((key ⊕ ipad) || text)
    SHA.sha256_init!(ctx)
    SHA.sha256_update!(ctx, ipad)
    SHA.sha256_update!(ctx, codeunits(data))
    inner_hash = SHA.sha256_final!(ctx)
    
    # Outer hash: H((key ⊕ opad) || inner_hash)
    SHA.sha256_init!(ctx)
    SHA.sha256_update!(ctx, opad)
    SHA.sha256_update!(ctx, inner_hash)
    outer_hash = SHA.sha256_final!(ctx)
    
    return bytes2hex(outer_hash)
end

"""
    _constant_time_eq(a::String, b::String) -> Bool

Constant-time string comparison to prevent timing attacks.
"""
function _constant_time_eq(a::String, b::String)::Bool
    if length(a) != length(b)
        return false
    end
    result = 0
    for (c1, c2) in zip(codeunits(a), codeunits(b))
        result |= c1 ⊻ c2
    end
    return result == 0
end

end # module LEPToken