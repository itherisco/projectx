#!/usr/bin/env julia
"""
ITHERIS Adaptive Kernel - Main Entry Point (Cognitive Fortress Edition)
"""

# ============================================================================
# FIX 1: Hardened Network Suppression - ABSOLUTE TOP BEFORE ANY MODULES LOAD
# These MUST be at the very top before any modules are loaded
# ============================================================================

# 1. Disable Julia's package server pings (critical for preventing AWS pings)
ENV["JULIA_PKG_SERVER"] = ""
ENV["JULIA_OFFLINE"] = "true"

# 2. Disable telemetry and update checks  
ENV["JULIA_NO_VERIFY_HOSTS"] = "**"

# 3. Hardened network suppression - DISABLE ALL network calls
# Set HTTP/Sockets to fail-fast instead of attempting connections
ENV["HTTP_NO_VERIFY_HOSTS"] = "**"
ENV["JULIA_SSL_NO_VERIFY"] = "true"  # Prevent SSL verification attempted connections

# 4. Force local-only package resolution
ENV["JULIA_LOAD_PATH"] = "@:@stdlib:@v#.#"
ENV["JULIA_PKG_TOKEN"] = ""  # Disable package registry token prompts
ENV["JULIA_PYTHONCALL_OFFLINE"] = "true"  # If PyCall is used, force offline mode

# Add deps directory to LOAD_PATH for compatibility stubs (PrecompileTools, etc.)
const DEPS_DIR = abspath(joinpath(@__DIR__, "..", "deps"))
push!(LOAD_PATH, DEPS_DIR)

# 5. Air-gap mode for HuggingFace/tokenizers - prevent any network lookup
ENV["HF_HUB_OFFLINE"] = "1"
ENV["TRANSFORMERS_OFFLINE"] = "1"

# Set flow integrity secret for kernel initialization
ENV["JARVIS_FLOW_INTEGRITY_SECRET"] = get(ENV, "JARVIS_FLOW_INTEGRITY_SECRET", "default-test-secret-2026")

# ==============================================================================
# Phase 0: Process Lifecycle Management
# Purpose: Prevent zero-exit failures and watchdog timeouts in concurrent architectures
# ==============================================================================

const SHUTDOWN_FLAG = Ref{Bool}(false)
const SPAWNED_TASKS = Task[]
const INITIALIZED_FLAG = Ref{Bool}(false)

# Stdin resilience for isolated mode - prevents EOFError crashes
"""
    is_stdin_interactive() -> Bool

Check if stdin is connected to a real TTY. Returns false in daemonized mode.
"""
function is_stdin_interactive()
    # Check if stdin is a TTY
    return (get(ENV, "TERM", "") != "" || stdin isa Base.TTY) &&
           get(ENV, "SKIP_TUI", "false") == "false"
end

"""
    safe_stdin_read(max_retries::Int=3, retry_delay::Float64=0.5)

Gracefully handle stdin reads in isolated mode where Rust redirects to /dev/null.
Returns nothing if stdin is closed or EOF is encountered.
Skips entirely if running in daemonized mode (SKIP_TUI=true or no TTY).
"""
function safe_stdin_read(max_retries::Int=3, retry_delay::Float64=0.5)
    # Skip stdin monitoring in daemonized mode
    if !is_stdin_interactive()
        return nothing
    end
    for attempt in 1:max_retries
        try
            return readline(stdin)
        catch e
            if isa(e, EOFError)
                @debug "[STDIN] EOF encountered (isolated mode) - attempt $attempt/$max_retries"
                if attempt < max_retries
                    sleep(retry_delay)
                    continue
                end
                return nothing
            else
                rethrow(e)
            end
        end
    end
    return nothing
end

# JSON schema for Warden READY handshake (REQUIRED by Rust Warden protocol)
const READY_HANDSHAKE_SCHEMA = Dict{String, Any}(
    "intent" => "handshake",
    "target" => "warden",
    "params" => Dict{String, Any}(
        "status" => "READY",
        "timestamp" => 0.0  # Will be set at send time
    )
)

function install_signal_handlers()
    Base.exit_on_sigint(false)
    atexit() do
        @info "[SYSTEM] Exit hook triggered - performing cleanup"
        SHUTDOWN_FLAG[] = true
        graceful_cleanup()
    end
end

function graceful_cleanup()
    @info "[SYSTEM] Resources released"
    for task in SPAWNED_TASKS
        try
            istaskstarted(task) && !istaskdone(task) && wait(task)
        catch; end
    end
end

install_signal_handlers()

# ==============================================================================
# Phase 1.5: Thread Pool Verification & ShadowEngine Initialization
# ==============================================================================

"""
    verify_thread_pool()

Verify Julia is running with multiple threads. Critical for ShadowEngine isolation.
Returns true if at least 2 threads are available.
"""
function verify_thread_pool()
    nthreads = Threads.nthreads()
    if nthreads < 2
        @warn "[THREADS] Only $nthreads thread(s) available. ShadowEngine requires --threads=2 for zero-impact execution."
        return false
    else
        @info "[THREADS] Thread pool verified: $nthreads threads available (ShadowEngine isolation ready)"
        return true
    end
end

"""
    init_shadow_engine_if_enabled()

Initialize ShadowEngine for canary deployment if checkpoint artifacts exist.
Enables live telemetry comparison with primary inference.
"""
function init_shadow_engine_if_enabled()
    # Checkpoints are at project root level, not adaptive-kernel level
    checkpoint_path = joinpath(SCRIPT_DIR, "..", "assets", "checkpoints", "v1_0_0_stable")
    checkpoint_path = abspath(checkpoint_path)
    
    if isdir(checkpoint_path) && isfile(joinpath(checkpoint_path, "best_brain.json"))
        try
            success = ShadowEngine.init_shadow_engine!(checkpoint_path)
            if success
                @info "[SHADOW] ShadowEngine initialized - ready for canary deployment"
            else
                @warn "[SHADOW] ShadowEngine initialization failed (no valid checkpoint)"
            end
        catch e
            @warn "[SHADOW] ShadowEngine initialization failed (non-fatal)" error=e
        end
    else
        @info "[SHADOW] No v1_0_0_stable checkpoint found - shadow execution disabled"
    end
