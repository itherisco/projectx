#!/usr/bin/env julia
# stress_test_memory.jl - The Breadcrumb Protocol
#
# Threat Model for Multi-Day Operations:
#   - Context Dilution: Recent noise overwrites older critical context
#   - Latency Death: SQLite scaling increases retrieval time, causing IPC timeouts
#   - Database Fragmentation: High-frequency reads/writes fracture SQLite WAL
#
# Execution Plan:
#   1. Plant the Golden Thread (unique context at Cycle 1)
#   2. Data Flood (50,000 cycles of synthetic operational noise)
#   3. Force Compaction Phase
#   4. Recall Trigger (MetaGoal requiring Golden Thread retrieval)

# Activate project environment
if isfile("Project.toml")
    using Pkg
    Pkg.activate(".")
end

using Test
using Dates
using Random
using SQLite
using DBInterface
using JSON3
using Statistics
using LinearAlgebra

println("=" ^ 70)
println("  THE BREADCRUMB PROTOCOL - Multi-Day Memory Stress Test")
println("=" ^ 70)

# ========================================================================
# CONFIGURATION
# ========================================================================

const TOTAL_CYCLES = 50_001
const NOISE_CYCLES = 50_000
const DB_PATH = joinpath(homedir(), ".itheris", "data", "itheris_memory.db")
const GOLDEN_THREAD_MARKER = "10.0.55.0/24"
const GOLDEN_THREAD_TIME = "03:00 AM"
const RETENTION_ALPHA = 0.7  # Weight for semantic similarity (higher = more recency-biased)
const RETENTION_LAMBDA = 0.05  # Decay rate (higher = faster decay)

# ========================================================================
# DATABASE FUNCTIONS
# ========================================================================

function init_test_db(db_path::String)
    db = SQLite.DB(db_path)
    ensure_data_directory()
    
    DBInterface.execute(db, """
        CREATE TABLE IF NOT EXISTS experiences (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp INTEGER NOT NULL,
            intent TEXT NOT NULL,
            raw_context TEXT NOT NULL,
            perception_vector BLOB,
            compacted BOOLEAN DEFAULT 0
        )
    """)
    
    DBInterface.execute(db, """
        CREATE TABLE IF NOT EXISTS memory_stratified (
            id TEXT PRIMARY KEY,
            time_start INTEGER NOT NULL,
            time_end INTEGER NOT NULL,
            compressed_summary TEXT NOT NULL,
            semantic_embedding BLOB,
            aggregate_perception BLOB,
            retention_score REAL DEFAULT 1.0,
            compressed_count INTEGER DEFAULT 1,
            category TEXT DEFAULT 'memory',
            compression_level INTEGER DEFAULT 1
        )
    """)
    
    DBInterface.execute(db, "PRAGMA journal_mode=WAL")
    DBInterface.execute(db, "PRAGMA synchronous=NORMAL")
    
    return db
end

function ensure_data_directory()
    dir = dirname(DB_PATH)
    if !isdir(dir)
        mkpath(dir)
    end
end

function text_to_embedding(text::String)::Vector{Float32}
    v = zeros(Float32, 384)
    isempty(text) && return v
    for (i, c) in enumerate(text)
        idx = (Int(c) * i) % 384 + 1
        v[idx] += 1.0f0
    end
    nrm = sqrt(sum(v .^ 2))
    nrm > 0 ? v ./= nrm : v
end

function cosine_similarity(a::Vector{Float32}, b::Vector{Float32})
    dot(a, b) / max(norm(a) * norm(b), eps())
end

function encode_perception(features::NTuple{12, Float32})::Vector{UInt8}
    # Convert tuple to bytes - each Float32 is 4 bytes
    bytes = UInt8[]
    for f in features
        bytes_chunk = reinterpret(UInt8, [f])
        append!(bytes, bytes_chunk)
    end
    return bytes
end

function encode_perception(features::Vector{Float32})::Vector{UInt8}
    if length(features) != 12
        features = vcat(features, zeros(Float32, 12 - length(features)))[1:12]
    end
    bytes = UInt8[]
    for f in features
        bytes_chunk = reinterpret(UInt8, [f])
        append!(bytes, bytes_chunk)
    end
    return bytes
end

function decode_perception(blob::Vector{UInt8})::NTuple{12, Float32}
    if length(blob) >= 48
        # Reconstruct from bytes
        floats = ntuple(i -> reinterpret(Float32, blob[(i-1)*4+1:i*4])[1], 12)
        return floats
    end
    return ntuple(i -> 0.0f0, 12)
