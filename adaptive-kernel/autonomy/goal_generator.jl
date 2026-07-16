"""
# Goal Generator Module

Automatically generates goals from system observations.
"""

using Dates
using UUIDs: uuid4

# Goal templates
const GOAL_TEMPLATES = Dict{Symbol, Dict{String, Any}}(
    :run_self_diagnostic => Dict{String, Any}("priority" => NORMAL, "reward" => 0.8, "risk" => LOW, "description" => "System health check"),
    :optimize_runtime => Dict{String, Any}("priority" => HIGH, "reward" => 0.9, "risk" => LOW, "description" => "Runtime optimization"),
    :compress_memory => Dict{String, Any}("priority" => HIGH, "reward" => 0.7, "risk" => LOW, "description" => "Memory compression"),
    :cleanup_logs => Dict{String, Any}("priority" => BACKGROUND, "reward" => 0.3, "risk" => LOW, "description" => "Log cleanup"),
    :verify_security => Dict{String, Any}("priority" => CRITICAL, "reward" => 1.0, "risk" => MEDIUM, "description" => "Security verification"),
    :index_new_knowledge => Dict{String, Any}("priority" => NORMAL, "reward" => 0.6, "risk" => LOW, "description" => "Knowledge indexing"),
    :check_disk_space => Dict{String, Any}("priority" => HIGH, "reward" => 0.4, "risk" => LOW, "description" => "Disk space check"),
    :backup_state => Dict{String, Any}("priority" => HIGH, "reward" => 0.7, "risk" => MEDIUM, "description" => "State backup"),
    :explore_optimizations => Dict{String, Any}("priority" => BACKGROUND, "reward" => 0.4, "risk" => LOW, "description" => "Explore system optimizations")
)

function generate(state::SystemState)::Vector{Goal}
    return generate(Dict("uptime" => state.uptime_seconds, "cpu_load" => state.cpu_load,
        "memory_usage" => state.memory_usage, "kernel_stats" => state.kernel_stats, "recent_events" => state.recent_events))
end

function generate(state::Dict{String, Any})::Vector{Goal}
    goals = Goal[]
    cpu_load = get(state, "cpu_load", 0.0)
    memory_usage = get(state, "memory_usage", 0.0)
    uptime = get(state, "uptime", 0)
    kernel_stats = get(state, "kernel_stats", Dict{String, Any}())
    free_mem_gb = get(kernel_stats, "mem_free", 0.0)
    
    if cpu_load > 70.0
        push!(goals, _create_goal(:optimize_runtime, Dict{String, Any}("trigger" => "high_cpu")))
    end
    if memory_usage > 80.0
        push!(goals, _create_goal(:compress_memory, Dict{String, Any}("trigger" => "high_memory")))
    end
    if free_mem_gb < 1.0
        push!(goals, _create_goal(:compress_memory, Dict{String, Any}("trigger" => "low_free_memory")))
    end
    if uptime % 300 < 5
        push!(goals, _create_goal(:run_self_diagnostic, Dict{String, Any}("trigger" => "periodic")))
    end
    if uptime % 1800 < 5
        push!(goals, _create_goal(:verify_security, Dict{String, Any}("trigger" => "periodic")))
    end
    if uptime % 3600 < 5
        push!(goals, _create_goal(:cleanup_logs, Dict{String, Any}("trigger" => "periodic")))
    end
    if uptime % 600 < 5
        push!(goals, _create_goal(:check_disk_space, Dict{String, Any}("trigger" => "periodic")))
    end
    if uptime % 900 < 5
        push!(goals, _create_goal(:index_new_knowledge, Dict{String, Any}("trigger" => "periodic")))
    end
    if cpu_load < 30.0 && rand() < 0.05
        push!(goals, _create_goal(:explore_optimizations, Dict{String, Any}("trigger" => "idle")))
    end
    return goals
end

function _create_goal(name::Symbol, context)::Goal
    template = get(GOAL_TEMPLATES, name, Dict{String, Any}("priority" => NORMAL, "reward" => 0.5, "risk" => LOW, "description" => string(name)))
    prio::Priority = template["priority"]
    risk::RiskLevel = template["risk"]
    reward::Float64 = template["reward"]
    return Goal(uuid4(), name, get(template, "description", string(name)), prio, reward, risk; context=context, created_by="state_based_heuristic")
end

function create_goal(name::Symbol, priority::Priority, estimated_reward::Float64, risk_level::RiskLevel;
        description::String=string(name), context::Dict{String, Any}=Dict{String, Any}())::Goal
    return Goal(uuid4(), name, description, priority, estimated_reward, risk_level; context=context)
end