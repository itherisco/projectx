module VectorMemory

using LinearAlgebra
using Dates
using Serialization
using JSON

# ============================================================================
# Memory Types
# ============================================================================

struct MemoryEntry
    id::String
    content::String
    embedding::Vector{Float32}
    timestamp::DateTime
    metadata::Dict{String, Any}
end

mutable struct VectorIndex
    entries::Vector{MemoryEntry}
    dim::Int
    persistence_path::String
    index_file::String

    function VectorIndex(dim::Int, base_path::String="/tmp/itheris_memory/")
        if !isdir(base_path)
            mkpath(base_path)
        end
        index_file = joinpath(base_path, "sovereign_memory.jld2")

        # Real Persistence: Load from disk if exists
        entries = if isfile(index_file)
            try
                open(index_file, "r") do io
                    deserialize(io)
                end
            catch e
                @warn "Failed to load memory index, starting fresh" error=e
                Vector{MemoryEntry}()
            end
        else
            Vector{MemoryEntry}()
        end

        new(entries, dim, base_path, index_file)
    end
end

# ============================================================================
# Core Functions
# ============================================================================

"""
    add_memory!(index::VectorIndex, content::String, embedding::Vector{Float32}, metadata::Dict=Dict())

Adds a new entry and persists to disk.
"""
function add_memory!(index::VectorIndex, content::String, embedding::Vector{Float32}, metadata::Dict=Dict())
    if length(embedding) != index.dim
        throw(ArgumentError("Embedding dimension mismatch"))
    end

    norm_emb = embedding ./ (norm(embedding) + 1e-10)

    entry = MemoryEntry(
        string(Base.UUIDs.uuid4()),
        content,
        norm_emb,
        now(),
        metadata
    )

    push!(index.entries, entry)

    # Real Persistence: Synchronous Save for Sovereign Integrity
    save(index)

    return entry.id
end

function search(index::VectorIndex, query_embedding::Vector{Float32}, k::Int=5)
    if isempty(index.entries)
        return []
    end

    q_norm = query_embedding ./ (norm(query_embedding) + 1e-10)

    similarities = map(index.entries) do entry
        dot(q_norm, entry.embedding)
    end

    perm = sortperm(similarities, rev=true)
    top_k = perm[1:min(k, length(perm))]

    return [(entry=index.entries[i], score=similarities[i]) for i in top_k]
end

function save(index::VectorIndex)
    try
        open(index.index_file, "w") do io
            serialize(io, index.entries)
        end
        return true
    catch e
        @error "CRITICAL: Memory persistence failure" error=e
        return false
    end
end

export VectorIndex, add_memory!, search, save

end # module
