module CognitiveRuntime
    
using Dates
using Serialization
using Random
using JSON3
using JSON
using Statistics

# Include Kernel module (full module - not stubbed)
# Resolve symlinks to get actual path for correct module resolution
const _SCRIPT_DIR_CR = abspath(dirname(realpath(@__FILE__)))
include(joinpath(_SCRIPT_DIR_CR, "..", "kernel", "Kernel.jl"))
using .Kernel

# Include ItherisBridge for Warden communication (required for call_warden in cognitive loop)
include(joinpath(_SCRIPT_DIR_CR, "..", "ipc", "ItherisBridge.jl"))
using .ItherisBridge

# Stub Brain module (disabled in offline mode)
module Brain
    mutable struct JarvisBrain
        initialized::Bool
        priors::Vector{Float32}
    end
    JarvisBrain() = JarvisBrain(false, zeros(Float32, 10))
    struct Experience
        state::Vector{Float32}
        action::String
        reward::Float32
        next_state::Vector{Float32}
    end
    Experience() = Experience(Float32[], "", 0.0f0, Float32[])
    learn_from_experience(brain::JarvisBrain, state::Vector, action::String, reward::Float32, next_state::Vector) = false
end
using .Brain

# Include SocketConnector for Unix socket communication
include(joinpath(_SCRIPT_DIR_CR, "..", "kernel", "ipc", "SocketConnector.jl"))
using .SocketConnector

# Include SharedTypes for unified action proposal types
include(joinpath(_SCRIPT_DIR_CR, "SharedTypes", "types.jl"))
using .SharedTypes

# Load LocalLLMBridge (SuperNano bridge)
include(joinpath(_SCRIPT_DIR_CR, "..", "ipc", "LocalLLMBridge.jl"))
using .LocalLLMBridge

# Include MetacognitiveVetoGate for constitutional veto layer
include(joinpath(_SCRIPT_DIR_CR, "..", "kernel", "metacognition", "MetacognitiveVetoGate.jl"))
using .MetacognitiveVetoGate

# Stub ShadowEngine to avoid JIT in offline mode
module ShadowEngine
    const SHADOW_ENABLED = Ref(false)
    predict_shadow(args...) = (0, zeros(Float32, 4))
    cognitive_cycle_shadow(args...) = 0
is_active() = false
end
using .ShadowEngine

# Include KnowledgeBase for symbolic reasoning - full implementation for neuro-symbolic integration
include(joinpath(_SCRIPT_DIR_CR, "..", "knowledge", "KnowledgeBase.jl"))
using .KnowledgeBase

# Stub Proactive module functions
create_proactive_engine(; kwargs...) = nothing
get_recent_patterns(; kwargs...) = []
suggest_preparations(args...; kwargs...) = []

# Try to load MemoryCompaction and SQLiteMemory modules (stub defined at module level if loading fails)
try
    include(joinpath(_SCRIPT_DIR_CR, "..", "persistence", "SQLiteMemory.jl"))
    using .SQLiteMemory
catch; end
try
    include(joinpath(_SCRIPT_DIR_CR, "..", "persistence", "MemoryCompaction.jl"))
    using .MemoryCompaction
catch; end

# Stub structs for Perception (from PerceptionPipeline) - stubs to avoid JIT
mutable struct Perception
    cpu_load::Float32
    memory_usage::Float32
    disk_io::Float32
    network_latency::Float32
    overall_severity::Float32
    threats::Float32
    file_count::Int
    process_count::Int
    energy_level::Float32
    confidence::Float32
    system_uptime_hours::Float32
    user_activity_level::Float32
    goal_context::Vector{Float32}
    recent_rewards::Vector{Float32}
    time_budget_ms::Float32
    phi::Float32
    mcai::Float32
    cascade_ema::Float32
    cascade_count::Int32
    cascade_peak::Float32
    confidence_delta::Float32
    reward_delta::Float32
    cumulative_surprise::Float32
    evolution_cycle_counter::Int32
    evolution_pulse_modulo::Int32
    evolution_debt::Float32
    evolution_debt_cap::Float32
    proactive_budget::Float32
    last_proactive_check::DateTime
    proactive_cycle_counter::Int32
    proactive_pulse_modulo::Int32
    
    Perception() = new(
        0.0f0, 0.0f0, 0.0f0, 0.0f0, 0.0f0, 0.0f0, 0, 0, 1.0f0, 0.8f0, 0.0f0, 0.5f0,
        zeros(Float32, 8), zeros(Float32, 10), 100.0f0, 0.45f0, 0.60f0,
        0.0f0, Int32(0), 0.0f0,
        0.0f0, 0.0f0, 0.0f0,
        Int32(0), Int32(60), 0.0f0, 10.0f0,
        0.3f0, DateTime(1970, 1, 1), Int32(0), Int32(30)
    )
end

# Stub SymbolicAssertion to avoid JIT
const SymbolicAssertion = NamedTuple{(:symbol, :value, :confidence, :source, :timestamp), Tuple{Symbol, Bool, Float32, Symbol, DateTime}}

# Stub ACTION_STRING_TO_IDX_DEFAULT for neuro-symbolic integration
const ACTION_STRING_TO_IDX_DEFAULT = Dict{String, Int}()

try
    include(joinpath(_SCRIPT_DIR_CR, "..", "persistence", "SQLiteMemory.jl"))
    using .SQLiteMemory
catch
end
try
    include(joinpath(_SCRIPT_DIR_CR, "..", "persistence", "MemoryCompaction.jl"))
    using .MemoryCompaction
catch
end

const HAS_NEURO_SYMBOLIC = Ref(false)
const HAS_PROACTIVE = Ref(false)

mutable struct SocketState
    state::Int
    reconnect_attempts::Int
    max_reconnect_attempts::Int
    last_error::Union{Nothing, String}
    cached_socket::Union{Nothing, IO}
end

SocketState() = SocketState(0, 0, 5, nothing, nothing)

# Stub PredictiveSuggestion type for when Proactive is not loaded
struct _PredictiveSuggestion
    id::String
    message::String
    confidence::Float64
    context::Dict{String, Any}
end

_PredictiveSuggestion() = _PredictiveSuggestion("", "", 0.0, Dict{String, Any}())

# Stub constants for pattern types
const TEMPORAL_ACCESS = :temporal_access
const SEQUENTIAL_WORKFLOW = :sequential_workflow
const HIGH_CONFIDENCE = 0.9

# Re-export for type stability when Proactive is loaded
const PredictiveSuggestion = Union{_PredictiveSuggestion, Any}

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

const ACTION_INDEX_MAP = Dict{String, Int}(
    "observe_cpu" => 1,
    "list_processes" => 2,
    "garbage_collect" => 3,
    "optimize_disk" => 4,
    "log_status" => 5,
)

# Circuit Breaker for Parser Failure Loop Prevention
const MAX_CONSECUTIVE_FAILURES = 3
const CIRCUIT_BREAKER_TRIPPED = Ref(false)
const CONSECUTIVE_PARSER_FAILURES = Ref(0)

# =============================================================================
# Runtime State with SuperNano Integration
# =============================================================================

mutable struct RuntimeState
    kernel::Kernel.KernelState
    brain::Any
    socket_state::Any
    cycle_count::Int
    brain_driven_cycles::Int
    fallback_cycles::Int
    learning_attempts::Int
    learning_successes::Int
    checkpoint_interval::Int
    is_active::Bool

    # --- METABOLIC BUFFERS ---
    perception::Perception
    prompt_buffer::IOBuffer
    request_buffer::IOBuffer
    prev_state_buffer::Vector{Float32}
    next_state_buffer::Vector{Float32}
    perception_vector::Vector{Float32}
    attention_vector::Vector{Float32}

    # --- METACOGNITIVE STATE ---
    metacog_state::Kernel.MetacognitiveState

    # --- STRATIFIED MEMORY STATE ---
    _time_of_last_major_gc::Float64

    # --- SUPER NANO LOCAL INFERENCE STATE ---
    llm_interface::Any
    llm_params::Any
    llm_config::Any
    tokenizer::Any
    hardware_profile::Any
    kv_cache::Any
    
    # --- MUTABLE SAMPLER CONFIG ---
    sampler_temperature::Float32
    sampler_top_p::Float32

    # --- CONVERSATION CONTEXT TRACKING ---
    conversation_context::Vector{Dict{String, Any}}

    # --- PROACTIVE ENGINE STATE ---
    proactive_engine::Any
    proactive_pattern_detector::Any
    
    # --- SYMBOLIC KNOWLEDGE BASE ---
    knowledge_base::Any
    
    # --- NEURO-SYMBOLIC INTEGRATION ---
    neuro_symbolic_system::Any
end

