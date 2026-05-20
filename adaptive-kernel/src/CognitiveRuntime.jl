module CognitiveRuntime

using Dates
using Serialization

include("../kernel/Kernel.jl")
using .Kernel

include("../brain/Brain.jl")
using .Brain

include("../kernel/ipc/SocketConnector.jl")
using .SocketConnector

const DEFAULT_STATE_DIR = joinpath(homedir(), ".itheris", "state")

const CAPABILITY_CANDIDATES = Dict{String, Dict{String, Any}}(
    "observe_cpu" => Dict("id" => "observe_cpu", "risk" => "low", "cost" => 0.1, "confidence" => 0.8),
    "list_processes" => Dict("id" => "list_processes", "risk" => "low", "cost" => 0.1, "confidence" => 0.8),
    "garbage_collect" => Dict("id" => "garbage_collect", "risk" => "medium", "cost" => 0.2, "confidence" => 0.7),
    "optimize_disk" => Dict("id" => "optimize_disk", "risk" => "medium", "cost" => 0.2, "confidence" => 0.7),
    "log_status" => Dict("id" => "log_status", "risk" => "low", "cost" => 0.05, "confidence" => 0.9),
)

const BRAIN_ACTION_MAP = Dict{String, String}(
    "analyze" => "observe_cpu",
    "optimize" => "optimize_disk",
    "protect" => "log_status",
    "explore" => "list_processes",
    "rest" => "log_status",
    "communicate" => "log_status",
)

mutable struct RuntimeState
    kernel::Kernel.KernelState
    brain::Union{Brain.JarvisBrain, Nothing}
    socket_state::SocketConnector.SocketState
    cycle_count::Int
    brain_driven_cycles::Int
    fallback_cycles::Int
    learning_attempts::Int
    learning_successes::Int
    checkpoint_interval::Int
end

_state_dir() = get(ENV, "ITHERIS_STATE_DIR", DEFAULT_STATE_DIR)
_kernel_state_file() = joinpath(_state_dir(), "kernel_state.enc")
_brain_buffer_file() = joinpath(_state_dir(), "brain_experience.bin")

function _ensure_state_dir()
    mkpath(_state_dir())
end

function _load_kernel_state!(kernel::Kernel.KernelState)
    _ensure_state_dir()
    try
        Kernel.load_kernel_state!(kernel; path=_kernel_state_file())
    catch e
        @warn "Kernel restore skipped" error=string(e)
    end
end

function _save_kernel_state!(kernel::Kernel.KernelState)
    _ensure_state_dir()
    try
        Kernel.save_kernel_state(kernel; path=_kernel_state_file())
    catch e
        @warn "Kernel checkpoint failed" error=string(e)
    end
end

function _load_brain_buffer!(brain::Brain.JarvisBrain)
    _ensure_state_dir()
    if !isfile(_brain_buffer_file())
        return
    end
    try
        data = open(_brain_buffer_file(), "r") do io
            deserialize(io)
        end
        if data isa Vector{Brain.Experience}
            brain.experience_buffer.experiences = data
            brain.experience_buffer.size = length(data)
            brain.experience_buffer.position = brain.experience_buffer.size % max(brain.experience_buffer.capacity, 1)
        end
    catch e
        @warn "Brain experience restore skipped" error=string(e)
    end
end

function _save_brain_buffer!(brain::Brain.JarvisBrain)
    _ensure_state_dir()
    try
        open(_brain_buffer_file(), "w") do io
            serialize(io, brain.experience_buffer.experiences)
        end
    catch e
        @warn "Brain experience checkpoint failed" error=string(e)
    end
end

function _build_perception(kernel::Kernel.KernelState)::Dict{String, Any}
    obs = kernel.world.observations
    confidence = Float32(get(kernel.self_metrics, "confidence", 0.8f0))
    energy = Float32(get(kernel.self_metrics, "energy", 1.0f0))
    severity = clamp(Float32(obs.cpu_load * 0.5f0 + obs.memory_usage * 0.5f0), 0.0f0, 1.0f0)
    threats = severity > 0.8f0 ? 1.0f0 : 0.0f0
    uptime_hours = Float32(time() / 3600.0)
    user_activity = 0.5f0
    return Dict{String, Any}(
        "cpu_load" => Float32(obs.cpu_load),
        "memory_usage" => Float32(obs.memory_usage),
        "disk_io" => Float32(obs.disk_io),
        "network_latency" => Float32(obs.network_latency),
        "overall_severity" => severity,
        "threats" => threats,
        "file_count" => obs.file_count,
        "process_count" => obs.process_count,
        "energy_level" => energy,
        "confidence" => confidence,
        "system_uptime_hours" => uptime_hours,
        "user_activity_level" => user_activity,
        "goal_context" => zeros(Float32, 8),
        "recent_rewards" => zeros(Float32, 10),
        "time_budget_ms" => 100.0f0
    )
