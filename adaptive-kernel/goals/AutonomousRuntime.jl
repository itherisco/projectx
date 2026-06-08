# Autonomous Runtime - The main organism loop for ITHERIS
# Integrates Goal Engine, Reality Feedback, Planning, and Execution

module AutonomousRuntime

using UUIDs, Dates, Statistics

# Include ITHERISCore for brain operations
include(joinpath(@__DIR__, "..", "brain", "itheris_core", "itheris_core_v2.jl"))
import .ITHERISCore

export AutonomousBrain, run_autonomous_cycle!, run_autonomous_loop!,
       initialize_autonomous_brain, AutonomousCycleResult, AutonomousStats,
       run_autonomous_organism!

# AutonomousBrain holds the complete autonomous system state
# Note: Goal and GoalPlan types are expected to come from GoalEngine and GoalToPlanCompiler modules
mutable struct AutonomousBrain
    brain_core
    cycle_count::Int
    running::Bool
    start_time::Float64
    last_goal
    last_plan
    last_reward::Float32
    cycle_delay::Float64
end

AutonomousBrain(brain_core) = AutonomousBrain(
    brain_core, 0, false, time(), nothing, nothing, 0.0f0, 0.01
)

struct AutonomousCycleResult
    cycle::Int
    state::Dict{String, Any}
    goal
    plan
    thought
    reward::Float32
    reward_components::Dict{String, Float32}
end

struct AutonomousStats
    cycle_count::Int
    uptime_seconds::Float64
    active_goals::Int
    completed_goals::Int
    avg_reward::Float64
    drives::Dict{String, Float32}
    emotional_state::Dict{String, Float32}
end

function initialize_autonomous_brain(;input_size::Int=10, hidden_size::Int=64)
    brain_core = ITHERISCore.initialize_brain(input_size, hidden_size)
    # Initialize goal system components
    brain_core.goal_queue = GoalQueue()
    brain_core.pressures = WorldPressures()
    return AutonomousBrain(brain_core)
end

function run_autonomous_cycle!(autonomous_brain::AutonomousBrain)
    brain = autonomous_brain.brain_core
    cycle = autonomous_brain.cycle_count + 1
    autonomous_brain.cycle_count = cycle

    # PERCEPTION: Sample system state
    state = Dict{String, Any}(
        "cpu_load" => rand() * 0.5 + 0.3,
        "memory_usage" => rand() * 0.4 + 0.4,
        "disk_io" => rand() * 0.3,
        "network_latency" => rand() * 100,
        "threats" => cycle % 50 == 0 ? ["potential_threat_$(cycle)"] : String[],
        "cycle_count" => cycle
    )

    # PRESSURE OBSERVATION: Convert world state to pressure signals
    observe_world!(brain.pressures, state)

    # GOAL GENERATION: Create goals from pressures
    if !isempty(brain.pressures.signals)
        generate_goals!(brain.goal_queue, brain.pressures, cycle, brain.memory.self_mod.drive_weights)
        schedule_goals!(brain.goal_queue)
    end

    # GOAL SELECTION: Get the highest priority goal
    goal = select_goal!(brain.goal_queue)
    autonomous_brain.last_goal = goal

    # PLANNING: Compile goal to executable plan
    plan = goal !== nothing ? GoalToPlanCompiler.compile_goal!(goal) : nothing
    autonomous_brain.last_plan = plan

    # INFERENCE: Generate thought/action from current state
    thought = infer(brain, state)

    # REALITY FEEDBACK: Compute reward from prediction vs observation
    brain_state = Dict{String, Any}(
        "prediction" => thought.prediction,
        "observation" => encode_perception(state),
        "goal_target" => goal !== nothing ? goal.description : nothing,
        "drives" => brain.memory.drives,
        "cpu_load" => state["cpu_load"],
        "memory_usage" => state["memory_usage"]
    )

    reward_metrics = RealityFeedback.compute_reward(brain_state)
    reward = reward_metrics.total
    autonomous_brain.last_reward = reward

    # LEARNING: Update brain with experience
    learn!(brain, state, state, thought, reward, 0.0f0)

    # Self-modification check
    if cycle % 100 == 0
        evaluate_self_modification!(brain)
    end

    # Clear pressures for next cycle
    clear_pressures!(brain.pressures)

    return AutonomousCycleResult(
        cycle, state, goal, plan, thought, reward, reward_metrics.raw_metrics
    )
end

function run_autonomous_loop!(autonomous_brain::AutonomousBrain; max_cycles::Int=1000)
    autonomous_brain.running = true
    autonomous_brain.start_time = time()

    results = AutonomousCycleResult[]

    for i in 1:max_cycles
        if !autonomous_brain.running
            break
        end

        result = run_autonomous_cycle!(autonomous_brain)
        push!(results, result)

        if i % 100 == 0
            @info "Autonomous cycle $i" reward=result.reward goals=length(autonomous_brain.brain_core.goal_queue.active)
        end

        sleep(autonomous_brain.cycle_delay)
    end

    return results
end

function get_autonomous_stats(autonomous_brain::AutonomousBrain)
    brain = autonomous_brain.brain_core

    avg_reward = isempty(brain.memory.experiences) ? 0.0 :
        mean([e.reward for e in brain.memory.experiences[max(1, end-99):end]])

    return AutonomousStats(
        autonomous_brain.cycle_count,
        time() - autonomous_brain.start_time,
        length(brain.goal_queue.active),
        length(brain.goal_queue.completed),
        avg_reward,
        brain.memory.drives,
        brain.memory.emotional_state
    )
end

function run_autonomous_organism!(max_cycles::Int=100; autonomus_brain=nothing)
    brain = autonomus_brain !== nothing ? autonomus_brain : initialize_autonomous_brain()
    return run_autonomous_loop!(brain, max_cycles=max_cycles)
end

end # module AutonomousRuntime