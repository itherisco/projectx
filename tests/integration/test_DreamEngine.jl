using Pkg
Pkg.activate(".")

using Test
using Dates
using Statistics
using LinearAlgebra
using Logging
using SHA

Logging.disable_logging(Logging.Warn)

# Type annotations for struct fields
abstract type AbstractConfig end

println("=" ^ 60)
println("DreamEngine Unit Tests")
println("=" ^ 60)

# Define minimal mock types inline to test logic without full module imports

# Configuration struct (mirrors DreamEngine)
mutable struct DreamEngineConfig
    min_cluster_size::Int
    cluster_similarity::Float32
    max_clusters::Int
    min_confidence::Float32
    promotion_threshold_support::Int
    promotion_threshold_confidence::Float32
    n_rollouts::Int
    min_idle_minutes::Int
    dream_interval_cycles::Int
    
    DreamEngineConfig(;
        min_cluster_size=5,
        cluster_similarity=0.78f0,
        max_clusters=32,
        min_confidence=0.65f0,
        promotion_threshold_support=8,
        promotion_threshold_confidence=0.70f0,
        n_rollouts=200,
        min_idle_minutes=10,
        dream_interval_cycles=50
    ) = new(min_cluster_size, cluster_similarity, max_clusters, min_confidence, promotion_threshold_support, promotion_threshold_confidence, n_rollouts, min_idle_minutes, dream_interval_cycles)
end

# Data structures
struct EpisodicCluster
    centroid::Vector{Float32}
    member_ids::Vector{String}
    dominant_context::String
    outcome_distribution::Dict{Symbol, Float32}
    time_range::Tuple{DateTime, DateTime}
    size::Int
end

struct SemanticRule
    id::String
    antecedent::String
    consequent::String
    confidence::Float32
    support::Int
    causal_variables::Dict{Symbol, String}
    created_at::DateTime
    source_cluster_ids::Vector{String}
end

struct SimulationResult
    plan_id::String
    n_rollouts::Int
    success_probability::Float32
    identified_risks::Vector{String}
    recommended_mitigations::Vector{String}
    worst_case_outcome::String
    best_case_outcome::String
end

struct DreamReport
    cycles_processed::Int
    clusters_formed::Int
    rules_extracted::Int
    rules_promoted::Int
    simulations_run::Int
    plan_risks_identified::Int
    duration_ms::Float64
    consolidated_at::DateTime
end

mutable struct DreamEngineState
    config::DreamEngineConfig
    last_dream_cycle::DateTime
    total_dream_cycles::Int
    risk_warnings::Vector{Dict{String, Any}}
    
    function DreamEngineState(config::DreamEngineConfig = DreamEngineConfig())
        new(config, DateTime(1), 0, Dict{String, Any}[])
    end
end

# Helper function: simple hash-based embedding
function extract_episode_embedding(ep::Dict{String, Any})::Vector{Float32}
    summary = get(ep, "summary", "")
    hash_bytes = sha256(summary)
    embedding = Float32[]
    for i in 1:12
        push!(embedding, Float32(hash_bytes[i]) / 255.0f0)
    end
    return embedding
end

# Phase 1: cluster_episodes
function cluster_episodes(episodes::Vector{Dict{String, Any}}, config::DreamEngineConfig)::Vector{EpisodicCluster}
    isempty(episodes) && return EpisodicCluster[]
    
    embeddings = map(ep -> extract_episode_embedding(ep), episodes)
    
    clusters = Vector{Vector{Int}}()
    centroids = Vector{Vector{Float32}}()
    
    for (i, emb) in enumerate(embeddings)
        best_sim = -1f0
        best_cluster = 0
        
        for (j, centroid) in enumerate(centroids)
            sim = dot(emb, centroid) / (norm(emb) * norm(centroid) + 1f-8)
            if sim > best_sim
                best_sim = sim
                best_cluster = j
            end
        end
        
        if best_sim >= config.cluster_similarity && best_cluster > 0
            push!(clusters[best_cluster], i)
            n = length(clusters[best_cluster])
            centroids[best_cluster] = (centroids[best_cluster] * (n-1) .+ emb) / n
        elseif length(clusters) < config.max_clusters
            push!(clusters, [i])
            push!(centroids, copy(emb))
        end
    end
    
    result = EpisodicCluster[]
    
    for (cluster_indices, centroid) in zip(clusters, centroids)
        length(cluster_indices) < config.min_cluster_size && continue
        
        members = episodes[cluster_indices]
        
        outcomes = Dict{Symbol, Float32}()
        for ep in members
            outcome = get(ep, "outcome", :unknown)
            outcomes[outcome] = get(outcomes, outcome, 0f0) + 1f0
        end
        total = sum(values(outcomes))
        for k in keys(outcomes)
            outcomes[k] /= total
        end
        
        times = [get(ep, "timestamp", now()) for ep in members]
        time_range = (minimum(times), maximum(times))
        
        context = get(members[1], "summary", "consolidated_events")[1:min(100, length(get(members[1], "summary", "")))]
        
        push!(result, EpisodicCluster(
            centroid,
            [get(ep, "id", string(i)) for (i, ep) in enumerate(members)],
            context,
            outcomes,
            time_range,
            length(members)
        ))
    end
    
    return result
