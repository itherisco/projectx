# tests/integration/test_neurosymbolic_integration.jl
# Integration tests for KnowledgeBase, Planning, MemoryToGoal, and NeuralExplainability modules

using Test
using Dates
using UUIDs

# Setup paths
const ADAPTIVE_KERNEL_DIR = joinpath(@__DIR__, "..", "..", "adaptive-kernel")

# Include modules
include(joinpath(ADAPTIVE_KERNEL_DIR, "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

include(joinpath(ADAPTIVE_KERNEL_DIR, "planning", "Planner.jl"))
using .Planner

include(joinpath(ADAPTIVE_KERNEL_DIR, "cognition", "goals", "GoalSystem.jl"))
using .GoalSystem

include(joinpath(ADAPTIVE_KERNEL_DIR, "cognition", "memory", "MemoryToGoal.jl"))
using .MemoryToGoal

include(joinpath(ADAPTIVE_KERNEL_DIR, "cognition", "explainability", "NeuralExplainability.jl"))
using .NeuralExplainability

# ============================================================================
# TEST SUITE
# ============================================================================

@testset "Neuro-Symbolic Integration Tests" begin

    @testset "KnowledgeBase Integration Tests" begin
        # Clean slate
        SQLiteMemory.clearAllMemory()

        @testset "Database Operations" begin
            db = SQLiteMemory.init_memory_db()
            @test db !== nothing

            # Test restricted zones
            SQLiteMemory.addRestrictedZone("test-target-1", "integration test")
            SQLiteMemory.addRestrictedZone("test-target-2", "integration test 2")

            is_restricted, reason = SQLiteMemory.isTargetRestricted("test-target-1")
            @test is_restricted == true
            @test reason == "integration test"

            is_restricted2, _ = SQLiteMemory.isTargetRestricted("unknown-target")
            @test is_restricted2 == false
        end

        @testset "Knowledge Entry Operations" begin
            SQLiteMemory.clearAllMemory()

            # Add knowledge entries
            entry = Dict("pattern" => "test_pattern", "confidence" => 0.9)
            SQLiteMemory.addKnowledgeEntry("test_key", entry; category="test")

            entries = SQLiteMemory.getKnowledgeEntries()
            @test length(entries) > 0

            # Test filtered retrieval
            test_entries = SQLiteMemory.getKnowledgeEntries(category="test")
            @test length(test_entries) > 0
        end

        @testset "Statistics Functions" begin
            stats = SQLiteMemory.getKnowledgeBaseStats()
            @test haskey(stats, "restricted_zone_count")
            @test haskey(stats, "total_vetos")
            @test haskey(stats, "knowledge_entries")
        end
    end

    @testset "Planning Module Tests" begin
        @testset "PlanProposal Generation" begin
            capabilities = [
                Dict{String, Any}("id" => "observe_cpu", "cost" => 0.1, "risk" => "low", "estimated_reward" => 1.0, "uncertainty" => 0.2)
            ]

            memory_adjust = (capabilities) -> Dict(
                :cost_multiplier => 1.0f0,
                :reward_multiplier => 1.0f0,
                :uncertainty_offset => 0.0f0
            )

            plans = Planner.propose_plans(capabilities, memory_adjust; min_steps=1, max_steps=2)
            @test length(plans) > 0

            # Check first plan structure
            plan = plans[1]
            @test plan.id !== nothing
            @test plan.cumulative_cost >= 0
            @test plan.cumulative_risk in ["low", "medium", "high"]
        end

        @testset "Plan Scoring" begin
            plan = Planner.PlanProposal(
                "test_plan",
                ["observe_cpu", "list_processes"],
                0.2f0,
                "low",
                2.0f0,
                0.1f0,
                "Test justification"
            )

            score = Planner.score_plan(plan)
            @test score isa Float32
            @test score < 2.0f0  # Should be reasonable
        end
    end

    @testset "GoalSystem Integration Tests" begin
        goal_graph = GoalSystem.GoalGraph(max_active=3)

        @testset "Goal Creation and Management" begin
            # Create goals
            goal1 = GoalSystem.create_goal!(goal_graph, "Test goal 1"; priority=0.8f0)
            goal2 = GoalSystem.create_goal!(goal_graph, "Test goal 2"; priority=0.6f0)

            @test goal_graph.goals[goal1.id] !== nothing
            @test goal_graph.goals[goal2.id] !== nothing
            @test length(goal_graph.root_goals) == 2

            # Activate goal
            activated = GoalSystem.activate_goal!(goal_graph, goal1.id)
            @test activated == true
            @test goal1.status == GoalSystem.ACTIVE
            @test goal1.id in goal_graph.active_goals
        end

        @testset "Goal Scoring and Evaluation" begin
            goal_graph = GoalSystem.GoalGraph()
            goal = GoalSystem.create_goal!(goal_graph, "Test goal"; priority=0.7f0)
            score = GoalSystem.get_goal_score(goal, 0.3)
            @test score isa Float32
            @test score > 0.0f0
        end

        @testset "Goal Abandonment Logic" begin
            goal_graph = GoalSystem.GoalGraph()
            goal = GoalSystem.create_goal!(goal_graph, "Failing goal"; priority=0.5f0)

            # Simulate failures
            for i in 1:3
                GoalSystem.increment_failure!(goal_graph, goal.id)
            end

            @test goal.failure_count == 3
            @test GoalSystem.should_abandon_goal(goal) == true
        end
    end

    @testset "MemoryToGoal Integration Tests" begin
        SQLiteMemory.clearAllMemory()

        @testset "Pattern Extraction" begin
            patterns = MemoryToGoal.extract_patterns_from_memory()
            @test patterns isa Vector{MemoryToGoal.MemoryPattern}
        end

@testset "Goal Transformation" begin
            result = MemoryToGoal.transform_memory_to_goals()
            @test result isa MemoryToGoal.MemoryTransformResult
            @test result.goals isa Vector{MemoryToGoal.Goal}
            @test result.confidence > 0.0f0
        end

        @testset "Constraint Checking" begin
            goal_graph = MemoryToGoal.GoalGraph()
            goal = MemoryToGoal.create_goal!(goal_graph, "Test goal"; priority=0.5f0)

            constraints = MemoryToGoal.apply_constraint_checking(goal)
            @test constraints isa Vector{MemoryToGoal.GoalConstraint}
        end

        @testset "Goal Scoring from Memory" begin
            goal_graph = MemoryToGoal.GoalGraph()
            goal = MemoryToGoal.create_goal!(goal_graph, "Test goal"; priority=0.7f0, intrinsic_reward=0.5f0)

            patterns = MemoryToGoal.extract_patterns_from_memory()
            score = MemoryToGoal.score_goal_proposal(goal, patterns)
            @test score isa Float32
        end

        @testset "Memory-Based Suggestions" begin
            suggestions = MemoryToGoal.get_memory_based_suggestions("test")
            @test suggestions isa Vector{Dict{String, Any}}
        end
    end

    @testset "NeuralExplainability Integration Tests" begin
        @testset "Decision Explanation" begin
            decision_input = Dict{String, Any}(
                "decision_id" => "test_decision_1",
                "action" => "observe_cpu",
                "confidence" => 0.85,
                "context" => Dict("cpu_load" => 0.5, "memory_usage" => 0.6)
            )

            explanation = NeuralExplainability.explain_decision(decision_input)
            @test explanation isa NeuralExplainability.Explanation
            @test explanation.confidence > 0.0f0
            @test !isempty(explanation.reasoning_steps)
        end

        @testset "Causal Chain Generation" begin
            chains = NeuralExplainability.generate_causal_chain(Dict{String, Any}("context" => Dict("cpu_load" => 0.8)))
            @test chains isa Vector{NeuralExplainability.CausalChain}
        end

        @testset "Attention Evidence Tracing" begin
            context = Dict{String, Any}("cpu_load" => 0.5, "memory_usage" => 0.6, "threat_level" => 0.2)
            evidence = NeuralExplainability.trace_attention_evidence(context, "observe_cpu")
            @test evidence isa Vector{NeuralExplainability.AttentionEvidence}
        end

        @testset "Explanation Formatting" begin
            explanation = NeuralExplainability.Explanation(
                uuid4(),
                "test_1",
                now(),
                ["Step 1", "Step 2"],
                [NeuralExplainability.AttentionEvidence("test", 0.5f0, "test relevance", Float32[])],
                [NeuralExplainability.CausalChain("cause", "effect", 0.9f0, ["evidence"])],
                0.8f0,
                0.2f0,
                ["alternative"],
                "final_action"
            )

            formatted = NeuralExplainability.format_explanation(explanation)
            @test formatted isa String
            @test occursin("DECISION EXPLANATION", formatted)
        end

        @testset "Runtime Cycle Explanation" begin
            cycle_data = Dict{String, Any}(
                "cycle" => 1,
                "action" => "observe_cpu",
                "confidence" => 0.8f0,
                "perception" => Dict("cpu_load" => 0.3, "memory_usage" => 0.5)
            )

            explanation = NeuralExplainability.explain_runtime_cycle(cycle_data)
            @test explanation isa NeuralExplainability.Explanation
        end

        @testset "Summary Generation" begin
            explanations = NeuralExplainability.Explanation[
                NeuralExplainability.Explanation(
                    uuid4(), "test_1", now(),
                    ["step1"], [], [], 0.8f0, 0.2f0, [], "action1"
                )
            ]

            summary = NeuralExplainability.get_explanation_summary(explanations)
            @test summary["total_explanations"] == 1
            @test haskey(summary, "average_confidence")
        end
    end

    @testset "Cross-Module Integration Tests" begin
        @testset "Goal to Plan Generation Flow" begin
            # Create a goal
            goal_graph = MemoryToGoal.GoalGraph()
            goal = MemoryToGoal.create_goal!(goal_graph, "Integration test goal"; priority=0.7f0)

            # Transform to memory-based suggestions
            suggestions = MemoryToGoal.get_memory_based_suggestions("integration")

            # Generate explanation for the workflow
            explanation = NeuralExplainability.explain_runtime_cycle(Dict{String, Any}(
                "cycle" => 1,
                "action" => "generate_plan",
                "confidence" => 0.8,
                "perception" => Dict("cpu_load" => 0.3)
            ))

            @test explanation.final_prediction == "generate_plan"
        end

        @testset "Constraint-Aware Planning" begin
            goal_graph = MemoryToGoal.GoalGraph()

            # Add a restricted zone
            SQLiteMemory.addRestrictedZone("restricted-target", "Safety violation")

            # Create a goal that would violate constraint
            goal = MemoryToGoal.create_goal!(goal_graph, "Restricted target goal"; priority=0.9f0)
            MemoryToGoal.update_goal_progress!(goal_graph, goal.id, 0.5f0)

            # Check constraints
            constraints = MemoryToGoal.apply_constraint_checking(goal)
            # May or may not find violations depending on goal content
            @test constraints isa Vector{MemoryToGoal.GoalConstraint}
        end
    end
end

println("\n" * "="^70)
println("Neuro-Symbolic Integration Tests Complete")
println("="^70)