"""
goal_state.jl - Goal-State Definition for Autonomous Cortex Loop

The Cortex observes, thinks, acts, and reflects based on a Goal Vector.
This module implements the OTRA (Observe-Think-Act-Reflect) cognitive loop
with SQLite memory integration and Warden feedback learning.
"""

module GoalState

using Dates
using UUIDs
using SQLite

# Import shared types
include("AutonomyTypes.jl")
using .AutonomyTypes

# Import persistence
include("../persistence/SQLiteMemory.jl")
using .SQLiteMemory

# Import kernel interface for Warden/Kernel approval
include("../kernel/kernel_interface.jl")
using .KernelInterface

# Import self-correction module
include("../../legos/SelfCorrection.jl")
using .SelfCorrection

# ============================================================================
# TYPES
# ============================================================================

"""
    GoalVector

Represents the desired end-state for the autonomous system.
Example: "Maintain memory optimization and monitor network for unauthorized egress"
"""
struct GoalVector
    objective::String
    subobjectives::Vector{String}
    priority::Priority
    created_at::DateTime
    deadline::Union{DateTime, Nothing}
    
    function GoalVector(objective::String;
                       subobjectives::Vector{String}=String[],
                       priority::Priority=NORMAL,
                       deadline::Union{DateTime, Nothing}=nothing)
        if isempty(subobjectives)
            # Auto-decompose objective into subobjectives
            subobjectives = _decompose_objective(objective)
        end
        new(objective, subobjectives, priority, now(), deadline)
    end
end

"""
    Observation

Result of the OBSERVE phase - system state and learned knowledge.
"""
struct Observation
    timestamp::DateTime
    system_state::Dict{String, Any}
    past_experiences::Vector{Dict{String, Any}}
    known_patterns::Vector{Dict{String, Any}}
    restricted_zones::Vector{String}
end

"""
    PlanProposal

Result of the THINK phase - proposed action sequence.
"""
struct PlanProposal
    goal_vector::GoalVector
    action_sequence::Vector{Dict{String, Any}}
    confidence::Float64
    risk_assessment::Float64
    based_on_learnings::Vector{String}
end

# ============================================================================
# CONSTANTS
# ============================================================================

const DEFAULT_DB_PATH = SQLiteMemory.DEFAULT_DB_PATH
const MAX_RETRY_ATTEMPTS = 3

# ============================================================================
# OBSERVE PHASE
# ============================================================================

"""
    observe(goal_vector::GoalVector) -> Observation

OBSERVE: Read SQLite memory to understand past experiences and learned patterns.
Returns current system state and historical knowledge.
"""
function observe(goal_vector::GoalVector; db_path::String=DEFAULT_DB_PATH)::Observation
    # Get current system state
    system_state = KernelInterface.get_system_state()
    
    # Initialize database connection
    db = SQLiteMemory.init_memory_db(db_path)
    
    # Recall relevant experiences from memory (last 50)
    experiences = SQLiteMemory.getRecentExperiences(50; db_path=db_path)
    past_experiences = [
        Dict(
            "prompt" => e.prompt,
            "action" => e.action,
            "result" => e.result,
            "success" => e.success,
            "timestamp" => e.timestamp
        ) for e in experiences
    ]
    
    # Find relevant learned patterns
    pattern_query = join(goal_vector.subobjectives, " ")
    learnings = SQLiteMemory.findLearnings(pattern_query; 
                                          min_confidence=0.3, 
                                          limit=10,
                                          db_path=db_path)
    known_patterns = [
        Dict(
            "pattern" => l.pattern,
            "context" => l.context,
            "outcome" => l.outcome,
            "confidence" => l.confidence
        ) for l in learnings
    ]
    
    # Get restricted zones (learned avoidances)
    restricted_zones = SQLiteMemory.getRestrictedZones(db_path=db_path)
    
    return Observation(
        now(),
        system_state,
        past_experiences,
        known_patterns,
        restricted_zones
    )
end

# ============================================================================
# THINK PHASE
# ============================================================================

