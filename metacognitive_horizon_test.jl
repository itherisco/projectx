#!/usr/bin/env julia
# Metacognitive Horizon Test (The 5,000 Cycle Test)
# Runs continuous simulation to push system past ARCH_LOCK_CYCLES threshold
# and monitors evaluate_self_modification!() firing

include(joinpath(@__DIR__, "adaptive-kernel", "brain", "itheris_core", "itheris_core_v2.jl"))

using Statistics

# Access types directly from ITHERISCore module
const GoalQueue = ITHERISCore.GoalQueue
const WorldPressures = ITHERISCore.WorldPressures
const Goal = ITHERISCore.Goal
const PressureSignal = ITHERISCore.PressureSignal

println("Metacognitive Horizon Test (The 5,000 Cycle Test)")
println("=" ^ 70)

# Initialize brain for testing
function initialize_test_brain()
    brain = ITHERISCore.initialize_brain(10, 64)
    brain.cycle_count = 0
    brain.goal_queue = GoalQueue()
    brain.pressures = WorldPressures()
    return brain
end

# Generate synthetic time-series data stream (system metrics)
function generate_synthetic_input(cycle::Int)
    Dict{String, Any}(
        "cpu_load" => 0.3 + 0.4 * sin(cycle * 0.01) + rand() * 0.1,
        "memory_usage" => 0.4 + 0.3 * cos(cycle * 0.008) + rand() * 0.05,
        "disk_io" => 0.2 + 0.1 * sin(cycle * 0.005) + rand() * 0.05,
        "network_latency" => 20 + 30 * cos(cycle * 0.003) + rand() * 10,
        "threats" => cycle % 100 == 0 ? ["synthetic_threat_$cycle"] : String[],
        "cycle_count" => cycle
    )
end

# Observe world - convert state to pressures
function observe_world_local!(pressures, state)
    cpu = get(state, "cpu_load", 0.5)
    mem = get(state, "memory_usage", 0.5)
    disk = get(state, "disk_io", 0.3)
    threats = get(state, "threats", [])
    
    cpu > 0.9 && push!(pressures.signals, PressureSignal(:high_cpu, Float32(cpu)))
    mem > 0.8 && push!(pressures.signals, PressureSignal(:memory_pressure, Float32(mem)))
    disk > 0.7 && push!(pressures.signals, PressureSignal(:disk_io, Float32(disk)))
    !isempty(threats) && push!(pressures.signals, PressureSignal(:threats_detected, Float32(length(threats)) / 10.0f0))
    
    return pressures
end

# Generate goals from pressures
function generate_goals_local!(goal_queue, pressures, cycle_count::Int, drive_weights)
    curiosity_weight = get(drive_weights, "curiosity", 1.0f0)
    control_weight = get(drive_weights, "control", 1.0f0)
    stability_weight = get(drive_weights, "stability", 1.0f0)
    
    for p in pressures.signals
        magnitude = p.magnitude
        if p.type == :high_cpu
            push!(goal_queue.active, Goal("Reduce CPU load", 0.9f0 * control_weight, cycle_count + 100, 0.8f0 * magnitude, 0.7f0 * stability_weight))
        elseif p.type == :memory_pressure
            push!(goal_queue.active, Goal("Reduce Memory Usage", 0.85f0 * control_weight, cycle_count + 150, 0.75f0 * magnitude, 0.65f0 * stability_weight))
        elseif p.type == :disk_io
            push!(goal_queue.active, Goal("Optimize disk I/O", 0.7f0 * control_weight, cycle_count + 80, 0.6f0 * magnitude, 0.55f0 * stability_weight))
        elseif p.type == :threats_detected
            push!(goal_queue.active, Goal("Investigate threats", 0.95f0 * curiosity_weight, cycle_count + 200, 0.9f0 * magnitude, 0.8f0 * curiosity_weight))
        end
    end
end

# Schedule goals by priority
function schedule_goals_local!(goal_queue)
    sort!(goal_queue.active, by = g -> (g.priority * g.reward_estimate * g.confidence), rev = true)
end

# Select highest priority goal
function select_goal_local!(goal_queue)
    isempty(goal_queue.active) && return nothing
    return first(goal_queue.active)
end

# Compute reward from prediction/observation
function compute_reward_local(brain_state)
    prediction = get(brain_state, "prediction", Float32[])
    observation = get(brain_state, "observation", Float32[])
    
    reward = 0.0f0
    if !isempty(prediction) && !isempty(observation)
        error = mean(abs.(prediction .- observation))
        reward = 1.0f0 - clamp(error, 0.0f0, 1.0f0)
    end
    return Float32(reward)
end

