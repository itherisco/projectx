"""
# EntityExtractor.jl

Enhanced entity extraction module for ITHERIS NLP Pipeline.

Provides:
- Named Entity Recognition (NER) with pattern matching
- Regular expression-based extraction
- Gazetteer-based location/person matching
- Custom entity training support
- Entity relationship extraction
- Multi-language entity patterns
"""

module EntityExtractor

using JSON
using Dates
using Printf

export Entity, EntityModel, EntityType, extract_entities, 
       train_entity_model, load_entity_model, save_entity_model,
       get_entity_types, normalize_entity, extract_relationships

# ============================================================================
# Entity Types
# ============================================================================

@enum EntityType begin
    PERSON
    ORGANIZATION
    LOCATION
    DATE
    TIME
    EMAIL
    URL
    PHONE
    MONEY
    PERCENTAGE
    NUMBER
    COMMAND
    FILE
    ACTION
    PROCESS
    PRODUCT
    EVENT
    WORK_OF_ART
    LANGUAGE
    UNKNOWN
end

# ============================================================================
# Data Structures
# ============================================================================

struct Entity
    text::String
    entity_type::EntityType
    start_pos::Int
    end_pos::Int
    confidence::Float64
    normalized_value::Union{String,Nothing}
    metadata::Dict{String,Any}
end

mutable struct EntityModel
    patterns::Dict{EntityType,Vector{Regex}}
    gazetteers::Dict{EntityType,Set{String}}
    embeddings::Union{Dict{String,Vector{Float32}},Nothing}
    contextual_rules::Vector{Function}
    custom_patterns::Dict{String,Regex}
end

# ============================================================================
# Model Initialization
# ============================================================================

"""
    EntityModel()::EntityModel

Create entity extraction model with default patterns and gazetteers.
"""
function EntityModel()::EntityModel
    patterns = Dict{EntityType,Vector{Regex}}(
        # Person names - Common patterns
        PERSON => [
            r"\b[A-Z][a-z]+\s+[A-Z][a-z]+\b",           # First Last
            r"\b[A-Z][a-z]+\s+[A-Z]\.\s+[A-Z][a-z]+\b", # First M. Last
            r"\bMr\.?\s+[A-Z][a-z]+\b",                # Mr. Name
            r"\bMs\.?\s+[A-Z][a-z]+\b",                # Ms. Name
            r"\bDr\.?\s+[A-Z][a-z]+\b",                # Dr. Name
        ],
        
        # Organizations
        ORGANIZATION => [
            r"\b[A-Z][a-z]+(?:\s+[A-Z][a-z]+)*\s+(?:Inc|LLC|Corp|Company|Ltd|Limited|Foundation)\b",
            r"\b(Google|Microsoft|Apple|Amazon|Meta|Facebook|Twitter|Netflix|Apple|IBM)\b",
            r"\b(United Nations|European Union|International Space Station)\b",
            r"\b(NASA|FBI|CIA|IRS|FDA|EPA)\b",
        ],
        
        # Locations - Cities and Countries
        LOCATION => [
            r"\b(New York|Los Angeles|Chicago|Houston|Phoenix|Philadelphia|San Antonio|San Diego|London|Paris|Tokyo|Berlin|Munich|Sydney|Toronto|Vancouver)\b",
            r"\b(USA|United States|UK|United Kingdom|France|Germany|Japan|China|India|Canada|Australia)\b",
        ],
        
        # Dates
        DATE => [
            r"\b(today|tomorrow|yesterday)\b",
            r"\b(\d{1,2})[/-](\d{1,2})[/-](\d{2,4})\b",
            r"\b(January|February|March|April|May|June|July|August|September|October|November|December)\s+(\d{1,2})(?:st|nd|rd|th)?(?:,\s+(\d{4}))?\b",
            r"\b(next|this)\s+(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)\b",
            r"\b(\d{4})[/-](\d{1,2})[/-](\d{1,2})\b",
        ],
        
# Time - match time formats like 2:30, 14:30
        TIME => [
            r"\b\d{1,2}:\d{2}\b",
            r"\b(morning|afternoon|evening|night|noon|midnight)\b",
        ],
        
        # Email
        EMAIL => [
            r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b",
        ],
        
        # URLs
        URL => [
            r"https?://[^\s<>\"]+",
            r"www\.[^\s<>\"]+",
        ],
        
        # Phone
        PHONE => [
            r"\b\(?\d{3}\)?[-.\s]?\d{3}[-.\s]?\d{4}\b",
            r"\+\d{1,3}[-.\s]?\(?\d{3}\)?[-.\s]?\d{3}[-.\s]?\d{4}\b",
        ],
        
        # Money
        MONEY => [
            r"\$[\d,]+\.?\d*",
            r"\b\d+\.?\d*\s*(dollars|USD|EUR|GBP|JPY)\b",
        ],
        
        # Percentage
        PERCENTAGE => [
            r"\b\d+\.?\d*\s*%\b",
        ],
        
        # Processes
        PROCESS => [
            r"\b(julia|python|node|npm|cargo|docker|nginx|apache|mysql|postgres|redis|julia)\.exe\b",
        ],
        
        # Products
        PRODUCT => [
            r"\b(iPhone|iPad|MacBook|Windows|Linux|Android|iOS|macOS)\b",
        ],
        
        # Events
        EVENT => [
            r"\b(meeting|appointment|conference|call|presentation|interview)\b",
        ],
        
        # Works of Art
        WORK_OF_ART => [
            r"\b([A-Z][^\.!?]+)\b(?=\s*(?:movie|film|book|song|album))",
        ],
    )
    
    gazetteers = Dict{EntityType,Set{String}}(
        LOCATION => Set(["new york", "los angeles", "san francisco", "london", "paris", "tokyo", "berlin", "munich", "sydney", "toronto", "vancouver"]),
        ORGANIZATION => Set(["itheris", "projectx", "jarvis"]),
        PERSON => Set(),  # Would be populated from user contacts
    )
    
    EntityModel(patterns, gazetteers, nothing, Function[], Dict{String,Regex}())
