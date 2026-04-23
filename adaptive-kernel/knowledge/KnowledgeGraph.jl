"""
KnowledgeGraph — Relational knowledge representation for Itheris

Provides:
- Entity and relationship storage
- Graph traversal and querying
- Fact tracking and verification
- Semantic queries
- Integration with episodic/semantic memory
"""

module KnowledgeGraph

using Dates
using UUIDs
using SQLite
using JSON
using Logging
using LinearAlgebra

export
    # Types
    Entity, Relationship, Fact, KnowledgeGraphDB,
    # Entity management
    create_entity!, get_entity, update_entity!, delete_entity!, find_entities,
    # Relationships
    create_relationship!, delete_relationship!, get_relationships,
    # Facts
    add_fact!, verify_fact, get_fact_confidence, update_fact!,
    # Queries
    query_graph, traverse, find_path, get_neighbors,
    # Reasoning
    infer_relationships, detect_conflicts, resolve_conflicts,
    # Import/Export
    export_graph, import_graph, merge_graphs

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    Entity — Knowledge graph entity/node
"""
struct Entity
    id::UUID
    name::String
    entity_type::String
    aliases::Vector{String}
    properties::Dict{String,Any}
    confidence::Float64
    source::String
    created_at::DateTime
    updated_at::DateTime
    embedding::Union{Vector{Float32},Nothing}
end

"""
    Relationship — Edge between entities
"""
struct Relationship
    id::UUID
    source_id::UUID
    target_id::UUID
    relation_type::String
    properties::Dict{String,Any}
    confidence::Float64
    bidirectional::Bool
    temporal::Union{Tuple{DateTime,DateTime},Nothing}  # Valid time range
    source_ref::String
    created_at::DateTime
end

"""
    Fact — Grounded fact with evidence
"""
struct Fact
    id::UUID
    statement::String
    subject_id::UUID
    predicate::String
    object_id::Union{UUID,Nothing}
    object_literal::Union{String,Nothing}
    confidence::Float64
    evidence::Vector{Dict{String,Any}}
    verified::Bool
    verification_method::Union{String,Nothing}
    created_at::DateTime
    expires_at::Union{DateTime,Nothing}
end

"""
    KnowledgeGraphDB — Graph database handle
"""
mutable struct KnowledgeGraphDB
    db::SQLite.DB
    path::String
    entity_cache::Dict{UUID,Entity}
    cache_enabled::Bool
end

"""
    QueryResult — Graph query result
"""
struct QueryResult
    entities::Vector{Entity}
    relationships::Vector{Relationship}
    facts::Vector{Fact}
    paths::Vector{Vector{UUID}}  # Entity ID paths
    score::Float64
end

# ============================================================================
# DATABASE INITIALIZATION
# ============================================================================

"""
    init_knowledge_graph!(path::String="knowledge_graph.db") -> KnowledgeGraphDB

