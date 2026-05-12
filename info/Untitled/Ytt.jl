using Pkg
# Added "Distributions" to the list below
for pkg in ["Random",       "Dates",       "UUIDs",       "Logging",       "JSON",       "ZMQ",       "Statistics",       "LinearAlgebra",       "Serialization",       "StatsBase",       "Distributions", "PromptingTools", "JSON3"]
    try
        Base.require(Main,       Symbol(pkg))
    catch
        try
            Pkg.add(pkg)
            Base.require(Main,       Symbol(pkg))
        catch e
            @warn "Could not install package $pkg: $e"
        end
    end
end

using Random,       Dates,       UUIDs,       Logging,       JSON,       ZMQ,       Statistics,       LinearAlgebra,       Serialization,       StatsBase,       Distributions, PromptingTools
using Distributions: Categorical
const PT = PromptingTools

# Use local Ollama by default, but allow OpenAI if a key is found
const USE_LOCAL = !haskey(ENV, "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")
const MODEL = USE_LOCAL ? "phi3:mini" : "gpt-4o-mini"

# Add ImaginaryExperience struct for simulated experiences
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
    imaginary_experiences::Vector{ImaginaryExperience}  # NEW:      For creative simulation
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
    latent_belief::Vector{Float32}  # NEW:     hidden belief (64)
    belief_inertia::Float32
    self_model::SelfModel
    learning_rate::Float32
    gamma::Float32
    cycle_count::Int
    last_hidden::Vector{Float32}  # NEW:     Store last latent state
    value_drift_ema::Float32
    world_model_error::Float32
    policy_temperature::Float32
    last_recalibration::Int
    belief_anchor::Vector{Float32}
    human_override::Bool
    mode::Symbol # :vector or :llm_exec
end

const INITIAL_TEMP = 1.5f0
const MIN_TEMP = 0.1f0
const ANNEAL_RATE = 0.0005f0
const LOYALTY_CONSTANT = 5.0f0
const INTERNAL_DECAY = 0.02f0
const ARCH_LOCK_CYCLES = 5000

function initialize_brain(input_size::Int=64,     hidden_size::Int=64)::Brain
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
        randn(Float32,     4,     hidden_size) .* 0.1f0,      
        zeros(Float32,     4),      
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
                 :vector) # Default mode
end

function encode_perception(perception::Dict{String, Any})::Vector{Float32}
    # Check if the perception is already a raw vector
    if haskey(perception, "raw_vector")
        raw_vec = get(perception, "raw_vector", zeros(Float32, 64))
        # Ensure it's the correct length
        if length(raw_vec) == 64
            return raw_vec
        else
            # Pad or truncate if necessary
            padded_vec = zeros(Float32, 64)
            len_to_copy = min(64, length(raw_vec))
            padded_vec[1:len_to_copy] = raw_vec[1:len_to_copy]
            return padded_vec
        end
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
    
    # Pad to the standard size of 64
    current_size = length(features)
    new_size = 64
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
    
    # Pad to consistent size (64)
    current_size = length(features)
    target_size = 64
    if current_size < target_size
        padding = zeros(Float32, target_size - current_size)
        features = vcat(features, padding)
    elseif current_size > target_size
        features = features[1:target_size]
    end
    
    return features
end

