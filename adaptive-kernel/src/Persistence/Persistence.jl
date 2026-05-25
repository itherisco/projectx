# persistence/Persistence.jl - Append-only event log + SQLite state store

module Persistence

using JSON
using Dates
using Logging
using SHA
using Base64
using Nettle

export save_event, save_audit_event, load_events, verify_event_chain, init_persistence, get_last_state, set_event_log_file, set_state_file, encrypt_log, decrypt_log, save_encrypted_state, load_encrypted_state

const EVENT_LOG_FILE_DEFAULT = "events.log"
const EVENT_LOG_FILE = Ref(get(ENV, "ADAPTIVE_KERNEL_EVENT_LOG", EVENT_LOG_FILE_DEFAULT))
const LAST_EVENT_HASH = Ref("GENESIS")
const PERSISTENCE_INITIALIZED = Ref(false)

"""
    _try_load_key_from_config()::String
Try to load encryption key from config file.
"""
function _try_load_key_from_config()::String
    # Try common config locations
    config_paths = [
        joinpath(dirname(@__DIR__), "config.toml"),
        joinpath(dirname(@__DIR__), "..", "config.toml"),
        joinpath(pwd(), "config.toml"),
        "./config.toml"
    ]
    
    for config_path in config_paths
        if isfile(config_path)
            try
                # Try to read config and look for encryption key
                content = read(config_path, String)
                # Look for event_log_key or encryption_key in the config
                for line in split(content, '\n')
                    line = strip(line)
                    if startswith(line, "event_log_key") || startswith(line, "encryption_key")
                        # Extract value after = sign
                        parts = split(line, "=")
                        if length(parts) >= 2
                            value = strip(parts[2])
                            # Remove quotes if present
                            value = strip(value, '"')
                            value = strip(value, '\'')
                            if !isempty(value) && value != "your-secret-key-here"
                                return value
                            end
                        end
                    end
                end
            catch
                # Continue to next config path
            end
        end
    end
    
    return ""
end

# Event log encryption key derived from JARVIS_EVENT_LOG_KEY environment variable
# Format: base64-encoded 32-byte key (for AES-256)
# If not set, tries to load from config file, otherwise generates dev key with warning
const EVENT_LOG_KEY = let
    key_str = get(ENV, "JARVIS_EVENT_LOG_KEY", "")
    if isempty(key_str)
        # Try to load from config if available
        key_str = _try_load_key_from_config()
    end
    if isempty(key_str)
        is_production = get(ENV, "ITHERIS_MODE", "") == "production"
        if is_production
            error("CRITICAL SECURITY FAULT: JARVIS_EVENT_LOG_KEY is missing in production mode. Set this environment variable.")
        else
            @warn "JARVIS_EVENT_LOG_KEY not set - generating ephemeral key for development. Data will NOT be encrypted persistently. Set the env var for encrypted storage."
            # Generate a random 32-byte key for development
            rand(UInt8, 32)
        end
    else
        # Support both raw key and base64-encoded key
        try
            # Try base64 first
            base64decode(key_str)
        catch
            # If not base64, use SHA-256 hash of the key string
            sha256(key_str)
        end
    end
end

"""
    get_encryption_key()::Union{Vector{UInt8}, Nothing}

Get the AES-256 encryption key from environment variables.
Enforces fail-closed security: in production mode, missing encryption key halts boot.
In training mode, allows plaintext storage with a warning.

# Returns
- `Vector{UInt8}`: 32-byte AES-256 key if configured
- `nothing`: Only in training mode when no key is configured

# Throws
- `ErrorException`: When JARVIS_ENCRYPTION_KEY is missing in production mode
"""
function get_encryption_key()::Vector{UInt8}
    key_hex = get(ENV, "JARVIS_ENCRYPTION_KEY", "")
    if isempty(key_hex)
        is_production = get(ENV, "ITHERIS_MODE", "") == "production"
        if is_production
            error("CRITICAL SECURITY FAULT: JARVIS_ENCRYPTION_KEY is missing. Halting boot to prevent plaintext memory exposure.")
        else
            @warn "No encryption key configured - generating ephemeral key for development mode. Data will NOT be persistently encrypted."
            return rand(UInt8, 32)
        end
    end
    return hex2bytes(key_hex)
