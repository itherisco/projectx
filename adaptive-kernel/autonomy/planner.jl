"""
# Goal Planner Module

Converts goals into execution plans using Hierarchical Task Network (HTN) decomposition.

Each plan step contains:
- action: String (what to do)
- required_capability: Symbol (which capability is needed)
- expected_result: String (what we expect to happen)
- risk_level: Symbol (:low, :medium, :high)

Uses types from AutonomyTypes for consistency.
"""

module Planner

using Dates
using UUIDs

# Import shared types
include("AutonomyTypes.jl")
using .AutonomyTypes

# Re-export types for convenience
export Plan, PlanStep, Goal, create_plan, summarize, validate, estimate_duration

# Goal to capability mapping (HTN domain)
const GOAL_DECOMPOSITION = Dict{Symbol, Vector{PlanStep}}(
    :run_self_diagnostic => [
        PlanStep("check_system_logs", :read_logs, "Identify any errors in logs", :low),
        PlanStep("verify_processes", :check_processes, "Confirm all critical processes running", :low),
        PlanStep("check_memory_usage", :observe_memory, "Report memory usage", :low),
    ],
    :optimize_runtime => [
        PlanStep("analyze_system_metrics", :observe_cpu, "Identify CPU bottlenecks", :low),
        PlanStep("identify_bottlenecks", :analyze_logs, "Find performance issues", :low),
        PlanStep("adjust_parameters", :configure_system, "Apply optimizations", :medium),
    ],
    :compress_memory => [
        PlanStep("analyze_memory", :observe_memory, "Identify memory-heavy objects", :low),
        PlanStep("gc_collect", :trigger_gc, "Run garbage collection", :medium),
        PlanStep("verify_improvement", :observe_memory, "Confirm memory freed", :low),
    ],
    :cleanup_logs => [
        PlanStep("analyze_log_size", :read_logs, "Check log file sizes", :low),
        PlanStep("archive_old_logs", :write_file, "Archive logs older than 7 days", :medium),
        PlanStep("delete_archived", :delete_files, "Remove archived logs", :high),
    ],
    :verify_security => [
        PlanStep("check_open_ports", :observe_network, "Verify expected ports only", :low),
        PlanStep("verify_capabilities", :check_permissions, "Confirm capability whitelist", :low),
        PlanStep("audit_recent_actions", :read_logs, "Check for suspicious activity", :medium),
    ],
    :index_new_knowledge => [
        PlanStep("scan_knowledge_base", :read_files, "Find new documents", :low),
        PlanStep("update_index", :index_documents, "Add to search index", :medium),
    ],
    :update_embeddings => [
        PlanStep("export_data", :read_files, "Get current embeddings", :low),
        PlanStep("recompute_embeddings", :compute_embeddings, "Generate new vectors", :high),
        PlanStep("update_store", :write_file, "Save updated embeddings", :medium),
    ],
    :check_disk_space => [
        PlanStep("scan_filesystems", :observe_filesystem, "Check disk usage", :low),
        PlanStep("identify_large_files", :read_files, "Find space consumers", :low),
    ],
    :backup_state => [
        PlanStep("serialize_state", :read_files, "Capture current state", :medium),
        PlanStep("write_backup", :write_file, "Write to backup location", :medium),
    ],
    :explore_optimizations => [
        PlanStep("analyze_system_state", :observe_system, "Gather comprehensive metrics", :low),
        PlanStep("identify_improvements", :analyze_performance, "Find optimization opportunities", :low),
        PlanStep("test_optimizations", :benchmark, "Validate improvements safely", :medium),
    ],
)

"""
Create an execution plan for a goal.
Returns empty plan if goal type is not supported.
"""
function create_plan(goal::Goal)::Plan
    steps = get(GOAL_DECOMPOSITION, goal.name, PlanStep[])

    description = "Plan for $(goal.name): $(goal.description)"
    estimated_duration = estimate_duration(steps)

    return Plan(
        uuid4(),
        goal.id,
        goal.name,
        description,
        steps;
        estimated_duration=estimated_duration
    )
end

"""
Get a human-readable plan summary.
"""
function summarize(plan::Plan)::String
    step_names = [step.action for step in plan.steps]
    return "Plan $(plan.id) for $(plan.goal_name): $(join(step_names, " → "))"
end

"""
Validate that a plan has all required steps.
"""
function validate(plan::Plan)::Bool
    return !isempty(plan.steps)
end

"""
Estimate total execution time for a plan.
"""
function estimate_duration(steps::Vector{PlanStep})::Float64
    total = 0.0
    for step in steps
        # Base time + risk factor
        base_time = 5.0  # 5 seconds base
        risk_factor = step.risk_level == :high ? 2.0 : step.risk_level == :medium ? 1.5 : 1.0
        total += base_time * risk_factor
    end
    return total
end

"""
Estimate duration for a Plan object.
"""
function estimate_duration(plan::Plan)::Float64
    return estimate_duration(plan.steps)
end

end # module