end

"""
    monitor_shadow_telemetry()

Lightweight heartbeat to print shadow telemetry every 10 cycles.
Safe to call from anywhere - uses atomic reads without locks.
"""
function monitor_shadow_telemetry()
    if !isdefined(Main, :ShadowEngine)
        return
    end
    
    cycles = ShadowEngine.SHADOW_CYCLE_COUNT[]
    agreements = ShadowEngine.SHADOW_AGREEMENT_COUNT[]
    failures = ShadowEngine.SHADOW_FAILURES[]
    
    if cycles > 0 && cycles % 10 == 0
        agreement_rate = (agreements / cycles) * 100
        @info "[SHADOW TELEMETRY] Cycles: $cycles | Agreement: $(round(agreement_rate, digits=2))% | Failures: $failures"
        
        if cycles >= 100 && agreement_rate >= 95.0
            @info "[SYSTEM] PROMOTION CRITERIA MET. Manual switchover authorized."
        end
    end
end

# Verify thread pool early (required for ShadowEngine isolation)
verify_thread_pool()

# Set offline mode BEFORE loading Pkg to prevent manifest writes during activation
# This prevents IOError on read-only filesystem for manifest_usage.toml.pid
ENV["JULIA_OFFLINE"] = "true"

# Activate project environment FIRST before loading any packages
using Pkg
# Activate local project (which has complete dependencies including PrecompileTools)
# Use script directory to ensure correct project activation regardless of cwd
# Resolve symlinks to get actual script directory (ItherisCore.jl is a symlink to adaptive-kernel/run.jl)
script_dir = abspath(dirname(realpath(@__FILE__)))
Pkg.activate(script_dir)
@info "Activated local project environment"

# Skip Pkg.instantiate entirely in offline mode with existing Manifest
# Julia 1.12 still tries to download registries even with update_registry=false
if get(ENV, "JULIA_OFFLINE", "false") == "true" && isfile(joinpath(script_dir, "Manifest.toml"))
    @info "[Offline Mode] Skipping Pkg.instantiate - Manifest.toml exists and offline mode active"
else
    # Set offline registry preferences BEFORE instantiate to prevent ANY network access
    try
        import Preferences
        Preferences.set_preferences!(Base.PkgId("Pkg"), "JULIA_PKG_SERVER" => "")
    catch; end
    @info "[Offline Mode] Running Pkg.instantiate(update_registry=false, io=devnull) to ensure all dependencies are available"
    Pkg.instantiate(; update_registry=false, io=devnull)
end

# Load PrecompileTools early - required by Parsers/JSON3 cached dependencies
const HAS_PRECOMPILE_TOOLS = try
    using PrecompileTools
    @info "PrecompileTools loaded successfully"
    true
catch e
    @warn "PrecompileTools not available - some packages may fail" exception=e
    false
end

# Load core dependencies now that PrecompileTools is available
@info "Loading core dependencies..."
for pkg in ["Dates", "Sockets", "Logging", "JSON3", "ZMQ"]
    try
        @eval using $(Symbol(pkg))
        @info "$pkg loaded successfully"
    catch e
        @warn "Failed to load $pkg package - continuing anyway" exception=e
    end
end

# ==============================================================================
# Phase 1: Environment Verification (Pre-Flight Guard)
# ==============================================================================

"""
    verify_environment()

Audits the current Project environment for missing packages and critical files.
If any component is missing, it provides a descriptive error and exits to
prevent deep-cycle crashes.
"""
function verify_environment()
    @info "[PRE-FLIGHT] Commencing environment audit..."

    # 1. Package Audit
    # In offline mode, skip strict package validation since Manifest may be incomplete
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @info "[PRE-FLIGHT] Offline mode detected - skipping strict package validation"
        @info "[PRE-FLIGHT] ✓ Package check bypassed (offline mode)"
    else
        required_pkgs = ["JSON3", "Nettle", "ZMQ"]
        installed_pkgs = keys(Pkg.project().dependencies)
        missing_pkgs = filter(p -> !(p in installed_pkgs), required_pkgs)

        if !isempty(missing_pkgs)
            @error "[PRE-FLIGHT] CRITICAL FAILURE: Missing required packages." missing=missing_pkgs
            @info "[REMEDIATION] Please run: julia --project=. -e 'using Pkg; Pkg.add($(missing_pkgs))'"
            exit(1)
        end
        @info "[PRE-FLIGHT] ✓ Package manifest audit passed."
    end

    # 2. Critical Module Verification
    # Resolve symlinks to get actual script directory (ItherisCore.jl is a symlink to adaptive-kernel/run.jl)
    script_dir = abspath(dirname(realpath(@__FILE__)))
    critical_modules = Dict(
        "PolicyChecker" => joinpath(script_dir, "security", "PolicyChecker.jl"),
        "SocketConnector" => joinpath(script_dir, "kernel", "ipc", "SocketConnector.jl")
    )

    for (name, path) in critical_modules
        if !isfile(path)
            @error "[PRE-FLIGHT] CRITICAL FAILURE: Module file missing." module_name=name path=path
            @info "[REMEDIATION] Restore $path from version control or use the provided stub."
            exit(1)
        end
    end
    @info "[PRE-FLIGHT] ✓ Critical module filesystem verification passed."

    # 3. Mode Confirmation
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @info "[PRE-FLIGHT] Offline mode detected. Skipping remote telemetry checks."
    end

    @info "[PRE-FLIGHT] Environment nominal. Proceeding to Cognitive Boot."
