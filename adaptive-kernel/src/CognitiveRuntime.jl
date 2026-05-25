module CognitiveRuntime
  
using Dates
using Serialization
using Random
using JSON3

include("../kernel/Kernel.jl")
using .Kernel

include("../brain/Brain.jl")
using .Brain

include("../kernel/ipc/SocketConnector.jl")
using .SocketConnector

# Include SuperNano for local inference
include(joinpath(@__DIR__, "..", "..", "julia llm", "SuperNano", "SuperNano.jl"))
using .SuperNano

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

# =============================================================================
# Runtime State with SuperNano Integration
# =============================================================================

# =============================================================================
# Pre-allocated Perception Struct for Zero-Allocation Hot Loops
# =============================================================================

mutable struct Perception
    cpu_load::Float32
    memory_usage::Float32
    disk_io::Float32
    network_latency::Float32
    overall_severity::Float32
    threats::Float32
    file_count::Int32
    process_count::Int32
    energy_level::Float32
    confidence::Float32
    system_uptime_hours::Float32
    user_activity_level::Float32
    goal_context::Vector{Float32}
    recent_rewards::Vector{Float32}
    time_budget_ms::Float32
end

function Perception()
    return Perception(
        0.0f0, 0.0f0, 0.0f0, 0.0f0, 0.0f0, 0.0f0,
        Int32(0), Int32(0),
        0.0f0, 0.0f0, 0.0f0, 0.0f0,
        zeros(Float32, 8), zeros(Float32, 10), 100.0f0
    )
end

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
    is_active::Bool

    # --- PRE-ALLOCATED BUFFERS (Zero-Allocation Hot Path) ---
    perception::Perception
    state_vec_buffer::Vector{Float32}
    prompt_buffer::IOBuffer
    request_buffer::Dict{String, Any}

    # --- SUPER NANO LOCAL INFERENCE STATE ---
    llm_interface::Union{Nothing, SuperNano.SuperNanoConfig}
    llm_params::Union{Nothing, NamedTuple}
    llm_config::SuperNano.SuperNanoConfig
    tokenizer::Union{Nothing, SuperNano.BPETokenizer.Tokenizer}
    hardware_profile::SuperNano.HardwareProfile
end

# Custom zero-allocation serialization for Perception struct
function JSON3.write(io::IO, p::Perception)
    JSON3.write(io, (
        cpu_load = p.cpu_load,
        memory_usage = p.memory_usage,
        disk_io = p.disk_io,
        network_latency = p.network_latency,
        overall_severity = p.overall_severity,
        threats = p.threats,
        file_count = p.file_count,
        process_count = p.process_count,
        energy_level = p.energy_level,
        confidence = p.confidence,
        system_uptime_hours = p.system_uptime_hours,
        user_activity_level = p.user_activity_level,
        goal_context = p.goal_context,
        recent_rewards = p.recent_rewards,
        time_budget_ms = p.time_budget_ms
    ))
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

"""
    _build_perception!(p::Perception, kernel::Kernel.KernelState)

In-place update of the Perception struct to eliminate heap allocations.
Reuses pre-allocated vectors and avoids fresh Dictionary creation.
"""
function _build_perception!(p::Perception, kernel::Kernel.KernelState)
    obs = kernel.world.observations

    # Direct field assignment (Zero-Allocation)
    p.cpu_load = Float32(obs.cpu_load)
    p.memory_usage = Float32(obs.memory_usage)
    p.disk_io = Float32(obs.disk_io)
    p.network_latency = Float32(obs.network_latency)

    confidence = Float32(get(kernel.self_metrics, "confidence", 0.8f0))
    energy = Float32(get(kernel.self_metrics, "energy", 1.0f0))

    p.overall_severity = clamp(Float32(p.cpu_load * 0.5f0 + p.memory_usage * 0.5f0), 0.0f0, 1.0f0)
    p.threats = p.overall_severity > 0.8f0 ? 1.0f0 : 0.0f0
    p.system_uptime_hours = Float32(time() / 3600.0)
    p.user_activity_level = 0.5f0
    p.file_count = Int32(obs.file_count)
    p.process_count = Int32(obs.process_count)
    p.energy_level = energy
    p.confidence = confidence

    # Note: goal_context and recent_rewards are mutated in-place if data is available.
    # Currently they remain as zeroed buffers.
    return p
