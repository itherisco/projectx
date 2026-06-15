# planning/Planning.jl - PDDL-style planning with temporal constraints
# Provides formal planning capabilities for the neuro-symbolic system

module Planning

using Dates

export Plan, PlanStep, TemporalConstraint, PlanningProblem,
       generate_plan, validate_plan, explain_plan,
       add_step!, set_deadline!, check_temporal_feasibility,
       create_temporal_constraint, get_plan_status, PlanStatus

# ============================================================================
# ENUMS
# ============================================================================

@enum PlanStatus begin
    NOT_STARTED
    IN_PROGRESS
    COMPLETED
    FAILED
    BLOCKED
    CANCELLED
end

# ============================================================================
# CORE STRUCTURES
# ============================================================================

"""
    TemporalConstraint - Time-related constraint on plan steps
"""
mutable struct TemporalConstraint
    kind::Symbol  # :deadline, :duration, :precedence, :resource
    target::String  # target step ID or resource name
    start_time::Union{DateTime, Nothing}
    end_time::Union{DateTime, Nothing}
    min_duration_ms::Int  # minimum duration in milliseconds
    max_duration_ms::Int  # maximum duration
    required_before::Union{String, Nothing}  # precedence constraint
end

TemporalConstraint(kind::Symbol, target::String) = 
    TemporalConstraint(kind, target, nothing, nothing, 0, typemax(Int), nothing)

"""
    PlanStep - Single step in a plan
"""
mutable struct PlanStep
    id::String
    action::String
    params::Dict{String, Any}
    status::PlanStatus
    start_time::Union{DateTime, Nothing}
    end_time::Union{DateTime, Nothing}
    urgency::Float32  # [0,1] - temporal urgency
    resources::Vector{String}
end

PlanStep(action::String; params::Dict{String, Any}=Dict{String, Any}(), urgency::Float32=0.5f0) = 
    PlanStep(fact_uuid(), action, params, NOT_STARTED, nothing, nothing, urgency, String[])

function fact_uuid()::String
    return bytes2hex(rand(UInt8, 16))
end

"""
    Plan - Complete plan with steps and constraints
"""
mutable struct Plan
    id::String
    goal::String
    steps::Vector{PlanStep}
    constraints::Vector{TemporalConstraint}
    created::DateTime
    deadline::Union{DateTime, Nothing}
    status::PlanStatus
    confidence::Float32
end

Plan(goal::String) = Plan(fact_uuid(), goal, PlanStep[], TemporalConstraint[], now(), nothing, NOT_STARTED, 0.8f0)

# ============================================================================
# PLANNING OPERATIONS
# ============================================================================

"""
    generate_plan(goal::String, available_actions::Vector{Dict{String, Any}})::Plan
Generate a plan to achieve a goal using available actions.
Uses heuristic: select actions that maximize progress toward goal.
"""
function generate_plan(goal::String, available_actions::Vector{Dict{String, Any}})::Plan
    plan = Plan(goal)
    
    # Phase 1: Select initial actions based on goal keywords
    action_priority = Dict{String, Float32}()
    
    # Heuristics mapping goal types to preferred actions
    if occursin("monitor", goal) || occursin("observe", goal)
        action_priority["observe_cpu"] = 0.9f0
        action_priority["list_processes"] = 0.7f0
    end
    
    if occursin("optimize", goal) || occursin("improve", goal)
        action_priority["optimize_disk"] = 0.8f0
        action_priority["garbage_collect"] = 0.6f0
    end
    
    if occursin("protect", goal) || occursin("secure", goal)
        action_priority["log_status"] = 0.9f0
    end
    
    # Add steps for high-priority actions
    for action_dict in available_actions
        action_id = get(action_dict, "id", get(action_dict, "action", ""))
        priority = get(action_dict, "priority", get(action_dict, "confidence", 0.0))
        
        if priority > 0.5f0 && haskey(action_priority, action_id)
            step = PlanStep(action_id; urgency=Float32(priority))
            push!(plan.steps, step)
        end
    end
    
    # Add default steps if no specific matches
    if isempty(plan.steps)
        push!(plan.steps, PlanStep("log_status"; urgency=0.5f0))
    end
    
    plan.status = IN_PROGRESS
    return plan
end

"""
    add_step!(plan::Plan, action::String; kwargs...)::PlanStep
Add a step to an existing plan.
"""
function add_step!(plan::Plan, action::String; 
                   urgency::Float32=0.5f0, 
                   params::Dict{String, Any}=Dict{String, Any}())::PlanStep
    step = PlanStep(action; urgency=urgency, params=params)
    push!(plan.steps, step)
    return step