Initialize knowledge graph database.
"""
function init_knowledge_graph!(path::String=joinpath(@__DIR__, "..", "persistence", "knowledge_graph.db"))::KnowledgeGraphDB
    db = SQLite.DB(path)
    
    # Entities table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS entities (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            entity_type TEXT NOT NULL,
            aliases TEXT,  -- JSON array
            properties TEXT,  -- JSON
            confidence REAL DEFAULT 1.0,
            source TEXT,
            created_at TEXT,
            updated_at TEXT,
            embedding BLOB
        )
    """)
    
    # Relationships table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS relationships (
            id TEXT PRIMARY KEY,
            source_id TEXT NOT NULL,
            target_id TEXT NOT NULL,
            relation_type TEXT NOT NULL,
            properties TEXT,
            confidence REAL DEFAULT 1.0,
            bidirectional INTEGER DEFAULT 0,
            valid_from TEXT,
            valid_until TEXT,
            source_ref TEXT,
            created_at TEXT,
            FOREIGN KEY (source_id) REFERENCES entities(id),
            FOREIGN KEY (target_id) REFERENCES entities(id)
        )
    """)
    
    # Facts table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS facts (
            id TEXT PRIMARY KEY,
            statement TEXT NOT NULL,
            subject_id TEXT NOT NULL,
            predicate TEXT NOT NULL,
            object_id TEXT,
            object_literal TEXT,
            confidence REAL DEFAULT 1.0,
            evidence TEXT,  -- JSON array
            verified INTEGER DEFAULT 0,
            verification_method TEXT,
            created_at TEXT,
            expires_at TEXT,
            FOREIGN KEY (subject_id) REFERENCES entities(id),
            FOREIGN KEY (object_id) REFERENCES entities(id)
        )
    """)
    
    # Indexes
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_entities_type ON entities(entity_type)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_entities_name ON entities(name)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_rel_source ON relationships(source_id)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_rel_target ON relationships(target_id)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_rel_type ON relationships(relation_type)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_facts_subject ON facts(subject_id)")
    
    @info "Knowledge graph database initialized" path=path
    
    KnowledgeGraphDB(db, path, Dict{UUID,Entity}(), true)
end

# ============================================================================
# ENTITY OPERATIONS
# ============================================================================

