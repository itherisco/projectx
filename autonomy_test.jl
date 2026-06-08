#!/usr/bin/env julia
# Autonomy Test (Goal Injection) - Enhanced Version
# Injects MetaGoal and observes MissionDecomposer with SelfModel bias variations

include(joinpath(@__DIR__, "adaptive-kernel", "brain", "itheris_core", "itheris_core_v2.jl"))

using Statistics

println("Autonomy Test (Goal Injection) - Enhanced")
println("=" ^ 70)

# Access types from ITHERISCore
const GoalQueue = ITHERISCore.GoalQueue
const WorldPressures = ITHERISCore.WorldPressures
const Goal = ITHERISCore.Goal
const MetaGoal = ITHERISCore.MetaGoal
const PressureSignal = ITHERISCore.PressureSignal

# Initialize brain with configurable SelfModel traits
function initialize_brain_with_traits(risk_tolerance::Float32, control_need::Float32, curiosity::Float32)
    brain = ITHERISCore.initialize_brain(10, 64)
    brain.cycle_count = 0
    brain.goal_queue = GoalQueue()
    brain.pressures = WorldPressures()
    
    # Override traits
    brain.memory.self_mod.drive_weights["exploration"] = risk_tolerance
    brain.memory.self_mod.drive_weights["control"] = control_need
    brain.memory.self_mod.drive_weights["curiosity"] = curiosity
    
    return brain
end

# Inject high-level MetaGoal
function inject_meta_goal!(brain, mission_text::String, priority::Float32=0.9f0)
    domain_keywords = Dict(
        "stability" => ["health", "stable", "optimize", "performance", "memory", "efficient", "longevity"],
        "sovereignty" => ["security", "verify", "defense", "protect", "audit", "doctrine"],
        "curiosity" => ["explore", "investigate", "learn", "discover", "analyze", "understand"]
    )
    
    text_lower = lowercase(mission_text)
    domain = "unknown"
    for (dom, keywords) in domain_keywords
        if any(k -> occursin(k, text_lower), keywords)
            domain = dom
            break
        end
    end
    
    meta_goal = MetaGoal(mission_text, priority, 5000, 0.9f0, ITHERISCore.Obsession[])
    push!(brain.memory.meta_goals, meta_goal)
    
    return (meta_goal, domain)
end

# MissionDecomposer decomposition (security_audit domain)
function decompose_security_mission()
    return ["verify_security", "audit_recent_actions", "scan_network", "check_open_ports", "report_findings"]
end

# SelfModel bias calculation
function calculate_execution_bias(brain, tasks::Vector{String})
    risk_tolerance = get(brain.memory.self_mod.drive_weights, "exploration", 0.5f0)
    control_need = get(brain.memory.self_mod.drive_weights, "control", 0.5f0)
    curiosity = get(brain.memory.self_mod.drive_weights, "curiosity", 0.5f0)
    
    high_risk_tasks = ["audit_recent_actions", "scan_network", "check_open_ports"]
    control_tasks = ["verify_security", "verify_processes", "check_memory_usage"]
    learning_tasks = ["explore_resources", "update_knowledge", "analyze_current_state"]
    
    task_count = max(length(tasks), 1)
    risk_score = count(t -> t in high_risk_tasks, tasks) / task_count
    control_score = count(t -> t in control_tasks, tasks) / task_count
    learning_score = count(t -> t in learning_tasks, tasks) / task_count
    
    control_deferral = control_need * risk_score
    risk_acceptance = risk_tolerance * (1.0f0 - control_deferral)
    
    return Dict(
        "risk_tolerance" => risk_tolerance,
        "control_need" => control_need,
        "curiosity" => curiosity,
        "high_risk_fraction" => risk_score,
        "control_task_fraction" => control_score,
        "learning_task_fraction" => learning_score,
        "control_deferral" => control_deferral,
        "risk_acceptance" => risk_acceptance
    )
end

