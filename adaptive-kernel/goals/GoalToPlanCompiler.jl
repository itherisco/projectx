# Goal-to-Plan Compiler - Transforms goals into executable capability sequences

module GoalToPlanCompiler

using UUIDs, Dates, Statistics

export GoalPlan, PlanStep, compile_goal!, execute_plan_step!, mark_plan_completed!,
       CapabilityGraph, build_system_capability_graph, get_capabilities_for_goal

# PlanStep represents a single action in an executable plan
struct PlanStep
    capability_id::String
    parameters::Dict{String, Any}
    expected_outcome::String
    order::Int
end

PlanStep(capability_id::String, params::Dict{String, Any}, outcome::String, order::Int) =
    PlanStep(capability_id, params, outcome, order)

# GoalPlan is a compiled sequence of capabilities
mutable struct GoalPlan
    goal_description::String
    goal_id::String
    steps::Vector{PlanStep}
    executed_steps::Vector{Int}
    completed::Bool
    success::Union{Bool, Nothing}
    start_time::Union{Float64, Nothing}
    end_time::Union{Float64, Nothing}
    total_reward::Float32
end

GoalPlan(goal::String, goal_id::String) = GoalPlan(goal, goal_id, PlanStep[], Int[], false, nothing, nothing, nothing, 0.0f0)

# CapabilityGraph maps goal types to available capabilities
mutable struct CapabilityGraph
    nodes::Dict{String, Vector{Tuple{String, String, String}}}  # goal -> [(capability, param, outcome)]
end

CapabilityGraph() = CapabilityGraph(Dict{String, Vector{Tuple{String, String, String}}}())

function build_system_capability_graph()
    graph = CapabilityGraph()

    graph.nodes["Reduce CPU load"] = [
        ("observe_cpu", "cpu_metrics", "monitor_cpu"),
        ("garbage_collect", "free_memory", "run_gc"),
        ("list_processes", "process_list", "identify_heavy")
    ]
    graph.nodes["Reduce Memory Usage"] = [
        ("observe_memory", "memory_metrics", "check_memory"),
        ("garbage_collect", "free_memory", "run_gc"),
        ("list_processes", "process_list", "identify_leak")
    ]
    graph.nodes["Optimize disk I/O"] = [
        ("observe_filesystem", "disk_stats", "check_disk"),
        ("optimize_disk", "optimized", "cleanup_disk")
    ]
    graph.nodes["Investigate threats"] = [
        ("list_processes", "process_list", "scan_processes"),
        ("observe_cpu", "cpu_metrics", "check_anomalies"),
        ("observe_network", "network_stats", "scan_network")
    ]

    return graph
end

function get_capabilities_for_goal(graph::CapabilityGraph, goal_description::String)
    return get(graph.nodes, goal_description, PlanStep[])
end

# compile_goal! - Takes a Goal (from GoalEngine) and compiles it to a GoalPlan
# This is the bridge between the Goal Engine and Execution
function compile_goal!(goal::T, graph::CapabilityGraph = build_system_capability_graph()) where T
    goal_id = goal.id
    goal_desc = goal.description

    plan = GoalPlan(goal_desc, goal_id)

    # Map goal to capability sequence
    capability_mapping = Dict{String, Vector{Tuple{String, String, String}}}()

    capability_mapping["Reduce CPU load"] = [
        ("observe_cpu", "cpu_metrics", "monitor_cpu"),
        ("garbage_collect", "free_memory", "run_gc"),
        ("list_processes", "process_list", "identify_heavy")
    ]

    capability_mapping["Reduce Memory Usage"] = [
        ("observe_memory", "memory_metrics", "check_memory"),
        ("garbage_collect", "free_memory", "run_gc"),
        ("list_processes", "process_list", "identify_leak")
    ]

    capability_mapping["Optimize disk I/O"] = [
        ("observe_filesystem", "disk_stats", "check_disk"),
        ("optimize_disk", "optimized", "cleanup_disk")
    ]

    capability_mapping["Investigate threats"] = [
        ("list_processes", "process_list", "scan_processes"),
        ("observe_cpu", "cpu_metrics", "check_anomalies"),
        ("observe_network", "network_stats", "scan_network")
    ]

    steps_data = get(capability_mapping, goal_desc, [("observe_cpu", "default", "default_action")])

    for (i, (cap_id, param_key, outcome)) in enumerate(steps_data)
        push!(plan.steps, PlanStep(
            cap_id,
            Dict{String, Any}("goal_id" => goal_id, "param_key" => param_key),
            outcome,
            i
        ))
        plan.total_reward += 0.1f0
    end

    plan.total_reward = min(goal.reward_estimate, plan.total_reward)

    return plan
end

function execute_plan_step!(plan::GoalPlan, step_index::Int, executor_fn::Function)
    step_index > length(plan.steps) && return false

    step = plan.steps[step_index]
    try
        result = executor_fn(step.capability_id, step.parameters)
        push!(plan.executed_steps, step_index)
        return result.success
    catch e
        @error "Plan step execution failed" step=step_index capability=step.capability_id error=e
        return false
    end
end

function mark_plan_completed!(plan::GoalPlan, success::Bool)
    plan.completed = true
    plan.success = success
    plan.end_time = time()
end

end # module GoalToPlanCompiler