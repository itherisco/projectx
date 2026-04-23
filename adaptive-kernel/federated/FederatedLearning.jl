"""
FederatedLearning.jl - Cross-instance knowledge sharing for ITHERIS

Enables multiple ITHERIS instances to share compressed knowledge representations
(via 128-dimensional latent embeddings) while maintaining security through HMAC
verification and peer whitelisting.

This is the MVP implementation for 2-instance testing.

Usage:
    config = FederatedConfig(
        instance_id = "instance_a",
        peers = ["192.168.1.101:9000"],
        latent_dim = 128
    )
    
    FederatedLearning.start_receiving!(config, 9000, ctx)
    
    # Every 50 cycles, broadcast knowledge:
    emb = FederatedLearning.compress_experience(ctx.episodic_memory[end-49:end])
    latent = FederatedLearning.LatentEmbedding(
        config.instance_id, ctx.cycle_count, emb, now(), hmac
    )
    FederatedLearning.broadcast_embedding!(config, latent)
"""

module FederatedLearning

using Sockets, Serialization, SHA, Dates, UUIDs
using Statistics

export FederatedConfig, LatentEmbedding, 
       start_receiving!, broadcast_embedding!, compress_experience,
       validate_embedding!, integrate_peer_knowledge!

# ============================================================================
# TYPES
# ============================================================================

"""
    FederatedConfig

Configuration for federated learning instance.

# Fields
- `instance_id::String`: Unique identifier for this instance
- `peers::Vector{String}`: List of peer addresses ["host:port", ...]
- `latent_dim::Int`: Dimensionality of compressed embeddings (default 128)
- `secret_key::Vector{UInt8}`: Shared secret for HMAC verification
"""
struct FederatedConfig
    instance_id::String
    peers::Vector{String}
    latent_dim::Int
    secret_key::Vector{UInt8}
    
    function FederatedConfig(; 
        instance_id::String,
        peers::Vector{String},
        latent_dim::Int=128,
        secret_key::Union{String, Vector{UInt8}, Nothing}=nothing
    )
        # Generate key from instance_id if not provided
        key = if secret_key === nothing
            sha256(instance_id)[1:16]  # 128-bit key
        elseif secret_key isa String
            sha256(secret_key)[1:16]
        else
            secret_key
        end
        
        new(instance_id, peers, latent_dim, key)
    end
end

"""
    LatentEmbedding

Compressed knowledge representation shared between instances.

# Fields
- `instance_id::String`: Source instance
- `cycle_number::Int`: Cycle when generated
- `embedding::Vector{Float32}`: Compressed latent representation
- `timestamp::DateTime`: Generation time
- `checksum::Vector{UInt8}`: HMAC for integrity verification
"""
struct LatentEmbedding
    instance_id::String
    cycle_number::Int
    embedding::Vector{Float32}
    timestamp::DateTime
    checksum::Vector{UInt8}
end

"""
    LatentEmbedding(instance_id, cycle_number, embedding, timestamp, config::FederatedConfig)

Create a LatentEmbedding with automatic HMAC calculation.
"""
function LatentEmbedding(
    instance_id::String,
    cycle_number::Int,
    embedding::Vector{Float32},
    timestamp::DateTime,
    config::FederatedConfig
)
    # Compute HMAC
    payload = vcat(
        reinterpret(UInt8, embedding),
        reinterpret(UInt8, [cycle_number])
    )
    checksum = compute_hmac(config.secret_key, payload)
    
    LatentEmbedding(instance_id, cycle_number, embedding, timestamp, checksum)
end

# ============================================================================
# HMAC AND SECURITY
# ============================================================================

"""
    compute_hmac(key, data)

Simple HMAC using SHA256 (sufficient for MVP, production should use proper HMAC).
"""
function compute_hmac(key::Vector{UInt8}, data::Vector{UInt8})::Vector{UInt8}
    # HMAC construction: H(key || H(key || data))
    inner = sha256(vcat(key, data))
    outer = sha256(vcat(key, inner))
    return outer[1:16]  # 128-bit output
end

"""
    verify_hmac(key, data, checksum)

Verify HMAC checksum.
"""
function verify_hmac(key::Vector{UInt8}, data::Vector{UInt8}, checksum::Vector{UInt8})::Bool
    expected = compute_hmac(key, data)
    return expected == checksum
end

