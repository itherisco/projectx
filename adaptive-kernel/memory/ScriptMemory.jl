# memory/ScriptMemory.jl - Procedural Memory for Synthesized Scripts
# Stores successful scripts keyed by task type for recall and reuse
# Integrates with the self-evolution system

module ScriptMemory

using Dates
using UUIDs
using JSON
using Serialization

export 
    ScriptMemoryStore,
    store_successful_script!,
    recall_similar_scripts,
    get_script_by_id,
    get_all_task_types,
    get_memory_stats,
    load_from_disk,
    save_to_disk

# ============================================================================
# SCRIPT MEMORY STORE
# ============================================================================

"""
    SynthesizedScript - Represents a successfully synthesized and executed script

# Fields
- `id::String`: Unique identifier
- `task_type::String`: Category of task (e.g., "http_request", "data_parse")
- `task_description::String`: Original task description
- `script_content::String`: The actual script code
- `language::String`: Programming language (julia, rust, python, shell)
- `execution_result::Dict`: Result of execution
- `created_at::DateTime`: When the script was synthesized
- `last_used_at::DateTime`: Last time the script was recalled
- `use_count::Int`: Number of times this script has been recalled
- `success_rate::Float64`: Ratio of successful executions
"""
mutable struct SynthesizedScript
    id::String
    task_type::String
    task_description::String
    script_content::String
    language::String
    execution_result::Dict{String, Any}
    created_at::DateTime
    last_used_at::DateTime
    use_count::Int
    success_rate::Float64
    
    function SynthesizedScript(
        task_type::String,
        task_description::String,
        script_content::String,
        language::String;
        execution_result::Dict{String, Any} = Dict()
    )
        now_time = now()
        new(
            string(uuid4())[1:8],
            task_type,
            task_description,
            script_content,
            language,
            execution_result,
            now_time,
            now_time,
            0,
            1.0  # Initial success rate
        )
    end
end

"""
    ScriptMemoryStore - Store for synthesized scripts with recall capability
"""
mutable struct ScriptMemoryStore
    scripts::Dict{String, SynthesizedScript}           # id -> script
    task_index::Dict{String, Set{String}}              # task_type -> set of script ids
    keyword_index::Dict{String, Set{String}}           # keyword -> set of script ids
    storage_path::String
    max_scripts::Int
    max_age_days::Int
    
    function ScriptMemoryStore(
        storage_path::String = joinpath(@__DIR__, "..", "..", "data", "script_memory");
        max_scripts::Int = 1000,
        max_age_days::Int = 90
    )
        new(
            Dict{String, SynthesizedScript}(),
            Dict{String, Set{String}}(),
            Dict{String, Set{String}}(),
            storage_path,
            max_scripts,
            max_age_days
        )
    end
end

# ============================================================================
# CORE OPERATIONS
# ============================================================================

"""
    store_successful_script! - Store a newly synthesized script

# Arguments
- `store::ScriptMemoryStore`: The memory store
- `task_type::String`: Category of the task
- `task_description::String`: Original task description
- `script_content::String`: The script code
- `language::String`: Programming language
- `execution_result::Dict`: Execution result

# Returns
- `String`: The ID of the stored script
"""
function store_successful_script!(
    store::ScriptMemoryStore,
    task_type::String,
    task_description::String,
    script_content::String,
    language::String;
    execution_result::Dict{String, Any} = Dict()
)::String
    
    # Create the script record
    script = SynthesizedScript(
        task_type,
        task_description,
        script_content,
        language;
        execution_result = execution_result
    )
    
    # Store in main dictionary
    store.scripts[script.id] = script
    
    # Index by task type
    if !haskey(store.task_index, task_type)
        store.task_index[task_type] = Set{String}()
    end
    push!(store.task_index[task_type], script.id)
    
    # Index by keywords
    keywords = extract_keywords(task_description)
    for keyword in keywords
        if !haskey(store.keyword_index, keyword)
            store.keyword_index[keyword] = Set{String}()
        end
        push!(store.keyword_index[keyword], script.id)
    end
    
    # Check capacity and prune if needed
    prune_old_scripts!(store)
    
    @info "Stored synthesized script" 
          id=script.id 
          task_type=task_type
          total_scripts=length(store.scripts)
    
    return script.id
end