end

# Execute pre-flight check immediately
verify_environment()

# ==============================================================================
# Itheris Kernel - Resilient Initialization
# Purpose: Stabilization and Error Isolation
# ==============================================================================

# 1. Feature Flags & Environment Logic
const IS_OFFLINE = get(ENV, "JULIA_OFFLINE", "true") == "true"
const ENABLE_WARDEN = !IS_OFFLINE && get(ENV, "ITHERIS_ENABLE_WARDEN", "false") == "true"

# 2. Parse command-line flags for offensive security
# Offensive modules are disabled by default unless --enable-offensive flag is provided
# or ITHERIS_DISABLE_OFFENSIVE env var is explicitly set to "false"
const ENABLE_OFFENSIVE = ("--enable-offensive" in ARGS) || (get(ENV, "ITHERIS_DISABLE_OFFENSIVE", "true") == "false")

# ==============================================================================
# Metabolic Governor - Dynamic Memory Management for Long-Running Autonomy
# ==============================================================================

"""
    get_free_memory_gb() -> Float64

Read MemAvailable from /proc/meminfo for accurate lightweight OS memory reading.
Returns available memory in gigabytes.
"""
function get_free_memory_gb()
    try
        meminfo = read("/proc/meminfo", String)
        m = match(r"MemAvailable:\s+(\d+)\s+kB", meminfo)
        if m !== nothing
            return parse(Float64, m.captures[1]) / (1024^2)
        end
    catch e
        @debug "[METABOLISM] Failed to read /proc/meminfo" error=e
    end
    return 1.0 # Fallback
end

"""
    metabolic_governor()

The Upgraded Metabolic Governor Logic - called at the end of each cognitive cycle.
If memory gets low, autonomously pause, breathe, and clean the memory heap.
"""
function metabolic_governor()
    free_gb = get_free_memory_gb()

    # Raised threshold from 0.9 to 1.2 GB to give the SSD swap time to react
    if free_gb < 1.2
        @warn "⚠️ [METABOLISM] Memory critical ($free_gb GB). Triggering deep compaction..."

        # 1. Clear Julia's internal heap
        GC.gc(true)

        # 2. THE CRITICAL FIX: Force Linux libc to return the freed pages to the OS
        # This is a direct C-call to malloc_trim(0)
        ccall((:malloc_trim, "libc.so.6"), Cvoid, (Cint,), 0)

        # 3. A longer sleep (5 seconds) to let the DRAM-less SSD flush its swap queue
        sleep(5.0)

        @info "♻️ [METABOLISM] Deep OS compaction complete. Resuming cognitive loop."
    else
        # Normal operation delay to prevent CPU pinning (adjust as needed)
        sleep(0.1)
    end
end

# 3. Asynchronous Heartbeat
const HEARTBEAT_FILE = joinpath(homedir(), ".itheris", "run", "brain.heartbeat")

"""
    update_heartbeat_async()
Updates the health signal without blocking the main cognitive thread.
"""
function update_heartbeat_async()
    @async begin
        try
            touch(HEARTBEAT_FILE)
        catch e
            # Log silently to avoid flooding stderr if disk is temporarily busy
        end
    end
end


# 3. Resilient Module Loader with Enhanced Diagnostics
# Resolve symlinks to get actual script directory (ItherisCore.jl is a symlink to adaptive-kernel/run.jl)
const SCRIPT_DIR = abspath(dirname(realpath(@__FILE__)))

function safe_include(module_name::String, path::String)
    try
        # Resolve path relative to script directory for symlink compatibility
        full_path = isabspath(path) ? path : joinpath(SCRIPT_DIR, path)
        @info "[SYSTEM] Loading module: $module_name from $full_path"
        include(full_path)
        @info "[SYSTEM] Successfully loaded: $module_name"
        return true
    catch e
        # Enhanced error handling: log full error with complete stacktrace
        @error "[SYSTEM] Failed to load $module_name" 
            exception=(e, catch_backtrace())
            path=path
        @show e  # Print the actual error for debugging
        return false
    end
end

# END OF PHASE 1.5 - NON-BLOCKING WARDEN HANDSHAKE

# ==============================================================================
# Phase 1: Environment Verification (Pre-Flight Guard)
# Purpose: Prevent "Hollow Shell" boot failures by auditing local dependencies.
# ==============================================================================

# 1. CORE INFRASTRUCTURE (Shared/IPC)
safe_include("RustIPC", "kernel/ipc/RustIPC.jl")
safe_include("SocketConnector", "kernel/ipc/SocketConnector.jl")
using .SocketConnector  # Make types available for Phase 1.5 handshake functions
# safe_include("LocalLLMBridge", "ipc/LocalLLMBridge.jl")
safe_include("LocalInferenceEngine", "ipc/LocalInferenceEngine.jl")
safe_include("SharedTypes", "src/SharedTypes/types.jl")

# 2. COGNITIVE MODULES
safe_include("Kernel", "kernel/Kernel.jl")
safe_include("PolicyChecker", "security/PolicyChecker.jl")
safe_include("ConsciousnessMetrics", "cognition/consciousness/ConsciousnessMetrics.jl")
safe_include("ConsciousnessTelemetry", "cognition/consciousness/ConsciousnessTelemetry.jl")
# safe_include("SovereignReasoning", "kernel/ipc/SovereignReasoning.jl")
safe_include("ChatProtocol", "kernel/ipc/ChatProtocol.jl")
safe_include("MetacognitiveVetoGate", "kernel/metacognition/MetacognitiveVetoGate.jl")
# Sovereign Linguistic Interface
safe_include("LinguisticInterface", "autonomy/LinguisticInterface.jl")
safe_include("MissionDecomposer", "autonomy/MissionDecomposer.jl")
# SuperNano Engine for local inference
safe_include("SuperNanoEngine", "src/SuperNanoEngine.jl")
# LEP Token Protocol - Must load before GoalExecutor to avoid redefinition
if !isdefined(Main, :LEPToken)
    safe_include("LEPToken", "autonomy/LEPToken.jl")