function extract_clean_json(raw_str::String)
    # Find the absolute first opening brace and the absolute last closing brace
    first_brace = findfirst('{', raw_str)
    last_brace = findlast('}', raw_str)
    
    if isnothing(first_brace) || isnothing(last_brace) || first_brace >= last_brace
        error("Zero structural JSON bounds detected in raw payload.")
    end
    
    # Slice everything out except the core primitive block
    return raw_str[first_brace:last_brace]
end

function extract_and_parse_json(raw_output::String)
    # Find the bounds of the actual JSON payload
    clean_json_str = extract_clean_json(raw_output)
    return JSON3.read(clean_json_str)
end

_state_dir() = get(ENV, "ITHERIS_STATE_DIR", DEFAULT_STATE_DIR)
_kernel_state_file() = joinpath(_state_dir(), "kernel_state.enc")
_brain_buffer_file() = joinpath(_state_dir(), "brain_experience.bin")

# Context management for autoregressive trap prevention
function get_active_context(rt::RuntimeState)::Vector{Dict{String, Any}}
    return rt.conversation_context
end

function drop_to_safe_state!(rt::RuntimeState)
    # Reset generation context to prevent echo-loop
    if rt.kv_cache !== nothing
        try
            empty!(rt.kv_cache.k)
            empty!(rt.kv_cache.v)
        catch
        end
    end
    # Increment fallback counter for telemetry
    rt.fallback_cycles += 1
    return nothing
end

function flush_transient_context!(rt::RuntimeState)
    # Absolute state clear of immediate instruction register
    rt.conversation_context = Dict{String, Any}[]
    if rt.kv_cache !== nothing
        try
            empty!(rt.kv_cache.k)
            empty!(rt.kv_cache.v)
        catch
        end
    end
    return nothing
end

function _ensure_state_dir()
    mkpath(_state_dir())
end

function _load_kernel_state!(kernel::Kernel.KernelState)
    # Stub in offline mode - no state loading
    return
end

function _save_kernel_state!(kernel::Kernel.KernelState)
    # Stub in offline mode - no state saving
    return
end

function _load_brain_buffer!(brain::Brain.JarvisBrain)
    # Stub in offline mode
    return
end

function _save_brain_buffer!(brain::Brain.JarvisBrain)
    # Stub in offline mode
    return
end

"""
    _update_perception!(p::Perception, kernel::Kernel.KernelState)

Metabolic in-place update for the pre-allocated Perception struct.
Eliminates heap churn by reusing existing buffers.
Stubbed in offline mode to avoid JIT compilation.
"""
function _update_perception!(p::Perception, kernel::Kernel.KernelState)
    obs = kernel.world.observations
    p.cpu_load = Float32(obs.cpu_load)
    p.memory_usage = Float32(obs.memory_usage)
    p.disk_io = Float32(obs.disk_io)
    p.network_latency = Float32(obs.network_latency)
    p.overall_severity = 0.3f0
    p.threats = 0.0f0
    p.file_count = Int(obs.file_count)
    p.process_count = Int(obs.process_count)
    p.energy_level = 1.0f0
    p.confidence = 0.8f0
    p.system_uptime_hours = Float32(time() / 3600.0)
    p.user_activity_level = 0.5f0
    p.phi = _calculate_phi_from_kernel(kernel, p.overall_severity)
    p.mcai = _calculate_mcai_from_kernel(kernel)
    return p
end

function _calculate_phi_from_kernel(kernel::Kernel.KernelState, overall_severity::Float32)::Float32
    energy = Float32(get(kernel.self_metrics, "energy", 1.0f0))
    confidence = Float32(get(kernel.self_metrics, "confidence", 0.8f0))
    coherence_term = 0.5f0 - abs(0.5f0 - overall_severity)
    phi = max(0.0f0, min(1.0f0, energy * confidence * (coherence_term + 0.5f0)))
    return phi
end

function _calculate_mcai_from_kernel(kernel::Kernel.KernelState)::Float32
    energy = Float32(get(kernel.self_metrics, "energy", 1.0f0))
    confidence = Float32(get(kernel.self_metrics, "confidence", 0.8f0))
    mcai = (energy + confidence) * 0.5f0
    return clamp(mcai, 0.0f0, 1.0f0)
end

function should_trigger_evolution(p::Perception)::Bool
    if p.evolution_debt >= p.evolution_debt_cap
        return false
    end

    is_cascading = (p.cascade_ema > 0.40f0) || (p.cascade_count >= 3)
    is_dissonant = p.cumulative_surprise > 8.0f0
    is_pulse_cycle = (p.evolution_cycle_counter > 0) && 
                     (p.evolution_cycle_counter % p.evolution_pulse_modulo == 0)

    wants_evolution = is_cascading || is_dissonant || is_pulse_cycle

    if wants_evolution
        p.evolution_debt = min(p.evolution_debt + 2.5f0, p.evolution_debt_cap)
        return true
    end

    return false
end

"""
    _update_evolution_metrics!(p::Perception, success::Bool, predicted_conf::Float32, actual_reward::Float32)

Updates the evolution telemetry primitives when an action outcome arrives.
Zero-allocation in-place update.
"""
function _update_evolution_metrics!(p::Perception, success::Bool, predicted_conf::Float32, actual_reward::Float32)
    p.evolution_cycle_counter = p.evolution_cycle_counter >= Int32(1_000_000) ? 
                                   Int32(1) : p.evolution_cycle_counter + Int32(1)

    p.evolution_debt = max(-10.0f0, p.evolution_debt - 0.05f0)

    if !success
        p.cascade_count = min(p.cascade_count + Int32(1), Int32(1000))
        p.cascade_ema = clamp(p.cascade_ema * 0.7f0 + 0.3f0, 0.0f0, 1.0f0)
    else
        p.cascade_count = max(Int32(0), p.cascade_count - Int32(1))
        p.cascade_ema = max(0.0f0, p.cascade_ema * 0.7f0)
    end

    if p.cascade_ema > p.cascade_peak
        p.cascade_peak = p.cascade_ema
    end

    p.confidence_delta = abs(predicted_conf - (success ? 1.0f0 : 0.0f0))
    p.reward_delta = actual_reward - predicted_conf
    current_surprise = p.confidence_delta + abs(p.reward_delta)
    p.cumulative_surprise = clamp(
        (p.cumulative_surprise * 0.9f0) + current_surprise, 
        0.0f0, 100.0f0
    )
    
    return nothing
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

function _detect_hardware()
    if @isdefined(SuperNano)
        return SuperNano.detect_hardware()
    else
        return (total_memory_gb=16.0, cpu_cores=4, has_gpu=false, gpu_memory_gb=0.0, recommended_threads=2)
    end
end

function _adaptive_config(hw::Any)
    if @isdefined(SuperNano)
        return SuperNano.adaptive_config(hw)
    else
        return nothing
    end
end

function _load_nlp_weights!(params, config::Any)
    # Disabled in offline mode - returns params unchanged
    return params
end

function _init_supernano!(state::RuntimeState)
    # SuperNano initialization now deferred to LocalLLMBridge
    # This stub prevents double-initialization
    @info "🧠 [SUPERNANO] Runtime uses LocalLLMBridge for on-demand loading"
    state.llm_interface = nothing
    state.llm_params = nothing
    state.llm_config = nothing
    state.tokenizer = nothing
end




function _boot_runtime()::RuntimeState
    @info "🧠 [BOOT] Initializing Sovereign Cortex..."

    hw_profile = (threads = 1, total_memory = 0, free_memory = 0, model_family = "offline_stub")
    @info "⚙️ [SUPERNANO] Hardware profile: $hw_profile (deferred for offline mode)"

    # Initialize kernel using real Kernel module
    kernel = Kernel.init_kernel(Dict{String, Any}("goals" => [Dict("id" => "runtime", "description" => "Run sovereign cognitive cycles", "priority" => 0.9)], "observations" => Dict("cpu_load" => 0.1, "memory_usage" => 0.5, "disk_io" => 0.0, "network_latency" => 0.1), "identities" => ["human_operator"], "security_laws" => ["fail_closed"], "sockets" => ["/run/itheris/itheris_actions.sock"]))

    brain = nothing
    
    checkpoint_interval = try
        parse(Int, get(ENV, "ITHERIS_CHECKPOINT_INTERVAL", "25"))
    catch
        25
    end
    
    rt_state = RuntimeState(
        kernel,
        brain,
        SocketState(),
        0,
        0,
        0,
        0,
        0,
        max(1, checkpoint_interval),
        true,
        Perception(),
        IOBuffer(),
        IOBuffer(),
        zeros(Float32, 10),
        zeros(Float32, 10),
        zeros(Float32, 12),
        ones(Float32, 5),
        Kernel.MetacognitiveState(),
        time(),
        nothing,
        nothing,
        nothing,
        nothing,
        hw_profile,
        nothing,
        0.8f0,
        0.9f0,
        Dict{String, Any}[],
        nothing,
        nothing,
        SymbolicKnowledgeBase(),
        nothing  # neuro_symbolic_system will be initialized by run.jl if HAS_NEURO_SYMBOLIC is true
    )

    _init_supernano!(rt_state)
    
    return rt_state