end

# ============================================================================
# Core Entity Extraction
# ============================================================================

"""
    extract_entities(model::EntityModel, text::String; confidence_threshold=0.6)::Vector{Entity}

Extract all entities from text using pattern matching and gazetteers.
"""
function extract_entities(model::EntityModel, text::String; confidence_threshold::Float64=0.6)::Vector{Entity}
    entities = Entity[]
    
    # Pattern-based extraction
    for (entity_type, regex_list) in model.patterns
        for regex in regex_list
            for m in eachmatch(regex, text)
                entity = Entity(
                    m.match,
                    entity_type,
                    m.offset,
                    m.offset + length(m.match),
                    0.85,  # Confidence
                    normalize_entity(string(m.match), entity_type),
                    Dict{String,Any}()
                )
                push!(entities, entity)
            end
        end
    end
    
    # Custom patterns
    for (name, regex) in model.custom_patterns
        for m in eachmatch(regex, text)
            entity = Entity(
                m.match,
                UNKNOWN,
                m.offset,
                m.offset + length(m.match),
                0.7,
                m.match,
                Dict{String,Any}("custom_type" => name)
            )
            push!(entities, entity)
        end
    end
    
    # Gazetteer-based extraction
    text_lower = lowercase(text)
    for (entity_type, gaz_set) in model.gazetteers
        for entry in gaz_set
            if occursin(entry, text_lower)
                start_idx = findfirst(entry, text_lower).start
                entity = Entity(
                    entry,
                    entity_type,
                    start_idx,
                    start_idx + length(entry),
                    0.95,
                    entry,
                    Dict{String,Any}()
                )
                push!(entities, entity)
            end
        end
    end
    
    # Remove overlapping entities (keep higher confidence)
    filter_overlapping!(entities)
    
    # Filter by confidence threshold
    filter!(e -> e.confidence >= confidence_threshold, entities)
    
    return entities
end

# ============================================================================
# Entity Normalization
# ============================================================================

