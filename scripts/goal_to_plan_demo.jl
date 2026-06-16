#!/usr/bin/env julia
# scripts/goal_to_plan_demo.jl - CLI command to demonstrate goal-to-plan generation
# Part of Neuro-Symbolic Integration for ProjectX Jarvis

using Dates
using UUIDs

# Setup paths
const ADAPTIVE_KERNEL_DIR = joinpath(@__DIR__, "..", "adaptive-kernel")

# Include modules
include(joinpath(ADAPTIVE_KERNEL_DIR, "cognition", "goals", "GoalSystem.jl"))
using .GoalSystem

include(joinpath(ADAPTIVE_KERNEL_DIR, "cognition", "memory", "MemoryToGoal.jl"))
using .MemoryToGoal

include(joinpath(ADAPTIVE_KERNEL_DIR, "planning", "AutonomousPlanner.jl"))
using .AutonomousPlanner

include(joinpath(ADAPTIVE_KERNEL_DIR, "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

# ============================================================================
# CLI FUNCTIONS
# ============================================================================

"""
    print_banner(topic::String)

Print a formatted banner for goal-to-plan demonstration.
"""
function print_banner(topic::String)
    println("\n" * "="^70)
    println("🎯 GOAL-TO-PLAN GENERATION DEMO: $(uppercase(topic))")
    println("="^70 * "\n")
end

"""
    demonstrate_learning_plan(topic::String)

Demonstrate learning plan creation and execution flow.
"""
function demonstrate_learning_plan(topic::String)
    # Create the learning plan
    plan = AutonomousPlanner.create_learning_plan(topic)

    println("📚 Learning Plan Generated:")
    println("   Topic: $(plan.topic)")
    println("   Module Count: $(length(plan.modules))")
    println("   Estimated Time: $(sum(m.estimated_duration_minutes for m in plan.modules)) minutes")
    println()

    println("📝 Modules:")
    for (i, mod) in enumerate(plan.modules)
        println("   $i. $(mod.title)")
        println("      Phase: $(mod.phase)")
        println("      Duration: $(mod.estimated_duration_minutes) min")
        println("      Difficulty: $(round(mod.difficulty * 100, digits=0))%")
        if !isempty(mod.key_concepts)
            println("      Concepts: $(join(mod.key_concepts[1:min(3, end)], ", "))")
        end
        println()
    end

    # Show Socratic challenge
    if !isempty(plan.socratic_challenges)
        socratic = first(plan.socratic_challenges)
        println("❓ Socratic Challenge Scheduled:")
        println("   Date: $(Dates.format(socratic.scheduled_at, "yyyy-mm-dd HH:MM"))")
        println("   Duration: $(socratic.duration_minutes) minutes")
        println("   Questions: $(length(socratic.question_bank))")
        println()
    end

    return plan
end

"""
    demonstrate_memory_based_goals()

Demonstrate memory-to-goal transformation.
"""
function demonstrate_memory_based_goals()
    println("🧠 Memory-Based Goal Generation:")
    println()

    # Extract patterns
    patterns = MemoryToGoal.extract_patterns_from_memory()
    println("   Patterns found in memory: $(length(patterns))")

    for pattern in patterns[1:min(3, end)]
        println("   - $(pattern.description) (confidence: $(round(pattern.confidence * 100, digits=1))%)")
    end
    println()

    # Transform to goals
    result = MemoryToGoal.transform_memory_to_goals()
    println("   Goals generated: $(length(result.goals))")
    println("   Overall confidence: $(round(result.confidence * 100, digits=1))%")
    println()

    return result
end

"""
    demonstrate_constraint_checking(goal::Goal)

Demonstrate constraint checking for a goal.
"""
function demonstrate_constraint_checking(goal::Goal)
    println("🔒 Constraint Checking for Goal:")
    println("   Goal: $(goal.description)")
    println()

    constraints = MemoryToGoal.apply_constraint_checking(goal)
    if isempty(constraints)
        println("   ✓ No constraints violated")
    else
        println("   ⚠ Constraints found:")
        for constraint in constraints
            println("     - $(constraint.message) (severity: $(round(constraint.severity * 100, digits=0))%)")
            println("       Remediation: $(constraint.remediation)")
        end
    end
    println()

    return constraints
end

"""
    demonstrate_explanation(cycle_data::Dict)

Demonstrate neural explainability.
"""
function demonstrate_explanation(cycle_data::Dict)
    println("⚡ Decision Explanation:")
    println()

    explanation = NeuralExplainability.explain_runtime_cycle(cycle_data)
    println(NeuralExplainability.format_explanation(explanation))
    println()

    return explanation
end

# ============================================================================
# MAIN DEMO FUNCTION
# ============================================================================

"""
    run_goal_to_plan_demo(topic::String="")

Main entry point for goal-to-plan demonstration.
If topic is empty, uses a default topic.
"""
function run_goal_to_plan_demo(topic::String="")
    effective_topic = isempty(topic) ? "Machine Learning Fundamentals" : topic

    # Print banner
    print_banner(effective_topic)

    # Demo 1: Learning plan creation
    plan = demonstrate_learning_plan(effective_topic)

    # Demo 2: Memory-based goals
    result = demonstrate_memory_based_goals()

    # Demo 3: Constraint checking
    if !isempty(plan.modules)
        demonstrate_constraint_checking(plan.modules[1])
    end

    # Demo 4: Neural explanation
    cycle_data = Dict{String, Any}(
        "cycle" => 1,
        "action" => "create_learning_plan",
        "confidence" => 0.9,
        "perception" => Dict(
            "cpu_load" => 0.3,
            "memory_usage" => 0.5,
            "energy_level" => 0.8
        )
    )
    demonstrate_explanation(cycle_data)

    println("="^70)
    println("✅ Demo Complete - All neuro-symbolic components integrated successfully")
    println("="^70)
end

# Parse command line arguments
function main()
    topic = ""
    for arg in ARGS
        if arg in ["-h", "--help"]
            println("Usage: julia goal_to_plan_demo.jl [TOPIC]")
            println("  TOPIC: Optional topic for learning plan (default: Machine Learning Fundamentals)")
            return
        elseif startswith(arg, "-")
            continue
        else
            topic = arg
        end
    end

    run_goal_to_plan_demo(topic)
end

# Run if executed directly
if abspath(PROGRAM_FILE) == @__FILE__ || isinteractive()
    main()
end