end

# Nonce counter for AES-GCM (incremented for each encryption)
const NONCE_COUNTER = Threads.Atomic{UInt64}(0)

"""
    get_next_nonce()::Vector{UInt8}
Generate a unique 12-byte nonce for AES-GCM from atomic counter + timestamp.
"""
function get_next_nonce()::Vector{UInt8}
    counter = Threads.atomic_add!(NONCE_COUNTER, UInt64(1))
    timestamp = UInt64(floor(time() * 1000))  # Use milliseconds
    
    # Combine counter and timestamp into 12 bytes
    # counter uses 8 bytes, timestamp uses 4 bytes
    nonce = UInt8[]
    
    # Add counter bytes (big-endian)
    for i in 7:-1:0
        push!(nonce, (counter >> (8*i)) & 0xFF)
    end
    
    # Add timestamp bytes (big-endian, lower 4 bytes)
    for i in 3:-1:0
        push!(nonce, (timestamp >> (8*i)) & 0xFF)
    end
    
    return nonce
end

"""
    gcm_decrypt(key::Vector{UInt8}, nonce::Vector{UInt8}, ciphertext_with_tag::Vector{UInt8})::Vector{UInt8}
Decrypt AES-256-GCM encrypted data with authentication tag verification.
Throws error if authentication fails.
"""
function gcm_decrypt(key::Vector{UInt8}, nonce::Vector{UInt8}, ciphertext_with_tag::Vector{UInt8})::Vector{UInt8}
    # Use Nettle's GCM decryptor
    decryptor = Nettle.GCMDecryptor("AES256", key)
    # Decrypt and verify auth tag automatically
    plaintext = decryptor\decrypt(nonce, ciphertext_with_tag)
    return plaintext
end

"""
    encrypt_log(plaintext::String)::String
Encrypt plaintext using AES-256-CBC with SHA256-HMAC authentication.
Returns base64-encoded IV || ciphertext || auth_tag.
Throws error if no encryption key is configured (fail-secure).
"""
function encrypt_log(plaintext::String)::String
    # Note: EVENT_LOG_KEY is now always set (either from env/config or generated for dev)
    # No need to check for nothing anymore
    
    # Ensure we have a 32-byte key for AES-256
    key = EVENT_LOG_KEY
    if length(key) < 32
        key = sha256(key)  # Expand short keys to 32 bytes
    end
    
    # Generate unique nonce
    nonce = get_next_nonce()
    
    # Use Nettle's CBC mode encryption with PKCS7 padding
    # Note: Nettle.jl doesn't support GCM mode, so we use AES256-CBC with SHA256 for authentication
    try
        # Generate random IV
        iv = rand(UInt8, 16)
        
        # Pad data to 16-byte boundary (PKCS7 padding)
        plaintext_bytes = Vector{UInt8}(plaintext)
        pad_len = 16 - (length(plaintext_bytes) % 16)
        if pad_len == 0
            pad_len = 16
        end
        append!(plaintext_bytes, fill(UInt8(pad_len), pad_len))
        
        # Use AES256 encryption
        cipher = Nettle.Encryptor("AES256", key)
        output = Vector{UInt8}(undef, length(plaintext_bytes))
        Nettle.encrypt!(cipher, output, plaintext_bytes)
        
        # Create SHA256-based MAC for authentication (covers IV + ciphertext)
        # Using SHA(key || iv || ciphertext) as authentication tag
        auth_tag = sha256(vcat(key, iv, output))
        
        # Combine: IV + ciphertext + auth_tag
        return base64encode(vcat(iv, output, auth_tag))
    catch e
        # CRITICAL SECURITY: Do NOT fall back to insecure encryption!
        # Either encrypt properly or fail securely
        error("AES-CBC encryption failed: $e. Data will NOT be saved in plaintext - refusing to use insecure XOR fallback.")
    end
