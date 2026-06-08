# autonomy/GoalExecutor.jl - Goal-State Logic Execution Engine
# Executes autonomous goals by decomposing them into atomic actions
# Integrates with SuperNano for planning and Warden for action approval
# Part of the Goal-State Logic system (run.jl integration)
#
# SECURITY: Uses LEPToken for all autonomous action authorization to prevent
# the Julia brain from spoofing its own approval.

module GoalExecutor

using Dates
using Logging
using JSON
using SQLite

# LEPToken is loaded by run.jl before GoalExecutor is included.
# Use LEPToken functions via Main.LEPToken (the module loaded in Main scope)
# This avoids the LEPToken.LEPToken redefinition error when included twice

# Import SocketConnector for Warden communication
include(joinpath(@__DIR__, "..", "kernel", "ipc", "SocketConnector.jl"))
using .SocketConnector

export execute_autonomous_goal, get_system_metrics, AutonomousPlan, PlanStep
export prepare_memory_context, generate_plan, process_denial_feedback
export execute_autonomous_goal_with_warden, simulate_action_approval

# ============================================================================
# TYPES (compatible with AutonomyTypes if available)
# ============================================================================

"""
    PlanStep - A single atomic action in an autonomous plan
"""
mutable struct PlanStep
    id::Int
    command::String
    params::Dict{String, Any}
    status::Symbol  # :pending, :approved, :denied, :skipped
    warden_response::Union{Nothing, Dict}
end

"""
    AutonomousPlan - Complete plan for goal execution
"""
mutable struct AutonomousPlan
    goal::String
    steps::Vector{PlanStep}
    created_at::DateTime
    current_step_index::Int
end

# ============================================================================
# SYSTEM METRICS - Perception
# ============================================================================

"""
    get_system_metrics() -> Dict

Perception function that returns current system state for planning.
Returns metrics like RAM, load, and available resources.
"""
function get_system_metrics()
    try
        load_avg = Sys.loadavg()
        free_mem = Sys.free_memory()
        total_mem = Sys.total_memory()
        
        return Dict(
            "timestamp" => time(),
            "load_average" => load_avg,
            "free_memory_mb" => free_mem / 1024^2,
            "total_memory_mb" => total_mem / 1024^2,
            "memory_pressure" => free_mem / total_mem,
            "cpu_count" => Sys.CPU_THREADS
        )
    catch e
        @warn "Failed to get system metrics" error=e
        return Dict(
            "timestamp" => time(),
            "load_average" => (0.0, 0.0, 0.0),
            "free_memory_mb" => 0.0,
            "total_memory_mb" => 1.0,
            "memory_pressure" => 0.5,
            "cpu_count" => 1
        )
    end
end

# ============================================================================
# PREPARATION - Memory Context
# ============================================================================

"""
    prepare_memory_context() -> Vector{Dict}

Get recent experiences from SQLite memory for context-aware planning.
Uses SQLiteMemory module if available, otherwise returns empty context.
"""
function prepare_memory_context()
    try
        # Try to use SQLiteMemory if loaded in the parent module
        if isdefined(Main, :SQLiteMemory)
            experiences = SQLiteMemory.getRecentExperiences(limit=10)
            return [Dict(
                "prompt" => e.prompt,
                "action" => e.action,
                "success" => e.success
            ) for e in experiences]
        end
    catch e
        @debug "SQLiteMemory not available for context" error=e
    end
    return Dict[]
end

# ============================================================================
# PLANNING - Using SuperNano or fallback
# ============================================================================

"""
    generate_plan(state::Dict, goal::String; memory_context=Dict[]) -> AutonomousPlan

Generate an autonomous plan using available inference or fallback logic.
Queries compliance constraints to filter restricted actions.
"""
function generate_plan(state::Dict, goal::String; memory_context=Dict[])
    @info "[PLANNER] Generating plan for goal" goal=goal
    
    # Load compliance constraints to filter out restricted actions
    restrictions = _load_online_learning_restrictions()
    
    # Simple plan generation (would integrate with SuperNano if available)
    steps = parse_simple_plan(goal)
    
    # Filter steps against compliance constraints
    allowed_steps = _filter_by_constraints(
        [Dict("command" => s.command, "params" => s.params) for s in steps],
        restrictions
    )
    
    plan = AutonomousPlan(
        goal,
        PlanStep[],
        now(),
        1
    )
    
    for (i, step_dict) in enumerate(allowed_steps)
        push!(plan.steps, PlanStep(
            i,
            get(step_dict, "command", ""),
            get(step_dict, "params", Dict{String, Any}()),
            :pending,
            nothing
        ))
    end
    
    @info "[PLANNER] Generated plan with steps" step_count=length(plan.steps)
    return plan
