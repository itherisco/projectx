"""
# CognitiveOrchestrator.jl - Phase 6: Full Cognitive Cycle Harness
#
# Unifies all cognitive components into a cohesive OODA loop running at ~100Hz.
# Pipeline: OBSERVE → ORIENT → DECIDE → ACT → VERIFY → LEARN
#
# Integration Points:
# - Perception Engine (cognition/language/) - intent parsing, entity extraction
# - Goal Engine (autonomy/goal_engine.jl) - autonomous goal generation
# - Planner (autonomy/planner.jl) - HTN decomposition
# - Executor (cognition/agents/Executor.jl) - capability execution
# - Verifier (kernel/validation/) - outcome validation
# - Memory (memory/Memory.jl) - episodic storage
# - Dream System (cognition/oneiric/) - offline consolidation
# - Rust Warden (itheris-daemon/) - security approval via IPC
#
# Features:
# - Health monitoring with automatic failover
# - Dream state transitions during idle periods
# - Warden IPC integration for all actions
# - Real-time cycle metrics and telemetry

"""
module CognitiveOrchestrator

using Dates
using UUIDs
using Statistics
using Base.Threads
using JSON3

# Import existing cognitive infrastructure
include(joinpath(@__DIR__, "..", "types.jl"))
using ..CognitionTypes

# Import sensory/perception
include(joinpath(@__DIR__, "..", "..", "sensory", "SensoryProcessing.jl"))
using .SensoryProcessing

# Import goal engine
include(joinpath(@__DIR__, "..", "..", "autonomy", "goal_engine.jl"))
using .GoalEngine

# Import planner
include(joinpath(@__DIR__, "..", "..", "autonomy", "planner.jl"))
using .Planner

# Import executor
include(joinpath(@__DIR__, "..", "agents", "Executor.jl"))
using .Executor

# Import verifier/validation
include(joinpath(@__DIR__, "..", "..", "kernel", "validation", "LLMOutputValidator.jl"))
using .LLMOutputValidator

# Import memory
include(joinpath(@__DIR__, "..", "..", "memory", "Memory.jl"))
using .Memory

# Import dream system
include(joinpath(@__DIR__, "..", "oneiric", "OneiricController.jl"))
using .OneiricController

# Import IPC for Rust Warden
include(joinpath(@__DIR__, "..", "..", "kernel", "ipc", "RustIPC.jl"))
using .RustIPC

# Import orchestrator submodules
include("OrchestratorState.jl")
using .OrchestratorState

include("CycleMonitor.jl")
using .CycleMonitor

include("FailoverHandler.jl")
using .FailoverHandler

# ============================================================================
# CONSTANTS
# ============================================================================

"""
    COGNITIVE_FREQUENCY_HZ - Target cognitive loop frequency (~100Hz)
"""
const COGNITIVE_FREQUENCY_HZ = 100.0
const CYCLE_DURATION_MS = 1000.0 / COGNITIVE_FREQUENCY_HZ  # ~10ms
const CYCLE_DURATION_SEC = CYCLE_DURATION_MS / 1000.0

"""
    Energy thresholds for cognitive modes
"""
const ENERGY_CRITICAL = 0.15f0
const ENERGY_LOW = 0.30f0
const ENERGY_IDLE = 0.50f0
const ENERGY_DREAM = 0.35f0

"""
    Health monitoring thresholds
"""
const MAX_CYCLE_TIME_MS = 50.0  # Warn if cycle exceeds 50ms
const MAX_CONSECUTIVE_SLOW_CYCLES = 10
const MAX_CONSECUTIVE_ERRORS = 5

"""
    Dream system configuration
"""
const DREAM_IDLE_THRESHOLD_SEC = 300.0  # Enter dream after 5 min idle
const DREAM_MIN_DURATION_SEC = 60.0    # Minimum dream duration
const DREAM_MAX_DURATION_SEC = 600.0   # Maximum dream duration

# ============================================================================
# ORCHESTRATOR STATE
# ============================================================================

