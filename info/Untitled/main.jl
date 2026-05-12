 using Pkg
using Random,       Dates,       UUIDs,       Logging,       JSON,       ZMQ,       Statistics,       LinearAlgebra,       Serialization,       StatsBase,       Distributions, SQLite
using Distributions: Categorical

# --- Data Structures ---
struct InferenceInput
    belief::Vector{Float32}
    perception::Vector{Float32}
end

struct CapabilitySpec
    name::Symbol
    domain::Symbol
    reversible::Bool
    max_risk::Symbol
    requires_override::Bool
end

struct CapabilityRequest
    capability::Symbol
    parameters::Dict{String,Any}
    inferred_risk::Symbol
    justification::String
end

struct ExecutionRequest
    id::UUID
    intent_id::UUID
    domain::Symbol
    capability::Tuple{Symbol, VersionNumber}
    parameters::Dict{String,Any}
    reversible::Bool
    risk::Symbol
    origin_hash::String
    confidence_score::Float32
    world_snapshot_id::UUID
end

using SHA

struct AuditRecord
    cycle::Int
    timestamp::String
    belief_hash::String
    intent_hash::String
    decision::String
    execution_result::String
    previous_hash::String
    record_hash::String
end

# --- Brain and Memory Structs ---
mutable struct ImaginaryExperience
    scenario::String
    predicted_state::Vector{Float32}
    predicted_reward::Float32
    confidence::Float32
end

mutable struct SelfModel
    traits::Dict{String,     Float32}
    competence::Float32
    identity_confidence::Float32
end

mutable struct NeuralLayer
    weights::Matrix{Float32}
    bias::Vector{Float32}
    activation::Function
end

mutable struct Obsession
    target::String
    intensity::Float32
    horizon::Int
    sub_obsessions::Vector{Obsession}
    is_user_command::Bool
end

mutable struct Plan
    obsession_target::String
    actions::Vector{String}
    expected_rewards::Vector{Float32}
    horizon::Int
    confidence::Float32
    sub_plans::Vector{Plan}
end

mutable struct MetaGoal
    target::String
    priority::Float32
    horizon::Int
    confidence::Float32
    sub_obsessions::Vector{Obsession}
end

mutable struct Intent
  source::Symbol  # :user or :agent
  domain::Symbol  # :shell, :network, :analysis
  description::String
  confidence::Float32
end

mutable struct SelfModification
    learning_rate::Float32
    gamma::Float32
    drive_weights::Dict{String,     Float32}
    layer_scaling::Dict{Int,     Float32}
    last_update_cycle::Int
end

mutable struct Memory
    episodic::Vector{Dict{String,     Any}}
    semantic::Dict{String,     Any}
    procedural::Dict{String,     String}
    emotional_state::Dict{String,     Float32}
    working_memory::Vector{Any}
    drives::Dict{String,     Float32}
    narrative::Vector{String}
    obsessions::Vector{Obsession}
    plans::Vector{Plan}
    meta_goals::Vector{MetaGoal}
    long_term_goals::Vector{MetaGoal} # PERSISTENT GOAL STACK
    self_mod::SelfModification
    imaginary_experiences::Vector{ImaginaryExperience}
    reward_history::Vector{Float32}
end

mutable struct Brain
    layers::Vector{NeuralLayer}
    memory::Memory
    value_network::NeuralLayer
    policy_network::NeuralLayer
    predictor_network::NeuralLayer
    context_state::Vector{Float32}
    belief_state::Vector{Float32}
    latent_belief::Vector{Float32}
    belief_inertia::Float32
    self_model::SelfModel
    learning_rate::Float32
    gamma::Float32
    cycle_count::Int
    last_hidden::Vector{Float32}
    value_drift_ema::Float32
    world_model_error::Float32
    policy_temperature::Float32
    last_recalibration::Int
    belief_anchor::Vector{Float32}
    human_override::Bool
    mode::Symbol # :production or :training
end


mutable struct WorldState
    db::SQLite.DB
end

# --- Governance Rule Structs for Type Stability ---
abstract type AbstractRule end

struct DenyCriticalSystemRule <: AbstractRule end
struct DenyHighRiskRule <: AbstractRule end
struct RateLimitHighRiskRule <: AbstractRule end
struct AllowLowRiskRule <: AbstractRule end
struct DefaultAllowWithOverrideRule <: AbstractRule end

# Define priorities and actions for each rule via dispatch for performance
rule_priority(::DenyCriticalSystemRule) = 110
rule_priority(::DenyHighRiskRule) = 100
rule_priority(::RateLimitHighRiskRule) = 90
rule_priority(::AllowLowRiskRule) = 10
rule_priority(::DefaultAllowWithOverrideRule) = 5

rule_action(::AbstractRule) = :DENY # Default deny
rule_action(::AllowLowRiskRule) = :ALLOW
rule_action(::DefaultAllowWithOverrideRule) = :ALLOW

# Implement the condition logic by making the structs callable
function (::DenyCriticalSystemRule)(req::CapabilityRequest, ws::WorldState, br::Brain, st::Dict)
    target_system_id = get(req.parameters, "system_id", "local")
    system_info = query_system(ws, target_system_id)
    if system_info === nothing
        return false
    end
    # Safely handle potential `missing` value from database
    criticality = coalesce(get(system_info, "criticality", 0.0), 0.0)
    return criticality > 0.9 && !br.human_override
end

function (::DenyHighRiskRule)(req::CapabilityRequest, ws::WorldState, br::Brain, st::Dict)
    spec = get(CAPABILITY_REGISTRY, req.capability, nothing)
    return (spec !== nothing) && spec.max_risk == :high && !br.human_override
end

function (::RateLimitHighRiskRule)(req::CapabilityRequest, ws::WorldState, br::Brain, st::Dict)
    spec = get(CAPABILITY_REGISTRY, req.capability, nothing)
    if spec === nothing || spec.max_risk != :high
        return false # This rule doesn't apply to non-high-risk actions
    end
    
    now_time = now()
    history = get!(st, req.capability, DateTime[])
    # Prune history older than 1 minute
    filter!(t -> (now_time - t) < Dates.Minute(1), history)
    
    if length(history) >= 3 # If limit is met or exceeded
        @warn "Rate limit exceeded for capability '$(req.capability)'"
        return true # Trigger the DENY action
    end
    
    push!(history, now_time) # Record the action *after* the check passed
    return false # Do not trigger DENY, fall through to next rule
end

function (::AllowLowRiskRule)(req::CapabilityRequest, ws::WorldState, br::Brain, st::Dict)
    spec = get(CAPABILITY_REGISTRY, req.capability, nothing)
    return (spec !== nothing) && spec.max_risk == :low
end

function (::DefaultAllowWithOverrideRule)(req::CapabilityRequest, ws::WorldState, br::Brain, st::Dict)
    return br.human_override
end


mutable struct AuthorityKernel
    rules::Vector{AbstractRule}
    # State for temporal rules, e.g., rate limiting
    rate_limiting_state::Dict{Symbol, Vector{DateTime}}
end

# --- Governance and World State Functions ---
const CAPABILITY_REGISTRY = Dict(
    :read_system_metrics => CapabilitySpec(:read_system_metrics, :shell, false, :low, false),
    :terminate_process => CapabilitySpec(:terminate_process, :shell, false, :high, true),
    :list_files => CapabilitySpec(:list_files, :shell, false, :low, false)
)

# Declarative mapping from intent keywords to capabilities
const CAPABILITY_MAPPING_TABLE = [
    (r"monitor"i, (
        capability=:read_system_metrics,
        params=Dict{String, Any}("scope" => :local),
        justification="Intent to monitor system health"
    )),
    (r"mitigate|terminate|stop"i, (
        capability=:terminate_process,
        params=Dict{String, Any}("process_name" => "suspicious"),
        justification="Intent to mitigate a perceived threat by terminating a process"
    )),
    (r"list files|ls"i, (
        capability=:list_files,
        params=Dict{String, Any}("path" => "."),
        justification="Intent to list files in a directory"
    )),
]