end

# Helper to safely access OnlineLearning functions
function _load_online_learning_restrictions()
    try
        if isdefined(Main, :OnlineLearning)
            return OnlineLearning.load_compliance_constraints(min_confidence=0.9)
        end
    catch e
        @debug "OnlineLearning not available" error=e
    end
    return String[]
end

function _filter_by_constraints(steps, restrictions)
    allowed = []
    for step in steps
        step_dict = step isa Dict ? step : Dict("command" => string(step))
        is_restricted = false
        for pattern in restrictions
            if occursin(pattern, JSON.json(step_dict))
                is_restricted = true
                break
            end
        end
        if !is_restricted
            push!(allowed, step)
        end
    end
    return allowed
end

"""
    parse_simple_plan(goal::String) -> Vector{PlanStep}

Parse goal into simple plan steps using keyword matching.
"""
function parse_simple_plan(goal::String)
    steps = PlanStep[]
    step_id = 1
    
    goal_lower = lowercase(goal)
    
    # Simple rule-based planning
    if occursin("memory", goal_lower) || occursin("optimize", goal_lower)
        push!(steps, PlanStep(step_id, "check_memory_usage", Dict("goal" => goal), :pending, nothing))
        step_id += 1
        push!(steps, PlanStep(step_id, "optimize_gc", Dict("goal" => goal), :pending, nothing))
        step_id += 1
    end
    
    if occursin("security", goal_lower) || occursin("verify", goal_lower)
        push!(steps, PlanStep(step_id, "verify_doctrine", Dict("goal" => goal), :pending, nothing))
        step_id += 1
        push!(steps, PlanStep(step_id, "audit_logs", Dict("goal" => goal), :pending, nothing))
        step_id += 1
    end
    
    if occursin("explore", goal_lower) || occursin("learn", goal_lower)
        push!(steps, PlanStep(step_id, "exec_recon", Dict("goal" => goal), :pending, nothing))
        step_id += 1
        push!(steps, PlanStep(step_id, "update_hippocampus", Dict("goal" => goal), :pending, nothing))
        step_id += 1
    end
    
    # Default step if no patterns matched
    if isempty(steps)
        push!(steps, PlanStep(1, "analyze_and_plan", Dict("goal" => goal), :pending, nothing))
    end
    
    return steps
end

# ============================================================================
# FEEDBACK INTEGRATION
# ============================================================================

"""
    process_denial_feedback(failed_action::Dict, reason::String)

Process a denied action through the Compliance Learning Protocol.
"""
function process_denial_feedback(failed_action::Dict, reason::String)
    println("🛡️ [LEARNING] Compliance constraint integrated: $reason")
    try
        if isdefined(Main, :OnlineLearning)
            OnlineLearning.ingest_denial_into_memory(failed_action, reason)
        end
    catch e
        @debug "OnlineLearning ingest failed" error=e
    end
    return true
end

# ============================================================================
# MAIN GOAL EXECUTION LOOP
# ============================================================================

"""
    execute_autonomous_goal(goal::String; max_iterations::Int=10, governor_sleep::Float64=2.0)

Main Goal-State Logic loop implementing the architecture:
1. Perception: Get system metrics
2. Planning: Generate plan with memory context
3. Action: Execute via Warden (simulated - would integrate with actual Warden)
4. Feedback: Denied actions stored as constraints via OnlineLearning

This creates a stabilizing loop where the system learns from failures.
"""
function execute_autonomous_goal(goal::String; max_iterations::Int=10, governor_sleep::Float64=2.0)
    println("🧠 [AUTONOMY] Targeting Goal: $goal")
    
    for iteration in 1:max_iterations
        println("\n[ITERATION] $iteration/$max_iterations")
        
        # 1. Perception
        state = get_system_metrics()
        println("   [PERCEPTION] System load: $(round(state["load_average"][1], digits=2))")
        
        # 2. Planning
        memory_context = prepare_memory_context()
        plan = generate_plan(state, goal, memory_context=memory_context)
        
        if isempty(plan.steps)
            println("   [PLANNER] No valid steps after compliance filtering")
            break
        end
        
        # 3. Action Execution (simulated - would integrate with Warden)
        step_executed = false
        for step in plan.steps
            println("   ⚙️ [ACTION] Executing: $(step.command)")
            
            # In a real implementation, this would call WardenSocket.request(step)
            # For now, simulate success for demonstration
            approved = simulate_action_approval(step)
            
            if approved
                println("   ✅ [GOAL] Action Successful.")
                step.status = :approved
                step_executed = true
            else
                # 4. Feedback Integration - Compliance Learning Protocol Triggered
                println("   🛡️ [LEARNING] Compliance protocol triggered")
                process_denial_feedback(
                    Dict("command" => step.command, "params" => step.params),
                    "Action denied by policy"
                )
                println("   [LEARNING] Breaking to re-plan with new constraint")
                break
            end
        end
        
        if !step_executed
            println("   [ITERATION] Stopped due to denied action - re-planning")
        else
            println("   [ITERATION] Completed successfully")
        end
        
        # Governor to prevent hyper-looping
        sleep(governor_sleep)
    end
    
    println("\n[COMPLETE] Goal execution finished after $max_iterations iterations")
