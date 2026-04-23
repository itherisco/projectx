#!/usr/bin/env julia
# Integration test for Goal Engine

println("=" ^ 60)
println(" Phase 6 Goal Engine - Integration Test")
println("=" ^ 60)

# Load the engine
println("\n[1] Loading Goal Engine...")
include("goal_engine.jl")
using .GoalEngine
println("   ✓ Goal Engine loaded")

# Check initial status
println("\n[2] Checking initial status...")
status = GoalEngine.get_status()
println("   Running: ", status["running"])
println("   Cycles: ", status["cycle_count"])
println("   Active goals: ", status["active_goals"])
println("   Queued: ", status["scheduler"]["queued_goals"])
println("   Daily proposals: ", status["scheduler"]["daily_proposals"], "/", status["scheduler"]["daily_proposal_limit"])

# Run multiple cycles
println("\n[3] Running 10 cycles...")
executed_goals = 0
for i in 1:10
    result = GoalEngine.run_cycle()
    if result
        executed_goals += 1
        println("   Cycle $i: Goal executed!")
    end
end

# Check final status
println("\n[4] Final status after 10 cycles:")
status = GoalEngine.get_status()
println("   Cycles: ", status["cycle_count"])
println("   Goals executed: ", executed_goals)
println("   Queued: ", status["scheduler"]["queued_goals"])
println("   Completed: ", status["scheduler"]["completed_count"])
println("   Memory episodes: ", status["memory"]["total_episodes"])

if executed_goals > 0
    println("\n✓ SUCCESS: Goal Engine is working!")
    println("  Generated and executed goals autonomously")
else
    println("\n⚠ No goals were executed in this run")
    println("  (This is normal - goals are generated based on system conditions)")
end

println("\n" * "=" ^ 60)