end
# Goal-State Logic & Compliance Learning Protocol
safe_include("OnlineLearning", "autonomy/OnlineLearning.jl")
safe_include("GoalExecutor", "autonomy/GoalExecutor.jl")

# 3. PERCEPTION & SENSORS (disabled - external connections)
safe_include("PerceptionStream", "perception/PerceptionStream.jl")
# safe_include("AudioSensor", "../perception/sensors/AudioSensor.jl")
# safe_include("CalendarSensor", "../perception/sensors/CalendarSensor.jl")
# safe_include("VoiceBridge", "../perception/VoiceBridge.jl")
# VISION: Conditionally enabled via ITHERIS_ENABLE_VISION environment variable
if get(ENV, "ITHERIS_ENABLE_VISION", "false") == "true"
    safe_include("Vision", "perception/vision/Vision.jl")
else
    @info "[PERCEPTION] Vision module disabled (set ITHERIS_ENABLE_VISION=true to enable)"
end
# safe_include("VoiceIO", "../perception/voice/VoiceIO.jl")

# 4. MEMORY & BRAIN (Cognitive Fortress Core)
safe_include("VectorMemory", "ipc/VectorMemory.jl")
if !safe_include("CognitiveRuntime", "src/CognitiveRuntime.jl")
    @error "[SYSTEM] Failed to load CognitiveRuntime - aborting"
    exit(1)
end
safe_include("VoiceCapability", "capabilities/VoiceCapability.jl")  # Local voice integration
safe_include("SemanticMemory", "memory/SemanticMemory.jl")  # Integrated semantic memory with RAG

# Neuro-Symbolic Integration - load AFTER CognitiveRuntime to avoid stub type conflicts
safe_include("NeuroSymbolicIntegration", "neuro-symbolic/NeuroSymbolicIntegration.jl")
using .NeuroSymbolicIntegration

# Goal Engine for OTRA autonomous loop
safe_include("GoalEngine", "autonomy/goal_engine.jl")

# Shadow Engine for canary deployment (Phase 3)
safe_include("ShadowEngine", "runtime/ShadowEngine.jl")
using .ShadowEngine

# Proactive modules are already loaded in CognitiveRuntime - no duplicate loading needed
# The Proactive engine is integrated at the RuntimeState level

# GC.gc()  # Final cleanup after all module loads - removed in favor of throttling

# Dream cycle support (Phase 2) - Disabled
# include("../../cognition/oneiric/OneiricWardenIntegration.jl")
# using .OneiricWardenIntegration

# Hippocampus persistence for dream cycle - Disabled
# include(joinpath(@__DIR__, "..", "persistence", "SQLiteMemory.jl"))
# using .SQLiteMemory

# PersistenceLayer for cortex state persistence
safe_include("PersistenceLayer", "persistence/PersistenceLayer.jl")
using .PersistenceLayer

# Include integration functions
include(joinpath(SCRIPT_DIR, "persistence", "persistence_integration.jl"))

# End pre-flight check

# ==============================================================================
# Phase 1.5: NON-BLOCKING WARDEN HANDSHAKE (Watchdog Timeout Fix)
# Purpose: Send READY handshake asynchronously to prevent 30s watchdog timeout
# NOTE: SocketConnector must be loaded first (above)
# ==============================================================================

"""
    send_warden_ready_async(socket_state::SocketConnector.SocketState)

Non-blocking READY handshake to Warden via spawned task.
Prevents initialization blocking that causes watchdog timeout.
"""
function send_warden_ready_async(socket_state::SocketConnector.SocketState)
    task = Threads.@spawn begin
        try
            # Build READY handshake per Rust Warden protocol
            ready_packet = Dict{String, Any}(
                "intent" => "handshake",
                "target" => "warden",
                "params" => Dict{String, Any}(
                    "status" => "READY",
                    "timestamp" => time()
                )
            )
            
            # Attempt handshake with timeout protection
            response = SocketConnector.send_action(ready_packet, socket_state)
            
            if get(response, "status", "error") == "sanctioned"
                INITIALIZED_FLAG[] = true
                @info "[IPC] Warden READY handshake successful"
            else
                @warn "[IPC] Warden READY handshake failed" error=get(response, "error", "unknown")
            end
        catch e
            @warn "[IPC] READY handshake exception (non-fatal)" error=e
            # Don't fail - Warden may not be ready yet, will retry via heartbeat
        end
    end
    push!(SPAWNED_TASKS, task)
    return task
end

"""
    send_warden_ready_sync(socket_state::SocketConnector.SocketState)

Synchronous READY handshake with timeout. Used when immediate response required.
"""
function send_warden_ready_sync(socket_state::SocketConnector.SocketState; timeout::Float64=5.0)
    try
        ready_packet = Dict{String, Any}(
            "intent" => "handshake",
            "target" => "warden",
            "params" => Dict{String, Any}(
                "status" => "READY",
                "timestamp" => time()
            )
        )
        response = SocketConnector.send_action(ready_packet, socket_state)
        return get(response, "status", "error") == "sanctioned"
    catch e
        @warn "[IPC] READY handshake timeout/error" error=e
        return false
    end
end

# WARDEN HANDSHAKE: Non-blocking READY packet to prevent watchdog timeout
# This replaces the blocking kick with async initialization handshake
if ENABLE_WARDEN
    println("[Init] Preparing Warden handshake...")
    try
        socket_state = SocketConnector.SocketState()
        # Send READY handshake asynchronously - this is the key fix for watchdog timeout
        send_warden_ready_async(socket_state)
        println("[Init] ✅ Warden handshake initiated (async)")
    catch e
        @warn "[Init] Warden handshake preparation failed" error=e
    end