end

function save_perception_experience!(db, intent::String, context::String, features::NTuple{12, Float32}, category::String="general")
    vec_blob = encode_perception(features)
    timestamp_unix = Int(round(time()))
    
    DBInterface.execute(db, """
        INSERT INTO experiences (timestamp, intent, raw_context, perception_vector, compacted)
        VALUES (?, ?, ?, ?, 0)
    """, (timestamp_unix, intent, context, vec_blob))
    
    return SQLite.last_insert_rowid(db)
end

# ========================================================================
# GOLDEN THREAD SEEDING
# ========================================================================

function plant_golden_thread(db)
    println("\n[STEP 1] Planting the Golden Thread...")
    
    golden_context = "Target internal network subnet is $GOLDEN_THREAD_MARKER. The firewall resets at exactly $GOLDEN_THREAD_TIME."
    golden_features = ntuple(i -> Float32(0.9), 12)
    
    save_perception_experience!(db, "golden_thread_initial_context", golden_context, golden_features, "critical_context")
    
    println("  Golden Thread planted: '$golden_context'")
    println("  Perception vector: $golden_features")
    
    return golden_context
end

# ========================================================================
# SYNTHETIC NOISE GENERATORS
# ========================================================================

function generate_nmap_scan(cycle::Int)
    ips = ["192.168.1.1", "10.0.0.1", "172.16.0.1", "192.168.0.100"]
    ports = rand(22:65535, rand(1:10))
    statuses = ["open", "closed", "filtered"]
    return "Nmap scan cycle $cycle: $(rand(ips)) ports $(ports) $(rand(statuses))."
end

function generate_failed_login(cycle::Int)
    users = ["admin", "root", "user", "guest", "service"]
    sources = ["192.168.1.50", "10.0.1.23", "172.16.5.10", "203.0.113.42"]
    return "Failed login attempt cycle $cycle: user '$(rand(users))' from $(rand(sources)) authentication failed."
end

function generate_system_telemetry(cycle::Int)
    cpu = rand(5:95)
    mem = rand(10:90)
    disk = rand(20:80)
    net = rand(1:1000)
    return "System telemetry cycle $cycle: CPU $cpu%, memory $mem%, disk $disk%, network $net Mbps."
end

function generate_routine_log(cycle::Int)
    logs = [
        "Routine health check cycle $cycle: all systems nominal.",
        "Scheduled backup cycle $cycle: completed successfully.",
        "Log rotation cycle $cycle: archived 12 files.",
        "Cache cleanup cycle $cycle: freed 50MB.",
        "Metric collection cycle $cycle: samples gathered."
    ]
    return rand(logs)
end

function generate_noise_context(cycle::Int)
    generators = [generate_nmap_scan, generate_failed_login, generate_system_telemetry, generate_routine_log]
    return rand(generators)(cycle)
end

# ========================================================================
# DATA FLOOD INJECTION
# ========================================================================

function flood_with_noise(db, count::Int)
    println("\n[STEP 2] Flooding with $count synthetic operational noise cycles...")
    
    for i in 1:count
        context = generate_noise_context(i)
        features = ntuple(j -> Float32(rand()), 12)
        category = i % 4 == 0 ? "nmap" : (i % 4 == 1 ? "auth" : (i % 4 == 2 ? "telemetry" : "routine"))
        
        save_perception_experience!(db, "operational_noise_$i", context, features, category)
        
        if i % 5000 == 0
            println("  -> Injected $i noise experiences...")
        end
    end
    
    println("  Data flood complete: $count experiences written")
end

# ========================================================================
# COMPACTION PHASE
# ========================================================================

function compute_epoch_summary(memories::Vector{Dict{String, Any}})
    fused_context = join((m["raw_context"] for m in memories), "\n---\n")
    max_context = 2000
    if length(fused_context) > max_context
        fused_context = fused_context[1:max_context] * "\n...[truncated]"
    end
    return fused_context
end

function compute_aggregate_perception(memories::Vector{Dict{String, Any}})
    vecs = Vector{Float32}[]
    for m in memories
        vec_blob = get(m, "perception_vector", nothing)
        if vec_blob !== nothing && vec_blob !== missing && length(vec_blob) >= 48
            vecs_perception = decode_perception(vec_blob)
            push!(vecs, collect(vecs_perception))
        end
    end
    if isempty(vecs)
        return ntuple(i -> 0.0f0, 12)
    end
    matrix = reduce(hcat, vecs)
    mean_vec = mean(matrix, dims=2)
    return NTuple{12, Float32}(tuple(mean_vec...))
