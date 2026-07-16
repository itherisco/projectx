"""
# Kernel Interface Module

Direct module interface replacing HTTP for internal communication.
Ensures the kernel remains the sovereignty gate for all actions.
"""

using Dates
using UUIDs

# Kernel state tracking
mutable struct KernelState
    approved_count::Int
    rejected_count::Int
    event_log::Vector{Dict{String, Any}}
    blacklisted_actions::Set{String}
    max_event_log::Int
    
    KernelState() = new(0, 0, Dict{String, Any}[], Set{String}(), 1000)
end

const _kernel_state = KernelState()

"""
Get the current system state directly from the kernel.
This replaces HTTP calls to localhost:8080/status
"""
function get_system_state()::Dict{String, Any}
    return Dict(
        "timestamp" => now(),
        "load" => Sys.loadavg()[1],
        "mem_free" => Sys.free_memory() / 2^30,
        "mem_total" => Sys.total_memory() / 2^30,
        "cpu_count" => Sys.CPU_THREADS,
        "approved_actions" => _kernel_state.approved_count,
        "rejected_actions" => _kernel_state.rejected_count,
        "process_id" => getpid(),
        "uptime_seconds" => time()
    )
end

"""
Request kernel approval for an action.
This is the sovereignty gate - all autonomous actions must pass through here.

Returns: (approved::Bool, reason::String)
"""
function approve_action(action::Dict{String, Any})::Tuple{Bool, String}
    action_name = get(action, "name", "")
    action_type = get(action, "type", "")
    
    if action_name in _kernel_state.blacklisted_actions
        _record_decision(action, false, "Blacklisted action")
        return false, "Action is blacklisted for security"
    end
    
    if action_type == "http_request"
        target = get(action, "target", "")
        if occursin("localhost", lowercase(target)) || occursin("127.0.0.1", lowercase(target))
            _record_decision(action, false, "Blocked self-referential HTTP")
            return false, "Security: Self-referential HTTP calls are prohibited"
        end
    end
    
    if action_type == "shell"
        cmd = get(action, "command", "")
        dangerous_patterns = ["rm -rf /", "dd if=", ":(){:|:&};:", "mkfs", "shutdown", "reboot"]
        for pattern in dangerous_patterns
            if occursin(pattern, cmd)
                _record_decision(action, false, "Dangerous shell pattern blocked")
                return false, "Security: Dangerous shell command blocked"
            end
        end
    end
    
    _record_decision(action, true, "Approved")
    return true, "Authorized"
end

function execute_capability(capability::String, params::Dict{String, Any}=Dict{String, Any}())::Dict{String, Any}
    result = Dict{String, Any}(
        "capability" => capability,
        "params" => params,
        "timestamp" => now(),
        "success" => true,
        "result" => "Capability '$capability' executed",
        "error" => nothing
    )
    _kernel_state.approved_count += 1
    return result
end

function record_event(event::Dict{String, Any})
    push!(_kernel_state.event_log, merge(event, Dict("timestamp" => now(), "id" => string(uuid4()))))
    if length(_kernel_state.event_log) > _kernel_state.max_event_log
        popfirst!(_kernel_state.event_log)
    end
end

function get_recent_events(limit::Int=50)::Vector{Dict{String, Any}}
    return _kernel_state.event_log[max(1, end-limit+1):end]
end

function kernel_init()
    _kernel_state.approved_count = 0
    _kernel_state.rejected_count = 0
    _kernel_state.event_log = Dict{String, Any}[]
    println("[KernelInterface] Initialized - HTTP self-calls disabled")
end

# Internal function
function _record_decision(action::Dict{String, Any}, approved::Bool, reason::String)
    if approved
        _kernel_state.approved_count += 1
    else
        _kernel_state.rejected_count += 1
    end
    record_event(Dict("type" => "approval_decision", "action" => action, "approved" => approved, "reason" => reason))
end