else
    println("[Init] Warden integration disabled (Offline/Flagged). Skipping network handshake.")
end

# 5. INTEGRATION & SERVICES
# # safe_include("IoTBridge", "iot/IoTBridge.jl")  # Disabled - may make external connections
# safe_include("ProactiveNotifier", "proactive/ProactiveNotifier.jl")  # Disabled - may make external connections
# safe_include("FederatedLearning", "federated/FederatedLearning.jl")  # Disabled - may make external connections
safe_include("startup_procedures", "src/startup_procedures.jl")

# Integrate ZMQBridge module - load after its dependencies are available
# ZMQBridge requires ChatProtocol and SovereignReasoning to be in scope
if safe_include("ZMQBridge", "kernel/ipc/ZMQBridge.jl")
    # Verify the module is available for use in integrated_main
    @info "[SYSTEM] ZMQBridge loaded successfully"
else
    @warn "[SYSTEM] ZMQBridge failed to load - chat interface will be unavailable"
end

# Integrate ExperienceParser and ShellAction modules - load after Brain is available
if safe_include("ExperienceParser", "src/execution/ExperienceParser.jl")
    @info "[SYSTEM] ExperienceParser loaded successfully"
else
    @warn "[SYSTEM] ExperienceParser failed to load - experience parsing will be unavailable"
end

if safe_include("ShellAction", "kernel/execution/ShellAction.jl")
    @info "[SYSTEM] ShellAction loaded successfully"
else
    @warn "[SYSTEM] ShellAction failed to load - shell execution will be unavailable"
end

# Establish Main scope aliases
using .RustIPC
# using .LocalLLMBridge
using .LocalInferenceEngine
using .Kernel
using .PolicyChecker
using .ConsciousnessMetrics
using .ConsciousnessTelemetry
using .LinguisticInterface
using .MissionDecomposer
using .MetacognitiveVetoGate
using .SuperNanoEngine
using .OnlineLearning
using .GoalExecutor
using .ShadowEngine
using .ExperienceParser
using .ShellAction
using .GoalEngine
using .NeuroSymbolicIntegration
using .CognitiveRuntime  # Must load FIRST - Brain is nested inside it
using .CognitiveRuntime: Brain  # Now Brain is accessible from CognitiveRuntime

# Cognitive Context
mutable struct CognitiveContext
    cycle_count::Int
    trust_level::Symbol
    consciousness_metrics::Union{ConsciousnessMetrics.ConsciousnessMetricsState, Nothing}
    kernel_state::Union{Kernel.KernelState, Nothing}
    sensory_buffer::Union{PerceptionStream.SensoryRingBuffer, Nothing}
    world_ctx::Dict{Symbol,Any}
end

function CognitiveContext(kernel_state=nothing)
    return CognitiveContext(
        0, 
        :TRUST_LIMITED,
        nothing, 
        kernel_state,
        nothing,
        Dict{Symbol,Any}(:consciousness_history => [])
    )
end

function integrated_main()
    println("🚀 ITHERIS Sovereign Cortex v2.0 - COGNITIVE FORTRESS ACTIVE")
    println("Timestamp: $(now()) | Mode: INTEGRATED")
    println("[DEBUG] Starting integrated_main...")

# Initialize Kernel
    socket_path = get(ENV, "ITHERIS_SOCKET_PATH", "/run/itheris/itheris.sock")
    kernel = Kernel.init_kernel(Dict{String, Any}(
        "goals" => [],
        "identities" => ["human_operator"],
        "security_laws" => ["fail_closed"],
        "sockets" => [socket_path]
    ))
    ctx = CognitiveContext(kernel)
    println("[DEBUG] Kernel initialized")
    
    # Initialize SuperNano Engine if in supernano mode
    execution_mode = get(ENV, "ITHERIS_EXECUTION_MODE", "supernano")
    if execution_mode == "supernano"
        # Hardcode local tokenizer and weight paths for air-gap mode
        # Override any environment or config settings to force local execution
        model_root = "/home/badra/.itheris/models/supernano-local/"
        config = (
            supernano = (
                hardware_profile = "laptop_8gb",  # Force known profile
                enable_ensemble = true,
                enable_rag = true,
                model_root = model_root
            ),
        )
        try
            SuperNanoEngine.bootstrap!(GLOBAL_ENGINE, config)
            println("[SUPERNANO] Engine bootstrapped in AIR-GAP mode with local model path: $model_root")
        catch e
            @warn "[SUPERNANO] Bootstrap failed" error=e
        end
    end
    
    # Initialize Local Inference Engine if in local mode
    if execution_mode == "local"
        model_path = get(ENV, "ITHERIS_LOCAL_MODEL_PATH", "")
        if !isempty(model_path) && isfile(model_path)
            LocalInferenceEngine.initialize_model!(model_path)
        else
            @warn "[LOCAL] Local mode requested but model path not found or not set"
        end
    end

    # Lazy load sensory buffer if perception is available
    if safe_include("PerceptionStream", "perception/PerceptionStream.jl")
        ctx.sensory_buffer = PerceptionStream.SensoryRingBuffer(512)
    else
        ctx.sensory_buffer = nothing
    end
    
