"""
# Autonomy Integration Tests

Tests for the autonomous goal engine subsystem.
"""

include("../../adaptive-kernel/autonomy/AutonomyTypes.jl")
using .AutonomyTypes

include("../../adaptive-kernel/autonomy/state_observer.jl")
include("../../adaptive-kernel/autonomy/goal_generator.jl")
include("../../adaptive-kernel/autonomy/goal_scheduler.jl")
include("../../adaptive-kernel/autonomy/planner.jl")
include("../../adaptive-kernel/autonomy/goal_executor.jl")
include("../../adaptive-kernel/autonomy/goal_evaluator.jl")
include("../../adaptive-kernel/autonomy/goal_memory.jl")

# Load kernel interface LAST (has init() which conflicts with state_observer)
include("../../adaptive-kernel/kernel/kernel_interface.jl")

run_all_tests() = begin
    println("=" ^ 60)
    println("🧪 ITHERIS Autonomy Integration Tests")
    println("=" ^ 60)
    
    passed = 0
    failed = 0
    
    # Test 1: State Observer
    try
        println("\n[TEST] State Observer")
        init()
        state = observe()
        @assert state.uptime_seconds !== nothing
        @assert state.cpu_load !== nothing
        @assert state.memory_usage !== nothing
        @assert state.kernel_stats !== nothing
        println("  ✓ State observation works")
        passed += 1
    catch e
        failed += 1
        println("  ✗ State Observer error: $e")
    end
    
    # Test 2: Goal Generator
    try
        println("\n[TEST] Goal Generator")
        test_state = Dict{String, Any}("uptime" => 100, "cpu_load" => 80.0, "memory_usage" => 85.0, "kernel_stats" => Dict{String, Any}("mem_free" => 0.5))
        goals = generate(test_state)
        @assert length(goals) >= 2
        for goal in goals
            @assert isa(goal.id, UUID)
            @assert isa(goal.name, Symbol)
            @assert isa(goal.priority, Priority)
        end
        println("  ✓ Goal generation works: $(length(goals)) goals generated")
        passed += 1
    catch e
        failed += 1
        println("  ✗ Goal Generator error: $e")
    end
    
    # Test 3: Goal Scheduler
    try
        println("\n[TEST] Goal Scheduler")
        test_goals = [create_goal(:test1, CRITICAL, 1.0, LOW),
                      create_goal(:test2, NORMAL, 0.5, LOW),
                      create_goal(:test3, BACKGROUND, 0.3, LOW)]
        for goal in test_goals
            @assert schedule(goal)
        end
        retrieved_goal = next_goal()
        @assert retrieved_goal !== nothing
        @assert retrieved_goal.priority == CRITICAL
        complete(retrieved_goal.id)
        println("  ✓ Scheduler prioritizes correctly")
        passed += 1
    catch e
        failed += 1
        println("  ✗ Goal Scheduler error: $e")
    end
    
    # Test 4: Kernel Interface
    try
        println("\n[TEST] Kernel Interface")
        kernel_init()
        state_dict = get_system_state()
        @assert haskey(state_dict, "timestamp")
        @assert haskey(state_dict, "load")
        safe_action = Dict{String, Any}("name" => "test_action", "type" => "capability")
        approved, reason = approve_action(safe_action)
        @assert approved
        dangerous_action = Dict{String, Any}("name" => "http_request", "type" => "http_request", "target" => "http://localhost:8080")
        approved, reason = approve_action(dangerous_action)
        @assert !approved
        @assert occursin("Security", reason)
        println("  ✓ Kernel approval enforced")
        passed += 1
    catch e
        failed += 1
        println("  ✗ Kernel Interface error: $e")
    end
    
    # Test 5: Planner
    try
        println("\n[TEST] Planner")
        goal = create_goal(:run_self_diagnostic, NORMAL, 0.8, LOW)
        plan = create_plan(goal)
        @assert plan.goal_id == goal.id
        @assert length(plan.steps) > 0
        for step in plan.steps
            @assert step.action !== nothing
            @assert step.required_capability !== nothing
        end
        @assert validate(plan)
        println("  ✓ Planner creates valid execution plans")
        passed += 1
    catch e
        failed += 1
        println("  ✗ Planner error: $e")
    end
    
    # Test 6: Goal Executor
    try
        println("\n[TEST] Goal Executor")
        goal = create_goal(:run_self_diagnostic, NORMAL, 0.8, LOW)
        plan = create_plan(goal)
        result = execute(plan, nothing)
        @assert result.goal_id == goal.id
        @assert result.plan_id == plan.id
        @assert result.success !== nothing
        @assert result.duration !== nothing
        @assert result.steps_completed !== nothing
        println("  ✓ Goal executor runs plans")
        passed += 1
    catch e
        failed += 1
        println("  ✗ Goal Executor error: $e")
    end
    
    # Test 7: Goal Evaluator
    try
        println("\n[TEST] Goal Evaluator")
        goal = create_goal(:run_self_diagnostic, NORMAL, 0.8, LOW)
        plan = create_plan(goal)
        result = execute(plan, nothing)
        state_before = Dict{String, Any}("cpu_load" => 50.0, "memory_usage" => 50.0)
        state_after = Dict{String, Any}("cpu_load" => 45.0, "memory_usage" => 45.0)
        evaluation = evaluate(goal, plan, result, state_before, state_after)
        @assert evaluation.goal_id == goal.id
        @assert evaluation.overall_score !== nothing
        @assert evaluation.latency_score !== nothing
        @assert evaluation.efficiency_score !== nothing
        @assert evaluation.improvement_score !== nothing
        println("  ✓ Goal evaluator calculates scores")
        passed += 1
    catch e
        failed += 1
        println("  ✗ Goal Evaluator error: $e")
    end
    
    # Test 8: Goal Memory
    try
        println("\n[TEST] Goal Memory")
        goal = create_goal(:run_self_diagnostic, NORMAL, 0.8, LOW)
        plan = create_plan(goal)
        result = execute(plan, nothing)
        state_before = Dict{String, Any}("cpu_load" => 50.0, "memory_usage" => 50.0)
        state_after = Dict{String, Any}("cpu_load" => 45.0, "memory_usage" => 45.0)
        evaluation = evaluate(goal, plan, result, state_before, state_after)
        record = store(goal, plan, result, evaluation)
        @assert record.goal_id == goal.id
        recent = get_recent(1)
        @assert length(recent) >= 1
        rate = get_success_rate(:run_self_diagnostic)
        @assert rate >= 0.0 && rate <= 1.0
        println("  ✓ Goal memory stores and retrieves experiences")
        passed += 1
    catch e
        failed += 1
        println("  ✗ Goal Memory error: $e")
    end
    
    # Test 9: Integration - Full Cycle
    try
        println("\n[TEST] Full Autonomy Cycle")
        init()
        kernel_init()
        state = observe()
        goals = generate(state)
        if !isempty(goals)
            schedule(goals[1])
            next_goal_val = next_goal()
            if next_goal_val !== nothing
                plan = create_plan(next_goal_val)
                approved, _ = approve_action(Dict{String, Any}("name" => string(next_goal_val.name), "type" => "goal"))
                if approved
                    result = execute(plan, nothing)
                    state_before = observe()
                    state_after = observe()
                    evaluation = evaluate(next_goal_val, plan, result, state_before, state_after)
                    store(next_goal_val, plan, result, evaluation)
                    println("  ✓ Full cycle completed successfully")
                else
                    println("  ✓ Full cycle (action not approved in test state)")
                end
            end
        else
            println("  ✓ Full cycle (no goals generated in test state)")
        end
        passed += 1
    catch e
        failed += 1
        println("  ✗ Full Cycle error: $e")
    end
    
    println("\n" * "=" ^ 60)
    println("Results: $passed passed, $failed failed")
    println("=" ^ 60)
    return failed == 0
end

run_all_tests()