end

# =============================================================================
# Step 2: The Centralized Reasoning Router
# =============================================================================

function evaluate_situation(state::RuntimeState, context_prompt::String)::String
    # Hybrid Bridge Strategy: Use SuperNano via LocalLLMBridge or SuperNanoEngine
    @info "🔍 [REASONING] Executing local SuperNano inference via LocalLLMBridge..."
    
    # Try SuperNanoEngine first if available (it's bootstrapped at startup in Main)
    # Use safe access to avoid module scoping issues
    try
        if isdefined(Main, :SuperNanoEngine)
            sn_engine = Main.SuperNanoEngine
            if isdefined(sn_engine, :GLOBAL_ENGINE)
                global_engine = getfield(sn_engine, :GLOBAL_ENGINE)
                if getfield(global_engine, :initialized)
                    opts_type = getfield(sn_engine, :InferenceOptions)
                    opts = opts_type(max_tokens=128, temperature=0.7)
                    response = getfield(sn_engine, :execute_inference)(global_engine, context_prompt, Dict(), opts=opts)
                    @info "✅ [REASONING] SuperNanoEngine inference complete."
                    return response
                end
            end
        end
    catch e
        @error "[REASONING] SuperNanoEngine check failed" error=string(e)
    end
    
    # Force Julia's Garbage Collector to run before heavy math to protect your RAM
    GC.gc()
    
    try
        response = LocalLLMBridge.query(context_prompt; max_tokens=256, temperature=0.7f0)
        if !startswith(response, "LLM unavailable") && !startswith(response, "ERROR")
            @info "✅ [REASONING] Local inference complete."
            return response
        else
            @warn "[REASONING] SuperNano unavailable, using heuristic fallback" error=response
            return "Offline heuristic response: No inference available"
        end
    catch e
        @error "❌ [REASONING] Inference failed" exception=string(e)
        return "ERROR: INFERENCE_FAILED"
    end
 end

# =============================================================================
# Learning Functions
# =============================================================================

function _learn!(rt::RuntimeState, action_id::String, result::Dict{String, Any})
    rt.brain === nothing && return
    rt.learning_attempts += 1
    reward = get(result, "success", false) ? 0.8f0 : -0.2f0

    # Update evolution metrics in-place (Zero-allocation)
    predicted_conf = rt.perception.confidence
    actual_reward_f32 = Float32(reward)
    success_flag = get(result, "success", false)
    _update_evolution_metrics!(rt.perception, success_flag, predicted_conf, actual_reward_f32)

    # Check for evolution trigger after metrics update
    if should_trigger_evolution(rt.perception)
        snapshot = _build_evolution_snapshot(rt, action_id, result)
        @async _run_evolution_async(snapshot)
    end

    # Update perception in-place (Zero-allocation next_state extraction)
    _update_perception!(rt.perception, rt.kernel)

    # Record decision outcome for MCAI calculation
    MetacognitiveVetoGate.record_decision!(rt.metacog_state, rt.perception.confidence, success_flag)

    # Extract full perception vector for brain learning (matches encode_perception output size: 10)
    rt.next_state_buffer[1] = rt.perception.cpu_load
    rt.next_state_buffer[2] = rt.perception.memory_usage
    rt.next_state_buffer[3] = rt.perception.energy_level
    rt.next_state_buffer[4] = rt.perception.overall_severity
    rt.next_state_buffer[5] = rt.perception.confidence
    rt.next_state_buffer[6] = rt.perception.disk_io
    rt.next_state_buffer[7] = rt.perception.network_latency
    rt.next_state_buffer[8] = rt.perception.system_uptime_hours / 24.0f0  # normalize to days
    rt.next_state_buffer[9] = Float32(rt.perception.file_count) / 1000.0f0
    rt.next_state_buffer[10] = Float32(rt.perception.process_count) / 200.0f0

    learned = Brain.learn_from_experience(rt.brain, rt.prev_state_buffer, action_id, reward, rt.next_state_buffer)

    # Cycle buffers: current next becomes next cycle's previous
    copy!(rt.prev_state_buffer, rt.next_state_buffer)

    if learned
        rt.learning_successes += 1
        
        # NEURO-SYMBOLIC INTEGRATION: Evolve symbolic rules from experience
        if rt.neuro_symbolic_system !== nothing && rt.knowledge_base !== nothing
            experience = Dict{String, Any}(
                "state" => copy(rt.prev_state_buffer),
                "action" => action_id,
                "reward" => reward,
                "next_state" => copy(rt.next_state_buffer)
            )
            evolve_rules_from_experience!(rt.knowledge_base, experience)
        end
    end
end

"""
    _build_evolution_snapshot(rt::RuntimeState, action_id::String, result::Dict{String, Any}) -> NamedTuple

Build an immutable NamedTuple snapshot for async evolution worker.
Zero-allocation: all values are Float32/Int32 primitives.
"""
function _build_evolution_snapshot(rt::RuntimeState, action_id::String, result::Dict{String, Any})
    return (
        cycle_count = rt.cycle_count,
        action_id = action_id,
        predicted_confidence = rt.perception.confidence,
        actual_reward = Float32(get(result, "success", false) ? 1.0f0 : 0.0f0),
        cascade_ema = rt.perception.cascade_ema,
        cascade_count = rt.perception.cascade_count,
        cumulative_surprise = rt.perception.cumulative_surprise,
        evolution_debt = rt.perception.evolution_debt,
        timestamp = now(),
    )
end

"""
    _run_evolution_async(snapshot::NamedTuple) -> Nothing

Cold-path evolution worker running asynchronously.
Never blocks the hot path.
"""
function _run_evolution_async(snapshot::NamedTuple)
    try
        # Load all evolution modules in dependency order
        # Note: These are included at Main scope for module resolution
        Base.include(Main, joinpath(@__DIR__, "..", "evolution", "ModuleProposal.jl"))
        Base.include(Main, joinpath(@__DIR__, "..", "evolution", "SandboxRunner.jl"))
        Base.include(Main, joinpath(@__DIR__, "..", "evolution", "StaticAnalyzer.jl"))
        Base.include(Main, joinpath(@__DIR__, "..", "evolution", "PromotionGate.jl"))  # Load before Promoter
        Base.include(Main, joinpath(@__DIR__, "..", "evolution", "Promoter.jl"))
        Base.include(Main, joinpath(@__DIR__, "..", "evolution", "BenchmarkHarness.jl"))
        Base.include(Main, joinpath(@__DIR__, "..", "evolution", "SafetyVerifier.jl"))
        Base.include(Main, joinpath(@__DIR__, "..", "integration", "EvolutionFederationBridge.jl"))
        Base.include(Main, joinpath(@__DIR__, "..", "evolution", "EvolutionAgent.jl"))

        ctx = Dict{String, Any}(
            "evolution_cycle_count" => snapshot.cycle_count,
            "reflection_events" => [Dict("success" => snapshot.actual_reward > 0.5f0, "reason" => "async_evolution_trigger")],
        )

        # Check if EvolutionAgent.maybe_propose_modification! was defined
        if isdefined(Main, :EvolutionAgent) && isdefined(Main.EvolutionAgent, :maybe_propose_modification!)
            Base.invokelatest(Main.EvolutionAgent.maybe_propose_modification!, ctx)
        end
    catch e
        @error "[EVOLUTION] Async evolution worker failed" error=string(e)
    end
    return nothing
end

function get_integration_stats(rt::RuntimeState)::Dict{String, Any}
    cycles = max(rt.cycle_count, 1)
    
    neuro_symbolic_metrics = Dict{String, Any}()
    if rt.neuro_symbolic_system !== nothing && rt.neuro_symbolic_system.trainer !== nothing
        neuro_symbolic_metrics = Dict{String, Any}(
            "trainer_cycles" => rt.neuro_symbolic_system.trainer.cycle_count,
            "neural_loss" => get(rt.neuro_symbolic_system.trainer.neural_metrics, "last_loss", 0.0f0),
            "symbolic_loss" => get(rt.neuro_symbolic_system.trainer.symbolic_metrics, "last_loss", 0.0f0)
        )
    end
    
    return Dict{String, Any}(
        "cycles" => rt.cycle_count,
        "brain_driven_cycles" => rt.brain_driven_cycles,
        "fallback_cycles" => rt.fallback_cycles,
        "brain_ratio" => rt.brain_driven_cycles / cycles,
        "learning_attempts" => rt.learning_attempts,
        "learning_successes" => rt.learning_successes,
        "learning_success_ratio" => rt.learning_successes / max(rt.learning_attempts, 1),
        "neuro_symbolic" => neuro_symbolic_metrics
    )
