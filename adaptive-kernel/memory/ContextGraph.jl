# adaptive-kernel/memory/ContextGraph.jl - Long-Term Relational Memory
# Implements entity-relationship graph for Level 4 Autonomy

module ContextGraph

using JSON
using Dates
using UUIDs

# Forward declaration or relative import for Persistence if needed
# Since it is in a separate directory, we might need to handle it carefully
# For now, we assume it can be included or used via the parent module

export Entity, Relationship, ContextGraphStore,
       add_entity!, add_relationship!, query_context,
       save_context_graph, load_context_graph

"""
    Entity - A persistent person, place, or concept
"""
struct Entity
    id::String
    name::String
    type::String  # :person, :location, :project, :concept
    metadata::Dict{String, Any}
end

"""
    Relationship - A link between two entities
"""
struct Relationship
    source_id::String
    target_id::String
    type::String  # :colleague, :located_at, :part_of, :collaborates_on
    metadata::Dict{String, Any}
end

"""
    ContextGraphStore - Long-term relational memory store
"""
mutable struct ContextGraphStore
    entities::Dict{String, Entity}
    relationships::Vector{Relationship}
    last_updated::DateTime

    ContextGraphStore() = new(Dict{String, Entity}(), Relationship[], now())
end

"""
    add_entity!(store, name, type, metadata)
Add or update an entity in the graph.
"""
function add_entity!(store::ContextGraphStore, name::String, type::String, metadata::Dict{String, Any}=Dict{String, Any}())
    id = string(uuid4())
    # Check if entity with same name and type already exists (simple deduplication)
    for (eid, e) in store.entities
        if e.name == name && e.type == type
            id = eid
            break
        end
    end

    entity = Entity(id, name, type, metadata)
    store.entities[id] = entity
    store.last_updated = now()
    return id
end

"""
    add_relationship!(store, source_id, target_id, type, metadata)
Add a relationship between two entities.
"""
function add_relationship!(store::ContextGraphStore, source_id::String, target_id::String, type::String, metadata::Dict{String, Any}=Dict{String, Any}())
    rel = Relationship(source_id, target_id, type, metadata)
    push!(store.relationships, rel)
    store.last_updated = now()
    return rel
end

"""
    query_context(store, entity_name)
Query the graph for an entity and its immediate relationships.
"""
function query_context(store::ContextGraphStore, name::String)
    entity_id = nothing
    for (id, e) in store.entities
        if lowercase(e.name) == lowercase(name)
            entity_id = id
            break
        end
    end

    if entity_id === nothing
        return nothing
    end

    # Find related entities
    related = []
    for rel in store.relationships
        if rel.source_id == entity_id
            target = get(store.entities, rel.target_id, nothing)
            if target !== nothing
                push!(related, (type=rel.type, entity=target))
            end
        elseif rel.target_id == entity_id
            source = get(store.entities, rel.source_id, nothing)
            if source !== nothing
                push!(related, (type="inverse_$(rel.type)", entity=source))
            end
        end
    end

    return (entity=store.entities[entity_id], relationships=related)
end

"""
    save_context_graph(store, path)
Persist the graph to JSON.
"""
function save_context_graph(store::ContextGraphStore, path::String="context_graph.json")
    data = Dict(
        "entities" => [Dict("id"=>e.id, "name"=>e.name, "type"=>e.type, "metadata"=>e.metadata) for e in values(store.entities)],
        "relationships" => [Dict("source_id"=>r.source_id, "target_id"=>r.target_id, "type"=>r.type, "metadata"=>r.metadata) for r in store.relationships],
        "last_updated" => string(store.last_updated)
    )

    open(path, "w") do f
        JSON.print(f, data)
    end
    @info "Context graph persisted to $path"
end

"""
    load_context_graph(path)
Load the graph from persistence.
"""
function load_context_graph(path::String="context_graph.json")
    store = ContextGraphStore()

    if isfile(path)
        data = JSON.parsefile(path)
        for e in data["entities"]
            store.entities[e["id"]] = Entity(e["id"], e["name"], e["type"], e["metadata"])
        end
        for r in data["relationships"]
            push!(store.relationships, Relationship(r["source_id"], r["target_id"], r["type"], r["metadata"]))
        end
        store.last_updated = DateTime(data["last_updated"])
    end

    return store
end

end # module