function encode_shell_result(outcome::Dict{String, Any})::Vector{Float32}
    features = zeros(Float32, 64)
    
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
    # Skip if human override is engaged
    if brain.human_override
        return
    end
    
    drives = brain.memory.drives
    if drives["curiosity"] > 0.7 && rand() < 0.2
        obs = Obsession("Investigate high severity threats",     0.8f0,     50,     Obsession[],  false)
        push!(brain.memory.obsessions,     obs)
        @info "New obsession spawned:  $(obs.target)"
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
    # Skip adaptation if human override is engaged
    if brain.human_override
        return
    end
    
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
            # Lock intensity to maximum and prevent decay
            obs.intensity = 1.0f0
            # User commands only decrement when the horizon (steps) is exhausted
            obs.horizon = max(0, obs.horizon - 1)
        else
            # Autonomous drives decay or fluctuate based on internal "mood"
            arousal_influence = brain.memory.emotional_state["arousal"] * 0.4f0
            new_intensity = (obs.intensity * 0.6f0) + arousal_influence - INTERNAL_DECAY
            obs.intensity = clamp(new_intensity, 0.0f0, 0.8f0) # Cap autonomous at 0.8
        end
    end
    
    # Sort: User commands (is_user_command=true) always come first, 
    # then sort by intensity for autonomous goals.
    sort!(brain.memory.obsessions, by = x -> (x.is_user_command, x.intensity), rev=true)
    
    # Prune expired obsessions
    filter!(o -> o.horizon > 0 || o.intensity > 0.1f0, brain.memory.obsessions)
end

function generate_meta_goals!(brain::Brain)
    # Skip generation if human override is engaged
    if brain.human_override
        return
    end
    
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
    # Skip adaptation if human override is engaged
    if brain.human_override
        return
    end
    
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
    # Skip enhancement if human override is engaged
    if brain.human_override
        return
    end
    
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
    # Lock self-modification until system is stable
    if brain.cycle_count < ARCH_LOCK_CYCLES
        return
    end
    
    # Skip self-modification if human override is engaged
    if brain.human_override
        return
    end
    
    insights = reflect(brain)
    stability_score = 1.0f0 - abs(insights["avg_reward"])
    
    brain.memory.self_mod.learning_rate *= 1.0f0 + 0.1f0*(0.5f0 - stability_score)
    brain.learning_rate = clamp(brain.memory.self_mod.learning_rate,     0.001f0,     0.1f0)
    
    brain.memory.self_mod.gamma *= 1.0f0 + 0.05f0*(insights["avg_confidence"] - 0.5f0)
    brain.gamma = clamp(brain.memory.self_mod.gamma,     0.8f0,     0.99f0)
    
    for (i,     layer) in enumerate(brain.layers)
        activity = mean(abs.(layer.weights))
        scale = 1.0f0 + 0.1f0*(0.5 - activity)
        brain.memory.self_mod.layer_scaling[i] = scale
        layer.weights .*= scale
    end
    
    brain.memory.self_mod.drive_weights["curiosity"] *= 1.0f0 + 0.05f0*(1.0 - stability_score)
    brain.memory.self_mod.drive_weights["control"] *= 1.0f0 + 0.03f0*stability_score
    brain.memory.self_mod.drive_weights["creativity"] *= 1.0f0 + 0.02f0*(1.0 - stability_score)
    
    for drive in keys(brain.memory.self_mod.drive_weights)
        brain.memory.self_mod.drive_weights[drive] = clamp(brain.memory.self_mod.drive_weights[drive],     0.1f0,     2.0f0)
    end
    
    brain.memory.self_mod.last_update_cycle = brain.cycle_count
    @info "Self-modification applied:  learning_rate=$(round(brain.learning_rate,     digits=4)),     gamma=$(round(brain.gamma,     digits=3))"
end

