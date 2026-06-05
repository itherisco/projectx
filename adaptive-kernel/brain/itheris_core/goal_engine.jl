# goal_engine.jl
# Goal Engine - Zero-Allocation Autonomous System
# All phases in one file to avoid module boundary issues
#
# Architecture:
#   Observe → Generate Goals → Schedule Goals → Create Plan → Execute →
#   Observe Outcome → Evaluate → Learn → Update Memory → Repeat

module GoalEngine

using Dates

export StateObservation, MetaGoal, GoalPlan, PlanTemplate
export GoalGeneratorBuffer, GoalScheduler, PlannerWorkspace
export GoalEngineWorkspace, create_goal_engine_workspace, autonomous_cycle!
export compute_prediction_error, compute_reward

# ============================================================================
# Phase 1-2: State Observation + Goal Generation (Zero-Allocation)
# ============================================================================

struct StateObservation
    timestamp::DateTime
    cpu_load::Float32
    memory_usage::Float32
    threat_score::Float32
    boredom::Float32
    curiosity::Float32
    prediction_error::Float32
end

StateObservation(system_metrics::Dict{String,Any}) = StateObservation(
    now(),
    Float32(get(system_metrics, "cpu_load", 0.0f0)),
    Float32(get(system_metrics, "memory_usage", 0.0f0)),
    Float32(get(system_metrics, "threat_score", 0.0f0)),
    Float32(get(system_metrics, "boredom", 0.0f0)),
    Float32(get(system_metrics, "curiosity", 0.5f0)),
    Float32(get(system_metrics, "prediction_error", 0.0f0))
)

# Pre-allocated mutable goal (updated in-place)
mutable struct MetaGoal
    name::String
    priority::Float32
    horizon::Int
    confidence::Float32
    is_active::Bool
end

MetaGoal(name, priority, horizon, confidence) = 
    MetaGoal(name, priority, horizon, confidence, false)

mutable struct GoalGeneratorBuffer
    pool::Vector{MetaGoal}
    active_count::Int
end

function create_goal_generator_buffer()
    pool = [
        MetaGoal("Resolve Anomaly", 0.0f0, 0, 0.0f0, false),
        MetaGoal("Security Investigation", 0.0f0, 0, 0.0f0, false),
        MetaGoal("Explore Novel State", 0.0f0, 0, 0.0f0, false),
        MetaGoal("Seek Novel Information", 0.0f0, 0, 0.0f0, false),
        MetaGoal("Investigate Resource Usage", 0.0f0, 0, 0.0f0, false)
    ]
    return GoalGeneratorBuffer(pool, 0)
end

function generate_goals!(buf::GoalGeneratorBuffer, obs::StateObservation)
    buf.active_count = 0
    
    @inbounds for goal in buf.pool
        goal.is_active = false
    end

    if obs.prediction_error > 0.30f0
        buf.active_count += 1
        g = buf.pool[1]
        g.priority = 0.95f0
        g.horizon = 100
        g.confidence = 0.90f0
        g.is_active = true
    end

    if obs.threat_score > 0.50f0
        buf.active_count += 1
        g = buf.pool[2]
        g.priority = 1.00f0
        g.horizon = 50
        g.confidence = 0.95f0
        g.is_active = true
    end

    if obs.curiosity > 0.70f0
        buf.active_count += 1
        g = buf.pool[3]
        g.priority = 0.60f0
        g.horizon = 200
        g.confidence = 0.75f0
        g.is_active = true
    end

    if obs.cpu_load > 0.80f0
        buf.active_count += 1
        g = buf.pool[5]
        g.priority = 0.85f0
        g.horizon = 80
        g.confidence = 0.88f0
        g.is_active = true
    end

    if obs.boredom > 0.60f0
        buf.active_count += 1
        g = buf.pool[4]
        g.priority = 0.55f0
        g.horizon = 150
        g.confidence = 0.70f0
        g.is_active = true
    end

    buf
end

# ============================================================================
# Phase 3: Goal Scheduler (Zero-Allocation Insertion Sort)
# ============================================================================

mutable struct GoalScheduler
    ranked_indices::Vector{Int}
    scores::Vector{Float32}
end

function create_goal_scheduler(max_goals::Int = 5)
    return GoalScheduler(zeros(Int, max_goals), zeros(Float32, max_goals))
end

function schedule_goals!(scheduler::GoalScheduler, pool::Vector{MetaGoal})
    max_len = length(pool)
    
    @inbounds for i in 1:max_len
        g = pool[i]
        if g.is_active
            scheduler.scores[i] = goal_score(g)
        else
            scheduler.scores[i] = -1.0f0
        end
        scheduler.ranked_indices[i] = i
    end

    # In-place insertion sort (descending)
    @inbounds for i in 2:max_len
        key_idx = scheduler.ranked_indices[i]
        key_score = scheduler.scores[key_idx]
        j = i - 1
        while j >= 1 && scheduler.scores[scheduler.ranked_indices[j]] < key_score
            scheduler.ranked_indices[j + 1] = scheduler.ranked_indices[j]
            j -= 1
        end
        scheduler.ranked_indices[j + 1] = key_idx
    end

    scheduler
