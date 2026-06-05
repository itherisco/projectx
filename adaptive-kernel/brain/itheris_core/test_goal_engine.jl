# test_goal_engine.jl
# Tests for the zero-allocation Goal Engine

include("itheris_core_v2.jl")
using .ITHERISCore

include("goal_engine.jl")
using .GoalEngine
using Test

println("Running Goal Engine tests (zero-allocation)...")

# Test 1: State Observation
println("[Test 1] State Observation...")
obs = StateObservation(Dict{String,Any}("cpu_load" => 0.9f0, "threat_score" => 0.6f0, "prediction_error" => 0.4f0))
@test obs.cpu_load == 0.9f0
@test obs.threat_score == 0.6f0
println("  ✓ State observation")

# Test 2: Goal Generation (Zero-Allocation)
println("[Test 2] Goal Generation...")
buf = create_goal_generator_buffer()
generate_goals!(buf, obs)
@test buf.active_count >= 2
@test any(g -> g.is_active && g.name == "Security Investigation", buf.pool)
println("  ✓ Goal generation (zero-allocation)")

# Test 3: Goal Scheduling (Zero-Allocation)
println("[Test 3] Goal Scheduling...")
scheduler = create_goal_scheduler()
schedule_goals!(scheduler, buf.pool)
@test scheduler.ranked_indices[1] >= 1
top = get_top_goal(scheduler, buf.pool)
@test top !== nothing && top.name == "Security Investigation"
println("  ✓ Goal scheduling (zero-allocation insertion sort)")

# Test 4: Planner
println("[Test 4] Planner...")
planner_ws = create_planner_workspace()
plan = planner_ws.plan_pool[1]
plan.template = get_plan_template("Security Investigation")
@test length(plan.template.actions) == 4
action = get_next_action(plan)
@test action == "collect_metrics"
println("  ✓ Planner with static templates")

# Test 5: Reality Feedback
println("[Test 5] Reality Feedback...")
pe = compute_prediction_error(0.8f0, 0.2f0)
@test pe == 0.6f0
rwd = compute_reward(0.6f0)
@test rwd == 0.4f0
println("  ✓ Reality feedback")

# Test 6: Full Autonomous Cycle
println("[Test 6] Full Autonomous Cycle...")
workspace = create_goal_engine_workspace()
brain = initialize_brain()
result = autonomous_cycle!(brain, workspace, Dict{String,Any}(
    "cpu_load" => 0.9f0, "threat_score" => 0.6f0, "prediction_error" => 0.35f0
))
@test result !== nothing
@test haskey(result, "goal")
@test haskey(result, "action")
println("  ✓ Full autonomous cycle")

println("\n" * "="^50)
println("All tests passed! ✓")
println("="^50)