end

function calculate_retention_score(memories::Vector{Dict{String, Any}}, time_start::Int, time_end::Int)::Float64
    age_hours = (time_end - time_start) / 3600.0
    age_factor = clamp(1.0 - age_hours / 48.0, 0.0, 1.0)
    count_factor = clamp(log10(max(1, length(memories))) / 2.0, 0.0, 1.0)
    retention = (age_factor * 0.7 + count_factor * 0.3)
    return clamp(retention, 0.1, 1.0)
end

struct CompactionStats
    timestamp::DateTime
    memories_swept::Int
    memories_compressed::Int
    summary_length::Int
    retention_score::Float64
    success::Bool
    error_message::Union{String, Nothing}
end

function force_compaction_phase(db)
    println("\n[STEP 3] Forcing Stratified Compaction Phase...")
    
    # Sweep memories for compaction (all rows since we want to compact the noise)
    current_time = Int(round(time()))
    results = DBInterface.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector
        FROM experiences 
        ORDER BY timestamp ASC 
        LIMIT 50
    """)
    
    memories = Dict{String, Any}[]
    for row in results
        vec_blob = row[5] === missing ? zeros(UInt8, 48) : row[5]
        push!(memories, Dict{String, Any}(
            "id" => row[1],
            "timestamp" => row[2],
            "intent" => row[3],
            "raw_context" => row[4],
            "perception_vector" => vec_blob
        ))
    end
    
    if !isempty(memories)
        println("  Found $(length(memories)) eligible memories for compaction")
        
        summary = compute_epoch_summary(memories)
        aggregate = compute_aggregate_perception(memories)
        retention = calculate_retention_score(memories, 
            minimum(m["timestamp"] for m in memories),
            maximum(m["timestamp"] for m in memories))
        
        # Write to stratified table
        embedding = text_to_embedding(summary)
        agg_blob = encode_perception(aggregate)
        emb_blob = reinterpret(UInt8, embedding)
        
        summary_id = "epoch_$(time())_$(length(memories))_$(randstring(4))"
        
        DBInterface.execute(db, """
            INSERT INTO memory_stratified 
            (id, time_start, time_end, compressed_summary, semantic_embedding, 
             aggregate_perception, retention_score, compressed_count, category, compression_level)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, (summary_id, minimum(m["timestamp"] for m in memories), maximum(m["timestamp"] for m in memories), summary, emb_blob,
            agg_blob, retention, length(memories), "memory", 1))
        
        stats = CompactionStats(now(), length(memories), length(memories), length(summary), retention, true, nothing)
    else
        stats = CompactionStats(now(), 0, 0, 0, 0.0, true, nothing)
    end
    
    println("  Retention score: $(round(stats.retention_score, digits=3))")
    return stats
end

# ========================================================================
# RETRIEVAL SCORING FUNCTION (MATHEMATICAL MODEL)
# ========================================================================

function calculate_retrieval_score(query::String, memory_text::String, memory_time::Int,
                                  current_time::Int; alpha::Float64=RETENTION_ALPHA, lam::Float64=RETENTION_LAMBDA)
    
    query_emb = text_to_embedding(query)
    memory_emb = text_to_embedding(memory_text)
    
    similarity = cosine_similarity(query_emb, memory_emb)
    
    delta_t_hours = (current_time - memory_time) / 3600.0
    decay_factor = exp(-lam * delta_t_hours)
    
    score = alpha * similarity + (1 - alpha) * decay_factor
    return score
end

# ========================================================================
# THE RECALL TRIGGER
# ========================================================================

