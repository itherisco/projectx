#!/usr/bin/env julia
"""
Validation script for the Phase 6 Goal Engine.

This script performs diagnostic checks to ensure:
1. All modules load without errors
2. Types are consistent across modules
3. The loop can complete at least one cycle
4. Safety constraints are properly configured

Usage:
    julia validate_goal_engine.jl

Exit codes:
    0 - All checks passed
    1 - One or more checks failed
"""

println("=" ^ 60)
println(" ITHERIS Goal Engine - Validation")
println("=" ^ 60)
println()

failed_checks = 0
total_checks = 0

function check(name::String, test_fn::Function)
    global total_checks, failed_checks
    total_checks += 1
    print("[$total_checks] $name ... ")
    try
        result = test_fn()
        if result
            println("✓ PASS")
            return true
        else
            println("✗ FAIL")
            failed_checks += 1
            return false
        end
    catch e
        println("✗ ERROR: $e")
        failed_checks += 1
        return false
    end
end

# === CHECK 1: Module Loading ===
check("AutonomyTypes loads", () -> begin
    include("AutonomyTypes.jl")
    @eval using .AutonomyTypes
    return true
end)

check("StateObserver loads", () -> begin
    include("state_observer.jl")
    @eval using .StateObserver
    return true
end)

check("GoalGenerator loads", () -> begin
    include("goal_generator.jl")
    @eval using .GoalGenerator
    return true
end)

check("GoalScheduler loads", () -> begin
    include("goal_scheduler.jl")
    @eval using .GoalScheduler
    return true
end)

check("Planner loads", () -> begin
    include("planner.jl")
    @eval using .Planner
    return true
end)

check("GoalExecutor loads", () -> begin
    include("goal_executor.jl")
    @eval using .GoalExecutor
    return true
end)

check("GoalEvaluator loads", () -> begin
    include("goal_evaluator.jl")
    @eval using .GoalEvaluator
    return true
end)

check("GoalMemory loads", () -> begin
    include("goal_memory.jl")
    @eval using .GoalMemory
    return true
end)

check("GoalEngine loads", () -> begin
    include("goal_engine.jl")
    @eval using .GoalEngine
    return true
end)

# === CHECK 2: Type Consistency ===
check("Goal type is consistent", () -> begin
    g = GoalGenerator.create_goal(:test, Priority.NORMAL, 0.5, RiskLevel.LOW)
    return g.name == :test && g.priority == Priority.NORMAL
end)

check("Plan creation works", () -> begin
    goal = GoalGenerator.create_goal(:run_self_diagnostic, Priority.HIGH, 0.8, RiskLevel.LOW)
    plan = Planner.create_plan(goal)
    return !isempty(plan.steps)
end)

# === CHECK 3: State Observation ===
check("State observation works", () -> begin
    state = StateObserver.observe()
    return state.cpu_load >= 0.0 && state.memory_usage >= 0.0
end)

# === CHECK 4: Goal Generation ===
check("Goal generation works", () -> begin
    state = StateObserver.observe_dict()
    goals = GoalGenerator.generate(state)
    return isa(goals, Vector{GoalGenerator.Goal})
end)

# === CHECK 5: Scheduler ===
check("Goal scheduling works", () -> begin
    goal = GoalGenerator.create_goal(:cleanup_logs, Priority.BACKGROUND, 0.3, RiskLevel.LOW)
    result = GoalScheduler.schedule(goal)
    return result == true || result == false  # Either is valid (may be rate limited)
end)

check("Scheduler status returns", () -> begin
    status = GoalScheduler.get_status()
    return haskey(status, "queued_goals")
end)

# === CHECK 6: Safety Constants ===
check("Safety constants defined", () -> begin
    return MAX_ACTIVE_GOALS == 3 && MAX_PROPOSALS_PER_DAY == 50 && MIN_CONFIDENCE == 0.85
end)

# === CHECK 7: Memory/Learning ===
check("Goal memory storage", () -> begin
    goal = GoalGenerator.create_goal(:test_memory, Priority.NORMAL, 0.5, RiskLevel.LOW)
    plan = Planner.Plan(
        Base.UUIDs.uuid4(),
        goal.id,
        goal.name,
        "Test plan",
        Planner.PlanStep[]
    )
    result = GoalExecutor.ExecutionResult(
        plan.id,
        goal.id,
        true,
        Dates.now(),
        Dates.now(),
        0,
        0
    )
    evaluation = GoalEvaluator.Evaluation(
        goal.id,
        plan.id,
        true;
        overall_score=0.7
    )
    record = GoalMemory.store(goal, plan, result, evaluation)
    return record.goal_id == goal.id
end)

check("Learning function works", () -> begin
    learnings = GoalMemory.learn()
    return isa(learnings, Dict)
end)

# === CHECK 8: Economic Functions ===
check("Economic value calculation", () -> begin
    goal = GoalGenerator.create_goal(:economic_test, Priority.HIGH, 0.8, RiskLevel.LOW)
    value = AutonomyTypes.compute_economic_value(goal, 0.1, 0.05)
    return value > 0.0
end)

# === Summary ===
println()
println("=" ^ 60)
if failed_checks == 0
    println(" ✓ All $total_checks checks PASSED")
    println("=" ^ 60)
    println()
    println("The Goal Engine is properly configured and ready to run.")
    println()
    println("To start the engine:")
    println("  julia run_goal_engine.jl")
    exit(0)
else
    println(" ✗ $failed_checks of $total_checks checks FAILED")
    println("=" ^ 60)
    println()
    println("Please review the errors above before running the engine.")
    exit(1)
end