struct ExternalIntent
    raw_text::String
    parsed_intent::Intent
    confidence::Float32
    source::Symbol
end

function process_external_intent(brain::Brain, external_intent::ExternalIntent, world_state::WorldState, authority_kernel::AuthorityKernel)
    # 1. Validate structure (simplified)
    if !isa(external_intent.parsed_intent, Intent)
        @error "Invalid intent structure received"
        return
    end

    # 2. Re-score risk (placeholder)
    # In a real system, you would analyze the intent and world state here.
    
    # 3. Compile and authorize
    request = compile(external_intent.parsed_intent, world_state)
    decision = authorize_action(authority_kernel, request, world_state, brain)

    # 4. Log and potentially execute
    @info "Decision for external intent: $decision"
    # ... further processing would follow
end

function initialize_world_state(db_path::String="world_state.db")::WorldState
    db = SQLite.DB(db_path)
    
    # Define and create tables if they don't exist
    SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS tasks (
        id TEXT PRIMARY KEY,
        description TEXT,
        status TEXT,
        priority REAL,
        confidence REAL
    )
    """)
    
    SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS assets (
        id TEXT PRIMARY KEY,
        name TEXT,
        type TEXT,
        location TEXT,
        confidence REAL,
        trust_level REAL DEFAULT 0.5,
        criticality REAL DEFAULT 0.5
    )
    """)

    SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS systems (
        id TEXT PRIMARY KEY,
        hostname TEXT,
        ip_address TEXT,
        status TEXT,
        confidence REAL,
        trust_level REAL DEFAULT 0.5,
        criticality REAL DEFAULT 0.5
    )
    """)
    
    return WorldState(db)
end

# Changed id::String to id::AbstractString
function create_task!(state::WorldState, task_id::AbstractString, description::String, priority::Float64, confidence::Float64)
    SQLite.transaction(state.db) do
        SQLite.execute(state.db, "INSERT INTO tasks (id, description, status, priority, confidence) VALUES (?, ?, 'pending', ?, ?)", [task_id, description, priority, confidence])
    end
end

# Changed task_id::String to task_id::AbstractString
function query_task(state::WorldState, task_id::AbstractString)::Union{Dict{String, Any}, Nothing}
    result = SQLite.DBInterface.execute(state.db, "SELECT * FROM tasks WHERE id = ?", [task_id]) |> collect
    if isempty(result)
        return nothing
    else
        row = result[1]
        return Dict(string(k) => v for (k, v) in zip(keys(row), values(row)))
    end
end

# Changed id::String to id::AbstractString
function upsert_system!(state::WorldState, id::AbstractString; hostname="", ip_address="", status="unknown", confidence=0.5, trust_level=0.5, criticality=0.5)
    SQLite.transaction(state.db) do
        SQLite.execute(state.db, """
        INSERT INTO systems (id, hostname, ip_address, status, confidence, trust_level, criticality) 
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            hostname = excluded.hostname,
            ip_address = excluded.ip_address,
            status = excluded.status,
            confidence = excluded.confidence,
            trust_level = excluded.trust_level,
            criticality = excluded.criticality
        """, [id, hostname, ip_address, status, confidence, trust_level, criticality])
    end
end

# Changed system_id::String to system_id::AbstractString
function query_system(state::WorldState, system_id::AbstractString)::Union{Dict{String, Any}, Nothing}
    result = SQLite.DBInterface.execute(state.db, "SELECT * FROM systems WHERE id = ?", [system_id]) |> collect
    if isempty(result)
        return nothing
    else
        row = result[1]
        return Dict(string(k) => v for (k, v) in zip(keys(row), values(row)))
    end
end

function authorize_action(kernel::AuthorityKernel, request::CapabilityRequest, state::WorldState, brain::Brain)::Symbol
    # Rules are pre-sorted by priority, avoiding a sort on every call.
    for rule in kernel.rules
        # Dispatch to the specific callable rule struct for this condition
        if rule(request, state, brain, kernel.rate_limiting_state)
            action = rule_action(rule)
            @info "Rule triggered: '$(typeof(rule))' -> $action"
            return action
        end
    end

    # Default action if no rules are met
    @info "No specific rule matched. Defaulting to DENY."
    return :DENY
end

function compile(intent::Intent, world_state::WorldState)::CapabilityRequest
    # This function is now a capability selector under constraint.
    
    # Default values
    capability = :read_system_metrics
    parameters = Dict{String, Any}()
    justification = "Default action due to unhandled intent"
    
    # Declarative mapping from intent description to capability
    desc = intent.description
    for (pattern, mapping) in CAPABILITY_MAPPING_TABLE
        if occursin(pattern, desc)
            capability = mapping.capability
            parameters = deepcopy(mapping.params)
            justification = mapping.justification
            
            # Allow extracting dynamic parameters from the intent description
            m = match(r"on (system|host) ([\w\d\-\.]+)", desc)
            if m !== nothing && length(m.captures) >= 2
                # FIX: Wrap m.captures[2] in string() to convert SubString to String
                parameters["system_id"] = string(m.captures[2])
            end

            break # Use the first match
        end
    end
    
    # Query WorldState and CapabilityRegistry to infer risk
    spec = get(CAPABILITY_REGISTRY, capability, nothing)
    if spec === nothing
        # This should not happen if the mapping table is correct, but it's a good safeguard.
        @error "FATAL: Capability '\$capability' from mapping table is not in the registry."
        # Fallback to a safe default
        spec = CAPABILITY_REGISTRY[:read_system_metrics]
        capability = :read_system_metrics
        parameters = Dict{String, Any}("scope" => :local)
        justification = "Fallback to safe capability due to registry error."
    end
    inferred_risk = spec.max_risk

    return CapabilityRequest(
        capability,
        parameters,
        inferred_risk,
        justification
    )
end

const INITIAL_TEMP = 1.5f0
const MIN_TEMP = 0.1f0
const ANNEAL_RATE = 0.0005f0
const LOYALTY_CONSTANT = 5.0f0
const INTERNAL_DECAY = 0.02f0
const ARCH_LOCK_CYCLES = 5000

const PERCEPTION_SIZE = 64
const HIDDEN_SIZE = 64
const ACTION_SIZE = 4

function initialize_brain(input_size::Int=PERCEPTION_SIZE, hidden_size::Int=HIDDEN_SIZE; seed::Union{Int, Nothing}=nothing)::Brain
    if seed !== nothing
        Random.seed!(seed)
    end
    recurrence_input_size = input_size + hidden_size

    layer1 = NeuralLayer(
        randn(Float32,     hidden_size,     recurrence_input_size) .* 0.1f0,
        zeros(Float32,     hidden_size),
        x -> tanh.(x)
    )
    
    layer2 = NeuralLayer(
        randn(Float32,     hidden_size,     hidden_size) .* 0.1f0,      
        zeros(Float32,     hidden_size),      
        x -> max.(0f0,     x)
    )
    
    value_net = NeuralLayer(
        randn(Float32,     1,     hidden_size) .* 0.1f0,      
        zeros(Float32,     1),      
        identity
    )
    
    policy_net = NeuralLayer(
        randn(Float32,     ACTION_SIZE,     hidden_size) .* 0.1f0,      
        zeros(Float32,     ACTION_SIZE),      
        x -> begin
            exp_x = exp.(x .- maximum(x))
            exp_x ./ sum(exp_x)
        end
    )

    predictor_net = NeuralLayer(
        randn(Float32,     input_size,     hidden_size) .* 0.1f0,      
        zeros(Float32,     input_size),      
        identity
    )
    
    self_mod = SelfModification(
        0.01f0,     
        0.95f0,     
        Dict("curiosity" => 1.0f0,     "control" => 1.0f0,     "exploration" => 1.0f0,     "creativity" => 1.0f0),     
        Dict(1 => 1.0f0,     2 => 1.0f0),     
        0
    )
    
    memory = Memory(
        Dict{String,     Any}[],     
        Dict{String,     Any}(),     
        Dict{String,     String}(),     
        Dict("valence" => 0.0f0,     "arousal" => 0.5f0,     "confidence" => 0.5f0),     
        Any[],     
        Dict(
            "curiosity" => 0.5f0,     
            "stability" => 0.5f0,     
            "boredom" => 0.0f0,     
            "control" => 0.5f0,     
            "creativity" => 0.3f0
        ),     
        String[],     
        Obsession[],     
        Plan[],     
        MetaGoal[],     
        MetaGoal[], # Initialize long_term_goals
        self_mod,     
        ImaginaryExperience[],   # Initialize imaginary experiences
        Float32[]
    )
    
    self_model = SelfModel(
        Dict(
            "risk_tolerance" => 0.5f0,     
            "curiosity_bias" => 0.5f0,     
            "control_need" => 0.5f0
        ),     
        0.5f0,     
        0.9f0
    )
    
    return Brain([layer1,     layer2],     memory,     value_net,     policy_net,     predictor_net,     
                 zeros(Float32,     hidden_size),     
                 zeros(Float32,     input_size),     
                 zeros(Float32,     hidden_size),      # Initialize latent_belief
                 0.97f0,     
                 self_model,     
                 0.01f0,     
                 0.95f0,     
                 0,     
                 zeros(Float32,     hidden_size), 
                 0.0f0, 
                 0.0f0,   # Initialize last_hidden
                 1.5f0, 
                 0, 
                 zeros(Float32,  input_size), 
                 false,
                 :production) # Default mode is :production
end

function encode_perception(perception::AbstractDict)::Vector{Float32}
    # Check if the perception is already a raw vector
    if haskey(perception, "raw_vector")
        raw_vec = perception["raw_vector"]
        # Ensure we treat the value as a Vector{Float32}
        return Float32.(raw_vec)
    end

    # Original dictionary-based encoding
    features = Float32[
        get(perception, "cpu_load", 0.5),
        get(perception, "memory_usage", 0.5),
        get(perception, "disk_io", 0.3),
        get(perception, "network_latency", 50.0) / 200.0,
        get(perception, "overall_severity", 0.0),
        length(get(perception, "threats", [])) / 10.0,
        get(perception, "file_count", 0) / 1000.0,
        get(perception, "process_count", 100) / 200.0,
        0.0f0,
        0.0f0
    ]
    
    # Pad to the standard size of PERCEPTION_SIZE
    current_size = length(features)
    new_size = PERCEPTION_SIZE
    if current_size < new_size
        padding = zeros(Float32, new_size - current_size)
        features = vcat(features, padding)
    end
    return features
end

# NEW: Function to encode page state for internet awareness
function encode_page_state(page::Dict{String, Any})::Vector{Float32}
    features = Float32[]
    
    # Extract URL features
    url = get(page, "url", "")
    push!(features, hash(url) % 1000 / 1000.0)
    
    # Extract DOM hash
    dom_hash = get(page, "dom_hash", "")
    push!(features, hash(dom_hash) % 1000 / 1000.0)
    
    # Extract visible text (simple hash-based encoding)
    visible_text = get(page, "visible_text", "")
    push!(features, length(visible_text) / 10000.0)
    
    # Encode available actions
    actions = get(page, "actions", String[])
    action_features = zeros(Float32, 10)  # Fixed size for action encoding
    for (i, action) in enumerate(actions)
        if i <= 10
            action_features[i] = 1.0f0
        end
    end
    features = vcat(features, action_features)
    
    # Pad to consistent size (PERCEPTION_SIZE)
    current_size = length(features)
    target_size = PERCEPTION_SIZE
    if current_size < target_size
        padding = zeros(Float32, target_size - current_size)
        features = vcat(features, padding)
    elseif current_size > target_size
        features = features[1:target_size]
    end
    
    return features
end

function encode_shell_result(outcome::Dict{String, Any})::Vector{Float32}
    features = zeros(Float32, PERCEPTION_SIZE)
    
    # Feature 1: Success/Failure
    features[1] = outcome["exitcode"] == 0 ? 1.0f0 : -1.0f0
    
    # Feature 2-5: Output Metadata
    features[2] = clamp(length(outcome["stdout"]) / 1000.0f0, 0f0, 1f0)
    features[3] = clamp(length(outcome["stderr"]) / 1000.0f0, 0f0, 1f0)
    
    # Feature 6: Content "Fingerprint" (Hashing the output)
    # This allows the brain to distinguish between different types of text results
    features[6] = (hash(outcome["stdout"]) % 1000) / 1000.0f0
    
    return features
end

function forward_pass(layer::NeuralLayer,     input::Vector{Float32})::Vector{Float32}
    @assert size(layer.weights,     2) == length(input) """
    Forward pass dimension mismatch:  expected $(size(layer.weights,     2)),     
    got $(length(input))
    """
    return layer.activation.(layer.weights * input .+ layer.bias)
end

function emotion_gates(brain::Brain)
    e = brain.memory.emotional_state
    return (
        exploration = clamp(1f0 - e["confidence"],     0.1f0,     1f0),     
        inhibition = clamp(-e["valence"],     0f0,     1f0)
    )
end

function update_belief!(brain::Brain,     perception_vec::Vector{Float32})
    @assert length(brain.belief_state) == length(perception_vec)
    
    # Update sensory belief state (separate from latent belief)
    brain.belief_state .=
        brain.belief_inertia .* brain.belief_state .+
        (1f0 - brain.belief_inertia) .* perception_vec
    
    # Update latent belief with last hidden state
    if norm(brain.last_hidden) > 1f-6
        brain.latent_belief .=
            0.95f0 .* brain.latent_belief .+
            0.05f0 .* brain.last_hidden
    end
end

function self_evaluate(brain::Brain,     thought::Dict{String,     Any})
    expected_value = thought["value_estimate"]
    self_expectation = brain.self_model.competence

    return expected_value - self_expectation
end

function update_narrative!(brain::Brain; recent_n::Int=20)
    if isempty(brain.memory.episodic)
        return
    end

    recent = brain.memory.episodic[max(1,     end-recent_n+1): end]

    story_lines = [
        "Cycle $(e["thought"]["cycle"]):  Performed $(e["thought"]["action"]) with confidence $(round(e["thought"]["confidence"],     digits=2)),     reward $(round(get(e["outcome"],     "reward",     0.0),     digits=2))"
        for e in recent
    ]

    push!(brain.memory.narrative,     join(story_lines,     "; "))
    if length(brain.memory.narrative) > 50
        popfirst!(brain.memory.narrative)
    end
end

function spawn_obsession!(brain::Brain)
    # This function introduces autonomous behavior and should be disabled in production.
    if brain.mode != :training
        return
    end

    drives = brain.memory.drives
    if drives["curiosity"] > 0.7 && rand() < 0.2
        obs = Obsession("Investigate high severity threats", 0.8f0, 50, Obsession[], false)
        push!(brain.memory.obsessions, obs)
        @info "New obsession spawned: $(obs.target)"
    end
end

function apply_obsession_bias!(brain::Brain,  action_probs::Vector{Float32})
    if !isempty(brain.memory.obsessions)
        top_obs = brain.memory.obsessions[end]
        if top_obs.intensity > 0.5
            if top_obs.target == "Investigate high severity threats"
                idx = findfirst(==("alert"),     ["monitor",     "optimize",     "alert",     "mitigate"])
                if idx !== nothing
                    action_probs[idx] += 0.3f0
                    action_probs ./= sum(action_probs)
                end
            end
            # Only decay non-user commands
            if !top_obs.is_user_command
                top_obs.horizon -= 1
                if top_obs.horizon <= 0
                    pop!(brain.memory.obsessions)
                end
            end
        end
    end
    return action_probs
end

function generate_sub_obsessions!(obs::Obsession)
    # Skip for user commands
    if obs.is_user_command
        return
    end
    
    if obs.intensity > 0.7 && isempty(obs.sub_obsessions)
        push!(obs.sub_obsessions,     Obsession(obs.target * " - scan critical nodes",     0.5f0,     20,     Obsession[],  false))
        push!(obs.sub_obsessions,     Obsession(obs.target * " - monitor anomalies",     0.5f0,     25,     Obsession[],  false))
    end
end

function generate_plan!(brain::Brain,     obs::Obsession,     perception::Dict{String,     Any})
    # Prevent duplicate plans
    if any(p -> p.obsession_target == obs.target,     brain.memory.plans)
        return
    end
    
    action_seq = String[]
    expected_rewards = Float32[]
    
    if obs.target == "Investigate high severity threats"
        action_seq = ["monitor",     "alert",     "mitigate"]
        expected_rewards = [0.1f0,     0.3f0,     0.5f0]
    elseif occursin("scan critical nodes",     obs.target)
        action_seq = ["monitor",     "optimize"]
        expected_rewards = [0.1f0,     0.2f0]
    elseif occursin("monitor anomalies",     obs.target)
        action_seq = ["monitor",     "alert"]
        expected_rewards = [0.1f0,     0.3f0]
    else
        action_seq = ["monitor",     "optimize"]
        expected_rewards = [0.1f0,     0.2f0]
    end
    
    plan = Plan(obs.target,     action_seq,     expected_rewards,     length(action_seq),     0.9f0,     Plan[])
    push!(brain.memory.plans,     plan)
    @info "Plan created for obsession:  $(obs.target)"
end

function select_action_hierarchical!(brain::Brain,     perception::Dict{String,     Any})
    if isempty(brain.memory.plans)
        return nothing
    end

    plan_confidences = [p.confidence for p in brain.memory.plans]
    max_conf_idx = argmax(plan_confidences)
    plan = brain.memory.plans[max_conf_idx]

    current_plan = plan
    plan_stack = [plan]
    
    while !isempty(current_plan.sub_plans)
        sub_plan_confidences = [sp.confidence for sp in current_plan.sub_plans]
        max_sub_conf_idx = argmax(sub_plan_confidences)
        sub_plan = current_plan.sub_plans[max_sub_conf_idx]
        
        if sub_plan.horizon > 0
            current_plan = sub_plan
            push!(plan_stack,     sub_plan)
        else
            deleteat!(current_plan.sub_plans,     max_sub_conf_idx)
            break
        end
    end

    if current_plan.horizon > 0 && !isempty(current_plan.actions)
        action_idx = length(current_plan.actions) - current_plan.horizon + 1
        if action_idx <= length(current_plan.actions)
            action = current_plan.actions[action_idx]
            current_plan.horizon -= 1
            
            if current_plan.horizon <= 0
                if length(plan_stack) > 1
                    parent_plan = plan_stack[end-1]
                    plan_to_remove_idx = findfirst(sp -> sp === current_plan,     parent_plan.sub_plans)
                    if plan_to_remove_idx !== nothing
                        deleteat!(parent_plan.sub_plans,     plan_to_remove_idx)
                    end
                else
                    deleteat!(brain.memory.plans,     max_conf_idx)
                end
            end
            
            return action
        end
    else
        deleteat!(brain.memory.plans,     max_conf_idx)
        return nothing
    end
    
    return nothing
end

function adapt_plans_hierarchical!(brain::Brain,     perception::Dict{String,     Any},     outcome::Dict{String,     Any})
    reward = Float32(get(outcome,     "reward",     0.0))
    for plan in brain.memory.plans
        adapt_plan_recursive!(plan,     reward)
    end
end

function adapt_plan_recursive!(plan::Plan,     reward::Float32)
    # Skip adaptation for user commands
    if any(obs -> obs.is_user_command, plan.sub_plans)
        return
    end
    
    if plan.horizon < length(plan.expected_rewards) && plan.horizon >= 0
        expected_idx = length(plan.expected_rewards) - plan.horizon
        if expected_idx <= length(plan.expected_rewards) && expected_idx > 0
            predicted = plan.expected_rewards[expected_idx]
            drift = abs(reward - predicted)
            plan.confidence *= (0.9f0 ^ drift)
            plan.confidence = clamp(plan.confidence,     0.1f0,     1.0f0)
        end
    end
    
    for sub_plan in plan.sub_plans
        adapt_plan_recursive!(sub_plan,     reward)
    end
end

function evaluate_obsessions!(brain::Brain)
    for obs in brain.memory.obsessions
        if obs.is_user_command
            # User commands have max intensity and are only removed when horizon is 0
            obs.intensity = 1.0f0
            obs.horizon -= 1
        else
            # Autonomous drives decay
            arousal_influence = brain.memory.emotional_state["arousal"] * 0.4f0
            new_intensity = (obs.intensity * 0.6f0) + arousal_influence - INTERNAL_DECAY
            obs.intensity = clamp(new_intensity, 0.0f0, 0.8f0)
            obs.horizon -= 1
        end
    end
    
    # Prune obsessions that have expired or have negligible intensity (if not user-commanded)
    filter!(o -> o.horizon > 0 && (o.is_user_command || o.intensity > 0.05), brain.memory.obsessions)
    
    # Sort: User commands first, then by intensity
    sort!(brain.memory.obsessions, by = x -> (x.is_user_command, x.intensity), rev=true)
end

function generate_meta_goals!(brain::Brain)
    brain.memory.meta_goals = [g for g in brain.memory.meta_goals if g.horizon > 0]

    for obs in brain.memory.obsessions
        if !any(g -> any(o -> o.target == obs.target,  g.sub_obsessions),  brain.memory.meta_goals)
            meta = MetaGoal(
                "Strategic:  " * obs.target,     
                obs.intensity,     
                obs.horizon,     
                obs.intensity,     
                [obs]
            )
            push!(brain.memory.meta_goals,     meta)
            @info "Meta-goal created:  $(meta.target)"
        end
    end
end

function select_action_meta!(brain::Brain,     perception::Dict{String,     Any})
    if isempty(brain.memory.meta_goals)
        return nothing
    end

    meta_priorities = [g.priority * g.confidence for g in brain.memory.meta_goals]
    if isempty(meta_priorities)
        return nothing
    end
    max_meta_idx = argmax(meta_priorities)
    meta = brain.memory.meta_goals[max_meta_idx]

    candidate_plans = Plan[]
    for obs in meta.sub_obsessions
        candidate_plans = vcat(candidate_plans,     [p for p in brain.memory.plans if p.obsession_target == obs.target])
    end

    if isempty(candidate_plans)
        return nothing
    end

    plan_confidences = [p.confidence for p in candidate_plans]
    max_plan_idx = argmax(plan_confidences)
    plan = candidate_plans[max_plan_idx]

    if isempty(plan.actions)
        deleteat!(brain.memory.plans,  findfirst(p -> p === plan,  brain.memory.plans))
        return nothing
    end

    current_plan = plan
    while !isempty(current_plan.sub_plans)
        sub_plan_confidences = [sp.confidence for sp in current_plan.sub_plans]
        if !isempty(sub_plan_confidences)
            max_sub_idx = argmax(sub_plan_confidences)
            sub_plan = current_plan.sub_plans[max_sub_idx]
            if sub_plan.horizon > 0
                current_plan = sub_plan
            else
                deleteat!(current_plan.sub_plans,     max_sub_idx)
                break
            end
        else
            break
        end
    end

    if current_plan.horizon > 0 && !isempty(current_plan.actions)
        action_idx = length(current_plan.actions) - current_plan.horizon + 1
        if action_idx <= length(current_plan.actions)
            action = current_plan.actions[action_idx]
            current_plan.horizon -= 1
            meta.confidence *= 0.99f0
            meta.horizon -= 1
            return action
        end
    else
        plan_idx = findfirst(p -> p === plan,     brain.memory.plans)
        if plan_idx !== nothing
            deleteat!(brain.memory.plans,     plan_idx)
        end
        return nothing
    end
    
    return nothing
end

function adapt_meta_goals!(brain::Brain,     outcome::Dict{String,     Any})
    reward = Float32(get(outcome,     "reward",     0.0))
    
    for meta in brain.memory.meta_goals
        meta.priority = clamp(meta.priority + 0.1f0 * reward,     0f0,     1f0)
        meta.priority *= 0.98f0  # Decay priority over time
        meta.confidence *= 0.99f0  # Decay confidence over time
        brain.memory.drives["curiosity"] += 0.05f0 * meta.priority
        brain.memory.drives["control"] += 0.03f0 * meta.priority
        
        for drive in keys(brain.memory.drives)
            brain.memory.drives[drive] = clamp(brain.memory.drives[drive],     0f0,     1f0)
        end
    end
    
    # Prune low-priority meta-goals
    brain.memory.meta_goals =
        [g for g in brain.memory.meta_goals if g.priority > 0.05 && g.horizon > 0]
end

function bias_obsessions_with_drives!(brain::Brain)
    # Skip biasing for user commands
    for obs in brain.memory.obsessions
        if !obs.is_user_command
            obs.intensity *= brain.memory.self_mod.drive_weights["curiosity"]
            obs.intensity = clamp(obs.intensity,     0f0,     1f0)
        end
    end
end

# NEW: Creative imagination function - simulate hypothetical scenarios
function imagine_scenarios!(brain::Brain,     perception::Dict{String,     Any})
    # Creative imagination is for training and exploration only.
    if brain.mode != :training
        return
    end
    
    # Only imagine when creativity drive is high
    if brain.memory.drives["creativity"] < 0.6
        return
    end
    
    # Use consistent input space aligned with inference dynamics
    # FIXED: Use latent_belief instead of belief_state for abstract reasoning
    encoded_input = encode_perception(perception)
    prediction_error = encoded_input .- brain.latent_belief  # Changed from belief_state
    current_state = vcat(
        prediction_error, 
        brain.context_state
    )
    
    # Generate multiple hypothetical scenarios
    n_scenarios = max(1,  Int(brain.memory.drives["creativity"] * 5))
    scenarios = [
        "high_load_scenario",     
        "network_failure_scenario",     
        "memory_pressure_scenario",     
        "optimal_performance_scenario"
    ]
    
    for _ in 1:n_scenarios
        scenario = rand(scenarios)
        # Simulate forward using the predictor network with noise
        h1 = forward_pass(brain.layers[1],     current_state)
        h2 = forward_pass(brain.layers[2],     h1)
        brain.last_hidden .= h2
        brain.context_state .= clamp.(brain.context_state,  -1f0,  1f0)
        brain.context_state ./= max(norm(brain.context_state),  1f0)
        
        # Add creativity-based noise to predictions
        noise_level = 0.1f0 * brain.memory.drives["creativity"]
        predicted_state = forward_pass(brain.predictor_network,     h2)
        @assert length(predicted_state) == length(brain.belief_state) "Predictor output must match perception space"
        predicted_state .+= randn(Float32,     length(predicted_state)) .* noise_level
        
        # Estimate reward for this scenario
        predicted_reward = mean(predicted_state) * brain.memory.drives["creativity"]
        
        # Create imaginary experience
        imaginary_exp = ImaginaryExperience(
            scenario,     
            predicted_state,     
            predicted_reward,     
            brain.memory.drives["creativity"]
        )
        
        push!(brain.memory.imaginary_experiences,     imaginary_exp)
    end
    
    # Limit imaginary experiences to prevent memory overflow
    if length(brain.memory.imaginary_experiences) > 200
        deleteat!(brain.memory.imaginary_experiences,  1:20)
    end
    
    @info "Generated $(n_scenarios) imaginary scenarios for creative planning"
end

# NEW: Use imaginary experiences to enhance planning
function enhance_planning_with_imagination!(brain::Brain)
    if isempty(brain.memory.imaginary_experiences) || isempty(brain.memory.plans)
        return
    end
    
    # Use the most confident imaginary experiences to adjust plan confidence
    recent_imaginary = brain.memory.imaginary_experiences[max(1,     end-10): end]
    
    for plan in brain.memory.plans
        # Adjust plan confidence based on how well it would perform in imaginary scenarios
        for imaginary_exp in recent_imaginary
            # Decay imaginary experience confidence
            imaginary_exp.confidence *= 0.98f0
            
            # Simple heuristic:  if the plan's expected rewards align with imaginary rewards
            if !isempty(plan.expected_rewards)
                avg_expected = mean(plan.expected_rewards)
                reward_alignment = 1.0f0 - abs(avg_expected - imaginary_exp.predicted_reward) / max(abs(avg_expected),     abs(imaginary_exp.predicted_reward),     1f-5)
                plan.confidence = clamp(plan.confidence * (1.0f0 + 0.1f0 * reward_alignment * imaginary_exp.confidence),     0.1f0,     1.0f0)
            end
        end
    end
    
    # Prune low-confidence imaginary experiences
    brain.memory.imaginary_experiences =
        [ie for ie in brain.memory.imaginary_experiences if ie.confidence > 0.1f0]
end

function evaluate_self_modification!(brain::Brain)
    if brain.mode != :training
        return
    end

    # Lock self-modification until system is stable
    if brain.cycle_count < ARCH_LOCK_CYCLES
        return
    end
    
    insights = reflect(brain)
    stability_score = 1.0f0 - abs(insights["avg_reward"])
    
    # brain.memory.self_mod.learning_rate *= 1.0f0 + 0.1f0*(0.5f0 - stability_score)
    # brain.learning_rate = clamp(brain.memory.self_mod.learning_rate,     0.001f0,     0.1f0)
    
    # brain.memory.self_mod.gamma *= 1.0f0 + 0.05f0*(insights["avg_confidence"] - 0.5f0)
    # brain.gamma = clamp(brain.memory.self_mod.gamma,     0.8f0,     0.99f0)
    
    # for (i,     layer) in enumerate(brain.layers)
    #     activity = mean(abs.(layer.weights))
    #     scale = 1.0f0 + 0.1f0*(0.5 - activity)
    #     brain.memory.self_mod.layer_scaling[i] = scale
    #     layer.weights .*= scale
    # end
    
    # brain.memory.self_mod.drive_weights["curiosity"] *= 1.0f0 + 0.05f0*(1.0 - stability_score)
    # brain.memory.self_mod.drive_weights["control"] *= 1.0f0 + 0.03f0*stability_score
    # brain.memory.self_mod.drive_weights["creativity"] *= 1.0f0 + 0.02f0*(1.0 - stability_score)
    
    # for drive in keys(brain.memory.self_mod.drive_weights)
    #     brain.memory.self_mod.drive_weights[drive] = clamp(brain.memory.self_mod.drive_weights[drive],     0.1f0,     2.0f0)
    # end
    
    # brain.memory.self_mod.last_update_cycle = brain.cycle_count
    # @info "Self-modification applied:  learning_rate=$(round(brain.learning_rate,     digits=4)),     gamma=$(round(brain.gamma,     digits=3))"
end

function infer(brain::Brain, input::InferenceInput, user_input::Union{String,Nothing}=nothing)::Tuple{Intent, Dict{String, Any}}
    # --- Vector-Based Inference ---
    update_belief!(brain, input.perception)
    
    combined_input = vcat(
        input.perception .- brain.latent_belief,
        brain.context_state
    )

    EXPECTED_STATE_DIM = size(brain.layers[1].weights, 2)
    if length(combined_input) != EXPECTED_STATE_DIM
        padding = zeros(Float32, EXPECTED_STATE_DIM - length(combined_input))
        combined_input = vcat(combined_input, padding)
    end
    
    h1 = forward_pass(brain.layers[1], combined_input)
    brain.context_state .= 0.8f0 .* brain.context_state .+ 0.2f0 .* h1
    brain.context_state .= clamp.(brain.context_state, -1f0, 1f0)
    brain.context_state ./= max(norm(brain.context_state), 1f0)
    h2 = forward_pass(brain.layers[2], h1)
    
    brain.last_hidden .= h2
    
    value = forward_pass(brain.value_network, h2)[1]
    action_probs = forward_pass(brain.policy_network, h2)
    action_probs = apply_obsession_bias!(brain, action_probs)
    
    temperature = brain.policy_temperature
    
    # In production mode, be deterministic (pick the best action).
    # In training mode, sample to encourage exploration.
    if brain.mode == :production
        action_idx = argmax(action_probs)
        scaled = action_probs # For entropy calculation
    else
        scaled = exp.(log.(action_probs .+ 1f-8) ./ temperature)
        scaled ./= sum(scaled)
        action_idx = rand(Categorical(scaled))
    end
    action_map = ["monitor", "optimize", "alert", "mitigate"]
    
    entropy = -sum(scaled .* log.(scaled .+ 1f-8))
    confidence = 1.0 - entropy / log(length(scaled))
    
    action_string = action_map[action_idx]
    
    thought_dict = Dict(
        "action" => action_string,
        "action_idx" => action_idx,
        "action_probs" => action_probs,
        "value_estimate" => Float64(value),
        "prediction" => forward_pass(brain.predictor_network, h2),
        "confidence" => confidence,
        "perception_hash" => hash(input.perception),
        "cycle" => brain.cycle_count
    )

    intent = Intent(
        :agent, # For now, all intents are from the agent
        :shell, # Domain is shell for now
        "Perform system action: $action_string",
        Float32(confidence)
    )
    return (intent, thought_dict)
end

function assimilate_thought!(brain::Brain,     thought::Dict{String,     Any})
    value = Float32(get(thought, "value_estimate", 0.0))
    if value > 0.5
        brain.memory.emotional_state["valence"] =
            0.9f0 * brain.memory.emotional_state["valence"] + 0.1f0 * value
    else
        brain.memory.emotional_state["valence"] =
            0.9f0 * brain.memory.emotional_state["valence"] - 0.1f0 * abs(value)
    end
end

function update_drives!(brain::Brain,     prediction_error::Float32)
    d = brain.memory.drives

    d["curiosity"] += 0.1f0 * prediction_error
    d["boredom"] += 0.01f0
    d["stability"] -= 0.05f0 * prediction_error
    d["creativity"] += 0.02f0 * abs(prediction_error)  # Creativity increases with uncertainty

    for k in keys(d)
        d[k] = clamp(d[k],     0f0,     1f0)
    end
end

function update_identity!(brain::Brain)
    if length(brain.memory.reward_history) > 1
        trend = mean(diff(brain.memory.reward_history))
        brain.self_model.competence = clamp(0.5f0 + trend,  0f0,  1f0)
    else
        brain.self_model.competence = 0.5f0
    end
end

function learn_from_experience!(brain::Brain,     
                                perception::Dict{String, Any},     
                                next_perception::Dict{String, Any},     
                                intent::Intent,
                                thought::Dict{String, Any},     
                                outcome::Dict{String, Any},
                                user_input::String)
    if brain.mode != :training
        return
    end
    
    reward = Float32(get(outcome,     "reward",     0.0))
    encoded = encode_perception(perception)
    update_belief!(brain,     encoded)
    
    # FIXED: Use latent_belief for abstract reasoning
    combined_input = vcat(
        encoded .- brain.latent_belief,  # Changed from belief_state
        brain.context_state
    )

    EXPECTED_STATE_DIM = size(brain.layers[1].weights,  2)
    current_input_dim = length(combined_input)

    if current_input_dim < EXPECTED_STATE_DIM
        padding = zeros(Float32,  EXPECTED_STATE_DIM - current_input_dim)
        combined_input = vcat(combined_input,  padding)
    elseif current_input_dim > EXPECTED_STATE_DIM
        combined_input = combined_input[1:EXPECTED_STATE_DIM]
    end

    hidden1 = forward_pass(brain.layers[1],     combined_input)
    hidden2 = forward_pass(brain.layers[2],     hidden1)
    current_value = forward_pass(brain.value_network,     hidden2)[1]
    next_value = Float32(get(outcome,     "next_value",     0.0f0))
    td_error = reward + brain.gamma * next_value - current_value
    
    brain.value_network.weights .+= brain.learning_rate * td_error * hidden2'
    brain.value_network.bias .+= brain.learning_rate * td_error
    
    probs = get(thought,     "action_probs",     Float32[])
    a = get(thought,     "action_idx",     1)
    if a > 0 && a <= length(probs) && brain.world_model_error <= 1.2
        advantage = td_error
        # Corrected policy gradient update using log-probability
        log_probs = log.(probs .+ 1f-9)
        grad_log_p = zeros(Float32, length(probs))
        grad_log_p[a] = advantage
        
        # Backpropagate the gradient through the policy network's final layer
        # This is a simplified version; a full backprop would be more complex
        d_output = grad_log_p .* probs # Simplified gradient signal
        
        grad_weights = d_output * hidden2'
        grad_bias = d_output
        
        brain.policy_network.weights .+= brain.learning_rate * 0.5f0 .* clamp.(grad_weights, -1f0, 1f0)
        brain.policy_network.bias .+= brain.learning_rate * 0.5f0 .* clamp.(grad_bias, -1f0, 1f0)
    end
    
    push!(brain.memory.episodic,     Dict(
        "perception" => perception,     
        "next_perception" => next_perception,     
        "intent" => intent,
        "thought" => thought,     
        "outcome" => outcome,     
        "user_input" => user_input, # Store the original intent
        "timestamp" => now()
    ))
    
    if length(brain.memory.episodic) > 2000
        deleteat!(brain.memory.episodic,  1:100)
    end

    # FIXED: Inject reward directly into drives & emotion
    brain.self_model.identity_confidence = clamp(
        brain.self_model.identity_confidence + 0.1f0 * tanh(reward),  
        0.01f0,  
        1.0f0
    )

    # Update emotional state with reward
    brain.memory.emotional_state["confidence"] =
        clamp(brain.memory.emotional_state["confidence"] + 0.2f0 * reward,  0f0,  1f0)

    # Update drives with reward
    brain.memory.drives["control"] += 0.1f0 * reward
    brain.memory.drives["curiosity"] -= 0.05f0 * reward

    push!(brain.memory.reward_history,  reward)
    if length(brain.memory.reward_history) > 50
        popfirst!(brain.memory.reward_history)
    end
end

function recall_recent_context(brain::Brain,     n::Int=5)
    if isempty(brain.memory.episodic)
        return []
    end
    return brain.memory.episodic[max(1,     end-n+1): end]
end

function decay_weights!(layer::NeuralLayer; rate=1f-4)
    layer.weights .*= (1f0 - rate)
end

function check_value_drift!(brain::Brain)
    if !isempty(brain.memory.episodic)
        if norm(brain.last_hidden) < 1f-6
            return
        end
        
        latent = brain.last_hidden
        pred = forward_pass(brain.predictor_network,  latent)
        @assert length(pred) == length(encode_perception(brain.memory.episodic[end]["perception"])) "Predictor output must match perception space"

        drift = mean(abs.(pred - encode_perception(brain.memory.episodic[end]["perception"])))
        brain.value_drift_ema = 0.98f0 * brain.value_drift_ema + 0.02f0 * drift

        if brain.value_drift_ema > 0.6f0
            if brain.cycle_count - brain.last_recalibration < 200
                return  # skip recalibration
            end

            if brain.memory.emotional_state["confidence"] < 0.25f0
                return
            end
            
            brain.memory.emotional_state["arousal"] += 0.2
            brain.memory.drives["curiosity"] += 0.1
            brain.memory.drives["creativity"] += 0.1
            @warn "Value drift detected! Cognitive recalibration triggered (EMA:  $(round(brain.value_drift_ema,  digits=4)))"
            
            brain.context_state .= 0.5f0 .* brain.context_state
            brain.belief_state .= encode_perception(brain.memory.episodic[end]["perception"])
            brain.memory.emotional_state["confidence"] = max(0.2f0,  brain.memory.emotional_state["confidence"] * 0.9f0)

            brain.belief_anchor = deepcopy(brain.belief_state)
            brain.last_recalibration = brain.cycle_count
        end
    end
end

function dream!(brain::Brain)
    if brain.mode != :training
        return 0.0f0
    end
    
    if length(brain.memory.episodic) < 10
        return 0.0f0
    end
    
    batch_size = min(length(brain.memory.episodic),     32)
    samples = brain.memory.episodic[shuffle(1:length(brain.memory.episodic))[1:batch_size]]
    
    total_prediction_error = 0.0f0
    
    for experience in samples
        state_t = encode_perception(experience["perception"])
        state_t_plus_1 = encode_perception(experience["next_perception"])
        # Fix dream input to avoid temporal leakage - use self-contained state
        dream_input = vcat(state_t .- state_t_plus_1,     zeros(Float32,     length(brain.context_state)))
        dream_input ./= max(norm(dream_input),  1f0)
        
        h1 = forward_pass(brain.layers[1],     dream_input)
        h2 = forward_pass(brain.layers[2],     h1)
        prediction = forward_pass(brain.predictor_network,     h2)
        @assert length(prediction) == length(state_t_plus_1) "Predictor output must match perception space"
        error = prediction - state_t_plus_1
        loss = sum(error .^ 2)
        total_prediction_error += loss
        # Fix backprop - use outer product instead of element-wise multiplication
        grad = -2.0f0 .* clamp.(error * h2',  -1f0,  1f0)
        brain.predictor_network.weights .+= (brain.learning_rate * 0.5f0) .* grad
    end
    
    avg_error = total_prediction_error / Float32(batch_size)
    brain.world_model_error = avg_error
    @info "Dream cycle complete. World Model Error: $(round(avg_error,     digits=4))"
    
    update_drives!(brain,     avg_error)
    brain.memory.drives["creativity"] *= exp(-0.1f0 * avg_error)
    
    return avg_error
end

function reflect(brain::Brain)::Dict{String,     Any}
    if isempty(brain.memory.episodic)
        # Fix return contract to be consistent
        return Dict(
            "avg_reward" => 0.0,     
            "avg_confidence" => 0.5,     
            "action_distribution" => Dict(),     
            "emotional_trend" => 0.0,     
            "experience_count" => 0,     
            "learning_stable" => true
        )
    end
    
    recent = brain.memory.episodic[max(1,     end-99): end]
    avg_reward = mean([Float32(get(e["outcome"],     "reward",     0.0)) for e in recent])
    avg_confidence = mean([Float32(get(e["thought"],     "confidence",     0.5)) for e in recent])
    
    action_counts = Dict{String,     Int}()
    for e in recent
        action = get(e["thought"],     "action",     "unknown")
        if isa(action,     String)
            action_counts[action] = get(action_counts,     action,     0) + 1
        end
    end
    
    emotional_trend = brain.memory.emotional_state["valence"]
    
    return Dict{String,     Any}(
        "avg_reward" => Float64(avg_reward),     
        "avg_confidence" => Float64(avg_confidence),     
        "action_distribution" => action_counts,     
        "emotional_trend" => Float64(emotional_trend),     
        "experience_count" => length(recent),     
        "learning_stable" => abs(avg_reward) < 1.0
    )
end


function counterfactual_infer(brain::Brain,     input::InferenceInput)
    original_intent, original_thought = infer(brain,     input)

    # Save state before mutation for counterfactual integrity
    saved_context = copy(brain.context_state)
    saved_belief = copy(brain.belief_state)
    saved_emotion = copy(brain.memory.emotional_state)

    brain.memory.emotional_state["confidence"] *= 0.8f0
    alt_intent, alt_thought = infer(brain,     input)

    # Restore state after second inference to maintain cognitive integrity
    brain.context_state .= saved_context
    brain.belief_state .= saved_belief
    brain.memory.emotional_state = saved_emotion

    if original_intent.confidence > alt_intent.confidence
        # Original is better; the alternative was rejected. Boost curiosity.
        brain.memory.drives["curiosity"] = clamp(brain.memory.drives["curiosity"] + 0.05f0, 0f0, 1f0)
        return original_intent, original_thought
    else
        return alt_intent, alt_thought
    end
end

function sanity_gate!(brain::Brain)
    if brain.memory.emotional_state["arousal"] > 0.9
        brain.memory.drives["creativity"] *= 0.7
        brain.memory.drives["curiosity"] *= 0.8
    end
end

function inject_command!(brain::Brain,  task_name::String,  duration::Int=100)
    new_obs = Obsession(
        task_name,  
        1.0f0,     # Maximum starting intensity
        duration,  
        Obsession[],  
        true      # is_user_command = true
    )
    push!(brain.memory.obsessions,  new_obs)
    @info "COMMAND RECEIVED:  $(task_name). Loyalty override engaged."
end

# NEW: Function to promote successful plans to procedural memory
function promote_to_procedural!(brain::Brain)
    # Key: user_input, Value: {description: count, successes: count}
    intent_actions = Dict{String, Dict{String, Dict{String, Int}}}()

    for episode in brain.memory.episodic
        user_input = get(episode, "user_input", nothing)
        intent = get(episode, "intent", nothing)
        reward = get(episode["outcome"], "reward", 0.0)

        if user_input !== nothing && intent !== nothing
            description = intent.description
            if !haskey(intent_actions, user_input)
                intent_actions[user_input] = Dict{String, Dict{String, Int}}()
            end
            if !haskey(intent_actions[user_input], description)
                intent_actions[user_input][description] = Dict("count" => 0, "successes" => 0)
            end

            intent_actions[user_input][description]["count"] += 1
            if reward > 0
                intent_actions[user_input][description]["successes"] += 1
            end
        end
    end

    # Now, find the most successful description for each intent
    for (intent_str, descriptions) in intent_actions
        best_description = ""
        max_success_rate = 0.0
        total_attempts = 0

        for (description, stats) in descriptions
            if stats["count"] > 3 # Minimum 4 attempts to be considered
                success_rate = stats["successes"] / stats["count"]
                if success_rate > 0.8 && success_rate >= max_success_rate
                    max_success_rate = success_rate
                    best_description = description
                    total_attempts = stats["count"]
                end
            end
        end

        if !isempty(best_description) && get(brain.memory.procedural, intent_str, "") != best_description
            brain.memory.procedural[intent_str] = best_description
            @info "Promoted to procedural memory: '$intent_str' -> `$best_description` (Success Rate: $(round(max_success_rate*100, digits=1))% over $total_attempts attempts)"
        end
    end
end


function promote_to_long_term_goals!(brain::Brain, priority_threshold=0.7f0, horizon_threshold=100)
    # Find candidate meta-goals that are not already long-term goals
    candidates = filter(
        mg -> mg.priority > priority_threshold && 
              mg.horizon > horizon_threshold && 
              !any(ltg -> ltg.target == mg.target, brain.memory.long_term_goals),
        brain.memory.meta_goals
    )

    if !isempty(candidates)
        for goal in candidates
            push!(brain.memory.long_term_goals, deepcopy(goal))
            @info "Promoted to Long-Term Goal: $(goal.target)"
        end
        # Prune low-priority long-term goals to maintain focus
        filter!(ltg -> ltg.priority > 0.3f0, brain.memory.long_term_goals)
    end
end

function save_snapshot!(brain::Brain, filepath::String="itheris.snapshot")
    tmp_path = filepath * ".tmp"
    try
        serialize(tmp_path, brain)
        mv(tmp_path, filepath; force=true)
        @info "Brain state successfully saved to $filepath"
    catch e
        @error "Failed to save brain state" exception=e
    end
end

function load_snapshot(filepath::String="itheris.snapshot")::Union{Brain, Nothing}
    if isfile(filepath)
        try
            brain = deserialize(filepath)
            @info "Brain state successfully loaded from $filepath"
            return brain
        catch e
            @error "Failed to load brain snapshot. A new brain will be initialized." exception=e
            return nothing
        end
    end
    return nothing
end

# --- ZMQ Contract and PNS Communication ---
struct PNS_ExecutionRequest_v1
    version::String
    request_id::String
    capability::String
    domain::String
    parameters::Dict{String,Any}
    risk_level::String
    requires_override::Bool
    timestamp_utc::String
end

function prepare_pns_message(exec_request::ExecutionRequest)::String
    # Map internal risk symbol to a string for the external contract
    risk_str = string(exec_request.risk)
    
    # Check if the capability requires override from the registry
    spec = get(CAPABILITY_REGISTRY, exec_request.capability[1], nothing)
    req_override = (spec !== nothing) ? spec.requires_override : true # Default to true for safety

    pns_req = PNS_ExecutionRequest_v1(
        "1.0",
        string(exec_request.id),
        string(exec_request.capability[1]),
        string(exec_request.domain),
        exec_request.parameters,
        risk_str,
        req_override,
        string(now(UTC))
    )

    return JSON.json(pns_req)
end


# NEW: Function to safely switch brain modes
function set_mode!(brain::Brain, mode::Symbol)
    if mode == :production
        brain.mode = :production
        # Ensure minimal randomness in production
        brain.policy_temperature = MIN_TEMP
        @info "Brain mode set to PRODUCTION. Learning and adaptation are now disabled."
    elseif mode == :training
        brain.mode = :training
        brain.policy_temperature = INITIAL_TEMP
        @info "Brain mode set to TRAINING. Learning and adaptation are now enabled."
    else
        @warn "Attempted to set invalid brain mode: $mode"
    end
end

function main_loop(;seed::Union{Int, Nothing}=42)
    println("\n" * "="^60)
    println("  ITHERIS v12.1 - COGNITIVE KERNEL")
    println("="^60 * "\n")

    # Initialization with a seed for deterministic runs
    brain = initialize_brain(seed=seed)
    world_state = initialize_world_state()
    
    # --- Define Governance Rules ---
    # Instantiate the rule structs and sort them once by priority.
    rules = sort([
        DenyCriticalSystemRule(),
        DenyHighRiskRule(),
        RateLimitHighRiskRule(),
        AllowLowRiskRule(),
        DefaultAllowWithOverrideRule()
    ], by=rule_priority, rev=true)

    authority_kernel = AuthorityKernel(rules, Dict())
    
    # Populate WorldState with a critical system
    upsert_system!(world_state, "prod-db-1", hostname="prod-db-1.internal", status="online", criticality=0.95, trust_level=0.2)
    upsert_system!(world_state, "local", hostname="dev-machine", status="online", criticality=0.3, trust_level=0.8)

    @info "Cognitive kernel initialized. Standing by for external control."

    # --- DEMONSTRATION of the full sovereign flow ---
    let last_audit_hash = "0000000000000000000000000000000000000000000000000000000000000000" # Genesis hash
        # Clear previous log for a clean demonstration run
        isfile("audit.log") && rm("audit.log")

        function run_cognitive_cycle(intent::Intent, brain::Brain, world_state::WorldState, authority_kernel::AuthorityKernel)
            brain.cycle_count += 1
            println("\n--- CYCLE $(brain.cycle_count): Processing Intent: '$(intent.description)' ---")

            # 1. Compile Intent to CapabilityRequest
            capability_request = compile(intent, world_state)
            @info "Compiled Intent to CapabilityRequest: $(capability_request.capability) with params $(capability_request.parameters)"

            # 2. AuthorityKernel authorizes the CapabilityRequest
            decision = authorize_action(authority_kernel, capability_request, world_state, brain)
            @info "AuthorityKernel decision: $decision"

            # 3. If allowed, create and prepare the final ExecutionRequest
            execution_result = :DENIED
            if decision == :ALLOW
                exec_request = ExecutionRequest(
                    uuid4(), uuid4(), CAPABILITY_REGISTRY[capability_request.capability].domain,
                    (capability_request.capability, v"1.0"), capability_request.parameters, false,
                    capability_request.inferred_risk, string(hash(intent)), intent.confidence, uuid4()
                )
                @info "AUTHORIZED: ExecutionRequest created: $(exec_request.id)"
                pns_message = prepare_pns_message(exec_request)
                @info "Prepared PNS message (ZMQ Contract v1):"
                println(pns_message)
                execution_result = :SUCCESS
            end

            # 4. Log the audit record
            record_data = Dict(
                "cycle" => brain.cycle_count, "timestamp" => string(now()),
                "belief_hash" => string(hash(brain.belief_state)), "intent_hash" => string(hash(intent)),
                "decision" => string(decision), "execution_result" => string(execution_result)
            )
            last_audit_hash = log_audit_record!(record_data, last_audit_hash)
            println("-------------------------------------------------")
        end

        # Run a high-risk cycle (should be denied)
        run_cognitive_cycle(Intent(:agent, :shell, "mitigate on local", 0.95f0), brain, world_state, authority_kernel)

        # Run a high-risk cycle on a CRITICAL system (should be denied through the full, correct flow)
        run_cognitive_cycle(Intent(:agent, :shell, "mitigate on system prod-db-1", 0.95f0), brain, world_state, authority_kernel)

        # Run a high-risk cycle with human override (should be allowed)
        brain.human_override = true
        run_cognitive_cycle(Intent(:agent, :shell, "mitigate on local", 0.95f0), brain, world_state, authority_kernel)
        brain.human_override = false

        # Run a low-risk cycle (should be allowed)
        run_cognitive_cycle(Intent(:agent, :shell, "monitor local system", 0.99f0), brain, world_state, authority_kernel)
        
        # Finally, export and verify the log
        println("\n--- Verifying Audit Log ---")
        export_and_verify_audit_log()
        println("-------------------------")
    end
end

function log_audit_record!(record_data::Dict, last_hash::String, log_path::String="audit.log")::String
    # Create the canonical string for hashing, excluding the record_hash itself
    canonical_string = join([
        record_data["cycle"],
        record_data["timestamp"],
        record_data["belief_hash"],
        record_data["intent_hash"],
        record_data["decision"],
        record_data["execution_result"],
        last_hash
    ], "|")
    
    current_hash = bytes2hex(sha256(canonical_string))

    record = AuditRecord(
        record_data["cycle"],
        record_data["timestamp"],
        record_data["belief_hash"],
        record_data["intent_hash"],
        record_data["decision"],
        record_data["execution_result"],
        last_hash,
        current_hash
    )

    try
        open(log_path, "a") do f
            write(f, JSON.json(record) * "\n")
        end
    catch e
        @error "Failed to write to audit log" exception=e
    end
    
    return current_hash
end

function export_and_verify_audit_log(log_path::String="audit.log")::Vector{AuditRecord}
    records = AuditRecord[]
    last_hash = "0000000000000000000000000000000000000000000000000000000000000000" # Genesis hash
    is_valid = true

    if !isfile(log_path)
        @warn "Audit log file not found at $log_path"
        return records
    end

    for line in eachline(log_path)
        try
            data = JSON.parse(line)
            record = AuditRecord(
                data["cycle"], data["timestamp"], data["belief_hash"], data["intent_hash"],
                data["decision"], data["execution_result"], data["previous_hash"], data["record_hash"]
            )

            # Verify the chain
            if record.previous_hash != last_hash
                @error "AUDIT LOG TAMPERING DETECTED! Hash mismatch at cycle $(record.cycle)."
                is_valid = false
                break
            end
            
            # Verify the record's own hash
            canonical_string = join([
                record.cycle, record.timestamp, record.belief_hash, record.intent_hash,
                record.decision, record.execution_result, record.previous_hash
            ], "|")
            expected_hash = bytes2hex(sha256(canonical_string))

            if record.record_hash != expected_hash
                 @error "AUDIT LOG TAMPERING DETECTED! Record hash invalid at cycle $(record.cycle)."
                 is_valid = false
                 break
            end

            push!(records, record)
            last_hash = record.record_hash
        catch e
            @error "Failed to parse audit log line" exception=e
            is_valid = false
            break
        end
    end

    if is_valid
        @info "Audit log verification successful. Total records: $(length(records))."
    end

    return records
end

if abspath(PROGRAM_FILE) == @__FILE__
    main_loop()
end
