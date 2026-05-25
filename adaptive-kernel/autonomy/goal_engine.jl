"""
# Autonomous Goal Engine - Phase 6 Implementation

Central orchestrator that transforms ITHERIS from a passive assistant
into a self-directed autonomous system.

Core Loop (100Hz):
    OBSERVE → GENERATE → SCHEDULE → SELECT → PLAN → EXECUTE → EVALUATE → LEARN

NEW: OTRA (Observe-Think-Act-Reflect) Loop for Goal-State autonomy:
    OBSERVE: Read SQLite memory for past experiences
    THINK: Generate plan to reach Goal Vector  
    ACT: Propose command to Warden
    REFLECT: On denial, log failure, adjust weights, generate new strategy

Integrates:
- StateObserver: System state monitoring
- GoalGenerator: Autonomous goal creation
- GoalScheduler: Priority-based goal queue
- Planner: HTN plan creation
- GoalExecutor: Safe execution with kernel approval
- GoalEvaluator: Result assessment
- GoalMemory: Strategic learning

Safety:
- Max 3 active goals (focus, not chaos)
- Max 50 proposals/day (rate limiting)
- All actions approved by Warden/Kernel
- LEP Veto Equation enforced
- Self-Correction layer for denied actions
"""

module GoalEngine

using Dates
using UUIDs

# Import all autonomy modules
include("AutonomyTypes.jl")
include("state_observer.jl")
include("goal_generator.jl")
include("goal_scheduler.jl")
include("planner.jl")
include("goal_executor.jl")
include("goal_evaluator.jl")
include("goal_memory.jl")

using .AutonomyTypes
using .StateObserver
using .GoalGenerator: generate, create_goal
using .GoalScheduler: schedule, next_goal, complete, fail, get_status as scheduler_status
using .Planner: create_plan, summarize, validate
using .GoalExecutor: execute, is_busy, get_stats as executor_stats
using .GoalEvaluator: evaluate, get_performance_summary
using .GoalMemory: store, get_recent, get_by_goal_type, learn, get_stats as memory_stats

# Import kernel interface for Warden/LEP validation
include("../kernel/kernel_interface.jl")
using .KernelInterface

# Import Goal-State module for OTRA loop
include("goal_state.jl")
using .GoalState

# Import OnlineLearning for self-correction feedback
include("../cognition/learning/OnlineLearning.jl")
using .OnlineLearning: process_warden_feedback!, generate_compliant_strategy!, 
                       calculate_new_weights!, autonomous_learning_loop

# ===== ENGINE STATE =====

mutable struct EngineRuntimeState
    running::Bool
    cycle_count::Int
    active_goals::Vector{Goal}
    last_cycle::DateTime
    start_time::DateTime

    EngineRuntimeState() = new(false, 0, Goal[], now(), now())
end

const _runtime_state = EngineRuntimeState()

# ===== PUBLIC API =====

export start, stop, run_cycle, get_status

"""
    start()

Start the autonomous goal engine.
This runs continuously until `stop()` is called.
"""
function start()
    println("=" ^ 60)
    println("🚀 ITHERIS Autonomous Goal Engine: Starting")
    println("=" ^ 60)

    # Initialize all subsystems
    KernelInterface.init()
    StateObserver.init()

    _runtime_state.running = true
    _runtime_state.start_time = now()

    println("[GoalEngine] Subsystems initialized")
    println("[GoalEngine] Loop interval: 0.01s (~100Hz)")
    println("[GoalEngine] Max active goals: $MAX_ACTIVE_GOALS")
    println("[GoalEngine] Daily proposal limit: $MAX_PROPOSALS_PER_DAY")

    # Run the main orchestration loop
    try
        run_orchestration_loop!()
    catch e
        println("[GoalEngine] Error in main loop: $e")
        @error "Goal Engine error" exception=e
    finally
        _runtime_state.running = false
        println("[GoalEngine] Engine stopped")
    end
end

"""
    stop()

Stop the goal engine gracefully.
"""
function stop()
    println("[GoalEngine] Stop requested...")
    _runtime_state.running = false
end

"""
    get_status() -> Dict{String, Any}

Get current engine status and metrics.
"""
function get_status()::Dict{String, Any}
    scheduler_status = GoalScheduler.get_status()
    executor_stats = GoalExecutor.get_stats()
    memory_stats = GoalMemory.get_stats()

    return Dict(
        "running" => _runtime_state.running,
        "cycle_count" => _runtime_state.cycle_count,
        "uptime_seconds" => round(Int, (now() - _runtime_state.start_time).value / 1000),
        "active_goals" => length(_runtime_state.active_goals),
        "scheduler" => scheduler_status,
        "executor" => executor_stats,
        "memory" => memory_stats
    )
end