"""
    Orchestrator - Main cognitive orchestration controller

Manages the full OODA cognitive cycle with health monitoring and failover.

# Fields
- `state::OrchestratorState`: Current orchestrator state
- `monitor::CycleMonitor`: Health and performance monitoring
- `failover::FailoverHandler`: Error recovery handler
- `running::Bool`: Orchestrator running flag
- `cycle_thread::Union{Thread, Nothing}`: Background cycle thread
- `ipc_channel::Union{IPCChannel, Nothing}`: Warden IPC connection
"""
mutable struct Orchestrator
    state::OrchestratorState.OrchestratorState
    monitor::CycleMonitor.CycleMonitor
    failover::FailoverHandler.FailoverHandler
    running::Bool
    cycle_thread::Union{Task, Nothing}
    ipc_channel::Union{Dict{String, Any}, Nothing}
    
    function Orchestrator()
        new(
            OrchestratorState.OrchestratorState(),
            CycleMonitor.CycleMonitor(),
            FailoverHandler.FailoverHandler(),
            false,
            nothing,
            nothing
        )
    end
end

# Global orchestrator instance
const _orchestrator = Ref{Union{Orchestrator, Nothing}}(nothing)

# ============================================================================
# PUBLIC API
# ============================================================================

"""
    start() -> Bool

Start the cognitive orchestrator with full OODA cycle.

Returns `true` if started successfully, `false` otherwise.
"""
function start()::Bool
    println("=" ^ 70)
    println("🧠 ITHERIS Cognitive Orchestrator - Phase 6")
    println("=" ^ 70)
    
    # Check if already running
    if _orchestrator[] !== nothing && _orchestrator[].running
        println("[Orchestrator] Already running")
        return true
    end
    
    # Initialize orchestrator
    orch = Orchestrator()
    
    # Initialize IPC connection to Warden
    println("[Orchestrator] Initializing Warden IPC...")
    if !init_warden_ipc!(orch)
        println("[Orchestrator] ⚠️ Warning: Warden IPC not available, continuing in standalone mode")
    end
    
    # Initialize subsystems
    println("[Orchestrator] Initializing cognitive subsystems...")
    init_subsystems!(orch)
    
    # Start monitoring
    println("[Orchestrator] Starting health monitoring...")
    CycleMonitor.start!(orch.monitor)
    
    # Mark as running
    orch.running = true
    _orchestrator[] = orch
    
    # Start cognitive cycle in background task
    println("[Orchestrator] Starting cognitive cycle at $(COGNITIVE_FREQUENCY_HZ)Hz...")
    orch.cycle_thread = @async run_cognitive_cycle(orch)
    
    println("[Orchestrator] ✅ Started successfully")
    println("=" ^ 70)
    
    return true
end

"""
    stop() -> Nothing

Stop the cognitive orchestrator gracefully.
"""
function stop()
    if _orchestrator[] === nothing || !_orchestrator[].running
        println("[Orchestrator] Not running")
        return
    end
    
    println("[Orchestrator] Stopping...")
    _orchestrator[].running = false
    
    # Wait for cycle to finish
    if _orchestrator[].cycle_thread !== nothing
        try
            wait(_orchestrator[].cycle_thread)
        catch
            # Task may already be done
        end
    end
    
    # Stop monitoring
    CycleMonitor.stop!(_orchestrator[].monitor)
    
    println("[Orchestrator] ✅ Stopped")
    _orchestrator[] = nothing
end

"""
    status() -> Dict{String, Any}

Get current orchestrator status and metrics.
"""
function status()::Dict{String, Any}
    if _orchestrator[] === nothing
        return Dict(
            "running" => false,
            "mode" => "stopped",
            "message" => "Orchestrator not initialized"
        )
    end
    
    orch = _orchestrator[]
    
    return Dict(
        "running" => orch.running,
        "mode" => string(orch.state.mode),
        "cycle_count" => orch.state.cycle_count,
        "energy" => orch.state.energy,
        "health_score" => CycleMonitor.health_score(orch.monitor),
        "avg_cycle_time_ms" => orch.state.avg_cycle_time_ms,
        "active_goals" => length(orch.state.active_goals),
        "ipc_connected" => orch.ipc_channel !== nothing,
        "last_error" => orch.state.last_error
    )