end

"""
    simulate_action_approval(step::PlanStep) -> Bool

Simulate action approval (placeholder for Warden integration).
In production, this would integrate with WardenSocket.
"""
function simulate_action_approval(step::PlanStep)
    # Simulate approval for demonstration
    # In production: return Warden.request(step).approved
    return true
end

# ============================================================================
# WARDEN-INTEGRATED EXECUTION (Phase 4A)
# ============================================================================

"""
    execute_autonomous_goal_with_warden(goal::String, socket_state::SocketConnector.SocketState; max_iterations::Int=10, governor_sleep::Float64=2.0)

Execute autonomous goal with Warden authorization via LEP tokens.
This version uses real cryptographic token verification.

# Arguments
- `goal::String`: The goal to execute
- `socket_state::SocketConnector.SocketState`: Socket connection to Warden
- `max_iterations::Int`: Maximum execution iterations
- `governor_sleep::Float64`: Sleep interval between iterations

# Returns
- Nothing (prints progress to stdout)
"""
function execute_autonomous_goal_with_warden(goal::String, socket_state::SocketConnector.SocketState; max_iterations::Int=10, governor_sleep::Float64=2.0)
    println("🧠 [AUTONOMY] Targeting Goal (with Warden): $goal")
    
    for iteration in 1:max_iterations
        println("\n[ITERATION] $iteration/$max_iterations")
        
        # 1. Perception
        state = get_system_metrics()
        println("   [PERCEPTION] System load: $(round(state["load_average"][1], digits=2))")
        
        # 2. Planning
        memory_context = prepare_memory_context()
        plan = generate_plan(state, goal, memory_context=memory_context)
        
if isempty(plan.steps)
            println("   [PLANNER] No valid steps after compliance filtering")
            sleep(5)
            continue
        end

        # 3. Action Execution with LEP token authorization
        step_executed = false
        for step in plan.steps
            println("   ⚙️ [ACTION] Executing: $(step.command)")
            
            # Generate LEP token for this action
            params = Dict("command" => step.command, "goal" => goal)
            token = LEPToken.generate_lep(step.command, params; risk_level="Low")
            
            # Verify token before sending (sanity check)
            if !LEPToken.verify_lep_signature(token)
                println("   🚫 [SECURITY] LEP token verification failed - skipping")
                continue
            end
            
            # Send to Warden with LEP token
            action = Dict(
                "intent" => "execute_capability",
                "target" => step.command,
                "params" => step.params,
                "requested_by" => "julia_autonomy",
                "flow_token" => LEPToken.serialize_lep(token)
            )
            
            response = SocketConnector.send_action(action, socket_state)
            
            if get(response, "status", "error") == "sanctioned"
                println("   ✅ [GOAL] Action sanctioned by Warden")
                step.status = :approved
                step_executed = true
            else
                # 4. Feedback Integration
                println("   🛡️ [LEARNING] Compliance protocol triggered")
                reason = get(response, "error", "Action denied by policy")
                process_denial_feedback(
                    Dict("command" => step.command, "params" => step.params),
                    reason
                )
                println("   [LEARNING] Breaking to re-plan with new constraint")
                break
            end
        end
        
        if !step_executed
            println("   [ITERATION] Stopped due to denied action - re-planning")
        else
            println("   [ITERATION] Completed successfully")
        end
        
        # Governor with crash safety - 5s cooldown on failure
        sleep(governor_sleep)
    end
    
    println("\n[COMPLETE] Goal execution finished after $max_iterations iterations")
end

end # module GoalExecutor