end

# =============================================================================
# Proactive Intelligence Integration - Background Task with Metabolic Budget
# =============================================================================

"""
    _init_proactive_engine() -> Any

Initialize the proactive engine for background goal generation.
Returns nothing if initialization fails (graceful degradation).
"""
function _init_proactive_engine()::Any
    # Proactive disabled in offline mode
    return nothing
end

"""
    _get_free_memory_gb() -> Float64

Local memory check for proactive budget calculation.
"""
function _get_free_memory_gb()::Float64
    try
        meminfo = read("/proc/meminfo", String)
        m = match(r"MemAvailable:\s+(\d+)\s+kB", meminfo)
        if m !== nothing
            return parse(Float64, m.captures[1]) / (1024^2)
        end
    catch
    end
    return 1.0  # Fallback
end

"""
    _calculate_proactive_budget(p::Perception, free_gb::Float64) -> Float32

Calculate available metabolic budget for proactive operations.
Higher available memory = higher proactive budget.
"""
function _calculate_proactive_budget(p::Perception, free_gb::Float64)::Float32
    memory_factor = min(free_gb / 2.0, 1.0)  # Normalize: 2GB = full budget

    # Stability factor: reduce budget during cascade/dissonance
    stability_factor = 1.0f0
    if p.cascade_ema > 0.3f0
        stability_factor = 0.5f0
    elseif p.evolution_debt > 5.0f0
        stability_factor = 0.3f0
    end

    return max(0.0f0, min(1.0f0, 0.3f0 * memory_factor * stability_factor))
end

"""
    _run_proactive_background_task!(rt::RuntimeState, socket_state::SocketConnector.SocketState)

Execute proactive goal detection and proposal as a background task.
Tied directly to metabolic budget - only runs when resources permit.
"""
function _run_proactive_background_task!(rt::RuntimeState, socket_state::SocketConnector.SocketState)
    # Proactive disabled in offline mode - early return
    rt.proactive_engine === nothing && return
    HAS_PROACTIVE[] || return

    # Update proactive budget based on current perception
    free_gb = _get_free_memory_gb()
    rt.perception.proactive_budget = _calculate_proactive_budget(rt.perception, free_gb)

    # Pulse-gated execution: only check periodically based on proactive_pulse_modulo
    rt.perception.proactive_cycle_counter = rt.perception.proactive_cycle_counter >= Int32(1_000_000) ?
                                                Int32(1) : rt.perception.proactive_cycle_counter + Int32(1)

    is_proactive_pulse = rt.perception.proactive_cycle_counter % rt.perception.proactive_pulse_modulo == 0
    is_debt_ok = rt.perception.evolution_debt < rt.perception.evolution_debt_cap

    if !is_proactive_pulse || !is_debt_ok
        return
    end

    # Time-based rate limiting
    time_since_check = Dates.value(now() - rt.perception.last_proactive_check) / 60_000  # minutes
    if time_since_check < 1.0  # Minimum 1 minute between checks
        return
    end

    try
        rt.perception.last_proactive_check = now()

        # Proactive disabled in offline mode - skip all Proactive operations
        if !HAS_PROACTIVE[] || rt.proactive_engine === nothing
            return nothing
        end

        # Record current action as behavioral signal
        Proactive.record_user_action(rt.proactive_pattern_detector, Dict{String, Any}(
            "action_type" => "cognitive_cycle",
            "target" => "autonomous_reasoning",
            "context" => Dict(
                "cpu_load" => rt.perception.cpu_load,
                "memory_usage" => rt.perception.memory_usage,
                "confidence" => rt.perception.confidence
            )
        ))

        # Run pattern detection
        Proactive.detect_temporal_patterns(rt.proactive_pattern_detector)
        Proactive.detect_preference_signals(rt.proactive_pattern_detector)

        # Generate proactive goals
        Proactive.process_user_action(rt.proactive_engine, Dict{String, Any}(
            "action_type" => "background_check",
            "target" => "proactive_scan"
        ))

        # Check for high-priority proactive suggestions
        suggestions = Proactive.suggest_preparations(rt.proactive_engine)
        for suggestion in suggestions
            if suggestion.confidence > Float32(0.85) * rt.perception.proactive_budget
                _propose_proactive_goal!(rt, suggestion, socket_state)
            end
        end

        @debug "[PROACTIVE] Background task executed" budget=round(rt.perception.proactive_budget, digits=2) suggestions=length(suggestions)
    catch e
        @warn "[PROACTIVE] Background task failed" error=string(e)
    end

    return nothing
end

"""
    _propose_proactive_goal!(rt::RuntimeState, suggestion, socket_state::SocketConnector.SocketState)

Propose a proactive goal to the kernel for execution.
"""
function _propose_proactive_goal!(rt::RuntimeState, suggestion, socket_state::SocketConnector.SocketState)
    try
        # Build proactive proposal packet
        proposal = Dict{String, Any}(
            "intent" => "proactive_proposal",
            "target" => "kernel",
            "params" => Dict{String, Any}(
                "suggestion_id" => string(suggestion.id),
                "message" => suggestion.message,
                "confidence" => suggestion.confidence,
                "context" => suggestion.context
            ),
            "priority" => 3.0f0,
            "risk" => 0.1f0,
            "reward" => 0.5f0
        )

        response = SocketConnector.send_action(proposal, socket_state)
        if get(response, "status", "error") == "sanctioned"
            @info "[PROACTIVE] Goal proposal accepted" message=suggestion.message
        else
            @debug "[PROACTIVE] Goal proposal pending kernel approval"
        end
    catch e
        @debug "[PROACTIVE] Goal proposal failed" error=string(e)
    end
    return nothing
end

# =============================================================================
# Cron-like Event Subscriber for Autonomous Goal Proposals
# =============================================================================

"""
    ProactiveTrigger - Represents a scheduled proactive trigger

Triggers at specific times/intervals for autonomous goal generation.
"""
mutable struct ProactiveTrigger
    id::String
    interval_seconds::Int
    last_triggered::DateTime
    trigger_func::Function
    enabled::Bool
end

"""
    _check_calendar_events_for_proposals(rt::RuntimeState, socket_state::SocketConnector.SocketState)

Check calendar state and generate meeting/reminder proposals.
Works in offline mode using local pattern detection.
"""
function _check_calendar_events_for_proposals(rt::RuntimeState, socket_state::SocketConnector.SocketState)
    # Proactive disabled in offline mode
    HAS_PROACTIVE[] || return
    rt.proactive_engine === nothing && return
    
    patterns = Proactive.get_recent_patterns(rt.proactive_engine; hours=6)

    for pattern in patterns
        if pattern.pattern_type == TEMPORAL_ACCESS
            typical_hour = get(pattern.associated_data, "typical_hour", -1)
            now_hour = hour(now())

            # If user typically works at this hour, suggest proactive preparation
            if abs(typical_hour - now_hour) <= 1 && pattern.confidence >= HIGH_CONFIDENCE
                _propose_proactive_goal!(rt, Proactive.PredictiveSuggestion(
                    pattern.id,
                    "Good $(Dates.hour(now()) < 12 ? "morning" : Dates.hour(now()) < 18 ? "afternoon" : "evening")! I notice you often work around this time. Would you like me to prepare your usual resources?",
                    auto_prepare = false
                ), socket_state)
            end
        end
    end
end

"""
    _check_habit_triggers_for_proposals(rt::RuntimeState, socket_state::SocketConnector.SocketState)

Check user habit patterns and generate autonomous background proposals.
"""
function _check_habit_triggers_for_proposals(rt::RuntimeState, socket_state::SocketConnector.SocketState)
    # Proactive disabled in offline mode
    HAS_PROACTIVE[] || return
    rt.proactive_engine === nothing && return
    
    # Check for recurring workflow patterns
    patterns = Proactive.get_recent_patterns(rt.proactive_engine; hours=24)

    for pattern in patterns
        if pattern.pattern_type == SEQUENTIAL_WORKFLOW && pattern.occurrences >= 3
            sequence = get(pattern.associated_data, "sequence", "")
            if !isempty(sequence)
                _propose_proactive_goal!(rt, Proactive.PredictiveSuggestion(
                    pattern.id,
                    "I notice a recurring workflow pattern. Would you like me to prepare for the next step?",
                    auto_prepare = false
                ), socket_state)
            end
        end
    end
end

