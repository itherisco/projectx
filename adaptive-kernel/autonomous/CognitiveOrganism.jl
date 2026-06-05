# autonomous/CognitiveOrganism.jl - Complete Autonomous Intelligence Stack
# Integrates Goal Engine, Reality Feedback, Planning, and Execution into a unified organism

module CognitiveOrganism

using UUIDs, Dates, Statistics

# Export all core types and functions
export 
    # Goal Engine
    Goal, GoalQueue, PressureSignal, WorldPressures,
    observe_world!, generate_goals!, schedule_goals!, select_goal!,
    add_pressure!, clear_pressures!, complete_goal!, compile_goal_to_plan, CompiledPlan, PlanStep,
    
    # Reality Feedback
    evaluate_outcome, compute_reward, RewardComponents, RewardMetrics,
    
    # Autonomous Runtime
    AutonomousBrain, run_autonomous_cycle!, run_autonomous_loop!,
    initialize_autonomous_brain, AutonomousCycleResult, AutonomousStats,
    
    # Convenience: run full autonomous organism
    run_autonomous_organism!

# Internal: Module placeholders (loaded inline)
goal_engine_code = """
# Goal Engine Module (embedded)
mutable struct Goal
    id::String
    description::String
    priority::Float32
    deadline::Int
    confidence::Float32
    reward_estimate::Float32
    created_at::Int
    completed::Bool
end
Goal(description::String, priority::Float32, deadline::Int, confidence::Float32, reward_estimate::Float32) =
    Goal(string(uuid4()), description, priority, deadline, confidence, reward_estimate, 0, false)

mutable struct GoalQueue
    active::Vector{Goal}
    completed::Vector{Goal}
end
GoalQueue() = GoalQueue(Goal[], Goal[])

mutable struct PressureSignal
    type::Symbol
    magnitude::Float32
    timestamp::Int
end
PressureSignal(type::Symbol, magnitude::Float32) = PressureSignal(type, magnitude, 0)

mutable struct WorldPressures
    signals::Vector{PressureSignal}
end
WorldPressures() = WorldPressures(PressureSignal[])

function add_pressure!(pressures::WorldPressures, type::Symbol, magnitude::Float32)
    push!(pressures.signals, PressureSignal(type, magnitude, 0))
end

function clear_pressures!(pressures::WorldPressures)
    empty!(pressures.signals)
end

function observe_world!(pressures::WorldPressures, state::Dict{String, Any})
    cpu = get(state, "cpu_load", 0.5)
    mem = get(state, "memory_usage", 0.5)
    disk = get(state, "disk_io", 0.3)
    threats = get(state, "threats", [])
    if cpu > 0.9; add_pressure!(pressures, :high_cpu, Float32(cpu)); end
    if mem > 0.8; add_pressure!(pressures, :memory_pressure, Float32(mem)); end
    if disk > 0.7; add_pressure!(pressures, :disk_io, Float32(disk)); end
    if !isempty(threats); add_pressure!(pressures, :threats_detected, Float32(length(threats)) / 10.0f0); end
    return pressures
end

function generate_goals!(goal_queue::GoalQueue, pressures::WorldPressures, cycle_count::Int, drive_weights::Dict{String, Float32})
    control_w = get(drive_weights, "control", 1.0f0)
    for p in pressures.signals
        magnitude = p.magnitude
        if p.type == :high_cpu
            push!(goal_queue.active, Goal("Reduce CPU load", 0.9f0 * control_w, cycle_count + 100, 0.8f0, 0.7f0))
        elseif p.type == :memory_pressure
            push!(goal_queue.active, Goal("Reduce Memory Usage", 0.85f0 * control_w, cycle_count + 150, 0.75f0, 0.65f0))
        elseif p.type == :disk_io
            push!(goal_queue.active, Goal("Optimize disk I/O", 0.7f0 * control_w, cycle_count + 80, 0.6f0, 0.55f0))
        elseif p.type == :threats_detected
            curiosity_w = get(drive_weights, "curiosity", 1.0f0)
            push!(goal_queue.active, Goal("Investigate threats", 0.95f0 * curiosity_w, cycle_count + 200, 0.9f0, 0.8f0))
        end
    end
end

function schedule_goals!(goal_queue::GoalQueue)
    sort!(goal_queue.active, by = g -> (g.priority * g.reward_estimate * g.confidence), rev = true)
end

function select_goal!(goal_queue::GoalQueue)
    isempty(goal_queue.active) && return nothing
    return first(goal_queue.active)
end

function complete_goal!(goal_queue::GoalQueue, goal_id::String)
    idx = findfirst(g -> g.id == goal_id, goal_queue.active)
    if idx !== nothing
        goal = splice!(goal_queue.active, idx)
        goal.completed = true
        push!(goal_queue.completed, goal)
    end
end
"""

# This file exists to provide a unified entry point into the autonomous organism
# The actual modules are loaded separately for modularity

end # module CognitiveOrganism