end

goal_score(goal::MetaGoal)::Float32 = 
    goal.priority * goal.confidence * (1.0f0 / max(Float32(goal.horizon), 1.0f0))

get_top_goal(scheduler::GoalScheduler, pool::Vector{MetaGoal})::Union{MetaGoal,Nothing} = 
    pool[scheduler.ranked_indices[1]].is_active ? pool[scheduler.ranked_indices[1]] : nothing

get_top_goal_index(scheduler::GoalScheduler)::Int = scheduler.ranked_indices[1]

# ============================================================================
# Phase 5: Planner (Static Templates + Parameter Binding)
# ============================================================================

const TEMPLATES = Dict{String, Vector{String}}(
    "Resolve Anomaly" => ["investigate_anomaly", "analyze_pattern", "propose_fix", "verify_fix"],
    "Security Investigation" => ["collect_metrics", "compare_baseline", "calculate_risk", "report"],
    "Explore Novel State" => ["query_memory", "find_unseen", "explore_area", "integrate_findings"],
    "Investigate Resource Usage" => ["monitor_system", "identify_bottleneck", "optimize_resource", "report_improvement"],
    "Seek Novel Information" => ["scan_environment", "retrieve_knowledge", "synthesize", "store_learning"]
)

struct PlanTemplate
    goal_name::String
    actions::Vector{String}
end

mutable struct GoalPlan
    template::PlanTemplate
    current_step::Int
    executed::Vector{String}
    parameters::Dict{String, Any}
end

GoalPlan(template::PlanTemplate) = GoalPlan(template, 0, String[], Dict{String,Any}())

mutable struct PlannerWorkspace
    plan_pool::Vector{GoalPlan}
    active_context::Dict{String, Any}
end

function create_planner_workspace(max_plans::Int = 1)
    return PlannerWorkspace([GoalPlan(PlanTemplate("", String[])) for _ in 1:max_plans], Dict{String, Any}())
end

get_plan_template(goal_name::String)::PlanTemplate = 
    PlanTemplate(goal_name, get(TEMPLATES, goal_name, ["analyze", "plan", "execute", "verify"]))

function bind_parameters!(plan::GoalPlan, context::Dict{String,Any})
    plan.parameters = context
    plan
end

function get_next_action(plan::GoalPlan)::Union{String,Nothing}
    plan.current_step >= length(plan.template.actions) && return nothing
    plan.current_step += 1
    action = plan.template.actions[plan.current_step]
    push!(plan.executed, action)
    return action
end

is_complete(plan::GoalPlan)::Bool = plan.current_step >= length(plan.template.actions)

# ============================================================================
# Phase 7: Reality Feedback (Zero-Allocation)
# ============================================================================

compute_prediction_error(expected::Float32, observed::Float32)::Float32 = abs(expected - observed)
compute_reward(prediction_error::Float32)::Float32 = Float32(1.0f0 - min(prediction_error, 1.0f0))

# ============================================================================
# Workspace and Master Loop
# ============================================================================

mutable struct GoalEngineWorkspace
    generator::GoalGeneratorBuffer
    scheduler::GoalScheduler
    planner::PlannerWorkspace
    active_goal_index::Int
end

create_goal_engine_workspace() = GoalEngineWorkspace(
    create_goal_generator_buffer(), create_goal_scheduler(), create_planner_workspace(), 0
)

function autonomous_cycle!(brain, workspace::GoalEngineWorkspace, system_state::Dict{String,Any})
    obs = StateObservation(system_state)
    generate_goals!(workspace.generator, obs)
    schedule_goals!(workspace.scheduler, workspace.generator.pool)
    
    top_goal = get_top_goal(workspace.scheduler, workspace.generator.pool)
    top_goal === nothing && return nothing
    
    workspace.active_goal_index = get_top_goal_index(workspace.scheduler)
    
    plan = workspace.planner.plan_pool[1]
    plan.template = get_plan_template(top_goal.name)
    plan.current_step = 0
    bind_parameters!(plan, system_state)
    
    action = get_next_action(plan)
    action === nothing && return nothing
    
    expected = Float32(plan.current_step) / Float32(length(plan.template.actions))
    observed = Float32(0.5)
    reward = compute_reward(compute_prediction_error(expected, observed))
    
    brain.memory.drives["curiosity"] = clamp(
        brain.memory.drives["curiosity"] + 0.1f0 * reward, 0f0, 1f0)
    
    Dict{String,Any}("goal" => top_goal.name, "action" => action, "reward" => reward)
end

end # module GoalEngine