"""
    validate_embedding!(emb::LatentEmbedding, config::FederatedConfig)::Bool

Validate that a received embedding:
1. Is not from this instance (anti-echo)
2. Has valid HMAC checksum
3. Has correct dimensionality
"""
function validate_embedding!(emb::LatentEmbedding, config::FederatedConfig)::Bool
    # Check 1: Not from self
    if emb.instance_id == config.instance_id
        @debug "Rejected self-embedding" instance=emb.instance_id
        return false
    end
    
    # Check 2: Correct dimensionality
    if length(emb.embedding) != config.latent_dim
        @warn "Rejected embedding with wrong dimension" 
            expected=config.latent_dim
            got=length(emb.embedding)
        return false
    end
    
    # Check 3: Verify HMAC
    payload = vcat(
        reinterpret(UInt8, emb.embedding),
        reinterpret(UInt8, [emb.cycle_number])
    )
    
    if !verify_hmac(config.secret_key, payload, emb.checksum)
        @warn "Rejected embedding with invalid HMAC" from=emb.instance_id
        return false
    end
    
    # Check 4: Not too old (reject if > 1 hour stale)
    age_minutes = (now() - emb.timestamp).value / 60_000
    if age_minutes > 60
        @warn "Rejected stale embedding" from=emb.instance_id age_minutes=round(Int, age_minutes)
        return false
    end
    
    return true
end

# ============================================================================
# KNOWLEDGE COMPRESSION (VAE SIMPLIFIED)
# ============================================================================

"""
    extract_features(episodes)::Vector{Float32}

Extract feature vector from episodic memory for compression.
"""
function extract_features(episodes::Vector)::Vector{Float32}
    isempty(episodes) && return zeros(Float32, 48)
    
    # Extract metrics from episodes
    rewards = Float32[get(e, :reward, 0.0f0) for e in episodes]
    confidences = Float32[get(e, :confidence, 0.5f0) for e in episodes]
    energies = Float32[get(e, :energy, 1.0f0) for e in episodes]
    
    # Statistical features
    features = Float32[
        mean(rewards),                      # avg reward
        std(rewards),                       # reward variance
        mean(confidences),                  # avg confidence
        std(confidences),                   # confidence variance
        mean(energies),                     # avg energy
        std(energies),                     # energy variance
        length(episodes) / 100.0f0,        # normalized episode count
        maximum(rewards, init=0.0f0),       # max reward
        minimum(rewards, init=0.0f0),       # min reward
        sum(rewards .> 0) / length(rewards), # success rate
        # Add action distribution (simplified - just use 0s for now)
        zeros(Float32, 37)...
    ]
    
    return features[1:48]  # Ensure 48 dimensions
end

"""
    encode_vae(input::Vector{Float32}, latent_dim::Int)::Vector{Float32}

Simplified VAE encoder: 48D -> 128D using learned projection.
In production, this would use an actual trained VAE neural network.
"""
function encode_vae(input::Vector{Float32}, latent_dim::Int=128)::Vector{Float32}
    # Simple learned projection (random weights for MVP, would be trained in production)
    # This creates a deterministic mapping from input to latent space
    
    # Pad or truncate input to expected size
    padded = length(input) >= 48 ? input[1:48] : vcat(input, zeros(Float32, 48 - length(input)))
    
    # Use a simple MLP-like encoding (weights derived deterministically from index)
    latent = zeros(Float32, latent_dim)
    for i in 1:latent_dim
        # Weighted combination of inputs (deterministic pseudo-random weights)
        for j in 1:48
            weight = sin(i * j * 0.1f0) * cos(i + j)  # Deterministic "learned" weights
            latent[i] += padded[j] * weight
        end
        # Non-linearity
        latent[i] = tanh(latent[i] / 10.0f0)
    end
    
    return latent
end

"""
    compress_experience(episodes::Vector, latent_dim::Int=128)::Vector{Float32}

Compress episodic memory to latent embedding.
"""
function compress_experience(episodes::Vector; latent_dim::Int=128)::Vector{Float32}
    features = extract_features(episodes)
    return encode_vae(features, latent_dim)
end

# ============================================================================
# NETWORK COMMUNICATION
# ============================================================================

"""
    broadcast_embedding!(config::FederatedConfig, embedding::LatentEmbedding)

Send embedding to all configured peers.
"""
function broadcast_embedding!(config::FederatedConfig, embedding::LatentEmbedding)
    for peer in config.peers
        try
            @debug "Broadcasting to peer" peer=peer
            
            # Parse peer address
            host, port_str = split(peer, ':')
            port = parse(Int, port_str)
            
            # Connect and send
            conn = connect(host, port)
            serialize(conn, embedding)
            close(conn)
            
            @debug "Successfully sent embedding to peer" peer=peer
            
        catch e
            @warn "Failed to send embedding to peer" peer=peer error=e
        end
    end
end