"""
    think(observation::Observation, goal_vector::GoalVector) -> PlanProposal

THINK: Generate a plan to reach the Goal Vector based on observations.
Uses past experiences and learned patterns to formulate strategy.
"""
function think(observation::Observation, goal_vector::GoalVector)::PlanProposal
    action_sequence = Dict{String, Any}[]
    based_on_learnings = String[]
    
    # Analyze restricted zones first
    for zone in observation.restricted_zones
        push!(based_on_learnings, "restricted_zone:$zone")
    end
    
    # Generate actions based on subobjectives
    for subobj in goal_vector.subobjectives
        action = _generate_action_for_subobjective(subobj, observation)
        if action !== nothing
            push!(action_sequence, action)
            if haskey(action, "based_on_learning")
                push!(based_on_learnings, action["based_on_learning"])
            end
        end
    end
    
    # Calculate confidence based on similar past experiences
    confidence = _calculate_confidence(observation, goal_vector)
    
    # Assess risk based on restricted zones and past failures
    risk_assessment = _calculate_risk(observation, goal_vector)
    
    return PlanProposal(
        goal_vector,
        action_sequence,
        confidence,
        risk_assessment,
        based_on_learnings
    )
end

"""
    _generate_action_for_subobjective(subobjective::String, observation::Observation)

Generate a specific action for a subobjective.
"""
function _generate_action_for_subobjective(subobjective::String, observation::Observation)::Union{Dict{String, Any}, Nothing}
    subobj_lower = lowercase(strip(subobjective))
    
    # Memory optimization actions
    if occursin("memory", subobj_lower)
        return Dict(
            "intent" => "OPTIMIZE_MEMORY",
            "target" => "memory_manager",
            "params" => Dict("action" => "consolidate"),
            "confidence_modifier" => 0.9
        )
    end
    
    # Network monitoring actions
    if occursin("network", subobj_lower) || occursin("egress", subobj_lower)
        return Dict(
            "intent" => "MONITOR_NETWORK",
            "target" => "network_monitor",
            "params" => Dict("monitor_type" => "egress"),
            "confidence_modifier" => 0.85
        )
    end
    
    # Default action - analyze and report
    return Dict(
        "intent" => "ANALYZE",
        "target" => "cortex",
        "params" => Dict("query" => subobjective),
        "confidence_modifier" => 0.7
    )
end

"""
    _calculate_confidence(observation::Observation, goal_vector::GoalVector) -> Float64

Calculate confidence based on past success rate for similar actions.
"""
function _calculate_confidence(observation::Observation, goal_vector::GoalVector)::Float64
    if isempty(observation.past_experiences)
        return 0.5
    end
    
    # Find similar past experiences
    similar_count = 0
    similar_success = 0
    
    for exp in observation.past_experiences
        for subobj in goal_vector.subobjectives
            if occursin(lowercase(subobj), lowercase(exp["prompt"])) ||
               occursin(lowercase(subobj), lowercase(exp["action"]))
                similar_count += 1
                similar_success += exp["success"] ? 1 : 0
                break
            end
        end
    end
    
    if similar_count == 0
        return 0.5
    end
    
    return similar_success / similar_count
end

"""
    _calculate_risk(observation::Observation, goal_vector::GoalVector) -> Float64

Calculate risk assessment based on restricted zones and past failures.
"""
function _calculate_risk(observation::Observation, goal_vector::GoalVector)::Float64
    base_risk = 0.1
    
    # Increase risk if there are restricted zones matching our objectives
    for zone in observation.restricted_zones
        for subobj in goal_vector.subobjectives
            if occursin(lowercase(zone), lowercase(subobj))
                base_risk += 0.3
            end
        end
    end
    
    # Increase risk based on past failures
    failure_count = count(e -> !e["success"], observation.past_experiences)
    base_risk += (failure_count / max(1, length(observation.past_experiences))) * 0.2
    
    return clamp(base_risk, 0.0, 1.0)
end

# ============================================================================
# ACT PHASE
# ============================================================================

"""
    act(proposal::PlanProposal) -> Tuple{Bool, String, Dict{String, Any}}

ACT: Propose the command to the Warden via KernelInterface.
Returns (success, message, full_result).
"""
function act(proposal::PlanProposal)::Tuple{Bool, String, Dict{String, Any}}
    results = Dict{String, Any}()
    
    for (idx, action) in enumerate(proposal.action_sequence)
        # Check against restricted zones
        action_str = string(action)
        for zone in proposal.goal_vector.objective  # Using cached observation via goal_vector
            # Zone check would normally use observation data
        end
        
        # Request kernel approval
        approved, reason = KernelInterface.approve_action(action)
        
        results["step_$idx"] = Dict(
            "action" => action,
            "approved" => approved,
            "reason" => reason
        )
        
        if !approved
            # Record the denial for learning
            _record_denial(action, reason)
            return (false, reason, results)
        end
        
        # Execute via kernel interface
        exec_result = KernelInterface.execute_capability(
            get(action, "target", "unknown"),
            get(action, "params", Dict{String, Any}())
        )
        
        results["step_$idx"]["result"] = exec_result
        
        if !get(exec_result, "success", false)
            return (false, get(exec_result, "error", "Execution failed"), results)
        end
    end
    
    return (true, "All actions completed successfully", results)