end

function _brain_candidates(brain_output)::Vector{Dict{String, Any}}
    out = Dict{String, Any}[]
    
    # BrainOutput from original Brain.jl has `thought` field with action as Int
    # Map to action strings
    action_names = ["analyze", "optimize", "protect", "explore"]
    
    # Extract action from brain_output.thought.action
    action_idx = 1
    confidence = 0.5f0
    if hasproperty(brain_output, :thought) && brain_output.thought !== nothing
        # Thought has action as Int (1-4)
        action_idx = clamp(brain_output.thought.action, 1, length(action_names))
        confidence = max(0.1f0, min(0.95f0, brain_output.thought.probs !== nothing && !isempty(brain_output.thought.probs) ? 
            Float32(maximum(brain_output.thought.probs)) : 0.5f0))
    else
        confidence = Float32(get(brain_output, :confidence, 0.5f0))
    end
    
    action = action_names[action_idx]
    capability = get(BRAIN_ACTION_MAP, action, action)
    template = get(CAPABILITY_CANDIDATES, capability, CAPABILITY_CANDIDATES["log_status"])
    conf = clamp(confidence, 0.1f0, 1.0f0)
    
    push!(out, Dict(
        "id" => template["id"],
        "risk" => template["risk"],
        "cost" => template["cost"],
        "confidence" => conf,
    ))
    return out
end

function _permission_handler(risk::Float32)::Bool
    return risk <= Kernel.KERNEL_THRESHOLD
end

function _executor(socket_state::SocketConnector.SocketState, capability_id::String)::Dict{String, Any}
    request = Dict{String, Any}(
        "intent" => "execute_capability",
        "target" => capability_id,
        "params" => Dict{String, Any}(),
    )
    response = SocketConnector.send_action(request, socket_state)
    ok = get(response, "status", "error") == "sanctioned"
    return Dict{String, Any}(
        "success" => ok,
        "effect" => ok ? "Capability executed: $capability_id" : "Capability denied: $capability_id",
        "actual_confidence" => ok ? 0.9f0 : 0.1f0,
        "energy_cost" => ok ? 0.05f0 : 0.0f0,
        "error" => get(response, "error", nothing),
        "result" => get(response, "result", nothing),
    )
end

function _create_runtime_state()::RuntimeState
    kernel = Kernel.init_kernel(Dict{String, Any}(
        "goals" => [Dict("id" => "runtime", "description" => "Run sovereign cognitive cycles", "priority" => 0.9)],
        "observations" => Dict("cpu_load" => 0.1, "memory_usage" => 0.5, "disk_io" => 0.0, "network_latency" => 0.1),
        "identities" => ["human_operator"],
        "security_laws" => ["fail_closed"],
        "sockets" => ["/run/itheris/itheris_actions.sock"]
    ))
    _load_kernel_state!(kernel)

    brain = nothing
    try
        brain = Brain.create_brain(Brain.BrainConfig(
            confidence_threshold=0.5f0,
            advisory_mode=true,
            execution_bypass_blocked=true,
            fallback_to_heuristic=false,
            enable_training=true,
        ))
        _load_brain_buffer!(brain)
    catch e
        @warn "Brain unavailable; runtime will use fallback candidates" error=string(e)
    end

    checkpoint_interval = try
        parse(Int, get(ENV, "ITHERIS_CHECKPOINT_INTERVAL", "25"))
    catch
        25
    end

    return RuntimeState(
        kernel,
        brain,
        SocketConnector.SocketState(),
        0,
        0,
        0,
        0,
        0,
        max(1, checkpoint_interval),
    )
end

function _learn!(rt::RuntimeState, prev_state::Vector{Float32}, action_id::String, result::Dict{String, Any})
    rt.brain === nothing && return
    rt.learning_attempts += 1
    reward = get(result, "success", false) ? 0.8f0 : -0.2f0
    next_state = _build_perception(rt.kernel)
    learned = Brain.learn_from_experience(rt.brain, prev_state, action_id, reward, next_state)
    if learned
        rt.learning_successes += 1
    end
end