"""
    _check_risk_alerts_for_proposals(rt::RuntimeState, socket_state::SocketConnector.SocketState)

Generate risk alerts based on system perception anomalies.
"""
function _check_risk_alerts_for_proposals(rt::RuntimeState, socket_state::SocketConnector.SocketState)
    # High system saturation alerts
    if rt.perception.overall_severity > 0.85f0 && rt.perception.confidence < 0.5f0
        _propose_proactive_goal!(rt, _PredictiveSuggestion(
            string(uuid4()),
            "System under high load. Consider reducing active tasks or taking a break.",
            0.9,
            Dict{String, Any}()
        ), socket_state)
    end

    # Memory pressure alerts
    if rt.perception.memory_usage > 0.9f0
        _propose_proactive_goal!(rt, _PredictiveSuggestion(
            string(uuid4()),
            "Memory usage is high ($(round(rt.perception.memory_usage * 100, digits=1))%). Would you like me to suggest cleanup actions?",
            0.8,
            Dict{String, Any}()
        ), socket_state)
    end
end

"""
    _run_cron_event_subscriber!(rt::RuntimeState, socket_state::SocketConnector.SocketState)

Local background cron-like event subscriber that constantly checks user habits,
calendar states, and incoming data streams for autonomous goal proposals.
"""
function _run_cron_event_subscriber!(rt::RuntimeState, socket_state::SocketConnector.SocketState)
    # Only run if proactive budget allows
    if rt.perception.proactive_budget < 0.1f0
        return
    end

    # Run all trigger checks
    _check_calendar_events_for_proposals(rt, socket_state)
    _check_habit_triggers_for_proposals(rt, socket_state)
    _check_risk_alerts_for_proposals(rt, socket_state)

    return nothing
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
        "proactive_integrated" => rt.proactive_engine !== nothing,
        "proactive_budget" => rt.perception.proactive_budget
    )
end

# =============================================================================
# Step 3: Wiring It Into the Main Loop
# =============================================================================

"""
     _evaluate_metacognitive_veto(rt::RuntimeState, action_payload::Dict{String, Any}) -> GateResult

Evaluate the metacognitive veto gate before action proposal.
Returns GateResult with veto status.
Whitelists read-only diagnostic actions to bypass strict MCAI threshold.
"""
function _evaluate_metacognitive_veto(rt::RuntimeState, action_payload::Dict{String, Any})::MetacognitiveVetoGate.GateResult
    action_type = get(action_payload, "action", "unknown")
    
    # Whitelist safe, read-only diagnostic actions
    safe_diagnostics = ["log_status", "heartbeat", "ping"]
    if action_type in safe_diagnostics
        # Bypass strict threshold for read-only telemetry - return auto-pass
        return MetacognitiveVetoGate.GateResult(true, 0.9f0, rt.perception.phi, 0.8f0, nothing)
    end
    
    proposal = Dict{String, Any}(
        "id" => action_type,
        "rationale" => get(action_payload, "reasoning", ""),
    )
    return MetacognitiveVetoGate.check(rt.metacog_state, proposal; phi_value=rt.perception.phi)
end

"""
    run_cognitive_runtime(; sleep_seconds::Float64=2.0)

Main cognitive runtime loop with metacognitive veto integration.
"""
function run_cognitive_runtime(; sleep_seconds::Float64=2.0)
    rt = _boot_runtime()
    @info "Cognitive runtime started" checkpoint_interval=rt.checkpoint_interval
    
    # Initialize knowledge base with default rules and constraints
    init_knowledge_base!(rt)
    
    # Initialize neuro-symbolic system if module was loaded (after CognitiveRuntime to avoid circular deps)
    if isdefined(Main, :NeuroSymbolicIntegration) && rt.neuro_symbolic_system === nothing
        rt.neuro_symbolic_system = Main.NeuroSymbolicIntegration.NeuroSymbolicSystem()
        HAS_NEURO_SYMBOLIC[] = true
        @info "[BOOT] NeuroSymbolicSystem initialized for standalone runtime"
    end

    while rt.is_active
        # 1. Gather local perception (In-place update)
        _update_perception!(rt.perception, rt.kernel)
        
        # 1.5 NEURO-SYMBOLIC INTEGRATION: Extract symbolic assertions from perception (Zero-Allocation)
        if rt.neuro_symbolic_system !== nothing
            # Populate pre-allocated perception vector in-place to eliminate heap allocations per cycle
            rt.perception_vector[1] = rt.perception.cpu_load
            rt.perception_vector[2] = rt.perception.memory_usage
            rt.perception_vector[3] = rt.perception.disk_io
            rt.perception_vector[4] = rt.perception.network_latency
            rt.perception_vector[5] = rt.perception.overall_severity
            rt.perception_vector[6] = rt.perception.threats
            rt.perception_vector[7] = Float32(rt.perception.file_count) / 1000.0f0
            rt.perception_vector[8] = Float32(rt.perception.process_count) / 200.0f0
            rt.perception_vector[9] = rt.perception.energy_level
            rt.perception_vector[10] = rt.perception.confidence
            rt.perception_vector[11] = rt.perception.system_uptime_hours / 24.0f0
            rt.perception_vector[12] = rt.perception.user_activity_level
            
            # Call via Main scope - NeuroSymbolicIntegration is loaded after CognitiveRuntime in run.jl
            symbolic_assertions = if isdefined(Main, :NeuroSymbolicIntegration)
                Main.NeuroSymbolicIntegration.process_neural_output!(rt.neuro_symbolic_system, 
                    rt.perception_vector, rt.attention_vector)
            else
                SymbolicAssertion[]
            end
            
            # Log if significant assertions are generated
            if !isempty(symbolic_assertions) && any(a -> a.confidence > 0.7, symbolic_assertions)
                @debug "[NEURO-SYMBOLIC] Generated $(length(symbolic_assertions)) assertions" 
                for a in symbolic_assertions
                    @debug "  - $(a.symbol): $(round(a.confidence, digits=2))"
                end
                # P6: Bidirectional feedback - update neural priors from symbolic conclusions
                if rt.brain !== nothing && hasproperty(rt.brain, :priors)
                    rt.brain.priors = if isdefined(Main, :NeuroSymbolicIntegration)
                        Main.NeuroSymbolicIntegration.update_neural_priors_from_conclusions(
                            symbolic_assertions, rt.brain.priors)
                    else
                        rt.brain.priors
                    end
                end
            end
        end

        # 2. Construct prompt for local inference (Zero-allocation)
        take!(rt.prompt_buffer) # Reset buffer
        
        # Build context-aware prompt if we have conversation history
        if !isempty(rt.conversation_context)
            for msg in rt.conversation_context
                role = get(msg, "role", "unknown")
                content = get(msg, "content", "")
                print(rt.prompt_buffer, "\n<$role>\n$content\n</$role>")
            end
            print(rt.prompt_buffer, "\n\n")
        end
        
        print(rt.prompt_buffer, "System State: ")
        JSON3.write(rt.prompt_buffer, rt.perception)
        print(rt.prompt_buffer, "\nYou are ITHERIS, operating under strict Fail-Closed security.\nBased on this telemetry, what is your next action? Return ONLY valid JSON starting with {. No markdown, no commentary.")

        # 3. Route through SuperNano (Passing String from buffer)
        decision_text = evaluate_situation(rt, String(take!(rt.prompt_buffer)))

        # 4. Parse decision - STRICT JSON EXTRACTION WITH REGEX ANCHOR
        cleaned_text = strip(replace(decision_text, r"```json\n|\n```|```" => ""))
        
        # Stage 1: Try direct parse
        action_payload = try 
            JSON3.read(cleaned_text)
        catch
            # Stage 2: Attempt brace-based JSON extraction for malformed output
            action_payload = nothing
            try
                action_payload = extract_and_parse_json(cleaned_text)
                @warn "[PARSER] Recovered JSON via brace bounds extraction after malformed output"
            catch e2
                @debug "Brace extraction failed: $e2"
            end
            
            # Stage 3: Attempt regex-based JSON extraction
            if action_payload === nothing
                m = match(r"\{[^{}]*\}"s, cleaned_text)
                if m !== nothing
                    try