end

"""
    _fill_state_vec!(vec::Vector{Float32}, p::Perception)

Utility to fill the pre-allocated state vector buffer from perception data.
"""
function _fill_state_vec!(vec::Vector{Float32}, p::Perception)
    # Extract first 5 scalar values for the brain's state vector
    vec[1] = p.cpu_load
    vec[2] = p.memory_usage
    vec[3] = p.disk_io
    vec[4] = p.network_latency
    vec[5] = p.overall_severity
    return vec
end

function _brain_candidates(brain_output)::Vector{Dict{String, Any}}
    out = Dict{String, Any}[]

    action_names = ["analyze", "optimize", "protect", "explore"]

    action_idx = 1
    confidence = 0.5f0
    if hasproperty(brain_output, :thought) && brain_output.thought !== nothing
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

# =============================================================================
# Step 1: Import and Global State Initialization
# =============================================================================

function _detect_hardware()::SuperNano.HardwareProfile
    return SuperNano.detect_hardware()
end

function _adaptive_config(hw::SuperNano.HardwareProfile)::SuperNano.SuperNanoConfig
    return SuperNano.adaptive_config(hw)
end

function _init_supernano!(state::RuntimeState)
    @info "🧠 [SUPERNANO] Initializing local inference engine..."

    # Detect hardware
    hw_profile = _detect_hardware()
    state.hardware_profile = hw_profile
    @info "⚙️ [SUPERNANO] Hardware profile locked: $hw_profile"

    # Create config based on hardware
    config = _adaptive_config(hw_profile)
    state.llm_config = config
    @info "⚙️ [SUPERNANO] Model config: $(config.embed_dim)d, $(config.num_layers)L, $(config.num_heads)h"

    # Initialize random params for testing (replace with model loading in production)
    rng = Random.MersenneTwister(42)
    params = SuperNano.init_params(rng, config)
    state.llm_params = params

    # Initialize tokenizer (BPE - will use byte fallback if not trained)
    state.tokenizer = nothing  # Will use byte fallback

    state.llm_interface = config
    @info "✅ [SUPERNANO] Local inference engine initialized"
end

function _boot_runtime()::RuntimeState
    @info "🧠 [BOOT] Initializing Sovereign Cortex..."

    # Detect your i5 hardware and enforce strict memory limits
    hw_profile = _detect_hardware()
    @info "⚙️ [SUPERNANO] Hardware profile locked: $hw_profile"

    # Initialize kernel
    kernel = Kernel.init_kernel(Dict{String, Any}("goals" => [Dict("id" => "runtime", "description" => "Run sovereign cognitive cycles", "priority" => 0.9)], "observations" => Dict("cpu_load" => 0.1, "memory_usage" => 0.5, "disk_io" => 0.0, "network_latency" => 0.1), "identities" => ["human_operator"], "security_laws" => ["fail_closed"], "sockets" => ["/run/itheris/itheris_actions.sock"]))
    _load_kernel_state!(kernel)

    # Initialize brain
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

# Initialize SuperNano
     rt_state = RuntimeState(
        kernel,
        brain,
        SocketConnector.SocketState(),
        0,
        0,
        0,
        0,
        0,
        max(1, checkpoint_interval),
        true,  # is_active - runtime starts active
        Perception(), # perception buffer
        zeros(Float32, 5), # state_vec_buffer
        IOBuffer(), # prompt_buffer
        Dict{String, Any}(
            "intent" => "execute_capability",
            "target" => "log_status",
            "params" => Dict{String, Any}("reasoning" => ""),
            "requested_by" => "julia_brain"
        ), # request_buffer
        nothing,  # llm_interface
        nothing,  # llm_params
        SuperNano.SuperNanoConfig(),  # llm_config (will be set)
        nothing,  # tokenizer
        SuperNano.HardwareProfile(hw_profile.total_memory_gb, hw_profile.cpu_cores, hw_profile.has_gpu, hw_profile.gpu_memory_gb, hw_profile.recommended_threads)  # hardware_profile
    )

    _init_supernano!(rt_state)

    return rt_state