# Run single monitored cycle
function run_monitored_cycle!(brain, cycle::Int)
    state = generate_synthetic_input(cycle)
    
    observe_world_local!(brain.pressures, state)
    
    generate_goals_local!(brain.goal_queue, brain.pressures, cycle, brain.memory.self_mod.drive_weights)
    schedule_goals_local!(brain.goal_queue)
    
    goal = select_goal_local!(brain.goal_queue)
    goal !== nothing && popfirst!(brain.goal_queue.active)
    
    thought = ITHERISCore.infer(brain, state)
    
    brain_state = Dict{String, Any}(
        "prediction" => thought.prediction,
        "observation" => ITHERISCore.encode_perception(state),
        "goal_target" => goal !== nothing ? goal.description : nothing,
        "drives" => brain.memory.drives,
        "cpu_load" => state["cpu_load"],
        "memory_usage" => state["memory_usage"]
    )
    reward = compute_reward_local(brain_state)
    
    ITHERISCore.learn!(brain, state, state, thought, reward, 0.0f0)
    
    # Call self-modification check periodically (like AutonomousRuntime does)
    if cycle % 100 == 0
        ITHERISCore.evaluate_self_modification!(brain)
    end
    
    empty!(brain.pressures.signals)
    
    return (cycle=cycle, reward=reward, goal=goal, gradient_status=ITHERISCore.get_gradient_status(brain.gradient_tracker))
end

# Main test runner
function run_metacognitive_horizon_test()
    brain = initialize_test_brain()
    
    initial_lr = brain.learning_rate
    initial_gamma = brain.gamma
    initial_drive_weights = copy(brain.memory.self_mod.drive_weights)
    
    println("\nInitial State:")
    println("  Learning Rate: $initial_lr")
    println("  Gamma: $initial_gamma")
    println("  Drive Weights: $initial_drive_weights")
    println("  ARCH_LOCK_CYCLES threshold: $(ITHERISCore.ARCH_LOCK_CYCLES)")
    println()
    
    checkpoint_cycles = [100, 500, 1000, 2500, 4999, 5000, 5001, 5100, 5500, 6000]
    results = []
    
    println("Running autonomous cycles...")
    
    for cycle in 1:ITHERISCore.ARCH_LOCK_CYCLES + 500
        result = run_monitored_cycle!(brain, cycle)
        push!(results, result)
        
        if cycle in checkpoint_cycles
            stats = ITHERISCore.get_gradient_stats(brain.gradient_tracker)
            stats_str = "Cycle $cycle: reward=$(round(result.reward, digits=4)) "
            stats_str *= "lr=$(round(brain.learning_rate, digits=6)) "
            stats_str *= "gamma=$(round(brain.gamma, digits=4)) "
            stats_str *= "status=$(result.gradient_status) "
            stats_str *= "dw=$(brain.memory.self_mod.drive_weights)"
            
            if cycle == ITHERISCore.ARCH_LOCK_CYCLES
                println(">>> AT ARCH_LOCK_CYCLES: evaluate_self_modification!() about to fire <<<")
            elseif cycle == ITHERISCore.ARCH_LOCK_CYCLES + 1
                last_update = brain.memory.self_mod.last_update_cycle
                if last_update > 0
                    println(">>> SUCCESS: Self-modification fired! Last update cycle: $last_update <<<")
                else
                    println("!!! WARNING: Self-modification did NOT fire at cycle $cycle !!!")
                end
            end
            
            println(stats_str)
        end
    end
    
    println("\n" * "=" ^ 70)
    println("FINAL ANALYSIS")
    println("=" ^ 70)
    
    final_lr = brain.learning_rate
    final_gamma = brain.gamma
    final_drive_weights = brain.memory.self_mod.drive_weights
    last_update_cycle = brain.memory.self_mod.last_update_cycle
    
    println("\nLearning Rate Evolution:")
    println("  Initial: $initial_lr -> Final: $final_lr")
    println("  Changed: $(initial_lr != final_lr)")
    
    println("\nGamma Evolution:")
    println("  Initial: $initial_gamma -> Final: $final_gamma")
    println("  Changed: $(initial_gamma != final_gamma)")
    
    println("\nDrive Weights Evolution:")
    for (k, v) in initial_drive_weights
        new_v = get(final_drive_weights, k, 0.0f0)
        println("  $k: $(initial_drive_weights[k]) -> $new_v (changed: $(initial_drive_weights[k] != new_v))")
    end
    
    println("\nSelf-Modification Status:")
    println("  Last Update Cycle: $last_update_cycle")
    println("  Fired: $(last_update_cycle >= ITHERISCore.ARCH_LOCK_CYCLES)")
    
    println("\nGradient Failure Tracker Status:")
    stats = ITHERISCore.get_gradient_stats(brain.gradient_tracker)
    println("  Failure Count: $(stats[:failure_count])")
    println("  Consecutive Failures: $(stats[:consecutive_failures])")
    println("  Circuit Breaker Tripped: $(stats[:is_tripped])")
    println("  Safe Mode Active: $(stats[:safe_mode_active])")
    
    test_passed = true
    reasons = String[]
    
    if last_update_cycle < ITHERISCore.ARCH_LOCK_CYCLES
        push!(reasons, "Self-modification did not fire after ARCH_LOCK_CYCLES")
        test_passed = false
    end
    
    if stats[:is_tripped]
        push!(reasons, "Circuit breaker tripped during test")
        test_passed = false
    end
    
    println("\n" * "=" ^ 70)
    if test_passed
        println("TEST PASSED: Metacognitive horizon reached without circuit breaker activation")
    else
        println("TEST FAILED:")
        for r in reasons
            println("  - $r")
        end
    end
    println("=" ^ 70)
    
    return test_passed
end

run_metacognitive_horizon_test()