"""
    normalize_entity(text::String, entity_type::EntityType)::Union{String,Nothing}

Normalize entity to standard format based on type.
"""
function normalize_entity(text::AbstractString, entity_type::EntityType)::Union{String,Nothing}
    text_lower = lowercase(text)
    
    if entity_type == DATE
        # Normalize dates to ISO format
        if text_lower == "today"
            return Dates.format(today(), "yyyy-mm-dd")
        elseif text_lower == "tomorrow"
            return Dates.format(today() + Day(1), "yyyy-mm-dd")
        elseif text_lower == "yesterday"
            return Dates.format(today() - Day(1), "yyyy-mm-dd")
        elseif occursin(r"next\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday)", text_lower)
            m = match(r"next\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday)", text_lower)
            if m !== nothing
                day_name = m.captures[1]
                days_ahead = get_next_weekday(day_name)
                return Dates.format(today() + Day(days_ahead), "yyyy-mm-dd")
            end
        end
    elseif entity_type == TIME
        # Normalize time to 24-hour format
        m = match(r"(\d{1,2}):(\d{2})\s*(AM|PM)?", text)
        if m !== nothing
            hour = parse(Int, m.captures[1])
            minute = parse(Int, m.captures[2])
            ampm = get(m.captures, 3, "")
            
            if ampm == "PM" && hour != 12
                hour += 12
            elseif ampm == "AM" && hour == 12
                hour = 0
            end
            
            return @sprintf("%02d:%02d", hour, minute)
        end
    elseif entity_type == EMAIL
        return lowercase(text)
    elseif entity_type == PHONE
        # Remove formatting
        return replace(replace(text, r"[^\d]" => ""), r"^1" => "")
    end
    
    return nothing
end

function get_next_weekday(day_name::String)::Int
    today_num = DayOfWeek(today())
    target_num = getfield(Dates, Symbol(uppercasefirst(day_name)))
    
    days_ahead = target_num - today_num
    if days_ahead <= 0
        days_ahead += 7
    end
    return days_ahead
end

# ============================================================================
# Overlap Filtering
# ============================================================================

function filter_overlapping!(entities::Vector{Entity})
    # Sort by confidence descending, then by position
    sort!(entities, by=e -> (e.confidence, -e.start_pos), rev=true)
    
    if length(entities) <= 1
        return
    end
    
    # Track which indices to keep
    keep_indices = Int[1]
    
    for i in 2:length(entities)
        overlaps = false
        for j in keep_indices
            e1, e2 = entities[i], entities[j]
            if (e1.start_pos <= e2.end_pos && e2.start_pos <= e1.end_pos)
                overlaps = true
                break
            end
        end
        
        if !overlaps
            push!(keep_indices, i)
        end
    end
    
    # Replace entities with filtered list using resize
    if length(keep_indices) < length(entities)
        filtered = entities[keep_indices]
        empty!(entities)
        append!(entities, filtered)
    end
end

# ============================================================================
# Entity Type Utilities
# ============================================================================

"""
    get_entity_types()::Vector{Symbol}

Get list of all supported entity types.
"""
function get_entity_types()::Vector{Symbol}
    return [
        :person, :organization, :location, :date, :time,
        :email, :url, :phone, :money, :percentage,
        :number, :command, :file, :process, :product, :event, :work_of_art
    ]
end

# ============================================================================
# Custom Pattern Support
# ============================================================================

"""
    add_custom_pattern!(model::EntityModel, name::String, pattern::String)

Add a custom regex pattern for entity extraction.
"""
function add_custom_pattern!(model::EntityModel, name::String, pattern::String)
    model.custom_patterns[name] = Regex(pattern)
end

# ============================================================================
# Training Support
# ============================================================================

"""
    train_entity_model(model::EntityModel, training_data::Vector{Dict})::EntityModel

Train entity model on labeled data.
Currently supports gazetteer population and pattern refinement.
"""
function train_entity_model(model::EntityModel, training_data::Vector{Dict})::EntityModel
    # Extract entities from training data to populate gazetteers
    for example in training_data
        entities = get(example, "entities", [])
        for ent in entities
            word = get(ent, "word", "")
            type_str = get(ent, "type", "")
            type = Symbol(uppercasefirst(type_str))
            
            # Map string to EntityType
            entity_type = get_entity_type_symbol(type)
            
            if entity_type !== nothing && !isempty(word)
                # Add to gazetteer
                if !haskey(model.gazetteers, entity_type)
                    model.gazetteers[entity_type] = Set{String}()
                end
                push!(model.gazetteers[entity_type], lowercase(word))
            end
        end
    end
    
    return model
end

function get_entity_type_symbol(sym::Symbol)::Union{EntityType,Nothing}
    str_name = lowercase(string(sym))
    
    for (type_str, type_sym) in ENTITY_TYPE_MAP
        if lowercase(type_str) == str_name || type_sym == sym
            return getfield(EntityExtractor, Symbol(type_str))
        end
    end
    
    return nothing
end

