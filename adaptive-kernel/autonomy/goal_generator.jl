"""
# Goal Generator Module

Automatically generates goals from system observations.

Goals are derived from:
- System health
- Maintenance requirements
- Memory management
- User context
- Optimization opportunities

Example goals:
- run_self_diagnostic
- optimize_runtime
- compress_memory
- index_new_knowledge
- update_embeddings
- verify_security
- cleanup_logs

Each goal includes metadata from AutonomyTypes.
"""

module GoalGenerator

using Dates
using UUIDs

# Import shared types
include("AutonomyTypes.jl")
using .AutonomyTypes: Goal, Priority, RiskLevel, GoalStatus
using .AutonomyTypes: Plan, PlanStep, ExecutionResult, Evaluation
using .AutonomyTypes: create_goal, priority_string, risk_string

export Goal, Priority, RiskLevel, GoalStatus
export priority_string, risk_string

# Goal templates for common autonomous tasks
# Use fully qualified names to avoid enum name collisions
const GOAL_TEMPLATES = Dict{Symbol, Dict}(
    :run_self_diagnostic => Dict(
        "priority" => Priority.NORMAL,
        "reward" => 0.8,
        "risk" => RiskLevel.LOW,
        "description" => "System health check"
    ),
    :optimize_runtime => Dict(
        "priority" => Priority.HIGH,
        "reward" => 0.9,
        "risk" => RiskLevel.LOW,
        "description" => "Runtime optimization"
    ),
    :compress_memory => Dict(
        "priority" => Priority.HIGH,
        "reward" => 0.7,
        "risk" => RiskLevel.LOW,
        "description" => "Memory compression"
    ),
    :cleanup_logs => Dict(
        "priority" => Priority.BACKGROUND,
        "reward" => 0.3,
        "risk" => RiskLevel.LOW,
        "description" => "Log cleanup"
    ),
    :verify_security => Dict(
        "priority" => Priority.CRITICAL,
        "reward" => 1.0,
        "risk" => RiskLevel.MEDIUM,
        "description" => "Security verification"
    ),
    :index_new_knowledge => Dict(
        "priority" => Priority.NORMAL,
        "reward" => 0.6,
        "risk" => RiskLevel.LOW,
        "description" => "Knowledge indexing"
    ),
    :update_embeddings => Dict(
        "priority" => Priority.NORMAL,
        "reward" => 0.5,
        "risk" => RiskLevel.LOW,
        "description" => "Embedding updates"
    ),
    :check_disk_space => Dict(
        "priority" => Priority.HIGH,
        "reward" => 0.4,
        "risk" => RiskLevel.LOW,
        "description" => "Disk space check"
    ),
    :backup_state => Dict(
        "priority" => Priority.HIGH,
        "reward" => 0.7,
        "risk" => RiskLevel.MEDIUM,
        "description" => "State backup"
    ),
    :explore_optimizations => Dict(
        "priority" => Priority.BACKGROUND,
        "reward" => 0.4,
        "risk" => RiskLevel.LOW,
        "description" => "Explore system optimizations"
    )
)

"""
Generate goals based on the current system state.
This is the core autonomous goal generation function.
"""
function generate(state::Dict{String, Any})::Vector{Goal}
    goals = Goal[]
    
    # Extract state parameters
    cpu_load = get(state, "cpu_load", 0.0)
    memory_usage = get(state, "memory_usage", 0.0)
    uptime = get(state, "uptime", 0)
    
    # Heuristic 1: High CPU -> optimize_runtime
    if cpu_load > 70.0
        push!(goals, _create_goal(:optimize_runtime, Dict(
            "trigger" => "high_cpu",
            "cpu_load" => cpu_load
        )))
    end
    
    # Heuristic 2: High memory -> compress_memory
    if memory_usage > 80.0
        push!(goals, _create_goal(:compress_memory, Dict(
            "trigger" => "high_memory",
            "memory_usage" => memory_usage
        )))
    end
    
    # Heuristic 3: Low free memory from kernel stats -> compress_memory
    kernel_stats = get(state, "kernel_stats", Dict{String, Any}())
    free_mem_gb = get(kernel_stats, "mem_free", 0.0)
    if free_mem_gb < 1.0
        push!(goals, _create_goal(:compress_memory, Dict(
            "trigger" => "low_free_memory",
            "free_mem_gb" => free_mem_gb
        )))
    end
    
    # Heuristic 4: Periodic health check (every 5 minutes of uptime)
    if uptime % 300 < 5
        push!(goals, _create_goal(:run_self_diagnostic, Dict(
            "trigger" => "periodic",
            "uptime" => uptime
        )))
    end
    
    # Heuristic 5: Periodic security check (every 30 minutes)
    if uptime % 1800 < 5
        push!(goals, _create_goal(:verify_security, Dict(
            "trigger" => "periodic",
            "uptime" => uptime
        )))
    end
    
    # Heuristic 6: Log cleanup (every 60 minutes)
    if uptime % 3600 < 5
        push!(goals, _create_goal(:cleanup_logs, Dict(
            "trigger" => "periodic",
            "uptime" => uptime
        )))
    end
    
    # Heuristic 7: Check disk space periodically
    if uptime % 600 < 5
        push!(goals, _create_goal(:check_disk_space, Dict(
            "trigger" => "periodic",
            "uptime" => uptime
        )))
    end
    
    # Heuristic 8: Knowledge indexing
    if uptime % 900 < 5
        push!(goals, _create_goal(:index_new_knowledge, Dict(
            "trigger" => "periodic",
            "uptime" => uptime
        )))
    end

    # Heuristic 9: Idle-time exploration (background optimization)
    # Generate exploration goals when system has been stable for a while
    cpu_load = get(state, "cpu_load", 0.0)
    if cpu_load < 30.0 && rand() < 0.05  # 5% chance when CPU is low
        push!(goals, _create_goal(:explore_optimizations, Dict(
            "trigger" => "idle_exploration",
            "cpu_load" => cpu_load
        )))
    end

    return goals
end

"""
Create a goal from a template with custom context.
"""
function _create_goal(name::Symbol, context::Dict{String, Any})::Goal
    template = get(GOAL_TEMPLATES, name, Dict(
        "priority" => Priority.NORMAL,
        "reward" => 0.5,
        "risk" => RiskLevel.LOW,
        "description" => string(name)
    ))

    description = get(template, "description", string(name))
    
    # Explicitly extract values to ensure correct types
    prio::Priority = template["priority"]
    risk::RiskLevel = template["risk"]
    reward::Float64 = template["reward"]

    return Goal(
        uuid4(),
        name,
        description,
        prio,
        reward,
        risk;
        context=context,
        created_by="state_based_heuristic"
    )
end

"""
Manually create a goal with explicit parameters.
"""
function create_goal(
    name::Symbol,
    priority::Priority,
    estimated_reward::Float64,
    risk_level::RiskLevel;
    description::String=string(name),
    context::Dict{String, Any}=Dict{String, Any}(),
    created_by::String="manual"
)::Goal
    return Goal(
        uuid4(),
        name,
        description,
        priority,
        estimated_reward,
        risk_level;
        context=context,
        created_by=created_by
    )
end

# Note: priority_string and risk_string are now imported from AutonomyTypes

end # module