"""
    run_cycle() -> Bool

Execute a single goal engine cycle.
Returns true if a goal was processed, false otherwise.
"""
function run_cycle()::Bool
    _runtime_state.cycle_count += 1
    cycle = _runtime_state.cycle_count

    # Step 1: OBSERVE - Get system state
    state = StateObserver.observe()

    # Log every 100 cycles
    if cycle % 100 == 0
        println("[GoalEngine] Cycle $cycle - CPU: $(state.cpu_load)%, Mem: $(state.memory_usage)%")
    end

    # Step 2: GENERATE - Create goals from observations
    new_goals = GoalGenerator.generate(StateObserver.observe_dict())

    if !isempty(new_goals)
        println("[GoalEngine] Generated $(length(new_goals)) new goals")
    end

    # Step 3: SCHEDULE - Add to priority queue
    scheduled_count = 0
    for goal in new_goals
        if GoalScheduler.schedule(goal)
            scheduled_count += 1
        end
    end

    # Step 4: SELECT - Get next goal from queue
    if GoalExecutor.is_busy()
        # Executor is busy, skip this cycle
        return false
    end

    goal = GoalScheduler.next_goal()
    if goal === nothing
        # No goals ready
        return false
    end

    # Track active goal
    push!(_runtime_state.active_goals, goal)

    # Step 5: PLAN - Create execution plan
    plan = Planner.create_plan(goal)

    if isempty(plan.steps)
        println("[GoalEngine] No plan available for goal: $(goal.name)")
        GoalScheduler.fail(goal.id, "No plan available")
        filter!(g -> g.id != goal.id, _runtime_state.active_goals)
        return false
    end

    println("[GoalEngine] Executing goal: $(goal.name) with $(length(plan.steps)) steps")

    # Capture state before execution for evaluation
    state_before = StateObserver.observe_dict()

    # Step 6-7: EXECUTE - Run plan with kernel approval
    result = GoalExecutor.execute(plan, KernelInterface)

    # Capture state after execution
    state_after = StateObserver.observe_dict()

    # Step 8: EVALUATE - Assess results
    evaluation = GoalEvaluator.evaluate(goal, plan, result, state_before, state_after)

    println("[GoalEngine] Goal $(goal.name) - Success: $(result.success), Score: $(round(evaluation.overall_score, digits=2))")

    # Step 9: LEARN - Store experience
    GoalMemory.store(goal, plan, result, evaluation)

    # Mark goal as completed or failed
    if result.success
        GoalScheduler.complete(goal.id)
    else
        error_msg = isempty(result.error_messages) ? "Execution failed" : result.error_messages[1]
        GoalScheduler.fail(goal.id, error_msg)
    end

    # Remove from active list
    filter!(g -> g.id != goal.id, _runtime_state.active_goals)

    # Periodic learning every 100 cycles
    if cycle % 100 == 0
        learnings = GoalMemory.learn()
        if !isempty(learnings)
            println("[GoalEngine] Learning update: $(length(learnings)) goal types analyzed")
        end
    end

    return true
end

# ===== INTERNAL FUNCTIONS =====

"""
    run_orchestration_loop!()

Main 100Hz orchestration loop.
"""
function run_orchestration_loop!()
    while _runtime_state.running
        try
            run_cycle()
        catch e
            println("[GoalEngine] Error in cycle $(_runtime_state.cycle_count): $e")
            @error "Cycle error" exception=e
        end

        # 100Hz = 0.01s sleep
        sleep(0.01)
    end
end

# ===== OTRA LOOP - Goal-State Autonomous Loop =====

"""
    run_otra_loop(goal_vector::String; cycles::Int=100)

Run the OTRA (Observe-Think-Act-Reflect) autonomous loop for Goal-State autonomy.
This implements the self-correction layer with Warden feedback.

# Arguments
- `goal_vector`: The desired end-state (e.g., "Maintain memory optimization...")
- `cycles`: Maximum iterations

# Returns
- Dict with status and learning metrics
"""
function run_otra_loop(goal_vector::String; cycles::Int=100)::Dict{String, Any}
    println("[GoalEngine] Starting OTRA loop for: $goal_vector")
    
    result = Dict{String, Any}(
        "goal" => goal_vector,
        "cycles_executed" => 0,
        "denials" => 0,
        "recoveries" => 0,
        "final_status" => "timeout"
    )
    
    for cycle in 1:cycles
        result["cycles_executed"] = cycle
        
        # Check self-correction cool-down
        if SelfCorrection.check_status()
            println("[OTRA] Cool-down in progress, waiting...")
            sleep(1.0)
            continue
        end
        
        # OBSERVE: Read SQLite memory
        observation = GoalState.observe(GoalState.GoalVector(goal_vector))
        println("[OTRA] OBSERVE: $(length(observation.past_experiences)) experiences, $(length(observation.known_patterns)) patterns")
        
        # THINK: Generate plan to reach goal
        proposal = GoalState.think(observation, GoalState.GoalVector(goal_vector))
        println("[OTRA] THINK: $(length(proposal.action_sequence)) actions, confidence=$(round(proposal.confidence, digits=2))")
        
        # ACT: Propose to Warden
        success, message, exec_result = GoalState.act(proposal)
        println("[OTRA] ACT: success=$success")
        
        # REFLECT: Handle denial with self-correction
        if !success
            result["denials"] += 1
            println("[OTRA] REFLECT: Denied - $message")
            
            # Log the denial into learnings table
            GoalState.reflect(true, get(exec_result, "step_1", Dict()), message)
            
            # Process through OnlineLearning for weight adjustment
            state = OnlineLearning.LearningState()
            brain = OnlineLearning.IncrementalBrain()
            
            feedback = OnlineLearning.process_warden_feedback!(brain, state, 
                                                              get(exec_result, "step_1", Dict()),
                                                              Dict("approved" => false, "reason" => message))
            
            if feedback["learned"]
                result["recoveries"] += 1
                println("[OTRA] Self-corrected: generating compliant strategy")
            end
        else
            result["final_status"] = "achieved"
            println("[OTRA] Goal achieved!")
            break
        end
    end
    
    return result
end

"""
    start_otra(goal_vector::String; cycles::Int=100)

Start the OTRA autonomous loop with a Goal Vector.
"""
function start_otra(goal_vector::String; cycles::Int=100)
    println("=" ^ 60)
    println(" ITHERIS Phase 6 - OTRA Autonomous Loop")
    println(" Goal Vector: $goal_vector")
    println("=" ^ 60)
    
    return run_otra_loop(goal_vector; cycles=cycles)
end

# Export new OTRA functions
export run_otra_loop, start_otra

end # module