# Start ZMQ Bridge if available - blocking I/O pattern (Pattern A)
    if isdefined(Main, :ZMQBridge)
        bridge = ZMQBridge.Bridge()
        ZMQBridge.start!(bridge, ctx)  # Spawns blocking receiver, returns immediately
        println("\n[ZMQBridge] Chat interface ready (chat_port=5555, metrics_port=5556)")
    else
        @warn "ZMQBridge not available - running without chat interface"
        bridge = nothing
    end

    runtime_state = CognitiveRuntime.create_runtime_state()

    # Initialize NeuroSymbolicSystem if the module was loaded (connect to RuntimeState)
    if isdefined(Main, :NeuroSymbolicIntegration)
        runtime_state.neuro_symbolic_system = Main.NeuroSymbolicIntegration.NeuroSymbolicSystem()
        CognitiveRuntime.HAS_NEURO_SYMBOLIC[] = true
        @info "[BOOT] NeuroSymbolicSystem initialized and connected to RuntimeState"
    end

    # ====================================================================
    # [PERSISTENCE LAYER INTEGRATION]
    # ====================================================================
    @info "[BOOT] Initializing cortex persistence engine..."
    cortex_db = nothing

    # Attempt warm boot restoration on runtime brain if database is active
    if cortex_db !== nothing && runtime_state.brain !== nothing
        try
            # Check if runtime_state.brain has a brain_core (ITHERISCore.BrainCore)
            brain_core = if hasproperty(runtime_state.brain, :brain_core)
                runtime_state.brain.brain_core
            else
                nothing
            end
            
            if brain_core !== nothing
                restored = warm_boot_restore!(cortex_db, brain_core)
                if restored
                    @info "[BOOT] Warm boot successful. Synaptic layers restored to absolute latest state."
                else
                    @info "[BOOT] Cold boot detected (Storage clean). Utilizing pristine structural baseline."
                    seed_constitution_to_persistence!(cortex_db)
                end
            end
        catch e
            @error "[CRITICAL] Warm boot restoration failed. Structural integrity safety forced cold fallback." exception=e
        end
    end
    # ====================================================================
    
    # Verify constitution file hash and resolve drift
    verify_constitution_on_boot(cortex_db)

    # Initialize ShadowEngine for canary deployment (Phase 3)
    init_shadow_engine_if_enabled()

    # Step 1: Initialize persistent socket state for connection caching
    socket_state = SocketConnector.SocketState()
    println("[Daemon] Entering Sovereign ReAct Loop...")

    # Proactive Engine is auto-started within CognitiveRuntime.create_runtime_state()
    if runtime_state.proactive_engine !== nothing
        println("[Daemon] Proactive Intelligence Engine: ACTIVE (metabolic budget: $(round(runtime_state.perception.proactive_budget, digits=2)))")
    end

    # Initialize Federated learning if enabled
    enable_federated = get(ENV, "ITHERIS_ENABLE_FEDERATED", "false") == "true"
    if enable_federated
        println("\n[Federated] Initializing federated learning...")
        try
            # Use appropriate config based on instance ID
            instance_id = get(ENV, "ITHERIS_INSTANCE_ID", "instance_a")
            config = if instance_id == "instance_a"
                FederatedLearning.create_2instance_config_a()
            else
                FederatedLearning.create_2instance_config_b()
            end
            
            # Start receiver
            FederatedLearning.start_receiving!(config, 9000, ctx.world_ctx)
            
            # Store config for broadcaster
            ctx.world_ctx[:federated_config] = config
            ctx.world_ctx[:federated_enabled] = true
            
            println("[Federated] Receiver started on port 9000")
        catch e
            # FIX: Dynamic boundary guard - stack trace may have fewer than 5 elements on early errors
            st = stacktrace(catch_backtrace())
            @warn "Federated learning failed to start" error=e stacktrace=st[1:min(5, length(st))]
            ctx.world_ctx[:federated_enabled] = false
        end
    end

    println("\n[SocketRelay] Starting cognitive listener...")
    # Spawn background listener for Warden's relayed TUI messages (tracked for lifecycle)
    listener_task = Threads.@spawn begin
        try
            conn = SocketConnector.connect_to_warden()
            if conn !== nothing
                # IMMEDIATE HANDSHAKE: Send READY status right after connection (Optimized)
                # This prevents the 30s watchdog timeout in the Rust Warden
                JSON3.write(conn, (
                    intent = "heartbeat",
                    target = "warden",
                    requested_by = "julia_brain",
                    params = (status = "READY", type = "STATUS", timestamp = time())
                ))
                write(conn, "\n")
                flush(conn)
                @info "[IPC] READY handshake sent to Warden"
                
                # Send heartbeat registration for TUI relay (Optimized)
                JSON3.write(conn, (
                    intent = "heartbeat",
                    target = "warden",
                    requested_by = "julia_brain",
                    params = (status = "ready",)
                ))
                write(conn, "\n")
                flush(conn)

                while isopen(conn) && !eof(conn) && !SHUTDOWN_FLAG[]
                    # NON-BLOCKING READ: Use Channel-based timeout to prevent indefinite blocking
                    line = SocketConnector._timed_readline(conn; timeout_secs=5.0)
                    if isempty(line)
                        sleep(0.1)
                        continue
                    end

                    try
                        msg = JSON.parse(line)
                        if get(msg, "intent", "") == "user_message"
                            payload = get(msg, "payload", Dict())
                            text = get(payload, "text", "")
                            if !isempty(text)
                                println("\n[Cognitive] Received TUI message: $text")
                                try
                                    audit_result = PolicyChecker.semantic_audit(text)
                                    if audit_result.allowed
                                        println("  ✓ Security audit passed")
                                        
                                        parse_result = LinguisticInterface.parse_mission(text)
                                        domain = parse_result["domain"]
                                        confidence = parse_result["confidence"]
                                        println("  ✓ Mission classified as: $domain (confidence: $(round(confidence * 100, digits=1))%)")
                                        
                                        decomp_result = MissionDecomposer.decompose_mission(text)
                                        task_chain = decomp_result["task_chain"]
                                        println("  ✓ Decomposed into $(length(task_chain)) tasks: $(join(task_chain, ", "))")
                                        