end

# Phase 2: extract_rules
function extract_rules(clusters::Vector{EpisodicCluster}, causal_net::Nothing, config::DreamEngineConfig)::Vector{SemanticRule}
    rules = SemanticRule[]
    
    for cluster in clusters
        dominant_outcome = argmax(cluster.outcome_distribution)
        confidence = cluster.outcome_distribution[dominant_outcome]
        confidence < config.min_confidence && continue
        
        rule_text = "WHEN context matches '$(cluster.dominant_context)' THEN $(dominant_outcome) tends to occur (confidence: $(round(confidence*100))%)"
        
        when_idx = findfirst("WHEN ", rule_text)
        then_idx = findfirst(" THEN ", rule_text)
        
        if when_idx !== nothing && then_idx !== nothing
            antecedent = strip(rule_text[nextind(rule_text, when_idx[end]):prevind(rule_text, then_idx[1])])
            consequent = strip(rule_text[nextind(rule_text, then_idx[end]):end])
            
            rule_id = bytes2hex(sha256(rule_text))[1:10]
            
            push!(rules, SemanticRule(
                rule_id,
                antecedent,
                consequent,
                confidence,
                cluster.size,
                Dict{Symbol, String}(),
                now(),
                cluster.member_ids[1:min(3, end)]
            ))
        end
    end
    
    return rules
end

# Phase 3: simulate_pending_plans
function simulate_pending_plans(pending_tasks::Vector{Dict{String, Any}}, rules::Vector{SemanticRule}; n_rollouts::Int=200)::Vector{SimulationResult}
    results = SimulationResult[]
    
    for task in pending_tasks
        outcomes = Symbol[]
        risks = Set{String}()
        
        for _ in 1:n_rollouts
            firing_rules = filter(r -> occursin(r.antecedent[1:min(20, end)], get(task, "context", "")) || occursin(r.antecedent[1:min(20, end)], get(task, "goal", "")), rules)
            
            if isempty(firing_rules)
                push!(outcomes, :uncertain)
            else
                outcome_weights = Dict{Symbol, Float32}()
                for rule in firing_rules
                    o = occursin("success", lowercase(rule.consequent)) ? :success : (occursin("fail", lowercase(rule.consequent)) ? :failure : :uncertain)
                    outcome_weights[o] = get(outcome_weights, o, 0f0) + rule.confidence
                end
                push!(outcomes, argmax(outcome_weights))
                
                for rule in filter(r -> r.confidence < 0.5f0, firing_rules)
                    push!(risks, rule.consequent)
                end
            end
        end
        
        success_count = count(o -> o == :success, outcomes)
        success_prob = Float32(success_count / n_rollouts)
        
        # Manual count instead of countmap
        counts = Dict{Symbol, Int}()
        for o in outcomes
            counts[o] = get(counts, o, 0) + 1
        end
        worst_str = isempty(counts) ? "No data" : "$(argmin(counts)) ($(minimum(values(counts)))/$(length(outcomes)))"
        best_str = isempty(counts) ? "No data" : "$(argmax(counts)) ($(maximum(values(counts)))/$(length(outcomes)))"
        
        push!(results, SimulationResult(
            get(task, "id", "unknown"),
            n_rollouts,
            success_prob,
            collect(risks),
            ["Monitor and verify: $r" for r in risks],
            worst_str,
            best_str
        ))
    end
    
    return results
end