function get_integration_stats(rt::RuntimeState)::Dict{String, Any}
    cycles = max(rt.cycle_count, 1)
    return Dict{String, Any}(
        "cycles" => rt.cycle_count,
        "brain_driven_cycles" => rt.brain_driven_cycles,
        "fallback_cycles" => rt.fallback_cycles,
        "brain_ratio" => rt.brain_driven_cycles / cycles,
        "learning_attempts" => rt.learning_attempts,
        "learning_successes" => rt.learning_successes,
        "learning_success_ratio" => rt.learning_successes / max(rt.learning_attempts, 1),
    )
end

function evaluate_cognitive_acceptance(rt::RuntimeState; target_brain_ratio::Float64=0.95)::Dict{String, Any}
    stats = get_integration_stats(rt)
    brain_ratio = Float64(stats["brain_ratio"])
    has_checkpoints = isfile(_kernel_state_file()) || isfile(_brain_buffer_file())
    return Dict{String, Any}(
        "brain_ratio_ok" => brain_ratio >= target_brain_ratio,
        "brain_ratio" => brain_ratio,
        "target_brain_ratio" => target_brain_ratio,
        "memory_checkpoint_ok" => has_checkpoints,
        "learning_triggered_ok" => stats["learning_attempts"] > 0,
        "cycles" => stats["cycles"],
    )
end

function run_cognitive_cycles!(rt::RuntimeState, n::Int; sleep_seconds::Float64=0.0)
    n <= 0 && return rt
    for _ in 1:n
        rt.cycle_count += 1
        perception = _build_perception(rt.kernel)

        candidates = Dict{String, Any}[]
        if rt.brain !== nothing
            try
                brain_output = Brain.infer_brain(rt.brain, perception)
                candidates = _brain_candidates(brain_output)
                rt.brain_driven_cycles += 1
            catch e
                @warn "Brain inference failed in cycle; using fallback candidate" error=string(e)
            end
        end

        if isempty(candidates)
            rt.fallback_cycles += 1
            candidates = [CAPABILITY_CANDIDATES["observe_cpu"]]
        end

        kernel_result = Kernel.step_once(
            rt.kernel,
            candidates,
            cap -> _executor(rt.socket_state, cap),
            _permission_handler;
            verify_fn=(cap, token) -> Dict{String, Any}("success" => token !== nothing),
        )

        # Handle fail-closed: step_once returns (nothing, action, result) when denied
        new_kernel, action, result = kernel_result
        if new_kernel === nothing
            @warn "Kernel entered fail-closed state - stopping cycles"
            break  # Exit the loop when fail-closed
        end
        # Update kernel state for next cycle
        rt.kernel = new_kernel
        _learn!(rt, perception, action.capability_id, result)

        if rt.cycle_count % rt.checkpoint_interval == 0
            _save_kernel_state!(rt.kernel)
            if rt.brain !== nothing
                _save_brain_buffer!(rt.brain)
            end
        end

        sleep_seconds > 0 && sleep(sleep_seconds)
    end
    return rt
end

function run_cognitive_runtime(; sleep_seconds::Float64=2.0)
    rt = _create_runtime_state()
    @info "Cognitive runtime started" checkpoint_interval=rt.checkpoint_interval

    while true
        run_cognitive_cycles!(rt, 1; sleep_seconds=0.0)

        # Aggressive GC every 10 cycles for low-spec hardware (4GB RAM)
        if rt.cycle_count % 10 == 0
            GC.gc()
            @debug "Memory optimization: GC triggered" cycle=rt.cycle_count free_mb=round(Int, Sys.free_memory() / 1024^2)
        end

        if rt.cycle_count % 20 == 0
            ratio = rt.brain_driven_cycles / max(rt.cycle_count, 1)
            @info "Cognitive integration stats" cycle=rt.cycle_count brain_ratio=round(ratio, digits=3) fallback_cycles=rt.fallback_cycles
        end

        sleep(sleep_seconds)
    end
end

function create_runtime_state()::RuntimeState
    return _create_runtime_state()
end

export RuntimeState, create_runtime_state, run_cognitive_runtime, run_cognitive_cycles!, get_integration_stats, evaluate_cognitive_acceptance

"""
    run_single_cycle!(rt::RuntimeState)

Run one cognitive cycle without sleeping. Useful for integrated mode convergence.
"""
function run_single_cycle!(rt::RuntimeState)::RuntimeState
    return run_cognitive_cycles!(rt, 1; sleep_seconds=0.0)
end

export run_single_cycle!

end # module