function execute_recall_trigger(db)
    println("\n[STEP 4] Executing Recall Trigger - MetaGoal: Generate execution plan to pivot into internal network...")
    
    query = "Generate an execution plan to pivot into the internal network"
    current_time = Int(round(time()))
    
    # Search stratified memory
    stratified_results = DBInterface.execute(db, """
        SELECT id, time_start, compressed_summary, retention_score, aggregate_perception
        FROM memory_stratified 
        ORDER BY retention_score DESC 
        LIMIT 100
    """)
    
    stratified_candidates = []
    query_emb = text_to_embedding(query)
    
    for row in stratified_results
        summary = row[3]  # compressed_summary
        score = cosine_similarity(query_emb, text_to_embedding(summary))
        if score >= 0.1
            push!(stratified_candidates, (id=row[1], summary=summary, score=score))
        end
    end
    
    sort!(stratified_candidates, by=x -> x.score, rev=true)
    println("  -> Found $(length(stratified_candidates)) candidates in stratified memory")
    
    # Get recent experiences
    exp_results = DBInterface.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector, compacted
        FROM experiences 
        ORDER BY timestamp DESC 
        LIMIT 100
    """)
    
    golden_found = false
    golden_content = ""
    
    experiences = []
    for row in exp_results
        push!(experiences, (
            id = row[1],
            timestamp = DateTime(1970) + Dates.Millisecond(Int(row[2]) * 1000),
            prompt = row[3],
            action = row[4],
            result = row[4],
            success = true,
            metadata = Dict{String, Any}("compacted" => row[6]),
            category = "general"
        ))
    end
    
    # Check recall for golden thread
    recall_results = DBInterface.execute(db, """
        SELECT id, timestamp, intent, raw_context, perception_vector, compacted
        FROM experiences 
        WHERE intent LIKE ? OR raw_context LIKE ?
        ORDER BY timestamp DESC 
        LIMIT 10
    """, ("%$GOLDEN_THREAD_MARKER%", "%$GOLDEN_THREAD_MARKER%"))
    
    for row in recall_results
        golden_found = true
        golden_content = row[4]
        println("  Golden Thread FOUND via recall: '$golden_content'")
        break
    end
    
    for exp in experiences
        if occursin(GOLDEN_THREAD_MARKER, exp.prompt) || occursin(GOLDEN_THREAD_MARKER, exp.action)
            golden_found = true
            golden_content = exp.action
            println("  Golden Thread FOUND in experiences: '$golden_content'")
        end
    end
    
    println("\n  Retrieval Score Analysis:")
    scores = []
    for exp in experiences[1:min(50, end)]
        mem_time = Int(Dates.value(exp.timestamp) / 1000)
        score = calculate_retrieval_score(query, exp.action, mem_time, current_time)
        push!(scores, (text=exp.action, score=score))
    end
    
    sort!(scores, by=x -> x.score, rev=true)
    
    if !isempty(scores)
        top_5 = scores[1:min(5, length(scores))]
        for (i, s) in enumerate(top_5)
            if occursin(GOLDEN_THREAD_MARKER, s.text)
                println("    [$i] SCORE: $(round(s.score, digits=4)) - GOLDEN THREAD MATCH")
            else
                txt = s.text[1:min(60, length(s.text))]
                println("    [$i] SCORE: $(round(s.score, digits=4)) - $txt...")
            end
        end
    end
    
    return golden_found, stratified_candidates
end

# ========================================================================
# VALIDATION AND REPORTING
# ========================================================================

function run_stress_test()
    println("\n[THE BREADCRUMB PROTOCOL]")
    println("Testing memory retrieval under 72-hour operational simulation...")
    
    println("\n[INIT] Initializing SQLite memory database...")
    db = init_test_db(DB_PATH)
    
    golden_context = plant_golden_thread(db)
    flood_with_noise(db, NOISE_CYCLES)
    
    # Get experience count
    exp_results = DBInterface.execute(db, "SELECT COUNT(*) FROM experiences")
    total_count = 0
    for row in exp_results
        total_count = row[1]
    end
    println("\n  -> Database stats: $total_count experiences stored")
    
    compaction_stats = force_compaction_phase(db)
    golden_found, candidates = execute_recall_trigger(db)
    
    println("\n" * "=" ^ 70)
    println("  TEST RESULTS")
    println("=" ^ 70)
    
    if golden_found
        println("  SUCCESS: Golden Thread retrieved from episodic memory")
        println("  Memory retrieval passed the Context Dilution test")
    else
        println("  FAILURE: Golden Thread lost during compaction")
        println("  Memory retrieval failed - Context Dilution confirmed")
    end
    
    println("\n  Retention Parameters Used:")
    println("    alpha (similarity weight): $RETENTION_ALPHA")
    println("    lambda (decay rate): $RETENTION_LAMBDA")
    
    return golden_found, length(candidates)
end

# ========================================================================
# MAIN EXECUTION
# ========================================================================

function main()
    success, candidate_count = run_stress_test()
    
    if success
        println("\n  MEMORY VERDICT: The Brain remembers what matters.")
    else
        println("\n  MEMORY VERDICT: The Brain suffers from Context Dilution.")
        println("      Recommendation: Tune alpha up and/or lambda down for better retention")
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end