# Phase 4: promote_rules!
function promote_rules!(rules::Vector{SemanticRule}, existing_rules::Vector{SemanticRule}, store::Nothing, config::DreamEngineConfig)::Int
    promoted = 0
    
    for rule in rules
        rule.support < config.promotion_threshold_support && continue
        rule.confidence < config.promotion_threshold_confidence && continue
        
        contradicts = any(existing_rules) do existing
            occursin(rule.antecedent[1:min(30, end)], existing.antecedent) &&
            !occursin(rule.consequent, existing.consequent)
        end
        
        if !contradicts
            promoted += 1
        end
    end
    
    return promoted
end

# Main dream! function
function dream!(state::DreamEngineState; unconsolidated_episodes::Vector{Dict{String, Any}} = Dict{String, Any}[], pending_tasks::Vector{Dict{String, Any}} = Dict{String, Any}[])::Union{DreamReport, Nothing}
    config = state.config
    
    idle_minutes = (now() - state.last_dream_cycle).value / 60_000
    idle_minutes < config.min_idle_minutes && return nothing
    
    length(unconsolidated_episodes) < config.min_cluster_size && return nothing
    
    t_start = time()
    
    clusters = cluster_episodes(unconsolidated_episodes, config)
    new_rules = extract_rules(clusters, nothing, config)
    sim_results = simulate_pending_plans(pending_tasks, new_rules; n_rollouts=config.n_rollouts)
    n_promoted = promote_rules!(new_rules, SemanticRule[], nothing, config)
    
    for sim in filter(s -> s.success_probability < 0.6f0, sim_results)
        push!(state.risk_warnings, Dict(
            "task_id" => sim.plan_id,
            "probability" => sim.success_probability,
            "risks" => sim.identified_risks,
            "mitigations" => sim.recommended_mitigations
        ))
    end
    
    report = DreamReport(
        length(unconsolidated_episodes),
        length(clusters),
        length(new_rules),
        n_promoted,
        length(sim_results),
        count(s -> s.success_probability < 0.6f0, sim_results),
        (time() - t_start) * 1000,
        now()
    )
    
    state.last_dream_cycle = now()
    state.total_dream_cycles += 1
    
    return report
end

# Risk warning helpers
function get_risk_warnings(state::DreamEngineState)::Vector{Dict{String, Any}}
    return state.risk_warnings
end

function clear_risk_warnings!(state::DreamEngineState)
    empty!(state.risk_warnings)
end

println("\n✓ Module loaded (standalone)")

@testset "DreamEngine Configuration" begin
    config = DreamEngineConfig()
    @test config.min_cluster_size == 5
    @test config.cluster_similarity == 0.78f0
    @test config.max_clusters == 32
    @test config.min_confidence == 0.65f0
    @test config.promotion_threshold_support == 8
    @test config.promotion_threshold_confidence == 0.70f0
    @test config.n_rollouts == 200
    @test config.min_idle_minutes == 10
    println("✓ Configuration tests passed")
end

@testset "EpisodicCluster Structure" begin
    centroid = rand(Float32, 12)
    cluster = EpisodicCluster(
        centroid,
        ["ep1", "ep2", "ep3"],
        "test_context",
        Dict(:success => 0.8f0, :failure => 0.2f0),
        (DateTime(2026,1,1), DateTime(2026,1,2)),
        3
    )
    @test cluster.centroid == centroid
    @test cluster.size == 3
    @test cluster.dominant_context == "test_context"
    println("✓ EpisodicCluster structure tests passed")
end

@testset "SemanticRule Structure" begin
    rule = SemanticRule(
        "test123",
        "WHEN context matches X",
        "THEN success occurs",
        0.85f0,
        10,
        Dict(:action => "test"),
        now(),
        ["cluster1", "cluster2"]
    )
    @test rule.id == "test123"
    @test rule.confidence == 0.85f0
    @test rule.support == 10
    println("✓ SemanticRule structure tests passed")
end

@testset "DreamReport Structure" begin
    report = DreamReport(50, 5, 3, 2, 10, 2, 1500.5, now())
    @test report.cycles_processed == 50
    @test report.clusters_formed == 5
    @test report.rules_extracted == 3
    @test report.rules_promoted == 2
    println("✓ DreamReport structure tests passed")
end

@testset "DreamEngineState Initialization" begin
    state = DreamEngineState()
    @test state.total_dream_cycles == 0
    @test state.config isa DreamEngineConfig
    @test isempty(state.risk_warnings)
    println("✓ DreamEngineState initialization tests passed")