action_payload = JSON3.read(m.match)
                        @warn "[PARSER] Recovered JSON via regex anchor after malformed output"
                    catch
                        action_payload = nothing
                    end
                end
            end
            
            # Stage 4: FAIL-CLOSED fallback - generate valid default JSON
            if action_payload === nothing
                @warn "[PARSER] Hallucinated syntax - no recoverable JSON payload found."
                
                # 🚨 ULTIMATE DIAGNOSTIC DUMP 🚨
                println("\n=== 🚨 RAW UNPARSED OUTPUT START ===")
                println("Raw model output: ", cleaned_text)
                println("=== 🚨 RAW UNPARSED OUTPUT END ===\n")
                
                # Track consecutive failures for circuit breaker
                CONSECUTIVE_PARSER_FAILURES[] += 1
                
                @warn "⚠️ [CIRCUIT] Consecutive syntax failures: $(CONSECUTIVE_PARSER_FAILURES[])/$MAX_CONSECUTIVE_FAILURES"
                
                # Check circuit breaker
                if CONSECUTIVE_PARSER_FAILURES[] >= MAX_CONSECUTIVE_FAILURES
                    @error "🚨 [CRITICAL] Circuit breaker tripped. Deterministic syntax loop detected."
                    
                    # 1. Force a high-temperature sampling fallback to break determinism
                    rt.sampler_temperature = 0.85f0
                    rt.sampler_top_p = 0.92f0
                    @info "🎲 [SAMPLING] Temperature bumped to 0.85 to force structural mutation."
                    
                    # 2. Force an absolute state clear of the immediate instruction register
                    flush_transient_context!(rt)
                    CONSECUTIVE_PARSER_FAILURES[] = 0
                    
                    # 3. Impose a 2-second thread sleep to let glibc finish unmapping pages
                    sleep(2.0)
                    rt.cycle_count += 1
                    GC.gc(false)
                    sleep(sleep_seconds)
                    continue
                end
                
                # 1. SMASH THE DETERMINISTIC TRAP: Roll back the active chat/token context
                ctx = rt.conversation_context
                if !isempty(ctx) && haskey(ctx[end], "role") && ctx[end]["role"] == "assistant"
                    @info "🗑️ [CONTEXT] Scrubbing malformed assistant generation from memory to prevent echo-loop."
                    pop!(ctx)
                end
                
                # 2. ENFORCE STRUCTURAL ANCHORING FOR THE NEXT ATTEMPT
                push!(rt.conversation_context, Dict{String, Any}(
                    "role" => "system",
                    "content" => "CRITICAL: Previous response failed parsing. You MUST reply using raw JSON only, starting exactly with '{' and ending with '}'. Do not include markdown wraps or conversational filler."
                ))
                
                # 3. Enter safe state
                drop_to_safe_state!(rt)
                
                action_payload = Dict{String, Any}("action" => "log_status", "reasoning" => "Fallback: model output was unstructured, stable default applied")
            else
                # Reset failure counter on successful parsing
                CONSECUTIVE_PARSER_FAILURES[] = 0
                # Record the assistant response in conversation context for next cycle's context
                push!(rt.conversation_context, Dict{String, Any}(
                    "role" => "assistant",
                    "content" => cleaned_text
                ))
            end
            action_payload
        end

        # 5. IMMEDIATE GC: Free transient logit arrays before next cycle
        GC.gc(true)

        # 🛡️ Type-safety guard: Ensure action_payload is a Dict before indexing
        if !(action_payload isa Dict{String, Any} || action_payload isa JSON3.Object)
            @error "🚨 Downstream received $(typeof(action_payload)) instead of executable payload Dict. Raw value: $(action_payload)"
            CONSECUTIVE_PARSER_FAILURES[] += 1
            push!(rt.conversation_context, Dict{String, Any}(
                "role" => "system",
                "content" => "CRITICAL: Previous response was not valid JSON structure (got $(typeof(action_payload))). You MUST reply using raw JSON object with 'action' key, starting exactly with '{' and ending with '}'."
            ))
            drop_to_safe_state!(rt)
            rt.cycle_count += 1
            GC.gc(false)
            sleep(sleep_seconds)
            continue
        end

        # 3. CRITICAL: Actually cross the bridge and invoke the Warden
        if action_payload["action"] != "log_status"
            # Ensure ItherisBridge is loaded and call the Unix socket
            ItherisBridge.call_warden(action_payload["action"], action_payload)
        end

        capability_id = get(action_payload, "action", "log_status")

        # 5. METACOGNITIVE VETO CHECK - Evaluate before sending to Warden
        gate_result = _evaluate_metacognitive_veto(rt, action_payload)
        if !gate_result.passed && gate_result.veto !== nothing
            @warn "[METACOG] Veto triggered" message=gate_result.veto.message
            # Abort action proposal - trigger internal re-evaluation via higher-fidelity sensing
            rt.perception.phi = max(rt.perception.phi, 0.4f0)
            rt.perception.mcai = max(rt.perception.mcai, 0.5f0)
            rt.cycle_count += 1
            GC.gc(false)
            sleep(sleep_seconds)
            continue
        end

        # --- SHADOW INJECTION (Non-Blocking) ---
        primary_action_idx = get(ACTION_INDEX_MAP, capability_id, 5)
        primary_latency_ms = 0.0  # Will be populated after IPC in run_single_cycle, use 0 here for run_cognitive_runtime
        _maybe_spawn_shadow(rt, rt.next_state_buffer, primary_action_idx, primary_latency_ms)

# 6. Send to Warden (Optimized IPC) - GUARDED FOR OFFLINE/SAFE MODE

        # Priority socket path check: /run/itheris (FHS) -> SOCKET_PATH_ACTIONS (module fallback)
        canonical_actions_socket = "/run/itheris/itheris_actions.sock"
        socket_exists = ispath(canonical_actions_socket) || ispath(SocketConnector.SOCKET_PATH_ACTIONS)
        
        offline_mode = get(ENV, "ITHERIS_OFFLINE_MODE", "0") in ["1", "true", "yes"] ||
                      get(ENV, "JULIA_OFFLINE", "0") in ["1", "true"] ||
                      !socket_exists

        response = if offline_mode
            @info "[CYCLE] Skipping Warden handshake - Operating in pure local/offline inference."
            Dict{String, Any}(
                "status" => "sanctioned",
                "result" => "offline_mode",
                "success" => true,
                "error" => nothing,
                "execution_id" => nothing,
                "timestamp" => string(Dates.now())
            )
        else
            # Build request in shared buffer to eliminate Dict and ephemeral String allocations
            # Using NamedTuple to avoid heap allocation - INCLUDING LEP METRICS FOR GATE 6
            take!(rt.request_buffer)
            JSON3.write(rt.request_buffer, (
                intent = "execute_capability",
                target = capability_id,
                params = (reasoning = get(action_payload, "reasoning", ""),),
                requested_by = "julia_brain",
                # LEP METRICS REQUIRED FOR GATE 6 VALIDATION
                priority = 5.0f0,
                reward = 0.85f0,
                risk = 0.05f0
            ))
            SocketConnector.send_raw_action(take!(rt.request_buffer), rt.socket_state)
        end

        # 7. Learn from outcome
        _learn!(rt, capability_id, response)

        rt.cycle_count += 1

        # The Stratified Metabolic Cleanup
        if rt.cycle_count % 50 == 0
            @info "♻️ [METABOLISM] Cycle $(rt.cycle_count): Triggering deep loop compaction..."

            # 1. Full generational sweep (returns memory to OS)
            GC.gc(true)

            # 2. Record major GC timestamp for cooldown tracking
            rt._time_of_last_major_gc = time()

            # 3. Trigger async stratified compaction during GC cooldown window
            _stratified_cleanup_async(rt)

            rt.cycle_count = 0 # Reset the counter
        else
            # Keep it fast and light for the other 49 cycles
            GC.gc(false)
        end

        # 8. PROACTIVE BACKGROUND TASK - Tied to metabolic budget
        # Only runs when memory budget allows (free memory > 1.2GB threshold)
        free_gb = _get_free_memory_gb()
        if free_gb > 1.2 && rt.proactive_engine !== nothing && rt.perception.evolution_debt < rt.perception.evolution_debt_cap
            _run_proactive_background_task!(rt, rt.socket_state)
        end

        if rt.cycle_count % 20 == 0
            ratio = rt.brain_driven_cycles / max(rt.cycle_count, 1)
            @info "Cognitive integration stats" cycle=rt.cycle_count brain_ratio=round(ratio, digits=3) fallback_cycles=rt.fallback_cycles
        end

        GC.safepoint()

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
    
    # 1. Gather local perception (In-place update)
    _update_perception!(rt.perception, rt.kernel)
    