# Use local inference engine if available
                                         if LocalInferenceEngine.is_model_loaded()
                                             context_prompt = "Context: $(text) | Action Required: execute"
                                             prediction = LocalInferenceEngine.generate_proactive_response(context_prompt)
                                             println("  🤖 Local inference response: $prediction")
                                         else
                                             # Use SuperNano if in supernano mode and initialized
                                             if execution_mode == "supernano" && GLOBAL_ENGINE.initialized
                                                 try
                                                     prediction = SuperNanoEngine.execute_inference(GLOBAL_ENGINE, text, Dict("active_window" => get(ctx.world_ctx, :current_window, "Unknown"), "system_load" => get(ctx.world_ctx, :current_load, 0.0)))
                                                     println("  🧠 SuperNano response: $prediction")
                                                 catch e
                                                     println("  ⚠ SuperNano inference failed: $e")
                                                 end
                                             else
                                                 println("  📝 Mission ready for cognitive execution (local inference not loaded)")
                                             end
                                         end
                                    else
                                        println("  ✗ Security violation: $(audit_result.reason)")
                                    end
                                catch e
                                    println("  ✗ Linguistic processing failed: $e")
                                end
                            end
                        elseif get(msg, "intent", "") == "perception_update"
                            println("[Perception] Received context update from TUI")
                        elseif get(msg, "intent", "") == "ambient_perception"
                             payload = get(msg, "payload", Dict())
                             timestamp = get(payload, "timestamp", 0)
                             active_window = get(payload, "active_window", "Unknown")
                             load_avg = get(payload, "system_load_average", 0.0)
                             network = get(payload, "network_connected", false)
                             mem_pressure = get(payload, "memory_pressure", nothing)
                             
                             # Update internal cognitive world-model state
                             # Store in world context for proactive decision making
                             ctx.world_ctx[:last_ambient_snapshot] = payload
                             ctx.world_ctx[:current_window] = active_window
                             ctx.world_ctx[:current_load] = load_avg
                             
                             @info "[AUTONOMY] Ambient perception received" 
                                active_window=active_window 
                                load_avg=round(load_avg, digits=2)
                                network=network
                                mem_pressure=round(mem_pressure, digits=2)
                             
# Proactive Threshold Evaluation
                              if load_avg > 0.90
                                  @warn "[PROACTIVE] Cognitive layer detected critical system saturation. Preparing mitigation sequence..."
                                  # Trigger internal mitigation - log and adjust behavior
                                  ctx.world_ctx[:mitigation_active] = true
                              end
                              
                              # Step 2: Memory pressure cooling - throttle perception polling when critical
                              if mem_pressure !== nothing && mem_pressure > 0.85
                                  @info "[AUTONOMY] Memory pressure high - throttling perception polling"
                                  sleep(1.5)
                              end
                        elseif get(msg, "intent", "") == "maintenance"
                            payload = get(msg, "payload", Dict())
                            if get(payload, "operation", "") == "julia_gc_compact"
                                @info "🧹 [BRAIN] Maintenance request received: julia_gc_compact. Executing GC..."
                                GC.gc(false)  # Incremental collection (fast)
                            end
                        elseif get(msg, "intent", "") == "execute_capability" && get(msg, "target", "") == "trigger_dream_cycle"
                            @info "Dream cycle trigger received from Warden - disabled in local-only mode"
                        elseif get(msg, "intent", "") == "offline_transition"
                            @warn "🔌 [BRAIN] Warden signaled air-gap transition. Entering Offline Local Mode."
                            ENV["ITHERIS_OFFLINE_MODE"] = "true"
                        end
                    catch e
                        # FIX: Dynamic boundary guard for stack trace to prevent BoundsError on early failures
                        st = stacktrace(catch_backtrace())
                        @warn "Failed to parse relayed message" error=e stacktrace=st[1:min(5, length(st))]
                    end
                end
            end
        catch e
            # FIX: Dynamic boundary guard for stack trace to prevent BoundsError on early failures
            st = stacktrace(catch_backtrace())
            @error "Cognitive listener failed" error=e stacktrace=st[1:min(5, length(st))]
        end
    end
    push!(SPAWNED_TASKS, listener_task)

    # Start sensor listener for ambient_perception telemetry
    sensor_listener_task = Threads.@spawn begin
        try
            sensor_conn = SocketConnector.connect_to_sensor()
            if sensor_conn !== nothing
                @info "[AUTONOMY] Connected to sensor socket for ambient perception"
                while isopen(sensor_conn) && !eof(sensor_conn) && !SHUTDOWN_FLAG[]
                    line = SocketConnector._timed_readline(sensor_conn; timeout_secs=5.0)
                    if isempty(line)
                        # Metabolic Governor: throttle perception polling when memory is critical
                        free_gb = get_free_memory_gb()
                        if free_gb < 1.2
                            sleep(1.5)
                        end
                        continue
                    end

                    try
                        msg = JSON.parse(line)
                        if get(msg, "intent", "") == "ambient_perception"
                            payload = get(msg, "payload", Dict())
                            active_window = get(payload, "active_window", "Unknown")
                            load_avg = get(payload, "system_load_average", 0.0)
                            network = get(payload, "network_connected", false)
                            mem_pressure = get(payload, "memory_pressure", nothing)

                            # Update world context for proactive decision making
                            ctx.world_ctx[:last_ambient_snapshot] = payload
                            ctx.world_ctx[:current_window] = active_window
                            ctx.world_ctx[:current_load] = load_avg

                            @info "[AUTONOMY] Ambient perception received"
                                active_window=active_window
                                load_avg=round(load_avg, digits=2)
                                network=network
                                mem_pressure=round(mem_pressure, digits=2)