end

# =============================================================================
# Step 2: The Centralized Reasoning Router
# =============================================================================

function evaluate_situation(state::RuntimeState, context_prompt::String)::String
    @info "🔍 [REASONING] Executing offline local inference..."

    # Note: Explicit GC.gc() removed to prevent hot-loop jitter.
    # Stratified cleanup is now managed in the main loop.

    try
        # Execute the prompt entirely within the local CPU/RAM constraints
        if state.llm_params !== nothing && state.llm_config !== nothing
            local_response = SuperNano.generate_with_tokenizer(
                state.llm_params,
                state.llm_config,
                state.tokenizer,
                context_prompt
            )

            @info "✅ [REASONING] Local inference complete."
            return local_response
        else
            @warn "[REASONING] SuperNano not initialized"
            return "ERROR: SUPER_NANO_NOT_INITIALIZED"
        end
    catch e
        @error "❌ [REASONING] SuperNano inference failed: $e"
        return "ERROR: INFERENCE_FAILED"
    end
end

# =============================================================================
# Learning Functions
# =============================================================================

function _learn!(rt::RuntimeState, prev_state::Vector{Float32}, action_id::String, result::Dict{String, Any})
    rt.brain === nothing && return
    rt.learning_attempts += 1
    reward = get(result, "success", false) ? 0.8f0 : -0.2f0

    # Use pre-allocated perception and buffer to extract next_state
    _build_perception!(rt.perception, rt.kernel)
    _fill_state_vec!(rt.state_vec_buffer, rt.perception)

    # We MUST copy the buffer because the Experience struct will store the reference.
    # This is a conscious single allocation to preserve memory integrity.
    next_state = copy(rt.state_vec_buffer)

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

# =============================================================================
# Step 3: Wiring It Into the Main Loop
# =============================================================================

function run_cognitive_runtime(; sleep_seconds::Float64=2.0)
    rt = _boot_runtime()
    @info "Cognitive runtime started" checkpoint_interval=rt.checkpoint_interval

    while rt.is_active
        # 1. Gather local telemetry (Zero-Allocation)
        _build_perception!(rt.perception, rt.kernel)

        # Pre-capture state vector for learning (single allocation to preserve history)
        _fill_state_vec!(rt.state_vec_buffer, rt.perception)
        state_vec = copy(rt.state_vec_buffer)

        # 2. Construct the prompt using pre-allocated IOBuffer
        truncate(rt.prompt_buffer, 0)
        write(rt.prompt_buffer, "System State: ")
        JSON3.write(rt.prompt_buffer, rt.perception)
        write(rt.prompt_buffer, "\nYou are ITHERIS, operating under strict Fail-Closed security.\nBased on this telemetry, what is your next action? Return only JSON.\n")
        prompt = String(take!(rt.prompt_buffer))

        # 3. Route through SuperNano (NO EXTERNAL NETWORK CALLS)
        decision_text = evaluate_situation(rt, prompt)

        # 4. Parse the local decision
        action_payload = try
            JSON3.read(decision_text)
        catch
            nothing
        end

        # 5. Send to Warden via SocketConnector (Zero-Allocation Buffer Reuse)
        capability_id = action_payload !== nothing ? get(action_payload, :action, "log_status") : "log_status"
        rt.request_buffer["target"] = string(capability_id)
        rt.request_buffer["params"]["reasoning"] = action_payload !== nothing ? get(action_payload, :reasoning, "") : "Failed to parse decision"
        
        response = SocketConnector.send_action(rt.request_buffer, rt.socket_state)

        # 6. Learn from the outcome
        _learn!(rt, state_vec, string(capability_id), response)

        rt.cycle_count += 1
        
        # The Stratified Metabolic Cleanup
        if rt.cycle_count % 50 == 0
            @info "♻️ [METABOLISM] Cycle $(rt.cycle_count): Triggering deep loop compaction..."
            
            # 1. Full generational sweep (returns memory to OS)
            GC.gc(true) 
            
            # 2. Direct hit to glibc to instantly collapse unmanaged BLAS/C arrays
            ccall(:jl_malloc_trim, Cvoid, (Cint,), 0) 
            
            rt.cycle_count = 0 # Reset the counter
        else
            # Keep it fast and light for the other 49 cycles
            GC.gc(false) 
        end

        if rt.cycle_count % 20 == 0
            ratio = rt.brain_driven_cycles / max(rt.cycle_count, 1)
            @info "Cognitive integration stats" cycle=rt.cycle_count brain_ratio=round(ratio, digits=3) fallback_cycles=rt.fallback_cycles
        end

        sleep(sleep_seconds)  # Rest the loop to prevent CPU spiking
    end
