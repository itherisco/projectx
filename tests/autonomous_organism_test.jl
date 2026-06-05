using Test
using UUIDs
using Statistics

# Set up environment
ENV["JARVIS_KERNEL_SECRET"] = get(ENV, "JARVIS_KERNEL_SECRET", "test-secret")

include("adaptive-kernel/brain/itheris_core/itheris_core_v2.jl")
include("adaptive-kernel/goals/GoalEngine.jl")
include("adaptive-kernel/goals/RealityFeedback.jl")
include("adaptive-kernel/goals/GoalToPlanCompiler.jl")

using .ITHERISCore
using .GoalEngine
using .RealityFeedback
using .GoalToPlanCompiler

# AutonomousRuntime uses the same types, no separate include needed

@testset "Goal Engine Types (in ITHERISCore)" begin
    @testset "Goal struct" begin
        goal = Goal("Test goal", 0.9f0, 100, 0.8f0, 0.7f0)
        @test goal.description == "Test goal"
        @test goal.priority == 0.9f0
        @test goal.completed == false
        @test !isempty(goal.id)
    end

    @testset "GoalQueue" begin
        queue = GoalQueue()
        @test isempty(queue.active)
        @test isempty(queue.completed)

        goal = Goal("Reduce CPU load", 0.9f0, 100, 0.8f0, 0.7f0)
        push!(queue.active, goal)
        @test length(queue.active) == 1
    end

    @testset "WorldPressures" begin
        pressures = WorldPressures()
        @test isempty(pressures.signals)

        add_pressure!(pressures, :high_cpu, 0.95f0)
        @test length(pressures.signals) == 1
        @test pressures.signals[1].type == :high_cpu
    end
end

@testset "Goal Engine Functions" begin
    @testset "observe_world!" begin
        pressures = WorldPressures()

        high_cpu_state = Dict{String, Any}("cpu_load" => 0.95, "memory_usage" => 0.5)
        observe_world!(pressures, high_cpu_state)
        @test any(p.type == :high_cpu for p in pressures.signals)

        pressures2 = WorldPressures()
        high_mem_state = Dict{String, Any}("cpu_load" => 0.5, "memory_usage" => 0.85)
        observe_world!(pressures2, high_mem_state)
        @test any(p.type == :memory_pressure for p in pressures2.signals)
    end

    @testset "generate_goals!" begin
        queue = GoalQueue()
        pressures = WorldPressures()

        add_pressure!(pressures, :high_cpu, 0.95f0)

        drive_weights = Dict("curiosity" => 1.0f0, "control" => 1.0f0, "stability" => 0.5f0)
        generate_goals!(queue, pressures, 1, drive_weights)

        @test length(queue.active) >= 1
    end

    @testset "schedule_goals!" begin
        queue = GoalQueue()

        g1 = Goal("Low priority", 0.3f0, 100, 0.5f0, 0.4f0)
        g2 = Goal("High priority", 0.9f0, 100, 0.8f0, 0.7f0)
        g3 = Goal("Medium priority", 0.6f0, 100, 0.6f0, 0.5f0)

        push!(queue.active, g2)
        push!(queue.active, g1)
        push!(queue.active, g3)

        schedule_goals!(queue)

        @test queue.active[1].priority >= queue.active[2].priority
    end

    @testset "select_goal!" begin
        queue = GoalQueue()
        @test select_goal!(queue) === nothing

        goal = Goal("Test", 0.9f0, 100, 0.8f0, 0.7f0)
        push!(queue.active, goal)
        @test select_goal!(queue) == goal
    end

    @testset "complete_goal!" begin
        queue = GoalQueue()
        goal = Goal("Test", 0.9f0, 100, 0.8f0, 0.7f0)
        push!(queue.active, goal)

        complete_goal!(queue, goal.id)
        @test isempty(queue.active)
        @test length(queue.completed) == 1
        @test queue.completed[1].completed == true
    end
end

@testset "Reality Feedback" begin
    @testset "RewardComponents" begin
        components = RewardComponents()
        @test components.prediction_accuracy == 0.25f0
        @test components.goal_progress == 0.25f0
    end

    @testset "evaluate_prediction_accuracy" begin
        pred = Float32[0.5, 0.6, 0.7]
        obs = Float32[0.5, 0.6, 0.7]
        acc = evaluate_prediction_accuracy(pred, obs)
        @test acc ≈ 1.0f0

        obs2 = Float32[1.0, 1.0, 1.0]
        acc2 = evaluate_prediction_accuracy(pred, obs2)
        @test acc2 < 1.0f0
        @test acc2 >= 0.0f0
    end

    @testset "compute_reward" begin
        brain_state = Dict{String, Any}(
            "prediction" => Float32[0.5, 0.5, 0.5],
            "observation" => Float32[0.5, 0.5, 0.5],
            "goal_target" => nothing,
            "drives" => Dict("curiosity" => 0.5f0, "creativity" => 0.5f0),
            "cpu_load" => 0.5,
            "memory_usage" => 0.5
        )

        metrics = compute_reward(brain_state)
        @test metrics.total >= 0.0f0
        @test metrics.total <= 1.0f0
    end
end

@testset "GoalToPlanCompiler" begin
    @testset "CapabilityGraph" begin
        graph = build_system_capability_graph()
        @test haskey(graph.nodes, "Reduce CPU load")
        @test haskey(graph.nodes, "Reduce Memory Usage")
    end

    @testset "compile_goal!" begin
        goal = Goal("Reduce CPU load", 0.9f0, 100, 0.8f0, 0.7f0)
        plan = compile_goal!(goal)

        @test plan.goal_description == "Reduce CPU load"
        @test !isempty(plan.steps)
        @test plan.steps[1].capability_id == "observe_cpu"
    end

    @testset "compile_goal! with unknown goal" begin
        goal = Goal("Unknown goal", 0.5f0, 50, 0.5f0, 0.3f0)
        plan = compile_goal!(goal)

        @test plan.goal_description == "Unknown goal"
        @test !isempty(plan.steps)
    end
end

@testset "Full Integration" begin
    @testset "Autonomous cycle flow" begin
        # Initialize brain - goal system is integrated
        brain = initialize_brain(input_size=10, hidden_size=64)

        state = Dict{String, Any}("cpu_load" => 0.95, "memory_usage" => 0.5, "disk_io" => 0.3, "threats" => String[])

        # Test the full cycle
        observe_world!(brain.pressures, state)
        generate_goals!(brain.goal_queue, brain.pressures, brain.cycle_count, brain.memory.self_mod.drive_weights)
        schedule_goals!(brain.goal_queue)
        goal = select_goal!(brain.goal_queue)

        @test goal !== nothing
        @test goal.description == "Reduce CPU load"

        plan = compile_goal!(goal)
        @test !isempty(plan.steps)

        thought = infer(brain, state)
        @test thought.action >= 1
        @test thought.action <= 4
    end
end

println("All autonomous organism tests passed!")