"""
    recall_similar_scripts - Find scripts similar to a given task

# Arguments
- `store::ScriptMemoryStore`: The memory store
- `task_description::String`: Description of the task to find scripts for
- `task_type::Union{String, Nothing}`: Optional task type filter
- `max_results::Int`: Maximum number of results to return

# Returns
- `Vector{SynthesizedScript}`: Matching scripts sorted by relevance
"""
function recall_similar_scripts(
    store::ScriptMemoryStore,
    task_description::String;
    task_type::Union{String, Nothing} = nothing,
    max_results::Int = 5
)::Vector{SynthesizedScript}
    
    candidate_ids = Set{String}()
    
    # Start with task type filter if provided
    if task_type !== nothing && haskey(store.task_index, task_type)
        candidate_ids = union(candidate_ids, store.task_index[task_type])
    end
    
    # Add matching keyword matches
    keywords = extract_keywords(task_description)
    for keyword in keywords
        if haskey(store.keyword_index, keyword)
            candidate_ids = union(candidate_ids, store.keyword_index[keyword])
        end
    end
    
    # If no candidates, try broader search
    if isempty(candidate_ids)
        # Fall back to returning most recently used scripts
        candidate_ids = Set(keys(store.scripts))
    end
    
    # Score and rank candidates
    scored = Vector{Tuple{String, Float64}}()
    for id in candidate_ids
        if haskey(store.scripts, id)
            script = store.scripts[id]
            score = calculate_relevance(script, task_description, keywords)
            push!(scored, (id, score))
        end
    end
    
    # Sort by score (highest first)
    sort!(scored, by = x -> x[2], rev = true)
    
    # Get top results
    results = SynthesizedScript[]
    for (id, score) in scored[1:min(max_results, length(scored))]
        script = store.scripts[id]
        script.last_used_at = now()
        script.use_count += 1
        push!(results, script)
    end
    
    @info "Recalled scripts" 
          task=task_description[1:min(50, length(task_description))]
          found=length(results)
    
    return results
end

"""
    get_script_by_id - Retrieve a specific script by ID
"""
function get_script_by_id(store::ScriptMemoryStore, script_id::String)::Union{SynthesizedScript, Nothing}
    return get(store.scripts, script_id, nothing)
end

"""
    get_all_task_types - Get list of all stored task types
"""
function get_all_task_types(store::ScriptMemoryStore)::Vector{String}
    return collect(keys(store.task_index))
end

"""
    get_memory_stats - Get statistics about the script memory
"""
function get_memory_stats(store::ScriptMemoryStore)::Dict{String, Any}
    total_scripts = length(store.scripts)
    total_task_types = length(store.task_index)
    total_keywords = length(store.keyword_index)
    
    # Calculate average success rate
    total_success = 0.0
    total_use = 0
    for script in values(store.scripts)
        total_success += script.success_rate * script.use_count
        total_use += script.use_count
    end
    avg_success_rate = total_use > 0 ? total_success / total_use : 0.0
    
    # Find most used script
    most_used_id = ""
    most_used_count = 0
    for (id, script) in store.scripts
        if script.use_count > most_used_count
            most_used_id = id
            most_used_count = script.use_count
        end
    end
    
    return Dict(
        "total_scripts" => total_scripts,
        "total_task_types" => total_task_types,
        "total_keywords" => total_keywords,
        "average_success_rate" => avg_success_rate,
        "total_recalls" => total_use,
        "most_used_script" => most_used_id,
        "most_used_count" => most_used_count,
        "storage_path" => store.storage_path
    )
end

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

"""
    extract_keywords - Extract searchable keywords from task description
"""
function extract_keywords(description::String)::Vector{String}
    keywords = Set{String}()
    
    # Common technical patterns
    patterns = [
        "http" => "network",
        "https" => "network",
        "ftp" => "network",
        "ssh" => "network",
        "json" => "parsing",
        "xml" => "parsing",
        "yaml" => "parsing",
        "csv" => "parsing",
        "file" => "filesystem",
        "directory" => "filesystem",
        "path" => "filesystem",
        "database" => "database",
        "sql" => "database",
        "api" => "api",
        "rest" => "api",
        "graphql" => "api",
        "encrypt" => "crypto",
        "decrypt" => "crypto",
        "hash" => "crypto",
        "sort" => "algorithm",
        "search" => "algorithm",
        "filter" => "algorithm"
    ]
    
    desc_lower = lowercase(description)
    for (pattern, keyword) in patterns
        if occursin(pattern, desc_lower)
            push!(keywords, keyword)
        end
    end
    
    # Also add significant words
    words = split(description, r"\s+")
    for word in words
        cleaned = strip(word, [',', '.', '!', '?', ':', ';'])
        if length(cleaned) > 3
            push!(keywords, lowercase(cleaned))
        end
    end
    
    return collect(keywords)
end