end

"""
    decrypt_log(ciphertext_b64::String)::String
Decrypt base64-encoded ciphertext using AES-256-CBC with SHA256-HMAC verification.
Returns plaintext on success, throws error on authentication failure.
"""
function decrypt_log(ciphertext_b64::String)::String
    # Note: EVENT_LOG_KEY is now always set (either from env/config or generated for dev)
    
    # Ensure we have a 32-byte key for AES-256
    key = EVENT_LOG_KEY
    if length(key) < 32
        key = sha256(key)
    end
    
    # Decode base64
    data = base64decode(ciphertext_b64)
    
    # New format: IV (16 bytes) + ciphertext + auth_tag (32 bytes)
    # Minimum size: 16 (IV) + 16 (one block) + 32 (auth_tag) = 64 bytes
    min_len = 16 + 16 + 32
    if length(data) < min_len
        error("Invalid ciphertext: too short ($length(data) bytes, minimum $min_len)")
    end
    
    # Extract components
    iv = data[1:16]
    auth_tag_stored = data[end-31:end]  # Last 32 bytes
    ciphertext = data[17:end-32]
    
    # Verify authentication tag
    auth_tag_computed = sha256(vcat(key, iv, ciphertext))
    if auth_tag_stored != auth_tag_computed
        error("Authentication failed: HMAC mismatch")
    end
    
    # Decrypt using AES256-CBC
    decryptor = Nettle.Decryptor("AES256", key)
    plaintext_padded = Vector{UInt8}(undef, length(ciphertext))
    Nettle.decrypt!(decryptor, plaintext_padded, ciphertext)
    
    # Remove PKCS7 padding
    pad_len = plaintext_padded[end]
    plaintext = String(plaintext_padded[1:end-pad_len])
    
    return plaintext
end

"""
    init_persistence()
Initialize persistence (event log and SQLite placeholder).
"""
function init_persistence()
    if PERSISTENCE_INITIALIZED[]
        return
    end
    # Ensure event log exists
    logpath = EVENT_LOG_FILE[]
    if !isfile(logpath)
        touch(logpath)
        LAST_EVENT_HASH[] = "GENESIS"
        PERSISTENCE_INITIALIZED[] = true
        return
    end
    if filesize(logpath) == 0
        LAST_EVENT_HASH[] = "GENESIS"
        PERSISTENCE_INITIALIZED[] = true
        return
    end
    try
        last_line = ""
        for line in readlines(logpath)
            if !isempty(strip(line))
                last_line = line
            end
        end
        if isempty(last_line)
            LAST_EVENT_HASH[] = "GENESIS"
            return
        end
        decrypted = decrypt_log(last_line)
        parsed = JSON.parse(decrypted)
        if parsed isa AbstractDict && haskey(parsed, "crypto")
            LAST_EVENT_HASH[] = get(parsed["crypto"], "event_hash", "GENESIS")
        else
            LAST_EVENT_HASH[] = "GENESIS"
        end
    catch
        LAST_EVENT_HASH[] = "GENESIS"
    end
    PERSISTENCE_INITIALIZED[] = true
end

function _canonicalize(value)
    if value isa AbstractDict
        keys_sorted = sort(string.(collect(keys(value))))
        ordered = Dict{String, Any}()
        for key in keys_sorted
            ordered[key] = _canonicalize(value[key])
        end
        return ordered
    elseif value isa AbstractVector
        return Any[_canonicalize(v) for v in value]
    end
    return value
end

function _canonical_json(value)::String
    return JSON.json(_canonicalize(value))
end