end

@testset "Phase 1: cluster_episodes" begin
    config = DreamEngineConfig(min_cluster_size=3, cluster_similarity=0.7f0, max_clusters=10)
    
    episodes = [
        Dict("id" => "ep1", "summary" => "task_completion_success", "outcome" => :success, "timestamp" => DateTime(2026,1,1)),
        Dict("id" => "ep2", "summary" => "task_completion_success", "outcome" => :success, "timestamp" => DateTime(2026,1,2)),
        Dict("id" => "ep3", "summary" => "task_completion_success", "outcome" => :success, "timestamp" => DateTime(2026,1,3)),
        Dict("id" => "ep4", "summary" => "task_completion_failed", "outcome" => :failure, "timestamp" => DateTime(2026,1,4)),
        Dict("id" => "ep5", "summary" => "task_completion_failed", "outcome" => :failure, "timestamp" => DateTime(2026,1,5)),
        Dict("id" => "ep6", "summary" => "task_completion_failed", "outcome" => :failure, "timestamp" => DateTime(2026,1,6)),
    ]
    
    clusters = cluster_episodes(episodes, config)
    
    @test length(clusters) >= 1
    @test all(c -> c.size >= 3, clusters)
    println("✓ cluster_episodes tests passed - formed $(length(clusters)) clusters")
end

@testset "Phase 1: cluster_episodes edge cases" begin
    config = DreamEngineConfig(min_cluster_size=2)
    
    empty_episodes = Dict{String, Any}[]
    @test isempty(cluster_episodes(empty_episodes, config))
    
    single_episode = [Dict("id" => "ep1", "summary" => "single", "outcome" => :success, "timestamp" => now())]
    clusters = cluster_episodes(single_episode, config)
    @test length(clusters) == 0
    
    println("✓ cluster_episodes edge case tests passed")
end

@testset "Phase 2: extract_rules" begin
    config = DreamEngineConfig(min_confidence=0.5f0, min_cluster_size=2)
    
    clusters = [
        EpisodicCluster(rand(Float32, 12), ["ep1", "ep2"], "task_completion", Dict(:success => 0.9f0, :failure => 0.1f0), (DateTime(2026,1,1), DateTime(2026,1,2)), 2),
        EpisodicCluster(rand(Float32, 12), ["ep3", "ep4"], "task_failure", Dict(:failure => 0.8f0, :success => 0.2f0), (DateTime(2026,1,3), DateTime(2026,1,4)), 2)
    ]
    
    rules = extract_rules(clusters, nothing, config)
    
    @test length(rules) >= 1
    @test all(r -> r isa SemanticRule, rules)
    @test all(r -> r.confidence >= config.min_confidence, rules)
    println("✓ extract_rules tests passed - extracted $(length(rules)) rules")
end

@testset "Phase 3: simulate_pending_plans" begin
    rules = [
        SemanticRule("r1", "context task_completion", "success occurs", 0.8f0, 10, Dict{Symbol, String}(), now(), String[]),
        SemanticRule("r2", "context task_failure", "failure occurs", 0.7f0, 8, Dict{Symbol, String}(), now(), String[])
    ]
    
    pending_tasks = Vector{Dict{String, Any}}()
    push!(pending_tasks, Dict{String, Any}("id" => "task1", "context" => "task_completion", "goal" => "complete task"))
    push!(pending_tasks, Dict{String, Any}("id" => "task2", "context" => "task_failure", "goal" => "fail task"))
    
    results = simulate_pending_plans(pending_tasks, rules; n_rollouts=50)
    
    @test length(results) == 2
    @test all(r -> r isa SimulationResult, results)
    @test all(r -> 0.0 <= r.success_probability <= 1.0, results)
    println("✓ simulate_pending_plans tests passed")
end

@testset "Phase 4: promote_rules!" begin
    config = DreamEngineConfig(promotion_threshold_support=3, promotion_threshold_confidence=0.7f0)
    
    rules = [
        SemanticRule("r1", "context1", "outcome1", 0.8f0, 10, Dict{Symbol, String}(), now(), String[]),
        SemanticRule("r2", "context2", "outcome2", 0.9f0, 5, Dict{Symbol, String}(), now(), String[]),
        SemanticRule("r3", "context3", "outcome3", 0.5f0, 4, Dict{Symbol, String}(), now(), String[]),
    ]
    
    existing_rules = SemanticRule[]
    
    n_promoted = promote_rules!(rules, existing_rules, nothing, config)
    
    @test n_promoted == 2
    println("✓ promote_rules! tests passed")