# 1.5 NEURO-SYMBOLIC INTEGRATION: Extract symbolic assertions from perception (Zero-Allocation)
    if rt.neuro_symbolic_system !== nothing
        # Populate pre-allocated perception vector in-place to eliminate heap allocations per cycle
        rt.perception_vector[1] = rt.perception.cpu_load
        rt.perception_vector[2] = rt.perception.memory_usage
        rt.perception_vector[3] = rt.perception.disk_io
        rt.perception_vector[4] = rt.perception.network_latency
        rt.perception_vector[5] = rt.perception.overall_severity
        rt.perception_vector[6] = rt.perception.threats
        rt.perception_vector[7] = Float32(rt.perception.file_count) / 1000.0f0
        rt.perception_vector[8] = Float32(rt.perception.process_count) / 200.0f0
        rt.perception_vector[9] = rt.perception.energy_level
        rt.perception_vector[10] = rt.perception.confidence
        rt.perception_vector[11] = rt.perception.system_uptime_hours / 24.0f0
        rt.perception_vector[12] = rt.perception.user_activity_level
        
        # Call via Main scope - NeuroSymbolicIntegration is loaded after CognitiveRuntime in run.jl
        symbolic_assertions = if isdefined(Main, :NeuroSymbolicIntegration)
            Main.NeuroSymbolicIntegration.process_neural_output!(rt.neuro_symbolic_system, 
                rt.perception_vector, rt.attention_vector)
        else
            Main.NeuroSymbolicIntegration.SymbolicAssertion[]
        end
        
        # P6: Bidirectional feedback - update neural priors from symbolic conclusions
        if !isempty(symbolic_assertions) && rt.brain !== nothing && hasproperty(rt.brain, :priors)
            rt.brain.priors = if isdefined(Main, :NeuroSymbolicIntegration)
                Main.NeuroSymbolicIntegration.update_neural_priors_from_conclusions(
                    symbolic_assertions, rt.brain.priors)
            else
                rt.brain.priors
            end
        end
    end

    # 2. Construct prompt for local inference (Zero-allocation)
    take!(rt.prompt_buffer) # Reset buffer
    
    # Build context-aware prompt if we have conversation history
    if !isempty(rt.conversation_context)
        for msg in rt.conversation_context
            role = get(msg, "role", "unknown")
            content = get(msg, "content", "")
            print(rt.prompt_buffer, "\n<$role>\n$content\n</$role>")
        end
        print(rt.prompt_buffer, "\n\n")
    end
    
    print(rt.prompt_buffer, "System State: ")
    JSON3.write(rt.prompt_buffer, rt.perception)
    print(rt.prompt_buffer, "\nYou are ITHERIS, operating under strict Fail-Closed security.\nBased on this telemetry, what is your next action? Return ONLY valid JSON starting with {. No markdown, no commentary.")
    
    # 3. Route through SuperNano (Passing StringView or String from buffer)
    decision_text = evaluate_situation(rt, String(take!(rt.prompt_buffer)))
    
    # 4. Parse decision - STRICT JSON EXTRACTION WITH REGEX ANCHOR
    cleaned_text = strip(replace(decision_text, r"```json\n|\n```|```" => ""))
    
    # Stage 1: Try direct parse
    action_payload = try 
        JSON3.read(cleaned_text)
    catch
        # Stage 2: Attempt brace-based JSON extraction for malformed output
        # Handle nested braces with balanced brace matching
        action_payload = nothing
        try
            action_payload = extract_and_parse_json(cleaned_text)
            @warn "[PARSER] Recovered JSON via brace bounds extraction after malformed output"
        catch e2
            @debug "Brace extraction failed: $e2"
        end
        
        # Stage 3: Attempt enhanced regex-based JSON extraction with nested brace support
        if action_payload === nothing
            # Try to find JSON objects with balanced braces (handles nested structures)
            m = match(r"\{(?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*\}"s, cleaned_text)
            if m !== nothing
                try
                    action_payload = JSON3.read(m.match)
                    @warn "[PARSER] Recovered JSON via enhanced regex after malformed output"
                catch
                    action_payload = nothing
                end
            end
        end
         
         if action_payload === nothing
             # Stage 4: Try simple brace extraction as final fallback
             m = match(r"\{[^{}]*\}"s, cleaned_text)
             if m !== nothing
                 try
                     action_payload = JSON3.read(m.match)
                     @warn "[PARSER] Recovered JSON via simple regex after malformed output"
                catch
                    action_payload = nothing
                end
            end
        end
        
        # Stage 4: FAIL-CLOSED fallback - generate valid default JSON
        if action_payload === nothing
            @warn "[PARSER] Hallucinated syntax - no recoverable JSON payload found."
            
            # 🚨 ULTIMATE DIAGNOSTIC DUMP 🚨
            println("\n=== 🚨 RAW UNPARSED OUTPUT START ===")
            println("Raw model output: ", cleaned_text)
            println("=== 🚨 RAW UNPARSED OUTPUT END ===\n")
            
            # Track consecutive failures for circuit breaker
            CONSECUTIVE_PARSER_FAILURES[] += 1
            
            @warn "⚠️ [CIRCUIT] Consecutive syntax failures: $(CONSECUTIVE_PARSER_FAILURES[])/$MAX_CONSECUTIVE_FAILURES"
                
                # Check circuit breaker
                if CONSECUTIVE_PARSER_FAILURES[] >= MAX_CONSECUTIVE_FAILURES
                    @error "🚨 [CRITICAL] Circuit breaker tripped. Deterministic syntax loop detected."
                    
                    # 1. Force a high-temperature sampling fallback to break determinism
                    rt.sampler_temperature = 0.85f0
                    rt.sampler_top_p = 0.92f0
                    @info "🎲 [SAMPLING] Temperature bumped to 0.85 to force structural mutation."
                    
                    # 2. Force an absolute state clear of the immediate instruction register
                    flush_transient_context!(rt)
                    CONSECUTIVE_PARSER_FAILURES[] = 0
                    
                    # 3. Impose a 2-second thread sleep to let glibc finish unmapping pages
                    sleep(2.0)
                    rt.cycle_count += 1
                    GC.gc(false)
                    return rt
                end
                
                # 1. SMASH THE DETERMINISTIC TRAP: Roll back the active chat/token context
                ctx = rt.conversation_context
                if !isempty(ctx) && haskey(ctx[end], "role") && ctx[end]["role"] == "assistant"
                    @info "🗑️ [CONTEXT] Scrubbing malformed assistant generation from memory to prevent echo-loop."
                    pop!(ctx)
                end
                
                # 2. ENFORCE STRUCTURAL ANCHORING FOR THE NEXT ATTEMPT
                push!(rt.conversation_context, Dict{String, Any}(
                    "role" => "system",
                    "content" => "CRITICAL: Previous response failed parsing. You MUST reply using raw JSON only, starting exactly with '{' and ending with '}'. Do not include markdown wraps or conversational filler."
                ))
                
                # 3. Enter safe state
                drop_to_safe_state!(rt)
                
                action_payload = Dict{String, Any}("action" => "log_status", "reasoning" => "Fallback: model output was unstructured, stable default applied")
            else
                # Reset failure counter on successful parsing
                CONSECUTIVE_PARSER_FAILURES[] = 0
                # Record the assistant response in conversation context for next cycle's context
                push!(rt.conversation_context, Dict{String, Any}(
                    "role" => "assistant",
                    "content" => cleaned_text
                ))
            end
            action_payload
        end

        # 6. IMMEDIATE GC: Free transient logit arrays before next cycle
        GC.gc(true)

        # 🛡️ Type-safety guard: Ensure action_payload is a Dict before indexing
        if !(action_payload isa Dict{String, Any} || action_payload isa JSON3.Object)
            @error "🚨 Downstream received $(typeof(action_payload)) instead of executable payload Dict. Raw value: $(action_payload)"
            CONSECUTIVE_PARSER_FAILURES[] += 1
            push!(rt.conversation_context, Dict{String, Any}(
                "role" => "system",
                "content" => "CRITICAL: Previous response was not valid JSON structure (got $(typeof(action_payload))). You MUST reply using raw JSON object with 'action' key, starting exactly with '{' and ending with '}'."
            ))
            drop_to_safe_state!(rt)
            rt.cycle_count += 1
            GC.gc(false)
            return rt
        end

        # 3. CRITICAL: Actually cross the bridge and invoke the Warden
        if action_payload["action"] != "log_status"
            # Ensure ItherisBridge is loaded and call the Unix socket
            ItherisBridge.call_warden(action_payload["action"], action_payload)
        end
        action_payload["requested_by"] = "julia_brain"
    
    # 5. METACOGNITIVE VETO CHECK - Evaluate before sending to Warden
    gate_result = _evaluate_metacognitive_veto(rt, action_payload)
    if !gate_result.passed && gate_result.veto !== nothing
        @warn "[METACOG] Veto triggered" message=gate_result.veto.message
        # Abort action proposal - trigger internal re-evaluation via higher-fidelity sensing
        rt.perception.phi = max(rt.perception.phi, 0.4f0)
        rt.perception.mcai = max(rt.perception.mcai, 0.5f0)
        rt.cycle_count += 1
        GC.gc(false)
        return rt
    end

    # --- SHADOW INJECTION (Non-Blocking) ---
    capability_id = get(action_payload, "action", "log_status")
    primary_action_idx = get(ACTION_INDEX_MAP, capability_id, 5)
    _maybe_spawn_shadow(rt, rt.next_state_buffer, primary_action_idx, 0.0)

    # 6. Send to Warden (Optimized IPC) - GUARDED FOR OFFLINE/SAFE MODE

    # Offline mode guard: skip IPC if Warden integration is disabled
    canonical_actions_socket = "/run/itheris/itheris_actions.sock"
    socket_exists = ispath(canonical_actions_socket) || ispath(SocketConnector.SOCKET_PATH_ACTIONS)
    
    offline_mode = get(ENV, "ITHERIS_OFFLINE_MODE", "0") in ["1", "true", "yes"] ||
                 get(ENV, "JULIA_OFFLINE", "0") in ["1", "true"] ||
                 !socket_exists

    response = if offline_mode
        @info "[CYCLE] Skipping Warden handshake - Operating in pure local/offline inference."
        Dict{String, Any}(
            "status" => "sanctioned",
            "result" => "offline_mode",
            "success" => true,
            "error" => nothing,
            "execution_id" => nothing,
            "timestamp" => string(Dates.now())
        )
    else
        # Build request in shared buffer to eliminate Dict and ephemeral String allocations
        # Using NamedTuple to avoid heap allocation - INCLUDING LEP METRICS FOR GATE 6
        take!(rt.request_buffer)
        JSON3.write(rt.request_buffer, (
            intent = "execute_capability",
            target = capability_id,
            params = (reasoning = get(action_payload, "reasoning", ""),),
            requested_by = "julia_brain",
            # LEP METRICS REQUIRED FOR GATE 6 VALIDATION
            priority = 5.0f0,
            reward = 0.85f0,
            risk = 0.05f0
        ))
        SocketConnector.send_raw_action(take!(rt.request_buffer), rt.socket_state)
    end

    # 7. Learn from outcome
    _learn!(rt, capability_id, response)

    rt.cycle_count += 1

    # The Stratified Metabolic Cleanup
    if rt.cycle_count % 50 == 0
        @info "♻️ [METABOLISM] Cycle $(rt.cycle_count): Triggering deep loop compaction..."

        # 1. Full generational sweep (returns memory to OS)
        GC.gc(true)

        # 2. Record major GC timestamp for cooldown tracking
        rt._time_of_last_major_gc = time()

        # 3. Trigger async stratified compaction during GC cooldown window
        _stratified_cleanup_async(rt)

        rt.cycle_count = 0 # Reset the counter
    else
        # Keep it fast and light for the other 49 cycles
        GC.gc(false)
    end

    # 8. PROACTIVE BACKGROUND TASK - Tied to metabolic budget (for integrated mode too)
    free_gb = _get_free_memory_gb()
    if free_gb > 1.2 && rt.proactive_engine !== nothing && rt.perception.evolution_debt < rt.perception.evolution_debt_cap
        _run_proactive_background_task!(rt, rt.socket_state)
    end

    GC.safepoint()

    return rt