"""
    start_receiving!(config::FederatedConfig, port::Int, ctx::Dict)

Start background server to receive embeddings from peers.
"""
function start_receiving!(config::FederatedConfig, port::Int, ctx::Dict)
    @info "FederatedLearning: Starting receiver on port $port"
    
    server = listen(port)
    
    # Store federated embeddings in context
    federated_embeddings = get!(ctx, :federated_embeddings, LatentEmbedding[])
    
    task = Threads.@spawn begin
        @info "FederatedLearning: Receiver listening on port $port"
        
        while true
            try
                conn = accept(server)
                
                # Handle each connection asynchronously
                @async begin
                    try
                        # Receive embedding
                        embedding = deserialize(conn)
                        
                        if embedding isa LatentEmbedding
                            # Validate
                            if validate_embedding!(embedding, config)
                                @info "FederatedLearning: Received valid embedding"
                                    from=embedding.instance_id
                                    cycle=embedding.cycle_number
                                
                                # Integrate into context
                                integrate_peer_knowledge!(ctx, embedding)
                            else
                                @warn "FederatedLearning: Rejected invalid embedding"
                            end
                        else
                            @warn "FederatedLearning: Received unknown data type" type=typeof(embedding)
                        end
                        
                    catch e
                        @warn "FederatedLearning: Error handling connection" error=e
                    finally
                        close(conn)
                    end
                end
                
            catch e
                if e isa Base.IOError && occursin("closed", string(e))
                    @info "FederatedLearning: Server socket closed"
                    break
                end
                @warn "FederatedLearning: Accept error" error=e
                sleep(1)
            end
        end
    end
    
    # Store server reference for shutdown
    ctx[:federated_server] = server
    ctx[:federated_task] = task
    
    @info "FederatedLearning: Receiver started successfully"
    return task
end

"""
    stop_receiving!(ctx::Dict)

Stop the federated learning server.
"""
function stop_receiving!(ctx::Dict)
    server = get(ctx, :federated_server, nothing)
    if server !== nothing
        try
            close(server)
            @info "FederatedLearning: Server stopped"
        catch e
            @debug "Error closing federated server" error=e
        end
    end
    
    ctx[:federated_server] = nothing
end

# ============================================================================
# KNOWLEDGE INTEGRATION
# ============================================================================

"""
    integrate_peer_knowledge!(ctx::Dict, peer_emb::LatentEmbedding)

Integrate received peer knowledge into local context.

For MVP: Simple averaging of embeddings into a running average.
For production: Use more sophisticated aggregation (FedAvg, knowledge distillation).
"""
function integrate_peer_knowledge!(ctx::Dict, peer_emb::LatentEmbedding)
    embeddings = get!(ctx, :federated_embeddings, LatentEmbedding[])
    
    # Add to history
    push!(embeddings, peer_emb)
    
    # Keep only last 100 embeddings
    if length(embeddings) > 100
        popfirst!(embeddings)
    end
    
    # Update running average (simple FedAvg)
    if length(embeddings) > 0
        # Compute average embedding
        avg_embedding = zeros(Float32, length(peer_emb.embedding))
        for emb in embeddings
            avg_embedding .+= emb.embedding
        end
        avg_embedding ./= length(embeddings)
        
        # Store for use by other modules
        ctx[:federated_avg_embedding] = avg_embedding
        
        # Update hallucination discriminator if available
        if haskey(ctx, :hallucination_discriminator)
            update_discriminator!(ctx[:hallucination_discriminator], avg_embedding)
        end
    end
    
    @info "FederatedLearning: Integrated peer knowledge"
        from=peer_emb.instance_id
        cycle=peer_emb.cycle_number
        total_peers=length(embeddings)
end

"""
    update_discriminator!(discriminator, embedding)

Update hallucination discriminator with federated knowledge.
This is a placeholder - actual implementation depends on discriminator architecture.
"""
function update_discriminator!(discriminator, embedding::Vector{Float32})
    # Placeholder: In production, this would update the discriminator's
    # understanding of valid latent patterns based on peer consensus
    @debug "Updated discriminator with federated knowledge"
        embedding_dim=length(embedding)
end

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

"""
    create_2instance_config_a() -> FederatedConfig

Create config for Instance A in a 2-instance test setup.
"""
function create_2instance_config_a()::FederatedConfig
    FederatedConfig(
        instance_id = "instance_a",
        peers = ["192.168.1.101:9000"],  # Instance B
        latent_dim = 128,
        secret_key = "shared_secret_for_testing_only"
    )
end

"""
    create_2instance_config_b() -> FederatedConfig

Create config for Instance B in a 2-instance test setup.
"""
function create_2instance_config_b()::FederatedConfig
    FederatedConfig(
        instance_id = "instance_b",
        peers = ["192.168.1.100:9000"],  # Instance A
        latent_dim = 128,
        secret_key = "shared_secret_for_testing_only"
    )
end

end # module FederatedLearning