end

function create_runtime_state()::RuntimeState
    return _boot_runtime()
end

"""
    run_single_cycle!(rt::RuntimeState)

Run one cognitive cycle without sleeping. Useful for integrated mode convergence.
"""
function run_single_cycle!(rt::RuntimeState)::RuntimeState
    # Run one iteration of the cognitive loop
    if !rt.is_active
        return rt
    end
    
    # 1. Gather local perception (Zero-Allocation)
    _build_perception!(rt.perception, rt.kernel)
    
    # Pre-capture state vector for learning (single allocation to preserve history)
    _fill_state_vec!(rt.state_vec_buffer, rt.perception)
    prev_state = copy(rt.state_vec_buffer)

    # 2. Construct prompt for local inference using IOBuffer
    truncate(rt.prompt_buffer, 0)
    write(rt.prompt_buffer, "System State: ")
    JSON3.write(rt.prompt_buffer, rt.perception)
    write(rt.prompt_buffer, "\nYou are ITHERIS, operating under strict Fail-Closed security.\nBased on this telemetry, what is your next action? Return only JSON.\n")
    prompt = String(take!(rt.prompt_buffer))
    
    # 3. Route through SuperNano
    decision_text = evaluate_situation(rt, prompt)
    
    # 4. Parse decision
    action_payload = try
        JSON3.read(decision_text)
    catch
        nothing
    end
    
    # 5. Send to Warden (Zero-Allocation Buffer Reuse)
    capability_id = action_payload !== nothing ? get(action_payload, :action, "log_status") : "log_status"
    rt.request_buffer["target"] = string(capability_id)
    rt.request_buffer["params"]["reasoning"] = action_payload !== nothing ? get(action_payload, :reasoning, "") : "Failed to parse decision"
    
    response = SocketConnector.send_action(rt.request_buffer, rt.socket_state)
    
    # 6. Learn from outcome
    _learn!(rt, prev_state, string(capability_id), response)
    
    rt.cycle_count += 1
    
    # The Stratified Metabolic Cleanup
    if rt.cycle_count % 50 == 0
        @info "♻️ [METABOLISM] Cycle $(rt.cycle_count): Triggering deep loop compaction..."
        
        # 1. Full generational sweep (returns memory to OS)
        GC.gc(true) 
        
        # 2. Direct hit to glibc to instantly collapse unmanaged BLAS/C arrays
        ccall(:jl_malloc_trim, Cvoid, (Cint,), 0) 
        
        rt.cycle_count = 0 # Reset the counter
    else
        # Keep it fast and light for the other 49 cycles
        GC.gc(false) 
    end
    return rt
end

"""
    stop_runtime!(rt::RuntimeState)

Gracefully stop the cognitive runtime. Sets is_active to false to signal
the main loop to exit.
"""
function stop_runtime!(rt::RuntimeState)
    @info "🛑 [BOOT] Stopping cognitive runtime..."
    rt.is_active = false
end

export RuntimeState, create_runtime_state, run_cognitive_runtime, run_single_cycle!, stop_runtime!

end # module
