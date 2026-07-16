"""
# Autonomous Goal Engine - Phase 6 Implementation

Central orchestrator that transforms ITHERIS from a passive assistant
into a self-directed autonomous system.

Core Loop (100Hz):
    OBSERVE → GENERATE → SCHEDULE → SELECT → PLAN → EXECUTE → EVALUATE → LEARN
"""

using Dates
using UUIDs

# Import AutonomyTypes - loaded before in parent scope
# All types come from Main.AutonomyTypes

# Engine state
mutable struct EngineRuntimeState
    running::Bool
    cycle_count::Int
    active_goals::Vector{Goal}
    start_time::DateTime

    EngineRuntimeState() = new(false, 0, Goal[], now())
end

const _runtime_state = EngineRuntimeState()

function start()
    println("=" ^ 60)
    println("🚀 ITHERIS Autonomous Goal Engine: Starting")
    println("=" ^ 60)

    _runtime_state.running = true
    _runtime_state.start_time = now()

    println("[GoalEngine] Max active goals: $MAX_ACTIVE_GOALS")
    println("[GoalEngine] Daily proposal limit: $MAX_PROPOSALS_PER_DAY")

    try
        run_orchestration_loop!()
    catch e
        println("[GoalEngine] Error in main loop: $e")
    finally
        _runtime_state.running = false
    end
end

function stop()
    _runtime_state.running = false
end

function get_status()::Dict{String, Any}
    return Dict(
        "running" => _runtime_state.running,
        "cycle_count" => _runtime_state.cycle_count,
        "active_goals" => length(_runtime_state.active_goals)
    )
end

function run_cycle()::Bool
    _runtime_state.cycle_count += 1

    state = observe()
    new_goals = generate(Dict("uptime" => time(), "cpu_load" => state.cpu_load,
        "memory_usage" => state.memory_usage, "kernel_stats" => state.kernel_stats))

    if GoalExecutor.is_busy()
        return false
    end

    goal = next_goal()
    if goal === nothing
        return false
    end

    push!(_runtime_state.active_goals, goal)
    plan = create_plan(goal)

    if isempty(plan.steps)
        GoalScheduler.fail(goal.id, "No plan available")
        filter!(g -> g.id != goal.id, _runtime_state.active_goals)
        return false
    end

    state_before = Dict("cpu_load" => state.cpu_load, "memory_usage" => state.memory_usage)
    result = execute(plan, nothing)
    state_after = Dict("cpu_load" => state.cpu_load, "memory_usage" => state.memory_usage)

    evaluation = evaluate(goal, plan, result, state_before, state_after)
    GoalMemory.store(goal, plan, result, evaluation)

    if result.success
        GoalScheduler.complete(goal.id)
    else
        GoalScheduler.fail(goal.id, "Execution failed")
    end

    filter!(g -> g.id != goal.id, _runtime_state.active_goals)
    return true
end

function run_orchestration_loop!()
    while _runtime_state.running
        try
            run_cycle()
        catch e
            println("[GoalEngine] Error: $e")
        end
        sleep(0.01)
    end
end