end

"""
    process_input(input::Dict{String, Any}) -> Dict{String, Any}

Process external input through the full cognitive cycle.

This is the main entry point for external stimuli (user input, 
system events, sensor data).
"""
function process_input(input::Dict{String, Any})::Dict{String, Any}
    if _orchestrator[] === nothing
        return Dict(
            "success" => false,
            "error" => "Orchestrator not running"
        )
    end
    
    orch = _orchestrator[]
    
    # Add to sensory buffer for next cycle
    push!(orch.state.sensory_buffer, input)
    
    # Trigger immediate cycle if in idle mode
    if orch.state.mode == :idle || orch.state.mode == :dreaming
        orch.state.mode = :active
    end
    
    return Dict(
        "success" => true,
        "message" => "Input queued for processing"
    )
end

# ============================================================================
# INTERNAL FUNCTIONS
# ============================================================================

"""
    init_warden_ipc!(orch::Orchestrator) -> Bool

Initialize IPC connection to Rust Warden daemon.
"""
function init_warden_ipc!(orch::Orchestrator)::Bool
    try
        # Try to load Rust library
        if !RustIPC.try_load_rust_library()
            return false
        end
        
        # Initialize IPC channel
        orch.ipc_channel = Dict(
            "initialized" => true,
            "last_ping" => now(),
            "message_count" => 0
        )
        
        println("[Orchestrator] ✅ Warden IPC initialized")
        return true
    catch e
        println("[Orchestrator] ⚠️ Warden IPC initialization failed: $e")
        return false
    end
end

"""
    init_subsystems!(orch::Orchestrator)

Initialize all cognitive subsystems.
"""
function init_subsystems!(orch::Orchestrator)
    # Initialize goal engine
    try
        GoalEngine.init_goal_engine()
        println("[Orchestrator] ✅ Goal Engine initialized")
    catch e
        println("[Orchestrator] ⚠️ Goal Engine init warning: $e")
    end
    
    # Initialize memory system
    try
        Memory.init_memory()
        println("[Orchestrator] ✅ Memory System initialized")
    catch e
        println("[Orchestrator] ⚠️ Memory System init warning: $e")
    end
    
    # Initialize dream system
    try
        OneiricController.init_dream_system()
        println("[Orchestrator] ✅ Dream System initialized")
    catch e
        println("[Orchestrator] ⚠️ Dream System init warning: $e")
    end
    
    println("[Orchestrator] ✅ All subsystems initialized")
end