end

"""
    set_deadline!(plan::Plan, deadline::DateTime)
Set deadline for a plan.
"""
function set_deadline!(plan::Plan, deadline::DateTime)
    plan.deadline = deadline
    plan.constraints = TemporalConstraint[]
    push!(plan.constraints, TemporalConstraint(:deadline, plan.id, nothing, deadline, 0, 0, nothing))
end

"""
    create_temporal_constraint(kind::Symbol, target::String; kwargs...)::TemporalConstraint
Create a temporal constraint.
"""
function create_temporal_constraint(kind::Symbol, target::String;
                                  start_time::Union{DateTime, Nothing}=nothing,
                                  end_time::Union{DateTime, Nothing}=nothing,
                                  min_duration_ms::Int=0,
                                  max_duration_ms::Int=typemax(Int),
                                  required_before::Union{String, Nothing}=nothing)::TemporalConstraint
    return TemporalConstraint(kind, target, start_time, end_time, min_duration_ms, max_duration_ms, required_before)
end

# ============================================================================
# VALIDATION AND EXPLANATION
# ============================================================================

"""
    validate_plan(plan::Plan, context::Dict{String, Any})::Tuple{Bool, Vector{String}}
Validate plan against context (resources, time, constraints).
Returns (valid, list_of_issues).
"""
function validate_plan(plan::Plan, context::Dict{String, Any})::Tuple{Bool, Vector{String}}
    issues = String[]
    
    # Check temporal feasibility
    if plan.deadline !== nothing
        now_time = now()
        if now_time > plan.deadline
            push!(issues, "Plan deadline already passed")
        end
    end
    
    # Check resources
    available_resources = get(context, "resources", String[])
    for step in plan.steps
        for resource in step.resources
            if !(resource in available_resources)
                push!(issues, "Missing resource: $resource for step $(step.id)")
            end
        end
    end
    
    # Check constraints
    for constraint in plan.constraints
        if constraint.kind == :duration
            # Would validate duration against estimated step time
        end
    end
    
    return (isempty(issues), issues)
end

"""
    check_temporal_feasibility(plan::Plan, current_time::DateTime)::Tuple{Bool, String}
Check if plan can complete before deadline given current time.
"""
function check_temporal_feasibility(plan::Plan, current_time::DateTime)::Tuple{Bool, String}
    plan.deadline === nothing && return (true, "No deadline set")
    
    remaining_time_ms = Dates.value(plan.deadline - current_time)
    estimated_duration_ms = length(plan.steps) * 2000  # 2s per step estimate
    
    if estimated_duration_ms > remaining_time_ms
        return (false, "Estimated duration ($(estimated_duration_ms / 1000)s) exceeds remaining time ($(remaining_time_ms / 1000 / 3600) hours)")
    end
    
    return (true, "Plan is temporally feasible")
end

"""
    explain_plan(plan::Plan)::String
Generate natural language explanation of plan.
"""
function explain_plan(plan::Plan)::String
    confidence_pct = round(Int, plan.confidence * 100)
    deadline_str = plan.deadline !== nothing ? " (deadline: $(plan.deadline))" : ""
    status_str = string(plan.status)
    
    explanation = "Plan for '$(plan.goal)' ($(status_str)$(deadline_str))\n"
    confidence_info = "Confidence: $(confidence_pct)%\n"
    
    explanation *= "Steps:\n"
    for (i, step) in enumerate(plan.steps)
        step_status = string(step.status)
        explanation *= "  $i. $(step.action) [$(step_status), urgency=$(step.urgency)]\n"
    end
    
    return explanation
end

"""
    get_plan_status(plan::Plan)::PlanStatus
Get current status of plan.
"""
function get_plan_status(plan::Plan)::PlanStatus
    return plan.status
end

# ============================================================================
# SYMBOLIC INTEGRATION
# ============================================================================

"""
    suggest_plan_from_rules(kb, goal::String, context::Dict{String, Any})::Plan
Generate plan from symbolic knowledge base rules.
"""
function suggest_plan_from_rules(kb, goal::String, context::Dict{String, Any})::Plan
    plan = Plan(goal)
    
    # This would query the knowledge base for relevant plans
    # For now, use heuristics
    if occursin("investigate", goal)
        add_step!(plan, "observe_cpu"; urgency=0.9f0)
        add_step!(plan, "list_processes"; urgency=0.7f0)
    end
    
    if occursin("optimize", goal)
        add_step!(plan, "observe_cpu"; urgency=0.5f0)
        add_step!(plan, "optimize_disk"; urgency=0.8f0)
    end
    
    return plan
end

end # module