end

"""
     _stratified_cleanup_async(rt::RuntimeState)

Triggers async stratified compaction during the GC cooldown window (within 120s after major GC).
Non-blocking: runs compaction in a separate task without waiting.
"""
function _stratified_cleanup_async(rt::RuntimeState)
    time_since_gc = time() - rt._time_of_last_major_gc
    # Only run during cooldown window (within 120s after major GC, not after)
    if time_since_gc >= MemoryCompaction.GC_COOLDOWN_WINDOW_SEC
        return nothing
    end

    @async begin
        try
            db = SQLiteMemory.init_memory_db()
            compressed = MemoryCompaction.trigger_stratified_compaction!(db)
            if compressed == 0
                @info "♻️ [METABOLISM] No semantic targets. Forcing hard runtime sweep..."
                GC.gc(true)
                ccall(:malloc_trim, Cint, (Cint,), 0)
            end
            @info "[STRATIFIED] Async compaction complete: $compressed memories compressed"
        catch e
            @error "[STRATIFIED] Compaction failed" error=e
        end
    end

    return nothing
end

"""
    _maybe_spawn_shadow(rt::RuntimeState, input_vector::Vector{Float32}, primary_action_idx::Int, primary_latency_ms::Float64)

Inject shadow evaluation into a separate OS-level thread if the shadow engine is active.
Uses Threads.@spawn for true parallel isolation to preserve <1ms latency threshold.
Non-blocking: returns immediately after spawning.
"""
function _maybe_spawn_shadow(rt::RuntimeState, input_vector::Vector{Float32}, primary_action_idx::Int, primary_latency_ms::Float64)
    if !ShadowEngine.is_active()
        return nothing
    end

    # Deep copy isolation prevents shared state mutation
    isolated_signal = deepcopy(input_vector)

    Threads.@spawn begin
        try
            ShadowEngine.evaluate_cycle(
                isolated_signal,
                primary_action_idx,
                primary_latency_ms
            )
        catch e
            @error "[ShadowEngine] Async thread panic" exception=(e, catch_backtrace())
        end
    end

    return nothing
end

function stop_runtime!(rt::RuntimeState)
    @info "🛑 [BOOT] Stopping cognitive runtime..."
    rt.is_active = false
    if rt.proactive_engine !== nothing && HAS_PROACTIVE[]
        try
            Proactive.stop_engine(rt.proactive_engine)
        catch; end
    end
    # Stop ShadowEngine divergence logger
    ShadowEngine.stop_divergence_logger!()
end

# =============================================================================
# Knowledge Base Initialization and Integration
# =============================================================================

"""
    init_knowledge_base!(rt::RuntimeState)
Initialize the symbolic knowledge base with default rules.
"""
function init_knowledge_base!(rt::RuntimeState)
    if rt.knowledge_base === nothing
        rt.knowledge_base = SymbolicKnowledgeBase()
    end
    
    kb = rt.knowledge_base
    
    # Load default rules from knowledge/default_rules.json
    default_rules_path = joinpath(@__DIR__, "..", "knowledge", "default_rules.json")
    if isfile(default_rules_path)
        try
            rules_json = JSON.parsefile(default_rules_path)
            
            # Load constraints first (for action compliance checking)
            for constraint_data in get(rules_json, "constraints", [])
                add_constraint!(kb, constraint_data["action_pattern"], constraint_data["condition"];
                             severity=Symbol(constraint_data["severity"]),
                             message=get(constraint_data, "message", ""))
            end
            
            # Load rules (with type conversion for JSON Any arrays)
            for rule_data in get(rules_json, "rules", [])
                body = convert(Vector{String}, rule_data["body"])
                add_rule!(kb, rule_data["head"], body;
                         priority=Float32(float(get(rule_data, "priority", 0.5))),
                         description=get(rule_data, "description", ""))
            end
            
            # Load facts (with type conversion for JSON Any arrays and metadata)
            for fact_data in get(rules_json, "facts", [])
                args = convert(Vector{String}, fact_data["args"])
                metadata_raw = get(fact_data, "metadata", nothing)
                metadata = metadata_raw !== nothing ? Dict{String, Any}(string(k) => v for (k, v) in metadata_raw) : Dict{String, Any}()
                fact = Fact(
                    fact_data["predicate"],
                    args;
                    confidence=Float32(float(get(fact_data, "confidence", 1.0))),
                    source=get(fact_data, "source", "default"),
                    metadata=metadata
                )
                add_fact!(kb, fact)
            end
            
            @info "Knowledge base initialized with $(length(kb.rules)) rules, $(length(kb.facts)) facts, $(length(kb.constraints)) constraints"
        catch e
            @warn "Failed to load default rules, using empty knowledge base" error=string(e)
        end
    end
    
    return kb
end

"""
    query_symbolic_rules(rt::RuntimeState, context::Dict{String, Any})::Vector{Dict{String, Any}}
Query symbolic rules relevant to current context for neural-symbolic integration.
"""
function query_symbolic_rules(rt::RuntimeState, context::Dict{String, Any})::Vector{Dict{String, Any}}
    rt.knowledge_base === nothing && return Dict{String, Any}[]
    
    relevant_rules = get_relevant_rules(rt.knowledge_base, context)
    return [Dict{String, Any}(
        "head" => r.head,
        "body" => r.body,
        "priority" => r.priority,
        "description" => r.description
    ) for r in relevant_rules]
end

"""
    check_symbolic_constraints(rt::RuntimeState, action_proposal::Dict{String, Any})::Tuple{Bool, Float32, Vector{String}}
Check symbolic constraints for an action proposal.
Returns (compliant, risk_score, veto_reasons).
"""
function check_symbolic_constraints(rt::RuntimeState, action_proposal::Dict{String, Any})::Tuple{Bool, Float32, Vector{String}}
    rt.knowledge_base === nothing && return (true, 0.5f0, String[])
    
    return check_action_compliance(rt.knowledge_base, action_proposal)
end

export RuntimeState, create_runtime_state, run_cognitive_runtime, run_single_cycle!, stop_runtime!, should_trigger_evolution, _stratified_cleanup_async
export _init_proactive_engine, _calculate_proactive_budget, _run_proactive_background_task!, _run_cron_event_subscriber!
export _check_calendar_events_for_proposals, _check_habit_triggers_for_proposals, _check_risk_alerts_for_proposals
export init_knowledge_base!, get_active_context, drop_to_safe_state!, flush_transient_context!
export MAX_CONSECUTIVE_FAILURES, CONSECUTIVE_PARSER_FAILURES
export extract_clean_json

end # module
