#!/usr/bin/env julia
# Simple module loading test

println("Step 1: Loading AutonomyTypes...")
include("AutonomyTypes.jl")
using .AutonomyTypes
println("  ✓ AutonomyTypes loaded")

println("Step 2: Loading StateObserver...")
include("state_observer.jl")
using .StateObserver
println("  ✓ StateObserver loaded")

println("Step 3: Testing StateObserver.observe()...")
state = observe()
println("  ✓ observe() returned: CPU=$(state.cpu_load)%, Mem=$(state.memory_usage)%")

println("Step 4: Loading GoalGenerator...")
include("goal_generator.jl")
using .GoalGenerator
println("  ✓ GoalGenerator loaded")

println("Step 5: Testing GoalGenerator.generate()...")
state_dict = StateObserver.observe_dict()
goals = GoalGenerator.generate(state_dict)
println("  ✓ Generated $(length(goals)) goals")

println("Step 6: Loading GoalScheduler...")
include("goal_scheduler.jl")
using .GoalScheduler
println("  ✓ GoalScheduler loaded")

println("Step 7: Testing GoalScheduler.schedule()...")
if length(goals) > 0
    result = GoalScheduler.schedule(goals[1])
    println("  ✓ Scheduled goal: $result")
else
    # Create a test goal
    test_goal = GoalGenerator.create_goal(:test, Priority.NORMAL, 0.5, RiskLevel.LOW)
    result = GoalScheduler.schedule(test_goal)
    println("  ✓ Scheduled test goal: $result")
end

println("Step 8: Loading Planner...")
include("planner.jl")
using .Planner
println("  ✓ Planner loaded")

println("Step 9: Loading GoalExecutor...")
include("goal_executor.jl")
using .GoalExecutor
println("  ✓ GoalExecutor loaded")

println("Step 10: Loading GoalEvaluator...")
include("goal_evaluator.jl")
using .GoalEvaluator
println("  ✓ GoalEvaluator loaded")

println("Step 11: Loading GoalMemory...")
include("goal_memory.jl")
using .GoalMemory
println("  ✓ GoalMemory loaded")

println()
println("=" ^ 50)
println("All modules loaded successfully!")
println("=" ^ 50)