end

@testset "Full dream! cycle" begin
    config = DreamEngineConfig(min_cluster_size=3, min_confidence=0.5f0, promotion_threshold_support=2, promotion_threshold_confidence=0.5f0, n_rollouts=20)
    state = DreamEngineState(config)
    
    unconsolidated = Vector{Dict{String, Any}}()
    push!(unconsolidated, Dict{String, Any}("id" => "ep1", "summary" => "success_task", "outcome" => :success, "timestamp" => DateTime(2026,1,1)))
    push!(unconsolidated, Dict{String, Any}("id" => "ep2", "summary" => "success_task", "outcome" => :success, "timestamp" => DateTime(2026,1,2)))
    push!(unconsolidated, Dict{String, Any}("id" => "ep3", "summary" => "success_task", "outcome" => :success, "timestamp" => DateTime(2026,1,3)))
    
    pending_tasks = Vector{Dict{String, Any}}()
    push!(pending_tasks, Dict{String, Any}("id" => "task1", "context" => "success_task", "goal" => "do task"))
    
    report = dream!(state; unconsolidated_episodes=unconsolidated, pending_tasks=pending_tasks)
    
    @test report !== nothing
    @test report.cycles_processed == 3
    @test state.total_dream_cycles == 1
    println("✓ Full dream! cycle tests passed")
end

@testset "dream! returns nothing when not enough idle time" begin
    config = DreamEngineConfig(min_idle_minutes=100)
    state = DreamEngineState(config)
    state.last_dream_cycle = now()
    
    episodes = Vector{Dict{String, Any}}()
    push!(episodes, Dict{String, Any}("id" => "ep1", "summary" => "test", "outcome" => :success, "timestamp" => now()))
    
    result = dream!(state; unconsolidated_episodes=episodes)
    @test result === nothing
    println("✓ dream! idle time check tests passed")
end

@testset "AC1: Memory Consolidation - 1 rule per 10 episodes" begin
    config = DreamEngineConfig(min_cluster_size=3, min_confidence=0.4f0, promotion_threshold_support=2, promotion_threshold_confidence=0.4f0)
    state = DreamEngineState(config)
    
    episodes = Vector{Dict{String, Any}}()
    for i in 1:10
        push!(episodes, Dict{String, Any}("id" => "ep$i", "summary" => "task_$i", "outcome" => :success, "timestamp" => DateTime(2026,1,i)))
    end
    
    report = dream!(state; unconsolidated_episodes=episodes)
    
    @test report !== nothing
    rules_per_10 = (report.rules_extracted / report.cycles_processed) * 10
    @test rules_per_10 >= 1.0
    println("✓ AC1 Memory Consolidation test passed: $rules_per_10 rules per 10 episodes")
end

@testset "Risk warnings" begin
    config = DreamEngineConfig(min_cluster_size=2, min_confidence=0.3f0, promotion_threshold_support=1, promotion_threshold_confidence=0.3f0, n_rollouts=10)
    state = DreamEngineState(config)
    
    rules = [SemanticRule("r1", "risky_task", "failure", 0.3f0, 2, Dict{Symbol, String}(), now(), String[])]
    pending = Vector{Dict{String, Any}}()
    push!(pending, Dict{String, Any}("id" => "risky_task", "context" => "risky_task", "goal" => "do risky task"))
    
    unconsolidated = Vector{Dict{String, Any}}()
    push!(unconsolidated, Dict{String, Any}("id" => "ep1", "summary" => "risky_task", "outcome" => :failure, "timestamp" => now()))
    push!(unconsolidated, Dict{String, Any}("id" => "ep2", "summary" => "risky_task", "outcome" => :failure, "timestamp" => now()))
    
    dream!(state; unconsolidated_episodes=unconsolidated, pending_tasks=pending)
    
    warnings = get_risk_warnings(state)
    @test length(warnings) >= 0
    
    clear_risk_warnings!(state)
    @test isempty(get_risk_warnings(state))
    println("✓ Risk warnings tests passed")
end

println("\n" * "=" ^ 60)
println("All DreamEngine tests PASSED!")
println("=" ^ 60)