function infer(brain::Brain,     perception::Dict)
    encoded_input = encode_perception(perception)
    update_belief!(brain,     encoded_input)
    
    # FIXED: Use latent_belief for abstract reasoning instead of belief_state
    combined_input = vcat(
        encoded_input .- brain.latent_belief,  # Changed from belief_state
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
    
    h1 = forward_pass(brain.layers[1],     combined_input)
    brain.context_state .= 0.8f0 .* brain.context_state .+ 0.2f0 .* h1 
    # Apply proper context state normalization to prevent latent explosion
    brain.context_state .= clamp.(brain.context_state,     -1f0,     1f0)
    brain.context_state ./= max(norm(brain.context_state),     1f0)
    h2 = forward_pass(brain.layers[2],     h1)
    
    # Store the last hidden state - this is the key addition
    brain.last_hidden .= h2
    
    value = forward_pass(brain.value_network,     h2)[1]
    action_probs = forward_pass(brain.policy_network,     h2)
    
    action_probs = apply_obsession_bias!(brain,     action_probs)
    
    predicted_next_state = forward_pass(brain.predictor_network,     h2)
    
    thought_dict = Dict{String,     Any}("value_estimate" => Float64(value))
    self_error = self_evaluate(brain,     thought_dict)

    if abs(self_error) > 0.3
        brain.memory.emotional_state["arousal"] += 0.2f0
        brain.memory.emotional_state["confidence"] *= 0.9f0
    end
    
    gates = emotion_gates(brain)
    
    temperature = brain.policy_temperature
    scaled = exp.(log.(action_probs .+ 1f-8) ./ temperature)
    scaled ./= sum(scaled)
    
    action_idx = rand(Categorical(scaled))
    action_map = ["monitor",     "optimize",     "alert",     "mitigate"]
    
    # Fix confidence saturation
    entropy = -sum(scaled .* log.(scaled .+ 1f-8))
    confidence = 1.0 - entropy / log(length(scaled))
    
    return Dict(
        "action" => action_map[action_idx],     
        "action_idx" => action_idx,     
        "action_probs" => action_probs,     
        "value_estimate" => Float64(value),     
        "prediction" => predicted_next_state,     
        "confidence" => confidence,     
        "perception_hash" => hash(JSON.json(perception)),     
        "cycle" => brain.cycle_count
    )
end

function assimilate_thought!(brain::Brain,     thought::Dict{String,     Any})
    value = Float32(get(thought,     "value_estimate",     0.0))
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
                                perception::Dict,     
                                next_perception::Dict,     
                                thought::Dict,     
                                outcome::Dict,
                                user_input::String)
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
        # Fix policy gradient - use proper log-prob gradient
        h = hidden2 ./ max(norm(hidden2),  1f-6)
        for i in 1:length(probs)
            indicator = (i == a) ? 1f0 :  0f0
            grad_scalar = advantage * (indicator - probs[i])
            # The gradient for the weights is the outer product of the error signal and the hidden state
            grad = grad_scalar .* h
            brain.policy_network.weights[i,     :] .+= (brain.learning_rate * 0.3f0) .* clamp.(grad,     -1f0,     1f0)
            brain.policy_network.bias[i] += brain.learning_rate * 0.3f0 * grad_scalar
        end
    end
    
    push!(brain.memory.episodic,     Dict(
        "perception" => perception,     
        "next_perception" => next_perception,     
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


function counterfactual_infer(brain::Brain,     perception::Dict{String, Any})
    original = infer(brain,     perception)

    # Save state before mutation for counterfactual integrity
    saved_context = copy(brain.context_state)
    saved_belief = copy(brain.belief_state)
    saved_emotion = copy(brain.memory.emotional_state)

    brain.memory.emotional_state["confidence"] *= 0.8f0
    alt = infer(brain,     perception)

    # Restore state after second inference to maintain cognitive integrity
    brain.context_state .= saved_context
    brain.belief_state .= saved_belief
    brain.memory.emotional_state = saved_emotion

    if Float32(get(original, "confidence", 0.0)) > Float32(get(alt, "confidence", 0.0))
        # Original is better; the alternative was rejected. Boost curiosity.
        brain.memory.drives["curiosity"] = clamp(brain.memory.drives["curiosity"] + 0.05f0, 0f0, 1f0)
        return original
    else
        return alt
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
    # Key: user_input, Value: {command: count, successes: count}
    intent_actions = Dict{String, Dict{String, Dict{String, Int}}}()

    for episode in brain.memory.episodic
        # The user_input is now stored in the episodic memory
        user_input = get(episode, "user_input", nothing)
        command = get(episode["thought"], "action", nothing)
        reward = get(episode["outcome"], "reward", 0.0)

        if user_input !== nothing && command !== nothing
            if !haskey(intent_actions, user_input)
                intent_actions[user_input] = Dict{String, Dict{String, Int}}()
            end
            if !haskey(intent_actions[user_input], command)
                intent_actions[user_input][command] = Dict("count" => 0, "successes" => 0)
            end

            intent_actions[user_input][command]["count"] += 1
            if reward > 0
                intent_actions[user_input][command]["successes"] += 1
            end
        end
    end

    # Now, find the most successful command for each intent
    for (intent, commands) in intent_actions
        best_command = ""
        max_success_rate = 0.0
        total_attempts = 0

        for (command, stats) in commands
            if stats["count"] > 3 # Minimum 4 attempts to be considered
                success_rate = stats["successes"] / stats["count"]
                if success_rate > 0.8 && success_rate >= max_success_rate
                    max_success_rate = success_rate
                    best_command = command
                    total_attempts = stats["count"]
                end
            end
        end

        if !isempty(best_command) && get(brain.memory.procedural, intent, "") != best_command
            brain.memory.procedural[intent] = best_command
            @info "Promoted to procedural memory: '$intent' -> `$best_command` (Success Rate: $(round(max_success_rate*100, digits=1))% over $total_attempts attempts)"
            try
                speak("I've learned a new skill for: " * intent)
            catch
                @warn "TTS unavailable"
            end
        end
    end
end

function execute_shell_command(command_string::String)::Dict{String, Any}
    stdout_buf = IOBuffer()
    stderr_buf = IOBuffer()
    process = nothing
    try
        # Use `bash -c` to execute the command string in a shell environment
        cmd = pipeline(`bash -c "$command_string"`, stdout=stdout_buf, stderr=stderr_buf)
        process = run(cmd, wait=true)
        
        # Read the captured output
        stdout_str = String(take!(stdout_buf))
        stderr_str = String(take!(stderr_buf))
        
        return Dict(
            "stdout" => stdout_str,
            "stderr" => stderr_str,
            "exitcode" => process.exitcode
        )
    catch e
        @error "Failed to execute shell command" exception=e
        return Dict(
            "stdout" => "",
            "stderr" => string(e),
            "exitcode" => -1 # Indicate failure
        )
    finally
        close(stdout_buf)
        close(stderr_buf)
    end
end

const FORBIDDEN = r"(rm\s+-rf\s+/|mkfs|dd\s+if=)"

function execute_action(action::String, context::Dict)
    if occursin(FORBIDDEN, action)
        @warn "Cognitive firewall blocked dangerous command: $action"
        return Dict("reward" => -1.0, "success" => false, "stdout" => "", "stderr" => "Command blocked by cognitive firewall", "exitcode" => -1)
    end

    if action == "monitor"
        # For now, monitor is a no-op that returns the current context
        return Dict("reward" => 0.1, "success" => true, "stdout" => "System nominal.", "stderr" => "", "exitcode" => 0)
    elseif action == "alert"
        # Alert is a simulated action
        return Dict("reward" => 0.2, "success" => true, "stdout" => "Alert raised.", "stderr" => "", "exitcode" => 0)
    else
        # Any other action is treated as a shell command
        return execute_shell_command(action)
    end
end

function save_brain(brain::Brain, filepath::String="itheris.snapshot")
    try
        serialize(filepath, brain)
        @info "Brain state successfully saved to $filepath"
    catch e
        @error "Failed to save brain state" exception=e
    end
end

function load_brain(filepath::String="itheris.snapshot")::Union{Brain, Nothing}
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

function ask_jarvis(brain::Brain, user_input::String)
    # 1. Construct the System Prompt (The "Identity")
    system_msg = """
    You are ITHERIS, an advanced AI system controller.
    Your goal is to interpret user requests and generate valid Shell Commands.
    
    RULES:
    - If the user asks for information (weather, time), generate a command to fetch it (e.g., `curl wttr.in`, `date`).
    - If the user wants an action (update system), generate the command (e.g., `sudo apt update`).
    - If the request is dangerous (delete root), REFUSE with "echo 'Safe mode prevented action'".
    - Return ONLY the shell command, no markdown, no explanation.
    """

    # 2. Call the LLM
    try
        msg = aigenerate(system_msg; model=MODEL, http_kwargs=(; readtimeout=30))
        # Refine with user input
        response = aigenerate("$system_msg\nUser: $user_input\nCommand:"; model=MODEL)
        return strip(response.content)
    catch e
        @error "LLM Failure" exception=e
        return "echo 'Neural Link Severed'"
    end
end

function speak(text::String)
    return # Added to prevent ALSA/Piper errors on headless server
    # Remove special chars that might break the shell
    clean_text = replace(text, r"['`]" => "")
    
    # Run Piper (adjust path to your binary)
    # echo "text" | ./piper --model en_US-ryan-medium --output_file /dev/stdout | aplay
    try
        cmd = pipeline(`echo "$clean_text"`, `piper --model en_US-lessac-medium --output-raw`, `aplay -r 22050 -f S16_LE -t raw -`)
        run(cmd)
    catch e
        @warn "Could not execute TTS command. Ensure 'piper' and 'aplay' are installed and in your PATH." exception=e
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
            try
                speak("I have a new long term goal: $(goal.target)")
            catch
                @warn "TTS unavailable"
            end
        end
        # Prune low-priority long-term goals to maintain focus
        filter!(ltg -> ltg.priority > 0.3f0, brain.memory.long_term_goals)
    end
end

function run_jarvis()
    println("\n" * "="^60)
    println("  ITHERIS v12 - HYBRID EXECUTIVE AGENT")
    println("="^60 * "\n")
    println("\n\033[1;31mSECURITY WARNING: This agent can execute arbitrary shell commands.")
    println("Only run commands from trusted sources. You are responsible for any actions taken.\033[0m\n")

    brain = load_brain()
    if brain === nothing
        brain = initialize_brain()
    end
    brain.mode = :llm_exec # Set mode for Jarvis operation
    
    cycle = brain.cycle_count # Resume cycle count from loaded brain

    try
        while true
            print("\nITHERIS [Ready] > ")
            user_input = readline(stdin)

            if user_input == "exit" break end
            if isempty(user_input) continue end

            # Step 1: Procedural Memory "Reflex Arc"
            command_to_execute = ""
            if haskey(brain.memory.procedural, user_input)
                command_to_execute = brain.memory.procedural[user_input]
                println("BRAIN > Procedural Memory: `$(command_to_execute)`")
                try
                    speak("I know how to do that.")
                catch
                    @warn "TTS unavailable"
                end
            else
                # Step 2: Intent Recognition (LLM Cortex)
                command_to_execute = ask_jarvis(brain, user_input)
                println("BRAIN > Intent: \"$(user_input)\" -> Action: `$(command_to_execute)`")
                try
                    speak("Executing: " * user_input)
                catch
                    @warn "TTS unavailable"
                end
            end

            # Step 3: Goal Injection (Cognitive Core)
            inject_command!(brain, command_to_execute, 5)

            # Step 4: The Executive Loop (Full Cognitive Cycle)
            while !isempty(brain.memory.obsessions) && brain.memory.obsessions[1].is_user_command
                cycle += 1
                brain.cycle_count = cycle
                current_task = brain.memory.obsessions[1]

                @info "Cycle $cycle: Executing command: $(current_task.target)"

                # a. Perceive
                perception_vec = brain.belief_state
                perception_dict = Dict("raw_vector" => perception_vec)

                # b. Infer (Conditionally)
                thought = Dict{String, Any}()
                if brain.mode == :vector
                    thought = infer(brain, perception_dict)
                else
                    # In LLM mode, create a placeholder thought for the learning system
                    thought = Dict(
                        "action" => current_task.target,
                        "action_idx" => -1, # Sentinel for LLM action
                        "value_estimate" => 0.5, # Assume neutral value
                        "confidence" => 0.9, # High confidence from LLM
                        "cycle" => brain.cycle_count
                    )
                end
                
                # c. Select & Execute Action
                action_to_perform = current_task.target
                println("  [ACTION]: Executing via unified executor -> `$(action_to_perform)`")
                outcome = execute_action(action_to_perform, perception_dict)

                # d. Learn
                reward = outcome["exitcode"] == 0 ? 1.0f0 : -1.0f0
                next_perception_vec = encode_shell_result(outcome)
                
                learn_from_experience!(brain, perception_dict, 
                                       Dict("raw_vector" => next_perception_vec), 
                                       thought, Dict{String, Any}("reward" => reward),
                                       user_input) # Pass original intent for procedural learning
                
                # e. Update & Report
                update_belief!(brain, next_perception_vec)
                evaluate_obsessions!(brain)
                
                if reward > 0
                    println("  [RESULT]: Success.")
                    try
                        speak("Task successful.")
                    catch
                        @warn "TTS unavailable"
                    end
                    current_task.horizon = 0
                else
                    println("  [RESULT]: Failure (Code $(outcome["exitcode"])). stderr: $(get(outcome, "stderr", "N/A"))")
                    try
                        speak("Task failed. I will adapt.")
                    catch
                        @warn "TTS unavailable"
                    end
                end

                if !isempty(outcome["stdout"])
                    println("OUTPUT > " * outcome["stdout"])
                    summary = aigenerate("Summarize this in 1 sentence: $(outcome["stdout"])"; model=MODEL)
                    try
                        speak(summary.content)
                    catch
                        @warn "TTS unavailable"
                    end
                end

                # Step 5: Autonomous Consolidation (Dreaming & Reflection)
                if brain.cycle_count % 20 == 0
                    println("\n--- Entering REM Sleep (Dreaming) ---")
                    try
                        speak("Entering REM sleep to consolidate memory.")
                    catch
                        @warn "TTS unavailable"
                    end
                    dream_error = dream!(brain)
                    
                    if dream_error > 1.0f0
                        @warn "High world model error ($(round(dream_error, digits=3))). Forcing recalibration."
                        try
                            speak("My understanding of the world is inconsistent. Recalibrating now.")
                        catch
                            @warn "TTS unavailable"
                        end
                        brain.policy_temperature = min(brain.policy_temperature * 1.5f0, 3.0f0) 
                        dream!(brain)
                    else
                        brain.policy_temperature = max(brain.policy_temperature * 0.95f0, MIN_TEMP)
                    end

                    insights = reflect(brain)
                    promote_to_long_term_goals!(brain)
                    promote_to_procedural!(brain) # Learn from recent experiences

                    println("\n" * "="^60)
                    println("Reflection (Cycle $cycle)")
                    println("="^60)
                    println("Avg Reward:$(round(Float64(get(insights, "avg_reward", 0.0)), digits=3))")
                    println("Avg Confidence: $(round(Float64(get(insights, "avg_confidence", 0.0)), digits=3))")
                    println("World Model Error:$(round(Float64(brain.world_model_error), digits=4))")
                    println("Policy Temperature: $(round(brain.policy_temperature, digits=3))")
                    println("Drives: $(brain.memory.drives)")
                    if !isempty(brain.memory.long_term_goals)
                        println("Long-Term Goals:")
                        for goal in brain.memory.long_term_goals
                            println("  - $(goal.target) (Priority: $(round(goal.priority, digits=2)))")
                        end
                    end
                    println("="^60 * "\n")
                end
            end
        end
    catch e
        @error "Core Loop Error" exception=e
    finally
        save_brain(brain)
        println("\nBrain shutdown complete.")
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    run_jarvis()
end
