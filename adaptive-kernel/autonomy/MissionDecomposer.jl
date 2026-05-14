# MissionDecomposer.jl - Philosophical Mission Decomposer
# Translates Mission Domains into Recursive Goal Chains
# Maps parsed domains to concrete task sequences for TaskPlanner

module MissionDecomposer

using Dates

# Import TaskPlanner for goal chain generation
include(joinpath(@__DIR__, "TaskPlanner.jl"))
using .TaskPlanner

# Import LinguisticInterface for domain definitions
include(joinpath(@__DIR__, "LinguisticInterface.jl"))
using .LinguisticInterface

# Import logging
include(joinpath(@__DIR__, "..", "src", "Logging.jl"))
using .ItherisLogging

export decompose_mission, get_domain_tasks, log_reasoning_chain

# ============================================================================
# DOMAIN TO TASK MAPPING
# ============================================================================

const DOMAIN_TASK_CHAINS = Dict(
    "STABILITY" => [
        "check_memory_usage",
        "optimize_gc",
        "check_disk_space"
    ],
    "SOVEREIGNTY" => [
        "verify_doctrine",
        "audit_logs",
        "check_warden_heartbeat"
    ],
    "CURIOSITY" => [
        "exec_recon",
        "update_hippocampus"
    ]
)

# ============================================================================
# MISSION DECOMPOSITION
# ============================================================================

"""
    decompose_mission(mission_text::String)::Dict

Decompose a natural language mission into a recursive goal chain.

The "Philosophical" Logic:
- STABILITY: System health and performance optimization
- SOVEREIGNTY: Security verification and doctrine enforcement
- CURIOSITY: Exploration and knowledge acquisition

# Arguments
- `mission_text::String`: Natural language mission statement

# Returns
- `Dict` with domain, tasks, plan, and decomposition metadata
"""
function decompose_mission(mission_text::String)::Dict
    # Parse the mission to identify domain
    parse_result = parse_mission(mission_text)

    domain = parse_result["domain"]
    confidence = parse_result["confidence"]

    # Get task chain for domain
    task_chain = get(DOMAIN_TASK_CHAINS, domain, String[])

    # Create TaskPlan using TaskPlanner
    plan = if !isempty(task_chain)
        # Create a synthetic intent for the domain
        domain_intent = "philosophical_$(lowercase(domain))"
        TaskPlan.plan_decomposition(domain_intent)
    else
        # Fallback for unknown domains
        fallback_plan = TaskPlan.TaskPlan(
            UUIDs.uuid4(),
            "unknown_mission",
            ["analyze_current_state", "identify_relevant_actions"],
            0,
            :pending,
            now()
        )
        fallback_plan
    end

    # Override the plan steps with domain-specific tasks if available
    if !isempty(task_chain)
        plan = TaskPlan.TaskPlan(
            plan.id,
            mission_text,  # Use original mission text as intent
            task_chain,    # Domain-specific tasks
            0,
            :pending,
            plan.created_at
        )
    end

    reasoning = "Mission mapped to $(domain) domain. Reason: keywords $(join(parse_result["keywords_matched"], ", "))."
    plan_desc = "Decomposing into: $(join(task_chain, ", "))"

    # Log reasoning chain
    log_reasoning_chain(mission_text, reasoning, plan_desc)

    result = Dict(
        "mission_text" => mission_text,
        "domain" => domain,
        "confidence" => confidence,
        "task_chain" => task_chain,
        "plan" => plan,
        "decomposed_at" => string(now()),
        "reasoning" => "Domain $(domain) mapped to $(length(task_chain)) philosophical tasks"
    )

    # Log the decomposition
    @info "MissionDecomposer: Mission decomposed" domain=domain tasks=length(task_chain) mission=mission_text
    # autonomy_log("Mission decomposed", Dict(
    #     "mission" => mission_text,
    #     "domain" => domain,
    #     "tasks" => task_chain,
    #     "confidence" => confidence
    # ))

    return result
end

"""
    get_domain_tasks(domain::String)::Vector{String}

Get the task chain associated with a specific domain.

# Arguments
- `domain::String`: Domain name (STABILITY, SOVEREIGNTY, CURIOSITY)

# Returns
- `Vector{String}`: Task chain for the domain
"""
function get_domain_tasks(domain::String)::Vector{String}
    return get(DOMAIN_TASK_CHAINS, domain, String[])
end

# ============================================================================
# EXPLANATION ENGINE
# ============================================================================

const COGNITION_LOG = joinpath(homedir(), ".itheris", "logs", "cognition.log")

"""
    log_reasoning_chain(input_text::String, inference::String, plan::String)

Log the reasoning chain for a mission to the cognition log.

# Arguments
- `input_text::String`: The original mission input
- `inference::String`: The inference reasoning
- `plan::String`: The planned decomposition
"""
function log_reasoning_chain(input_text::String, inference::String, plan::String)
    try
        mkpath(dirname(COGNITION_LOG))

        timestamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
        entry = """
$timestamp
Input: "$input_text"
Inference: $inference
Plan: $plan

"""

        open(COGNITION_LOG, "a") do f
            write(f, entry)
        end

        @debug "Reasoning chain logged to cognition.log"
    catch e
        @warn "Failed to log reasoning chain: $e"
    end
end

end  # module MissionDecomposer