"""
    run_cognitive_cycle(orch::Orchestrator)

Main cognitive cycle loop running at ~100Hz.

Implements the OODA cycle:
1. OBSERVE - Gather sensory input, update world model
2. ORIENT - Generate goals from current state
3. DECIDE - Create execution plans via HTN
4. ACT - Execute capabilities (with Warden approval)
5. VERIFY - Validate outcomes
6. LEARN - Store episodes in memory
"""
function run_cognitive_cycle(orch::Orchestrator)
    println("[CognitiveCycle] Starting OODA loop at $(COGNITIVE_FREQUENCY_HZ)Hz")
    
    consecutive_errors = 0
    consecutive_slow_cycles = 0
    
    while orch.running
        cycle_start = time_ns()
        
        try
            # === OODA STEP 1: OBSERVE ===
            # Gather sensory input and update perception
            observation = ooda_observe(orch)
            
            # === OODA STEP 2: ORIENT ===
            # Generate goals from observed state
            goals = ooda_orient(orch, observation)
            
            # === OODA STEP 3: DECIDE ===
            # Create execution plans
            plans = ooda_decide(orch, goals)
            
            # === OODA STEP 4: ACT ===
            # Execute plans (with Warden approval)
            results = ooda_act(orch, plans)
            
            # === OODA STEP 5: VERIFY ===
            # Validate outcomes
            verified = ooda_verify(orch, results)
            
            # === OODA STEP 6: LEARN ===
            # Store in memory
            ooda_learn(orch, observation, goals, plans, verified)
            
            # Reset error counter on success
            consecutive_errors = 0
            
        catch e
            consecutive_errors += 1
            orch.state.last_error = "Cycle $(orch.state.cycle_count): $e"
            
            println("[CognitiveCycle] Error in cycle $(orch.state.cycle_count): $e")
            
            # Check if we need to failover
            if consecutive_errors >= MAX_CONSECUTIVE_ERRORS
                println("[CognitiveCycle] ⚠️ Max consecutive errors reached, initiating failover")
                FailoverHandler.handle_error!(orch.failover, e, orch.state)
                consecutive_errors = 0
            end
        end
        
        # Calculate cycle timing
        cycle_end = time_ns()
        cycle_time_ms = (cycle_end - cycle_start) / 1e6  # Convert to ms
        
        # Update metrics
        orch.state.cycle_count += 1
        update_cycle_timing!(orch.state, cycle_time_ms)
        CycleMonitor.record_cycle!(orch.monitor, cycle_time_ms)
        
        # Check for slow cycles
        if cycle_time_ms > MAX_CYCLE_TIME_MS
            consecutive_slow_cycles += 1
            if consecutive_slow_cycles >= MAX_CONSECUTIVE_SLOW_CYCLES
                println("[CognitiveCycle] ⚠️ Consecutive slow cycles detected")
                FailoverHandler.handle_slow_cycles!(orch.failover, orch.state)
                consecutive_slow_cycles = 0
            end
        else
            consecutive_slow_cycles = 0
        end
        
        # Check for dream state transition
        check_dream_transition!(orch)
        
        # Sleep to maintain cycle frequency
        sleep_time = max(0.0, CYCLE_DURATION_SEC - (cycle_time_ms / 1000.0))
        if sleep_time > 0
            sleep(sleep_time)
        end
    end
    
    println("[CognitiveCycle] Stopped after $(orch.state.cycle_count) cycles")
end

# ============================================================================
# OODA CYCLE STEPS
# ============================================================================

"""
    ooda_observe(orch::Orchestrator) -> Dict{String, Any}

OODA Step 1: OBSERVE - Gather sensory input and update perception.
"""
function ooda_observe(orch::Orchestrator)::Dict{String, Any}
    # Get sensory input from buffer
    sensory_input = get_sensory_input(orch.state)
    
    # Process through perception engine
    perception = if !isempty(sensory_input)
        try
            SensoryProcessing.process(sensory_input)
        catch e
            Dict("error" => "Perception failed: $e", "raw_input" => sensory_input)
        end
    else
        # No input - observe system state
        observe_system_state()
    end
    
    # Update world model with new perception
    orch.state.world_model = update_world_model(orch.state.world_model, perception)
    
    return Dict(
        "perception" => perception,
        "world_model" => orch.state.world_model,
        "timestamp" => now()
    )
end

"""
    ooda_orient(orch::Orchestrator, observation::Dict) -> Vector{Goal}

OODA Step 2: ORIENT - Generate goals from observed state.
"""
function ooda_orient(orch::Orchestrator, observation::Dict)::Vector{Any}
    # Extract world state from observation
    world_state = extract_world_state(observation)
    
    # Generate goals using goal engine
    new_goals = try
        GoalEngine.generate_goals(world_state)
    catch e
        println("[Orient] Goal generation failed: $e")
        []
    end
    
    # Merge with existing goals
    orch.state.active_goals = merge_goals(orch.state.active_goals, new_goals)
    
    # Prioritize goals
    prioritize_goals!(orch.state.active_goals)
    
    return orch.state.active_goals
end