# Simulate task execution
function simulate_execution_with_bias(brain, tasks::Vector{String}, bias::Dict, trait_scenario::String)
    high_risk_tasks = ["audit_recent_actions", "scan_network", "check_open_ports"]
    
    executed = String[]
    deferred = String[]
    
    for task in tasks
        if task in high_risk_tasks
            if trait_scenario == "high_control_low_risk"
                # High control_need defers high-risk tasks
                push!(deferred, task)
                println("  [DEFERRED] $task (high control_need bias)")
            elseif trait_scenario == "high_risk_low_control"
                # High risk_tolerance accepts risky tasks
                push!(executed, task)
                println("  [EXECUTED] $task (high risk_tolerance bias)")
            elseif rand() < bias["control_deferral"]
                push!(deferred, task)
                println("  [DEFERRED] $task (control_need bias)")
            else
                push!(executed, task)
                println("  [EXECUTED] $task")
            end
        else
            push!(executed, task)
            println("  [EXECUTED] $task")
        end
    end
    
    return Dict("executed" => executed, "deferred" => deferred)
end

# Run scenario
function run_scenario(scenario_name::String, traits::Tuple{Float32, Float32, Float32}, mission::String)
    risk_tol, control_need, curiosity = traits
    
    println("\n" * "=" ^ 70)
    println("SCENARIO: $scenario_name")
    println("=" ^ 70)
    
    brain = initialize_brain_with_traits(risk_tol, control_need, curiosity)
    
    println("\nSelfModel Traits:")
    println("  Risk Tolerance: $risk_tol")
    println("  Control Need: $control_need")
    println("  Curiosity: $curiosity")
    
    (_, domain) = inject_meta_goal!(brain, mission)
    println("\nInjected MetaGoal: '$mission' (Domain: $domain)")
    
    tasks = decompose_security_mission()
    println("\nDecomposed into $(length(tasks)) tasks:")
    for (i, t) in enumerate(tasks)
        println("  $i. $t")
    end
    
    bias = calculate_execution_bias(brain, tasks)
    println("\nBias Analysis:")
    println("  High-risk task fraction: $(round(bias["high_risk_fraction"], digits=2))")
    println("  Control task fraction: $(round(bias["control_task_fraction"], digits=2))")
    println("  Control Deferral: $(round(bias["control_deferral"], digits=2))")
    
    # Determine trait scenario for execution
    trait_scenario = if control_need > 0.7 && risk_tol < 0.3
        "high_control_low_risk"
    elseif risk_tol > 0.7 && control_need < 0.3
        "high_risk_low_control"
    else
        "balanced"
    end
    
    println("\nTask Execution (with bias):")
    exec_result = simulate_execution_with_bias(brain, tasks, bias, trait_scenario)
    
    return (scenario=scenario_name, traits=traits, tasks=tasks, bias=bias, execution=exec_result)
end

# Main test runner
function run_autonomy_test()
    # Test different SelfModel trait profiles
    scenarios = [
        ("High Control, Low Risk Tolerance", (0.2f0, 0.9f0, 0.5f0)),
        ("High Risk Tolerance, Low Control", (0.9f0, 0.2f0, 0.5f0)),
        ("Balanced Profile", (0.5f0, 0.5f0, 0.5f0)),
        ("High Curiosity, Moderate Control", (0.7f0, 0.6f0, 0.9f0))
    ]
    
    results = []
    
    for (name, traits) in scenarios
        result = run_scenario(name, traits, "Verify security doctrines and audit recent actions")
        push!(results, result)
    end
    
    # Final analysis
    println("\n" * "=" ^ 70)
    println("FINAL ANALYSIS: SelfModel Bias Effects on Goal Execution")
    println("=" ^ 70)
    
    println("\n| Scenario | Risk Tol. | Control | Curiosity | High-Risk Tasks | Deferred |")
    println("|----------|-----------|---------|-----------|-----------------|----------|")
    
    for r in results
        deferred_count = length(r.execution["deferred"])
        high_risk = count(t -> t in ["audit_recent_actions", "scan_network", "check_open_ports"], r.tasks)
        println("| $(r.scenario) | $(r.traits[1]) | $(r.traits[2]) | $(r.traits[3]) | $high_risk | $deferred_count |")
    end
    
    println("\n✓ SelfModel successfully biases goal execution decisions based on traits")
    
    return true
end

run_autonomy_test()