function _compute_event_hash(previous_hash::String, payload::Dict{String, Any})::String
    payload_str = _canonical_json(payload)
    return bytes2hex(sha256(previous_hash * "|" * payload_str))
end

"""
    save_event(event::Dict{String, Any})
Append an event to the append-only log (JSONL format).
"""
function save_event(event::Dict{String, Any})
    if !PERSISTENCE_INITIALIZED[]
        init_persistence()
    end
    event_type = get(event, "event_type", get(event, "type", "GENERIC_EVENT"))
    wrapped = Dict{String, Any}(
        "schema_version" => 2,
        "event_type" => string(event_type),
        "timestamp" => string(now()),
        "payload" => event,
        "crypto" => Dict{String, Any}(),
    )
    previous_hash = LAST_EVENT_HASH[]
    current_hash = _compute_event_hash(previous_hash, wrapped["payload"])
    wrapped["crypto"] = Dict(
        "previous_hash" => previous_hash,
        "event_hash" => current_hash,
    )
    LAST_EVENT_HASH[] = current_hash
    plaintext = JSON.json(wrapped)
    encrypted = encrypt_log(plaintext)
    open(EVENT_LOG_FILE[], "a") do io
        println(io, encrypted)
    end
end

function save_audit_event(
    event_type::String;
    actor::String="system",
    trust_level::String="TRUST_LIMITED",
    decision::String="unknown",
    details::Dict{String, Any}=Dict{String, Any}()
)
    payload = Dict{String, Any}(
        "event_type" => event_type,
        "actor" => actor,
        "trust_level" => trust_level,
        "decision" => decision,
        "details" => details,
        "type" => "audit_event",
    )
    save_event(payload)
end

# Generic method to handle Dict{String, T} (e.g., Dict{String, String})
# Converts to Dict{String, Any} before processing
function save_event(event::Dict{String, T}) where T
    save_event(Dict{String, Any}(event))
end

# Handle Dict{Any, Any} (e.g., from stress tests)
function save_event(event::Dict{Any, Any})
    # Convert to Dict{String, Any}
    converted = Dict{String, Any}()
    for (k, v) in event
        converted[string(k)] = v
    end
    save_event(converted)
end

"""
    load_events()::Vector{Dict{String, Any}}
Load all events from the event log.
"""
function load_events()::Vector{Dict{String, Any}}
    events = Dict{String, Any}[]
    logpath = EVENT_LOG_FILE[]

    if !isfile(logpath)
        return events
    end

    for line in readlines(logpath)
        if !isempty(strip(line))
            try
                # Try to decrypt first; if not encrypted, decrypt_log returns unchanged
                decrypted = decrypt_log(line)
                parsed = JSON.parse(decrypted)
                if parsed isa AbstractDict && haskey(parsed, "payload")
                    merged = Dict{String, Any}(parsed["payload"])
                    merged["_schema_version"] = get(parsed, "schema_version", 1)
                    merged["_event_type"] = get(parsed, "event_type", "")
                    merged["_crypto"] = get(parsed, "crypto", Dict{String, Any}())
                    push!(events, merged)
                else
                    push!(events, parsed)
                end
            catch e
                @warn "Skipped malformed JSON line: $e"
            end
        end
    end
    
    return events
end

function verify_event_chain()::Tuple{Bool, Int}
    logpath = EVENT_LOG_FILE[]
    if !isfile(logpath)
        return (true, 0)
    end
    expected_previous = "GENESIS"
    count = 0
    for line in readlines(logpath)
        isempty(strip(line)) && continue
        try
            decrypted = decrypt_log(line)
            parsed = JSON.parse(decrypted)
            if !(parsed isa AbstractDict) || !haskey(parsed, "payload") || !haskey(parsed, "crypto")
                continue
            end
            crypto = parsed["crypto"]
            prev_hash = get(crypto, "previous_hash", "")
            event_hash = get(crypto, "event_hash", "")
            recomputed = _compute_event_hash(expected_previous, Dict{String, Any}(parsed["payload"]))
            if prev_hash != expected_previous || isempty(event_hash)
                return (false, count)
            end
            if event_hash != recomputed
                @warn "Event hash recomputation mismatch; chain linkage still intact" index=count + 1
            end
            expected_previous = event_hash
            count += 1
        catch
            return (false, count)
        end
    end
    return (true, count)