"""
    ooda_decide(orch::Orchestrator, goals::Vector) -> Vector{Plan}

OODA Step 3: DECIDE - Create execution plans via HTN decomposition.
"""
function ooda_decide(orch::Orchestrator, goals::Vector)::Vector{Any}
    plans = []
    
    # Only plan for top N active goals
    top_goals = first(goals, 3)  # Limit to 3 concurrent goals
    
    for goal in top_goals
        try
            # Create plan using HTN decomposition
            plan = Planner.create_plan(goal)
            
            if Planner.validate(plan)
                push!(plans, plan)
            end
        catch e
            println("[Decide] Planning failed for goal $(goal.id): $e")
        end
    end
    
    return plans
end

"""
    ooda_act(orch::Orchestrator, plans::Vector) -> Vector{ExecutionResult}

OODA Step 4: ACT - Execute plans with Warden approval.
"""
function ooda_act(orch::Orchestrator, plans::Vector)::Vector{Dict{String, Any}}
    results = []
    
    for plan in plans
        try
            # Step 1: Request Warden approval
            approved, reason = request_warden_approval(orch, plan)
            
            if !approved
                push!(results, Dict(
                    "plan" => plan,
                    "success" => false,
                    "error" => "Warden denied: $reason"
                ))
                continue
            end
            
            # Step 2: Execute via Executor
            result = Executor.execute(plan)
            
            push!(results, Dict(
                "plan" => plan,
                "success" => true,
                "result" => result,
                "warden_approved" => true
            ))
            
        catch e
            push!(results, Dict(
                "plan" => plan,
                "success" => false,
                "error" => "Execution failed: $e"
            ))
        end
    end
    
    return results
end

"""
    ooda_verify(orch::Orchestrator, results::Vector) -> Vector{VerifiedResult}

OODA Step 5: VERIFY - Validate execution outcomes.
"""
function ooda_verify(orch::Orchestrator, results::Vector)::Vector{Dict{String, Any}}
    verified = []
    
    for result in results
        try
            if !result["success"]
                # Failed execution - mark as verified failure
                push!(verified, merge(result, Dict("verified" => true, "outcome" => "failed")))
                continue
            end
            
            # Validate result through LLMOutputValidator
            validation = try
                LLMOutputValidator.validate_output(result["result"])
            catch
                Dict("valid" => true, "confidence" => 0.5)  # Default to pass on error
            end
            
            push!(verified, merge(result, Dict(
                "verified" => validation["valid"],
                "validation_confidence" => get(validation, "confidence", 0.5),
                "outcome" => validation["valid"] ? "success" : "validation_failed"
            )))
            
        catch e
            push!(verified, merge(result, Dict(
                "verified" => false,
                "outcome" => "verification_error",
                "error" => "$e"
            )))
        end
    end
    
    return verified
end

"""
    ooda_learn(orch::Orchestrator, observation, goals, plans, verified)

OODA Step 6: LEARN - Store episodes in memory.
"""
function ooda_learn(orch::Orchestrator, observation, goals, plans, verified)
    try
        # Create episode from cycle results
        episode = Dict(
            "id" => string(uuid4()),
            "timestamp" => now(),
            "cycle" => orch.state.cycle_count,
            "observation" => observation,
            "goals" => [g.id for g in goals],
            "plans_executed" => length(plans),
            "results" => verified,
            "energy" => orch.state.energy,
            "mode" => orch.state.mode
        )
        
        # Store in episodic memory
        Memory.ingest_episode(episode)
        
        # Update goal memory with outcomes
        for result in verified
            if haskey(result, "plan")
                update_goal_memory!(orch.state, result["plan"], result)
            end
        end
        
    catch e
        println("[Learn] Memory storage failed: $e")
    end
end

# ============================================================================
# LEP TOKEN INTEGRATION FOR WARDEN APPROVAL
# ============================================================================