"""
    calculate_relevance - Calculate relevance score for a script given a task
"""
function calculate_relevance(
    script::SynthesizedScript,
    task_description::String,
    task_keywords::Vector{String}
)::Float64
    score = 0.0
    
    # Base score from success rate
    score += script.success_rate * 0.3
    
    # Usage count bonus (logarithmic)
    score += min(0.3, log10(script.use_count + 1) * 0.1)
    
    # Recency bonus
    days_since_creation = (now() - script.created_at).value / (1000 * 60 * 60 * 24)
    score += max(0, 0.2 - days_since_creation * 0.01)
    
    # Keyword match bonus
    script_keywords = extract_keywords(script.task_description)
    matches = length(intersect(Set(task_keywords), Set(script_keywords)))
    score += min(0.4, matches * 0.1)
    
    return clamp(score, 0.0, 1.0)
end

"""
    prune_old_scripts - Remove old scripts when storage is full
"""
function prune_old_scripts!(store::ScriptMemoryStore)
    if length(store.scripts) <= store.max_scripts
        return
    end
    
    # Sort by last used time
    sorted = sort(collect(store.scripts), by = x -> x[2].last_used_at)
    
    # Remove oldest scripts until under capacity
    to_remove = length(store.scripts) - store.max_scripts
    for i in 1:to_remove
        id = sorted[i][1]
        script = store.scripts[id]
        
        # Remove from indices
        if haskey(store.task_index, script.task_type)
            delete!(store.task_index[script.task_type], id)
        end
        
        # Remove from keyword index
        keywords = extract_keywords(script.task_description)
        for keyword in keywords
            if haskey(store.keyword_index, keyword)
                delete!(store.keyword_index[keyword], id)
            end
        end
        
        delete!(store.scripts, id)
    end
    
    @info "Pruned old scripts" removed=to_remove remaining=length(store.scripts)
end

"""
    prune_by_age - Remove scripts older than max_age_days
"""
function prune_by_age!(store::ScriptMemoryStore)
    cutoff = now() - Day(store.max_age_days)
    
    to_remove = String[]
    for (id, script) in store.scripts
        if script.created_at < cutoff
            push!(to_remove, id)
        end
    end
    
    for id in to_remove
        script = store.scripts[id]
        
        if haskey(store.task_index, script.task_type)
            delete!(store.task_index[script.task_type], id)
        end
        
        keywords = extract_keywords(script.task_description)
        for keyword in keywords
            if haskey(store.keyword_index, keyword)
                delete!(store.keyword_index[keyword], id)
            end
        end
        
        delete!(store.scripts, id)
    end
    
    if !isempty(to_remove)
        @info "Pruned old scripts by age" removed=length(to_remove)
    end
end

# ============================================================================
# PERSISTENCE
# ============================================================================

"""
    save_to_disk - Save script memory to disk
"""
function save_to_disk(store::ScriptMemoryStore)::Bool
    try
        # Ensure directory exists
        if !isdir(store.storage_path)
            mkpath(store.storage_path)
        end
        
        # Serialize the store
        serialize_path = joinpath(store.storage_path, "script_memory.jls")
        open(serialize_path, "w") do f
            serialize(f, store)
        end
        
        @info "Script memory saved to disk" path=serialize_path
        return true
        
    catch e
        @warn "Failed to save script memory" error=e
        return false
    end
end

"""
    load_from_disk - Load script memory from disk
"""
function load_from_disk(
    storage_path::String = joinpath(@__DIR__, "..", "..", "data", "script_memory")
)::Union{ScriptMemoryStore, Nothing}
    
    serialize_path = joinpath(storage_path, "script_memory.jls")
    
    if !isfile(serialize_path)
        @info "No existing script memory found, creating new store"
        return ScriptMemoryStore(storage_path)
    end
    
    try
        store = open(serialize_path, "r") do f
            deserialize(f)
        end
        
        @info "Script memory loaded from disk" 
              scripts=length(store.scripts)
              task_types=length(store.task_index)
        
        return store
        
    catch e
        @warn "Failed to load script memory" error=e
        return ScriptMemoryStore(storage_path)
    end
end

# ============================================================================
# FACTORY FUNCTION
# ============================================================================

"""
    create_script_memory - Create a new script memory store
"""
function create_script_memory(
    storage_path::String = joinpath(@__DIR__, "..", "..", "data", "script_memory");
    load_existing::Bool = true
)::ScriptMemoryStore
    
    if load_existing
        store = load_from_disk(storage_path)
        if store !== nothing
            return store
        end
    end
    
    return ScriptMemoryStore(storage_path)
end

end # module ScriptMemory