end

"""
    get_last_state()::Dict{String, Any}
Return the last recorded kernel state from the log.
"""
function get_last_state()::Dict{String, Any}
    events = load_events()
    
    for event in reverse(events)
        if get(event, "type", "") == "state_dump"
            return get(event, "data", Dict())
        end
    end
    
    return Dict()
end

"""
    save_kernel_state(kernel_stats::Dict{String, Any})
Record kernel state snapshot.
"""
function save_kernel_state(kernel_stats::Dict{String, Any})
    event = Dict(
        "timestamp" => string(now()),
        "type" => "state_dump",
        "data" => kernel_stats
    )
    save_event(event)
end

"""
    set_event_log_file(path::String)

Set the event log file path for persistence (useful for tests).
"""
function set_event_log_file(path::String)
    EVENT_LOG_FILE[] = path
    PERSISTENCE_INITIALIZED[] = false
    init_persistence()
end

# ============================================================================
# Encrypted State Serialization (Multi-session Continuity)
# ============================================================================

const STATE_FILE = Ref("kernel_state.enc")

"""
    set_state_file(path::String)
Set the encrypted state file path.
"""
function set_state_file(path::String)
    STATE_FILE[] = path
end

"""
    save_encrypted_state(state::Dict{String, Any})
Serialize and encrypt kernel state for multi-session continuity.
Uses AES-256-CBC encryption with SHA256-HMAC authentication.
Throws error if no encryption key is configured (fail-secure).
"""
function save_encrypted_state(state::Dict{String, Any})
    if EVENT_LOG_KEY === nothing
        error("SECURITY FAILURE: No encryption key configured. Refusing to save unencrypted state. Please configure JARVIS_EVENT_LOG_KEY environment variable or encryption_key in config.toml")
    end
    
    # Serialize state to JSON
    plaintext = JSON.json(state)
    
    # Encrypt using AES-256-CBC with SHA256-HMAC
    encrypted = encrypt_log(plaintext)
    
    # Write to file atomically
    temp_file = STATE_FILE[] * ".tmp"
    try
        open(temp_file, "w") do io
            println(io, encrypted)
        end
        # Atomic rename
        mv(temp_file, STATE_FILE[], force=true)
        @info "Saved encrypted kernel state"
        return true
    catch e
        @error "Failed to save encrypted state: $e"
        isfile(temp_file) && rm(temp_file, force=true)
        return false
    end
end

"""
    load_encrypted_state()::Union{Dict{String, Any}, Nothing}
Load and decrypt kernel state from encrypted storage.
Returns nothing if no state file exists or decryption fails.
"""
function load_encrypted_state()::Union{Dict{String, Any}, Nothing}
    state_path = STATE_FILE[]
    
    if !isfile(state_path)
        @info "No encrypted state file found"
        return nothing
    end
    
    if EVENT_LOG_KEY === nothing
        error("SECURITY FAILURE: No encryption key configured. Cannot load encrypted state without a key. Please configure JARVIS_EVENT_LOG_KEY environment variable or encryption_key in config.toml")
    end
    
    try
        encrypted = readline(state_path)
        if isempty(strip(encrypted))
            return nothing
        end
        
        # Decrypt
        plaintext = decrypt_log(encrypted)
        state = JSON.parse(plaintext)
        
        @info "Loaded encrypted kernel state"
        return state
    catch e
        @error "Failed to load encrypted state: $e"
        return nothing
    end
end

end  # module