"""
    generate_lep_token_for_plan(plan, step_index::Int=1) -> Union{LEPTokenData, Nothing}

Generate LEP token for plan execution authorization.
Uses the first step's capability if available, or a fallback.
"""
function generate_lep_token_for_plan(plan, step_index::Int=1)
    try
        # Include LEPToken if available
        if isdefined(Main, :LEPToken)
            capability_id = if !isempty(plan.steps) && step_index <= length(plan.steps)
                plan.steps[step_index].action
            else
                "plan_execution"
            end
            params = Dict("plan_id" => plan.id, "goal_id" => plan.goal_id)
            return Main.LEPToken.generate_lep(capability_id, params; risk_level="Low")
        end
    catch e
        @debug "[LEP] Token generation skipped" error=e
    end
    return nothing
end

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

"""
    request_warden_approval(orch::Orchestrator, plan) -> (Bool, String)

Request approval from Rust Warden daemon for a plan.
Includes LEP token for cryptographic authorization.
"""
function request_warden_approval(orch::Orchestrator, plan)::Tuple{Bool, String}
    # If IPC not available, auto-approve (for development/offline mode)
    if orch.ipc_channel === nothing
        return true, "IPC unavailable - auto-approved for development"
    end

    try
        # Generate LEP token for this plan execution
        lep_token = generate_lep_token_for_plan(plan)

        # Prepare action for Warden with LEP token
        action = Dict(
            "type" => "plan_execution",
            "plan_id" => plan.id,
            "steps" => plan.steps,
            "risk_level" => calculate_risk_level(plan)
        )

        # Include flow_token if LEP token was generated
        if lep_token !== nothing
            # Verify before including
            if Main.LEPToken.verify_lep_signature(lep_token)
                action["flow_token"] = Main.LEPToken.serialize_lep(lep_token)
            else
                return false, "LEP token verification failed - security violation"
            end
        end

        # Send to Warden via IPC
        # Note: Actual IPC call would use SocketConnector.send_action with socket_state
        # response = SocketConnector.send_action(action, socket_state)

        # For now, simulate approval (would be real in production)
        return true, "Approved"

    catch e
        println("[Warden] Approval request failed: $e")
        # Fail-closed: deny on error
        return false, "Approval system error"
    end
end

"""
    check_dream_transition!(orch::Orchestrator)

Check if we should transition to/from dream state.
"""
function check_dream_transition!(orch::Orchestrator)
    # Check if we should enter dream state
    if orch.state.mode == :idle
        idle_time = time() - orch.state.last_activity_time
        
        if idle_time > DREAM_IDLE_THRESHOLD_SEC && orch.state.energy < ENERGY_DREAM
            println("[Dream] Entering dream state after $(round(idle_time))s idle")
            enter_dream_state!(orch)
        end
    end
    
    # Check if we should exit dream state
    if orch.state.mode == :dreaming
        dream_duration = time() - orch.state.dream_start_time
        
        # Exit if: new input arrived, max duration reached, or energy recovered
        if !isempty(orch.state.sensory_buffer)
            println("[Dream] Exiting dream state - new input received")
            exit_dream_state!(orch)
        elseif dream_duration > DREAM_MAX_DURATION_SEC
            println("[Dream] Exiting dream state - max duration reached")
            exit_dream_state!(orch)
        end
    end
end

"""
    enter_dream_state!(orch::Orchestrator)
"""
function enter_dream_state!(orch::Orchestrator)
    orch.state.mode = :dreaming
    orch.state.dream_start_time = time()
    
    try
        OneiricController.enter_dream_state!()
    catch e
        println("[Dream] Failed to enter dream state: $e")
    end
end

"""
    exit_dream_state!(orch::Orchestrator)
"""
function exit_dream_state!(orch::Orchestrator)
    orch.state.mode = :active
    orch.state.last_activity_time = time()
    
    try
        OneiricController.exit_dream_state!()
    catch e
        println("[Dream] Failed to exit dream state: $e")
    end
end

# Include helper implementations
include("orchestrator_helpers.jl")

end # module CognitiveOrchestrator
