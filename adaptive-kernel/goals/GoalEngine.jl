# Goal Engine Module - Helper functions for autonomous goal management
# Types are defined in ITHERISCore for seamless integration

module GoalEngine

using UUIDs, Dates

export Goal, GoalQueue, PressureSignal, WorldPressures,
       observe_world!, generate_goals!, schedule_goals!, select_goal!,
       add_pressure!, clear_pressures!, complete_goal!

# These types are re-exported for convenience - actual definitions in ITHERISCore
# Goal, GoalQueue, PressureSignal, WorldPressures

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

    if cpu > 0.9
        add_pressure!(pressures, :high_cpu, Float32(cpu))
    end

    if mem > 0.8
        add_pressure!(pressures, :memory_pressure, Float32(mem))
    end

    if disk > 0.7
        add_pressure!(pressures, :disk_io, Float32(disk))
    end

    if !isempty(threats)
        add_pressure!(pressures, :threats_detected, Float32(length(threats)) / 10.0f0)
    end

    return pressures
end

function generate_goals!(goal_queue::GoalQueue, pressures::WorldPressures, cycle_count::Int, drive_weights::Dict{String, Float32})
    curiosity_weight = get(drive_weights, "curiosity", 1.0f0)
    control_weight = get(drive_weights, "control", 1.0f0)
    stability_weight = get(drive_weights, "stability", 1.0f0)

    for p in pressures.signals
        magnitude = p.magnitude

        if p.type == :high_cpu
            push!(goal_queue.active, Goal(
                "Reduce CPU load",
                0.9f0 * control_weight,
                cycle_count + 100,
                0.8f0 * magnitude,
                0.7f0 * stability_weight
            ))
        elseif p.type == :memory_pressure
            push!(goal_queue.active, Goal(
                "Reduce Memory Usage",
                0.85f0 * control_weight,
                cycle_count + 150,
                0.75f0 * magnitude,
                0.65f0 * stability_weight
            ))
        elseif p.type == :disk_io
            push!(goal_queue.active, Goal(
                "Optimize disk I/O",
                0.7f0 * control_weight,
                cycle_count + 80,
                0.6f0 * magnitude,
                0.55f0 * stability_weight
            ))
        elseif p.type == :threats_detected
            push!(goal_queue.active, Goal(
                "Investigate threats",
                0.95f0 * curiosity_weight,
                cycle_count + 200,
                0.9f0 * magnitude,
                0.8f0 * curiosity_weight
            ))
        end
    end
end

function schedule_goals!(goal_queue::GoalQueue)
    sort!(goal_queue.active, by = g -> (
        g.priority * g.reward_estimate * g.confidence
    ), rev = true)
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

end # module GoalEngine