"""
    create_entity!(kg::KnowledgeGraphDB, name::String, entity_type::String;
                  aliases::Vector{String}=String[],
                  properties::Dict{String,Any}=Dict{String,Any}(),
                  confidence::Float64=1.0,
                  source::String="user",
                  embedding::Union{Vector{Float32},Nothing}=nothing) -> Entity
"""
function create_entity!(kg::KnowledgeGraphDB, name::String, entity_type::String;
                       aliases::Vector{String}=String[],
                       properties::Dict{String,Any}=Dict{String,Any}(),
                       confidence::Float64=1.0,
                       source::String="user",
                       embedding::Union{Vector{Float32},Nothing}=nothing)::Entity
    
    now_time = now()
    entity_id = uuid4()
    
    # Check for duplicates
    existing = find_entities(kg, name; fuzzy=false)
    for e in existing
        if e.name == name && e.entity_type == entity_type
            @info "Entity already exists, returning existing" name=name
            return e
        end
    end
    
    SQLite.execute(kg.db, """
        INSERT INTO entities (id, name, entity_type, aliases, properties, 
                            confidence, source, created_at, updated_at, embedding)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (string(entity_id), name, entity_type, JSON.json(aliases), JSON.json(properties),
          confidence, source, string(now_time), string(now_time),
          embedding === nothing ? nothing : vec(reinterpret(UInt8, embedding))))
    
    entity = Entity(entity_id, name, entity_type, aliases, properties, confidence,
                   source, now_time, now_time, embedding)
    
    # Cache
    if kg.cache_enabled
        kg.entity_cache[entity_id] = entity
    end
    
    entity
end

"""
    get_entity(kg::KnowledgeGraphDB, entity_id::UUID) -> Union{Entity,Nothing}
"""
function get_entity(kg::KnowledgeGraphDB, entity_id::UUID)::Union{Entity,Nothing}
    # Check cache
    if kg.cache_enabled && haskey(kg.entity_cache, entity_id)
        return kg.entity_cache[entity_id]
    end
    
    result = SQLite.DBInterface.execute(kg.db, 
        "SELECT * FROM entities WHERE id = ?", (string(entity_id),))
    
    for row in result
        entity = row_to_entity(row)
        kg.cache_enabled && (kg.entity_cache[entity_id] = entity)
        return entity
    end
    
    nothing
end

"""
    find_entities(kg::KnowledgeGraphDB, query::String; 
                  entity_type::Union{String,Nothing}=nothing,
                  fuzzy::Bool=true,
                  limit::Int=50) -> Vector{Entity}
"""
function find_entities(kg::KnowledgeGraphDB, query::String;
                      entity_type::Union{String,Nothing}=nothing,
                      fuzzy::Bool=true,
                      limit::Int=50)::Vector{Entity}
    
    entities = Entity[]
    
    # Exact match on name or aliases
    sql = "SELECT * FROM entities WHERE (name LIKE ? OR aliases LIKE ?)"
    params = Any["%$query%", "%$query%"]
    
    if entity_type !== nothing
        sql *= " AND entity_type = ?"
        push!(params, entity_type)
    end
    
    sql *= " LIMIT ?"
    push!(params, limit)
    
    result = SQLite.DBInterface.execute(kg.db, sql, params)
    
    for row in result
        push!(entities, row_to_entity(row))
    end
    
    entities
end

"""
    update_entity!(kg::KnowledgeGraphDB, entity_id::UUID; kwargs...) -> Bool
"""
function update_entity!(kg::KnowledgeGraphDB, entity_id::UUID; kwargs...)::Bool
    allowed = [:name, :entity_type, :aliases, :properties, :confidence, :embedding]
    updates = String[]
    params = Any[]
    
    for (key, val) in kwargs
        if key in allowed
            push!(updates, "$key = ?")
            if key == :aliases || key == :properties
                push!(params, JSON.json(val))
            elseif key == :embedding
                push!(params, val === nothing ? nothing : vec(reinterpret(UInt8, val)))
            else
                push!(params, val)
            end
        end
    end
    
    isempty(updates) && return false
    
    push!(updates, "updated_at = ?")
    push!(params, string(now()))
    push!(params, string(entity_id))
    
    sql = "UPDATE entities SET $(join(updates, ", ")) WHERE id = ?"
    
    try
        SQLite.execute(kg.db, sql, params)
        
        # Invalidate cache
        if kg.cache_enabled && haskey(kg.entity_cache, entity_id)
            delete!(kg.entity_cache, entity_id)
        end
        
        return SQLite.changes(kg.db) > 0
    catch e
        @warn "Entity update failed" error=e
        return false
    end
end

"""
    delete_entity!(kg::KnowledgeGraphDB, entity_id::UUID) -> Bool
"""
function delete_entity!(kg::KnowledgeGraphDB, entity_id::UUID)::Bool
    try
        # Delete related relationships
        SQLite.execute(kg.db, 
            "DELETE FROM relationships WHERE source_id = ? OR target_id = ?",
            (string(entity_id), string(entity_id)))
        
        # Delete related facts
        SQLite.execute(kg.db,
            "DELETE FROM facts WHERE subject_id = ? OR object_id = ?",
            (string(entity_id), string(entity_id)))
        
        # Delete entity
        SQLite.execute(kg.db, "DELETE FROM entities WHERE id = ?", (string(entity_id),))
        
        # Invalidate cache
        if kg.cache_enabled && haskey(kg.entity_cache, entity_id)
            delete!(kg.entity_cache, entity_id)
        end
        
        return SQLite.changes(kg.db) > 0
    catch e
        @warn "Entity deletion failed" error=e
        return false
    end
end

# ============================================================================
# RELATIONSHIP OPERATIONS
# ============================================================================

"""
    create_relationship!(kg::KnowledgeGraphDB, source_id::UUID, target_id::UUID,
                        relation_type::String;
                        properties::Dict{String,Any}=Dict{String,Any}(),
                        confidence::Float64=1.0,
                        bidirectional::Bool=false,
                        temporal::Union{Tuple{DateTime,DateTime},Nothing}=nothing,
                        source_ref::String="user") -> Relationship
"""
function create_relationship!(kg::KnowledgeGraphDB, source_id::UUID, target_id::UUID,
                             relation_type::String;
                             properties::Dict{String,Any}=Dict{String,Any}(),
                             confidence::Float64=1.0,
                             bidirectional::Bool=false,
                             temporal::Union{Tuple{DateTime,DateTime},Nothing}=nothing,
                             source_ref::String="user")::Relationship
    
    rel_id = uuid4()
    now_time = now()
    
    valid_from = temporal !== nothing ? string(temporal[1]) : nothing
    valid_until = temporal !== nothing ? string(temporal[2]) : nothing
    
    SQLite.execute(kg.db, """
        INSERT INTO relationships 
        (id, source_id, target_id, relation_type, properties, confidence, 
         bidirectional, valid_from, valid_until, source_ref, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (string(rel_id), string(source_id), string(target_id), relation_type,
          JSON.json(properties), confidence, bidirectional ? 1 : 0,
          valid_from, valid_until, source_ref, string(now_time)))
    
    # If bidirectional, create reverse relationship
    if bidirectional
        reverse_props = copy(properties)
        reverse_props["is_reverse"] = true
        
        rev_id = uuid4()
        SQLite.execute(kg.db, """
            INSERT INTO relationships 
            (id, source_id, target_id, relation_type, properties, confidence, 
             bidirectional, valid_from, valid_until, source_ref, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, (string(rev_id), string(target_id), string(source_id), relation_type,
              JSON.json(reverse_props), confidence, 0,
              valid_from, valid_until, source_ref, string(now_time)))
    end
    
    Relationship(rel_id, source_id, target_id, relation_type, properties,
                confidence, bidirectional, temporal, source_ref, now_time)
end

"""
    get_relationships(kg::KnowledgeGraphDB, entity_id::UUID;
                     direction::Symbol=:both,  # :outgoing, :incoming, :both
                     relation_type::Union{String,Nothing}=nothing) -> Vector{Relationship}
"""
function get_relationships(kg::KnowledgeGraphDB, entity_id::UUID;
                          direction::Symbol=:both,
                          relation_type::Union{String,Nothing}=nothing)::Vector{Relationship}
    
    relationships = Relationship[]
    params = Any[]
    
    if direction == :outgoing
        sql = "SELECT * FROM relationships WHERE source_id = ?"
        push!(params, string(entity_id))
    elseif direction == :incoming
        sql = "SELECT * FROM relationships WHERE target_id = ?"
        push!(params, string(entity_id))
    else
        sql = "SELECT * FROM relationships WHERE source_id = ? OR target_id = ?"
        push!(params, string(entity_id), string(entity_id))
    end
    
    if relation_type !== nothing
        sql *= " AND relation_type = ?"
        push!(params, relation_type)
    end
    
    result = SQLite.DBInterface.execute(kg.db, sql, params)
    
    for row in result
        push!(relationships, row_to_relationship(row))
    end
    
    relationships
end

"""
    delete_relationship!(kg::KnowledgeGraphDB, rel_id::UUID) -> Bool
"""
function delete_relationship!(kg::KnowledgeGraphDB, rel_id::UUID)::Bool
    SQLite.execute(kg.db, "DELETE FROM relationships WHERE id = ?", (string(rel_id),))
    SQLite.changes(kg.db) > 0
end

# ============================================================================
# FACT OPERATIONS
# ============================================================================

"""
    add_fact!(kg::KnowledgeGraphDB, statement::String, subject_id::UUID,
             predicate::String;
             object_id::Union{UUID,Nothing}=nothing,
             object_literal::Union{String,Nothing}=nothing,
             confidence::Float64=1.0,
             evidence::Vector{Dict{String,Any}}=Dict{String,Any}[],
             expires_at::Union{DateTime,Nothing}=nothing) -> Fact
"""
function add_fact!(kg::KnowledgeGraphDB, statement::String, subject_id::UUID,
                  predicate::String;
                  object_id::Union{UUID,Nothing}=nothing,
                  object_literal::Union{String,Nothing}=nothing,
                  confidence::Float64=1.0,
                  evidence::Vector{Dict{String,Any}}=Dict{String,Any}[],
                  expires_at::Union{DateTime,Nothing}=nothing)::Fact
    
    fact_id = uuid4()
    now_time = now()
    
    SQLite.execute(kg.db, """
        INSERT INTO facts 
        (id, statement, subject_id, predicate, object_id, object_literal,
         confidence, evidence, verified, created_at, expires_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (string(fact_id), statement, string(subject_id), predicate,
          object_id === nothing ? nothing : string(object_id),
          object_literal, confidence, JSON.json(evidence), 0, string(now_time),
          expires_at === nothing ? nothing : string(expires_at)))
    
    Fact(fact_id, statement, subject_id, predicate, object_id, object_literal,
         confidence, evidence, false, nothing, now_time, expires_at)
end

"""
    verify_fact(kg::KnowledgeGraphDB, fact_id::UUID; 
               method::String="manual", verified::Bool=true) -> Bool
"""
function verify_fact(kg::KnowledgeGraphDB, fact_id::UUID;
                    method::String="manual", verified::Bool=true)::Bool
    SQLite.execute(kg.db, """
        UPDATE facts SET verified = ?, verification_method = ? WHERE id = ?
    """, (verified ? 1 : 0, method, string(fact_id)))
    
    SQLite.changes(kg.db) > 0
end

"""
    get_fact_confidence(kg::KnowledgeGraphDB, subject_id::UUID, predicate::String,
                       object::Union{UUID,String}) -> Float64

Get confidence of a specific fact.
"""
function get_fact_confidence(kg::KnowledgeGraphDB, subject_id::UUID, predicate::String,
                            object::Union{UUID,String})::Float64
    if isa(object, UUID)
        result = SQLite.DBInterface.execute(kg.db, """
            SELECT confidence FROM facts 
            WHERE subject_id = ? AND predicate = ? AND object_id = ?
            ORDER BY confidence DESC LIMIT 1
        """, (string(subject_id), predicate, string(object)))
    else
        result = SQLite.DBInterface.execute(kg.db, """
            SELECT confidence FROM facts 
            WHERE subject_id = ? AND predicate = ? AND object_literal = ?
            ORDER BY confidence DESC LIMIT 1
        """, (string(subject_id), predicate, object))
    end
    
    for row in result
        return row.confidence
    end
    
    0.0
end

# ============================================================================
# GRAPH QUERIES
# ============================================================================

"""
    query_graph(kg::KnowledgeGraphDB; 
               entity_type::Union{String,Nothing}=nothing,
               relation_type::Union{String,Nothing}=nothing,
               property_filters::Dict{String,Any}=Dict{String,Any}(),
               min_confidence::Float64=0.0,
               limit::Int=100) -> QueryResult
"""
function query_graph(kg::KnowledgeGraphDB;
                    entity_type::Union{String,Nothing}=nothing,
                    relation_type::Union{String,Nothing}=nothing,
                    property_filters::Dict{String,Any}=Dict{String,Any}(),
                    min_confidence::Float64=0.0,
                    limit::Int=100)::QueryResult
    
    entities = Entity[]
    relationships = Relationship[]
    
    # Build entity query
    entity_sql = "SELECT * FROM entities WHERE confidence >= ?"
    params = Any[min_confidence]
    
    if entity_type !== nothing
        entity_sql *= " AND entity_type = ?"
        push!(params, entity_type)
    end
    
    entity_sql *= " LIMIT ?"
    push!(params, limit)
    
    result = SQLite.DBInterface.execute(kg.db, entity_sql, params)
    entity_ids = UUID[]
    
    for row in result
        entity = row_to_entity(row)
        
        # Check property filters
        matches = true
        for (key, val) in property_filters
            if !haskey(entity.properties, key) || entity.properties[key] != val
                matches = false
                break
            end
        end
        
        if matches
            push!(entities, entity)
            push!(entity_ids, entity.id)
        end
    end
    
    # Get relationships between these entities
    if !isempty(entity_ids) && relation_type !== nothing
        placeholders = join(["?" for _ in entity_ids], ",")
        rel_sql = """
            SELECT * FROM relationships 
            WHERE (source_id IN ($placeholders) OR target_id IN ($placeholders))
            AND relation_type = ?
        """
        rel_params = vcat(string.(entity_ids), string.(entity_ids), relation_type)
        
        rel_result = SQLite.DBInterface.execute(kg.db, rel_sql, rel_params)
        for row in rel_result
            push!(relationships, row_to_relationship(row))
        end
    end
    
    QueryResult(entities, relationships, Fact[], Vector{UUID}[], 1.0)
end

"""
    traverse(kg::KnowledgeGraphDB, start_id::UUID, steps::Int=2;
            relation_types::Vector{String}=String[],
            min_confidence::Float64=0.5) -> Vector{Entity}

Traverse graph from starting entity.
"""
function traverse(kg::KnowledgeGraphDB, start_id::UUID, steps::Int=2;
                 relation_types::Vector{String}=String[],
                 min_confidence::Float64=0.5)::Vector{Entity}
    
    visited = Set{UUID}([start_id])
    current_level = [start_id]
    all_entities = Entity[]
    
    for step in 1:steps
        next_level = UUID[]
        
        for entity_id in current_level
            rels = get_relationships(kg, entity_id)
            
            for rel in rels
                rel.confidence < min_confidence && continue
                !isempty(relation_types) && !(rel.relation_type in relation_types) && continue
                
                neighbor_id = rel.source_id == entity_id ? rel.target_id : rel.source_id
                
                if !(neighbor_id in visited)
                    push!(visited, neighbor_id)
                    push!(next_level, neighbor_id)
                    
                    neighbor = get_entity(kg, neighbor_id)
                    neighbor !== nothing && push!(all_entities, neighbor)
                end
            end
        end
        
        isempty(next_level) && break
        current_level = next_level
    end
    
    all_entities
end

"""
    find_path(kg::KnowledgeGraphDB, start_id::UUID, end_id::UUID;
             max_depth::Int=5,
             relation_types::Vector{String}=String[]) -> Union{Vector{UUID},Nothing}

Find shortest path between two entities (BFS).
"""
function find_path(kg::KnowledgeGraphDB, start_id::UUID, end_id::UUID;
                  max_depth::Int=5,
                  relation_types::Vector{String}=String[])::Union{Vector{UUID},Nothing}
    
    start_id == end_id && return [start_id]
    
    # BFS
    queue = [(start_id, [start_id])]
    visited = Set{UUID}([start_id])
    
    while !isempty(queue)
        current_id, path = popfirst!(queue)
        
        length(path) >= max_depth && continue
        
        rels = get_relationships(kg, current_id)
        
        for rel in rels
            !isempty(relation_types) && !(rel.relation_type in relation_types) && continue
            
            neighbor_id = rel.source_id == current_id ? rel.target_id : rel.source_id
            
            if neighbor_id == end_id
                return [path; neighbor_id]
            end
            
            if !(neighbor_id in visited)
                push!(visited, neighbor_id)
                push!(queue, (neighbor_id, [path; neighbor_id]))
            end
        end
    end
    
    nothing
end

"""
    get_neighbors(kg::KnowledgeGraphDB, entity_id::UUID;
                 relation_type::Union{String,Nothing}=nothing,
                 min_confidence::Float64=0.5) -> Vector{Tuple{Entity,String,Float64}}

Get neighbors with relationship info.
"""
function get_neighbors(kg::KnowledgeGraphDB, entity_id::UUID;
                      relation_type::Union{String,Nothing}=nothing,
                      min_confidence::Float64=0.5)::Vector{Tuple{Entity,String,Float64}}
    
    rels = get_relationships(kg, entity_id; relation_type=relation_type)
    
    neighbors = Tuple{Entity,String,Float64}[]
    
    for rel in rels
        rel.confidence < min_confidence && continue
        
        neighbor_id = rel.source_id == entity_id ? rel.target_id : rel.source_id
        neighbor = get_entity(kg, neighbor_id)
        
        if neighbor !== nothing
            direction = rel.source_id == entity_id ? "->" : "<-"
            push!(neighbors, (neighbor, "$(rel.relation_type) $(direction)", rel.confidence))
        end
    end
    
    neighbors
end

# ============================================================================
# REASONING
# ============================================================================

"""
    infer_relationships(kg::KnowledgeGraphDB, entity_id::UUID) -> Vector{Dict{String,Any}}

Infer new relationships based on existing graph patterns.
"""
function infer_relationships(kg::KnowledgeGraphDB, entity_id::UUID)::Vector{Dict{String,Any}}
    inferences = Dict{String,Any}[]
    
    # Get all neighbors
    neighbors = get_neighbors(kg, entity_id)
    
    # Simple transitive inference: if A->B and B->C, then A might relate to C
    for (neighbor, rel_info, conf) in neighbors
        # Get neighbor's neighbors
        neighbors_of_neighbor = get_neighbors(kg, neighbor.id)
        
        for (n2, rel2_info, conf2) in neighbors_of_neighbor
            if n2.id != entity_id
                inferred_conf = conf * conf2 * 0.5  # Decay for indirect relationship
                
                if inferred_conf > 0.3
                    push!(inferences, Dict(
                        "from_entity" => entity_id,
                        "to_entity" => n2.id,
                        "inferred_relation" => "related_to",
                        "path" => [(entity_id, neighbor.id), (neighbor.id, n2.id)],
                        "confidence" => inferred_conf,
                        "reasoning" => "$(rel_info) $(neighbor.name) $(rel2_info) $(n2.name)"
                    ))
                end
            end
        end
    end
    
    inferences
end

"""
    detect_conflicts(kg::KnowledgeGraphDB) -> Vector{Dict{String,Any}}

Detect contradictory facts in the knowledge graph.
"""
function detect_conflicts(kg::KnowledgeGraphDB)::Vector{Dict{String,Any}}
    conflicts = Dict{String,Any}[]
    
    # Find entities with contradictory facts
    result = SQLite.DBInterface.execute(kg.db, """
        SELECT f1.subject_id, f1.predicate, f1.object_id, f1.confidence as conf1,
               f2.confidence as conf2
        FROM facts f1
        JOIN facts f2 ON f1.subject_id = f2.subject_id 
                    AND f1.predicate = f2.predicate
                    AND f1.object_id != f2.object_id
                    AND f1.verified = 0 AND f2.verified = 0
        WHERE f1.confidence > 0.5 AND f2.confidence > 0.5
    """)
    
    for row in result
        push!(conflicts, Dict(
            "type" => "contradictory_objects",
            "subject_id" => UUID(row.subject_id),
            "predicate" => row.predicate,
            "object_id_1" => UUID(row.object_id),
            "confidence_1" => row.conf1,
            "confidence_2" => row.conf2
        ))
    end
    
    conflicts
end

# ============================================================================
# IMPORT/EXPORT
# ============================================================================

"""
    export_graph(kg::KnowledgeGraphDB; entity_types::Vector{String}=String[]) -> Dict{String,Any}
"""
function export_graph(kg::KnowledgeGraphDB; entity_types::Vector{String}=String[])::Dict{String,Any}
    entities = Entity[]
    relationships = Relationship[]
    facts = Fact[]
    
    # Get all entities
    if isempty(entity_types)
        result = SQLite.DBInterface.execute(kg.db, "SELECT * FROM entities")
    else
        placeholders = join(["?" for _ in entity_types], ",")
        result = SQLite.DBInterface.execute(kg.db, 
            "SELECT * FROM entities WHERE entity_type IN ($placeholders)", entity_types)
    end
    
    for row in result
        push!(entities, row_to_entity(row))
    end
    
    # Get relationships for these entities
    if !isempty(entities)
        entity_ids = [string(e.id) for e in entities]
        placeholders = join(["?" for _ in entity_ids], ",")
        
        rel_result = SQLite.DBInterface.execute(kg.db, """
            SELECT * FROM relationships 
            WHERE source_id IN ($placeholders) OR target_id IN ($placeholders)
        """, vcat(entity_ids, entity_ids))
        
        for row in rel_result
            push!(relationships, row_to_relationship(row))
        end
    end
    
    Dict(
        "entities" => [entity_to_dict(e) for e in entities],
        "relationships" => [relationship_to_dict(r) for r in relationships],
        "facts" => [fact_to_dict(f) for f in facts],
        "exported_at" => string(now())
    )
end

"""
    import_graph(kg::KnowledgeGraphDB, data::Dict{String,Any}; merge::Bool=true)
"""
function import_graph(kg::KnowledgeGraphDB, data::Dict{String,Any}; merge::Bool=true)
    !merge && error("Non-merge import not implemented")
    
    # Import entities
    for e_dict in get(data, "entities", [])
        entity_id = UUID(e_dict["id"])
        
        # Check if exists
        existing = get_entity(kg, entity_id)
        
        if existing === nothing
            # Create new
            aliases = get(e_dict, "aliases", String[])
            properties = get(e_dict, "properties", Dict{String,Any}())
            
            create_entity!(kg, e_dict["name"], e_dict["entity_type"];
                        aliases=aliases, properties=properties,
                        confidence=get(e_dict, "confidence", 1.0),
                        source=get(e_dict, "source", "import"))
        end
    end
    
    # Import relationships
    for r_dict in get(data, "relationships", [])
        source_id = UUID(r_dict["source_id"])
        target_id = UUID(r_dict["target_id"])
        
        properties = get(r_dict, "properties", Dict{String,Any}())
        
        create_relationship!(kg, source_id, target_id, r_dict["relation_type"];
                           properties=properties,
                           confidence=get(r_dict, "confidence", 1.0),
                           bidirectional=get(r_dict, "bidirectional", false))
    end
    
    @info "Graph import complete"
end

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

function row_to_entity(row)::Entity
    embedding = row.embedding === nothing ? nothing : 
        Vector{Float32}(reinterpret(Float32, row.embedding))
    
    Entity(
        UUID(row.id),
        row.name,
        row.entity_type,
        JSON.parse(row.aliases),
        JSON.parse(row.properties),
        row.confidence,
        row.source,
        DateTime(row.created_at),
        DateTime(row.updated_at),
        embedding
    )
end

function row_to_relationship(row)::Relationship
    temporal = if row.valid_from !== nothing && row.valid_until !== nothing
        (DateTime(row.valid_from), DateTime(row.valid_until))
    else
        nothing
    end
    
    Relationship(
        UUID(row.id),
        UUID(row.source_id),
        UUID(row.target_id),
        row.relation_type,
        JSON.parse(row.properties),
        row.confidence,
        row.bidirectional == 1,
        temporal,
        row.source_ref,
        DateTime(row.created_at)
    )
end

function entity_to_dict(e::Entity)::Dict{String,Any}
    Dict(
        "id" => string(e.id),
        "name" => e.name,
        "entity_type" => e.entity_type,
        "aliases" => e.aliases,
        "properties" => e.properties,
        "confidence" => e.confidence,
        "source" => e.source
    )
end

function relationship_to_dict(r::Relationship)::Dict{String,Any}
    Dict(
        "id" => string(r.id),
        "source_id" => string(r.source_id),
        "target_id" => string(r.target_id),
        "relation_type" => r.relation_type,
        "properties" => r.properties,
        "confidence" => r.confidence,
        "bidirectional" => r.bidirectional
    )
end

function fact_to_dict(f::Fact)::Dict{String,Any}
    Dict(
        "id" => string(f.id),
        "statement" => f.statement,
        "subject_id" => string(f.subject_id),
        "predicate" => f.predicate,
        "confidence" => f.confidence,
        "verified" => f.verified
    )
end

end # module KnowledgeGraph