const ENTITY_TYPE_MAP = Dict{String,Symbol}(
    "PERSON" => :person,
    "ORGANIZATION" => :organization,
    "LOCATION" => :location,
    "DATE" => :date,
    "TIME" => :time,
    "EMAIL" => :email,
    "URL" => :url,
    "PHONE" => :phone,
    "MONEY" => :money,
    "PERCENTAGE" => :percentage,
    "NUMBER" => :number,
    "COMMAND" => :command,
    "FILE" => :file,
    "PROCESS" => :process,
    "PRODUCT" => :product,
    "EVENT" => :event,
    "WORK_OF_ART" => :work_of_art,
    "ACTION" => :action,
    "UNKNOWN" => :unknown
)

# ============================================================================
# Entity Relationship Extraction
# ============================================================================

"""
    extract_relationships(model::EntityModel, text::String)::Vector{Dict{String,Any}}

Extract simple relationships between entities in text.
Looks for patterns like "X works at Y", "X lives in Y", etc.
"""
function extract_relationships(model::EntityModel, text::String)::Vector{Dict{String,Any}}
    entities = extract_entities(model, text)
    relationships = Dict{String,Any}[]
    
    # Simple relationship patterns
    relationship_patterns = [
        r"(\w+)\s+(?:works?\s+at|works?\s+for)\s+(\w+)",
        r"(\w+)\s+(?:lives?\s+in|is\s+from)\s+(\w+)",
        r"(\w+)\s+(?:founded|created|built)\s+(\w+)",
        r"(\w+)\s+(?:is\s+a\s+member\s+of|part\s+of)\s+(\w+)",
    ]
    
    for pattern in relationship_patterns
        for m in eachmatch(pattern, text)
            subj = m.captures[1]
            obj = m.captures[2]
            
            # Find entity types
            subj_entity = find_entity_containing(entities, subj)
            obj_entity = find_entity_containing(entities, obj)
            
            if subj_entity !== nothing && obj_entity !== nothing
                push!(relationships, Dict(
                    "subject" => subj,
                    "subject_type" => string(subj_entity.entity_type),
                    "object" => obj,
                    "object_type" => string(obj_entity.entity_type),
                    "relation" => extract_relation_type(pattern)
                ))
            end
        end
    end
    
    return relationships
end

function find_entity_containing(entities::Vector{Entity}, text::String)::Union{Entity,Nothing}
    for e in entities
        if occursin(lowercase(text), lowercase(e.text)) || occursin(lowercase(e.text), lowercase(text))
            return e
        end
    end
    return nothing
end

function extract_relation_type(pattern::Regex)::String
    pattern_str = string(pattern)
    if occursin("works", pattern_str)
        return "works_at"
    elseif occursin("lives", pattern_str)
        return "lives_in"
    elseif occursin("founded", pattern_str)
        return "founded"
    elseif occursin("member", pattern_str) || occursin("part", pattern_str)
        return "member_of"
    else
        return "related_to"
    end
end

# ============================================================================
# Model Persistence
# ============================================================================

"""
    save_entity_model(model::EntityModel, path::String)::Bool

Save entity model to JSON file.
"""
function save_entity_model(model::EntityModel, path::String)::Bool
    data = Dict(
        "patterns" => [[string(k), string(v)] for (k, vs) in model.patterns for v in vs],
        "gazetteers" => [[string(k), collect(v)] for (k, v) in model.gazetteers]
    )
    
    try
        dir = dirname(path)
        !isempty(dir) && !isdir(dir) && mkpath(dir)
        
        open(path, "w") do f
            JSON.print(f, data, 2)
        end
        return true
    catch e
        @error "Failed to save entity model" exception=e
        return false
    end
end

"""
    load_entity_model(path::String)::Union{EntityModel,Nothing}

Load entity model from JSON file.
"""
function load_entity_model(path::String)::Union{EntityModel,Nothing}
    if !isfile(path)
        return nothing
    end
    
    try
        data = open(path, "r") do f
            JSON.parse(f)
        end
        
        model = EntityModel()
        
        # Load gazetteers
        for gaz in data["gazetteers"]
            type_str = gaz[1]
            entries = gaz[2]
            entity_type = get_entity_type_symbol(Symbol(type_str))
            if entity_type !== nothing
                model.gazetteers[entity_type] = Set(lowercase.(entries))
            else
                # Try to add as custom entity type string
                model.gazetteers[UNKNOWN] = Set(lowercase.(entries))
            end
        end
        
        return model
    catch e
        @error "Failed to load entity model" exception=e
        return nothing
    end
end

end # module EntityExtractor