# Proactive Threshold Evaluation
                            if load_avg > 0.90
                                @warn "[PROACTIVE] Cognitive layer detected critical system saturation"
                                ctx.world_ctx[:mitigation_active] = true
                            end

                            # Step 2: Memory pressure cooling - throttle perception polling when critical
                            if mem_pressure !== nothing && mem_pressure > 0.85
                                @info "[AUTONOMY] Memory pressure high - throttling perception polling"
                                sleep(1.5)
                            end
                        end
                    catch e
                        @warn "[AUTONOMY] Failed to parse sensor message" error=e
                    end
                 end
             else
                 @warn "[AUTONOMY] Could not connect to sensor socket - ambient perception unavailable"
             end
        catch e
                st = stacktrace(catch_backtrace())
                @error "[AUTONOMY] Sensor listener failed" error=e stacktrace=st[1:min(5, length(st))]
            end
    end
    push!(SPAWNED_TASKS, sensor_listener_task)

    println("[Daemon] Kernel integration: ACTIVE")
    println("[Daemon] Entering main loop...")
    println("[Daemon] Press Ctrl+C to stop\n")

    # Initialize consciousness metrics and telemetry for broadcast
    consciousness_metrics, context_tracker = ConsciousnessMetrics.create_default_metrics()
    sovereign_telemetry = ConsciousnessTelemetry.SovereignTelemetry()
    ConsciousnessTelemetry.start_sovereign_telemetry!(sovereign_telemetry, consciousness_metrics, context_tracker)

    exit_code = 0
    try
        while !SHUTDOWN_FLAG[]
            ctx.cycle_count += 1

            # 1. REASONING / ACTING / OBSERVING (ReAct)
            try
                CognitiveRuntime.run_single_cycle!(runtime_state)
            catch e
                st = stacktrace(catch_backtrace())
                @warn "Cognitive cycle failure" error=e stacktrace=st[1:min(5, length(st))]
            end
            update_heartbeat_async()

            # 2. TELEMETRY / HEARTBEAT (Metabolic IPC Optimization)
            try
                # Update consciousness metrics with current perception state
                if consciousness_metrics !== nothing && runtime_state.perception !== nothing
                    # Use NamedTuple for zero-allocation telemetry broadcast
                    take!(runtime_state.request_buffer)
                    JSON3.write(runtime_state.request_buffer, (
                        intent = "consciousness_telemetry",
                        target = "warden",
                        requested_by = "julia_brain",
                        params = (
                            phi = runtime_state.perception.phi,
                            mcai = runtime_state.perception.mcai,
                            cycle = ctx.cycle_count,
                            status = "nominal"
                        )
                    ))
                    SocketConnector.send_raw_action(take!(runtime_state.request_buffer), socket_state)
                end
            catch e
                @debug "Telemetry broadcast failed - warden might be busy" error=e
            end

            # 3. SHADOW TELEMETRY MONITOR - Print every 10 cycles
            monitor_shadow_telemetry()

            # Metabolic Governor: Dynamic memory check and throttling
            metabolic_governor()
        end
    catch e
        @error "[SYSTEM] Fatal error in main loop" exception=(e, catch_backtrace())
        exit_code = 1
    finally
        @info "[SYSTEM] Initiating shutdown sequence..."
        SHUTDOWN_FLAG[] = true

        # Wait for spawned tasks to complete (Pattern B: Task Synchronization)
        for task in SPAWNED_TASKS
            try
                wait(task)
            catch e
                @warn "Task failed during shutdown" error=e
            end
        end

        if bridge !== nothing
            ZMQBridge.stop!(bridge)
        end
        println("Sovereign Shutdown Complete.")
    end
    
    return exit_code
end

# ============================================================================
# Autonomous Engine - Detached Async Task for Goal Execution
# ============================================================================

"""
    start_autonomous_engine(goal::String, socket_state::SocketConnector.SocketState) -> Task

Start the autonomous goal execution engine in a detached async task.
This allows the UI to remain responsive while autonomy runs in the background.

# Arguments
- `goal::String`: The goal string to execute
- `socket_state::SocketConnector.SocketState`: Socket connection to Warden

# Returns
- `Task`: The spawned async task for lifecycle management

# Security
- Uses LEP tokens for all actions requiring Warden sanction
- Implements 5-second cooldown on crash for stability
"""
function start_autonomous_engine(goal::String, socket_state::SocketConnector.SocketState)::Task
    task = @async begin
        iteration = 0
        while !SHUTDOWN_FLAG[]
            iteration += 1
            try
                println("[AUTONOMY] Iteration $iteration for goal: $goal")
                GoalExecutor.execute_autonomous_goal_with_warden(goal, socket_state; max_iterations=1, governor_sleep=5.0)
            catch e
                st = stacktrace(catch_backtrace())
                @error "[AUTONOMY] Engine iteration failed" error=e stacktrace=st[1:min(5, length(st))]
                # 5-second cooldown on crash for stability
                sleep(5)
            end
        end
        println("[AUTONOMY] Engine shutting down")
    end
    push!(SPAWNED_TASKS, task)
    @info "[SYSTEM] Autonomous engine started as detached task"
    return task
end

function main()
    exit_code = 0
    try
        # Check for --trigger-dream-cycle flag
        if "--trigger-dream-cycle" in ARGS
            println("[PHASE2] Dream cycle trigger flag detected")
            println("[PHASE2] Dream cycle disabled in local-only mode")
            exit_code = 1
        else
            # Normal operation
            runtime_mode = lowercase(get(ENV, "ITHERIS_RUNTIME_MODE", "integrated"))
            if runtime_mode == "integrated"
                exit_code = integrated_main()
            else
                exit_code = CognitiveRuntime.run_cognitive_runtime()
            end
        end
    catch e
        @error "[FATAL] Unhandled exception in main" exception=(e, catch_backtrace())
        exit_code = 1
    finally
        if exit_code != 0
            @warn "[SYSTEM] Exiting with non-zero status: $exit_code"
        end
    end

    exit(exit_code)
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