end

# ============================================================================
# REFLECT PHASE
# ============================================================================

"""
    reflect(denied::Bool, action::Dict{String, Any}, reason::String) -> Nothing

REFLECT: If the Warden denies the action, log failure, adjust weights, and generate new strategy.
"""
function reflect(denied::Bool, action::Dict{String, Any}, reason::String)::Nothing
    if !denied
        # Success - record positive reinforcement
        SelfCorrection.record_success()
        return
    end
    
    # Denied - record veto and learn
    SelfCorrection.record_veto()
    
    # Log the failure pattern into learnings table
    db = SQLiteMemory.init_memory_db(DEFAULT_DB_PATH)
    
    pattern = get(action, "intent", "UNKNOWN") * ":" * get(action, "target", "")
    SQLiteMemory.ingest_threat_pattern!(db, pattern, Float32(0.9))
    
    # Add to restricted zones if it's a permission/law violation
    if occursin("LEP", reason) || occursin("permission", lowercase(reason)) || 
       occursin("not sanctioned", lowercase(reason))
        SQLiteMemory.addRestrictedZone(
            pattern,
            "Auto-learned from Warden denial: $reason"
        )
    end
    
    println("[GoalState] Reflect: Learned from denial - $reason")
end

"""
    _record_denial(action::Dict{String, Any}, reason::String) -> Nothing

Record a denied action for learning purposes.
"""
function _record_denial(action::Dict{String, Any}, reason::String)::Nothing
    # Save to experiences for later analysis
    SQLiteMemory.saveExperience(
        "Autonomous action proposal",
        string(action),
        "DENIED: $reason";
        success=false,
        category="autonomy_denied"
    )
    
    # Emit stability pulse for TUI
    SelfCorrection.emit_stability_pulse()
end

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

"""
    _decompose_objective(objective::String) -> Vector{String}

Decompose a goal vector into subobjectives.
"""
function _decompose_objective(objective::String)::Vector{String}
    # Simple decomposition based on conjunctions
    parts = split(objective, r"[,&] "; limit=5)
    return [strip(p) for p in parts if !isempty(strip(p))]
end

"""
    run_autonomous_loop(goal_vector::GoalVector; max_cycles::Int=100) -> Bool

Run the complete OTRA loop for a specified number of cycles or until goal is achieved.
"""
function run_autonomous_loop(goal_vector::GoalVector; max_cycles::Int=100)::Bool
    println("[GoalState] Starting autonomous loop for: $(goal_vector.objective)")
    
    for cycle in 1:max_cycles
        if !SelfCorrection.check_status()  # Check if cooling down
            println("[GoalState] Cycle $cycle: Cool-down in progress, waiting...")
            sleep(1.0)
            continue
        end
        
        println("[GoalState] Cycle $cycle: OBSERVE → THINK → ACT → REFLECT")
        
        # OBSERVE
        observation = observe(goal_vector)
        println("[GoalState] OBSERVE: Found $(length(observation.past_experiences)) experiences, $(length(observation.known_patterns)) patterns")
        
        # THINK
        proposal = think(observation, goal_vector)
        println("[GoalState] THINK: Proposed $(length(proposal.action_sequence)) actions, confidence=$(round(proposal.confidence, digits=2))")
        
        # ACT
        success, message, results = act(proposal)
        println("[GoalState] ACT: Success=$success - $message")
        
        # REFLECT
        reflect(!success, get(results, "step_1", Dict()), message)
        
        if success
            println("[GoalState] Goal achieved in cycle $cycle")
            return true
        end
        
        sleep(0.1)  # Brief pause before next cycle
    end
    
    println("[GoalState] Max cycles reached without goal achievement")
    return false
end

# ============================================================================
# EXPORTS
# ============================================================================

export GoalVector, Observation, PlanProposal
export observe, think, act, reflect, run_autonomous_loop

end # module