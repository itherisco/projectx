#!/usr/bin/env julia
# harness/run.jl - Main event loop orchestrator

using JSON
using Dates
using Statistics

# Kernel.jl includes Persistence.jl internally - don't include separately to avoid redefinition errors
include("../kernel/Kernel.jl")
include("../memory/GoalLedger.jl")

using .Kernel
using .GoalLedger

# Global registry (no UNSAFE_MODE - kernel sovereignty cannot be bypassed)
const CAPABILITY_REGISTRY = Dict{String, Any}()

# Module cache to avoid redefinition warnings
const LOADED_CAPABILITY_MODULES = Dict{String, Module}()

"""
    load_registry(registry_file::String)
Load capability metadata from JSON registry.
Supports both nested format (with "capabilities" key) and flat format.
"""
function load_registry(registry_file::String)
    if !isfile(registry_file)
        @warn "Registry file not found: $registry_file"
        return
    end
    
    registry_data = JSON.parsefile(registry_file)
    
    # Handle both nested format (with "capabilities" key) and flat format
    caps = if haskey(registry_data, "capabilities")
        registry_data["capabilities"]
    else
        values(registry_data)
    end
    
    for cap in caps
        CAPABILITY_REGISTRY[cap["id"]] = cap
    end
    @info "Loaded $(length(CAPABILITY_REGISTRY)) capabilities"
end

"""
    default_permission_handler(risk::Union{String, Float32})::Bool
Default permission handler: allow "low" risk (or risk < 0.3), deny higher risk.
Can be overridden with --unsafe flag.
"""
function default_permission_handler(risk::Union{String, Float32})::Bool
    # Security: Never bypass sovereignty - always use proper risk assessment
    # This function provides a default implementation but the Kernel
    # performs its own risk assessment independently
    
    if risk isa Float32
        return risk < 0.3f0  # Allow low numeric risk (less than 0.3)
    else
        return risk == "low"  # Only allow low-risk by default
    end
end

"""
    execute_capability(cap_id::String, params::AbstractDict=Dict())::Dict{String,Any}
Execute a capability by loading and invoking it.
"""
function execute_capability(cap_id::String, params::AbstractDict=Dict{String, Any}())::Dict{String, Any}
    # Convert any AbstractDict to Dict{String, Any}
    if !(params isa Dict{String, Any})
        params = Dict{String, Any}(string(k) => v for (k, v) in params)
    end
    
    cap_meta = get(CAPABILITY_REGISTRY, cap_id, nothing)
    
    if cap_meta === nothing
        return Dict{String, Any}(
            "success" => false,
            "effect" => "Capability not found: $cap_id",
            "actual_confidence" => 0.0f0,
            "energy_cost" => 0.0f0
        )
    end
    
# Load capability module dynamically
    cap_file = "capabilities/$cap_id.jl"

    try
        if !isfile(cap_file)
            return Dict{String, Any}(
                "success" => false,
                "effect" => "Capability file not found: $cap_file",
                "actual_confidence" => 0.0f0,
                "energy_cost" => 0.0f0
            )
        end

        # Get the module name - try multiple conventions
        # Convention 1: ObserveCPU (uppercase acronym parts)
        parts = split(cap_id, "_")
        module_name_v1 = join([p == "cpu" || p == "http" || p == "iot" || p == "mcp" ? uppercase(p) : uppercasefirst(p) for p in parts])
        # Convention 2: Titlecase each part, preserve existing uppercase
        module_name_v2 = join([uppercasefirst(p) for p in parts])

        # Check cache first - use cap_id as the cache key
        mod = get(LOADED_CAPABILITY_MODULES, cap_id, nothing)

        if mod === nothing
            # Include and cache the module
            include(cap_file)

            # Try both conventions to find the module
            for candidate in [module_name_v1, module_name_v2]
                try
                    mod_candidate = getfield(Main, Symbol(candidate))
                    LOADED_CAPABILITY_MODULES[cap_id] = mod_candidate
                    mod = mod_candidate
                    break
                catch
                    continue
                end
            end
        end
        
        if mod === nothing
            error("Could not find module for capability $cap_id. Tried: $module_name_v1, $module_name_v2")
        end
        result = mod.execute(params)
        
        # Ensure result is Dict{String, Any}
        if !(result isa Dict{String, Any})
            result = Dict{String, Any}(k => v for (k, v) in result)
        end
        return result
        
    catch e
        return Dict{String, Any}(
            "success" => false,
            "effect" => "Execution error: $(string(e))",
            "actual_confidence" => 0.0f0,
            "energy_cost" => 0.0f0,
            "error" => string(e)
        )
    end
end

"""
    make_capability_candidates()::Vector{Dict{String,Any}}
Return list of available capabilities (metadata only).
"""
function make_capability_candidates()::Vector{Dict{String, Any}}
    return collect(values(CAPABILITY_REGISTRY))
end

"""
    run_harness(cycles::Int=20; unsafe::Bool=false, registry_path::String="registry/capability_registry.json")
Main entry point: initialize kernel, load capabilities, run event loop.
"""
function run_harness(cycles::Int=20; registry_path::String="registry/capability_registry.json")
    # SECURITY: No unsafe parameter - kernel sovereignty cannot be bypassed
    # All actions must go through proper Kernel approval
    
    @info "=== Adaptive Kernel Harness ===" cycles
    
    # Initialize persistence
    init_persistence()
    
    # Load registry
    load_registry(registry_path)
    
    # Initialize kernel
    # Ensure all core architectural keys are allocated at boot for Rust Warden handshake
    kernel_config = Dict{String, Any}(
        "goals"           => [
            Dict("id" => "nominal_operation", "description" => "Maintain system nominal operation", "priority" => 0.9),
            Dict("id" => "observe", "description" => "Continuous observation of system state", "priority" => 0.8)
        ],
        "observations"    => Dict(
            "cpu_load" => 0.5,
            "memory_usage" => 4096,
            "disk_io" => 100
        ),
        "identities"      => ["human_operator"],  # Matches Rust Warden's security rules
        "security_laws"   => ["fail_closed"],      # Enables fail-closed security model
        "sockets"         => ["/run/itheris/itheris_actions.sock"]  # Unix Domain Socket path
    )
    
    kernel = init_kernel(kernel_config)
    
    @info "Kernel initialized" cycle=kernel.cycle[]
    
    # === Goal Ledger Initialization ===
    # Initialize goal ledger from doctrine (if available)
    doctrine_path = get(ENV, "ITHERIS_DOCTRINE_PATH", "config/doctrine.yaml")
    n_doctrine_goals = try
        load_doctrine_goals!(doctrine_path)
    catch e
        @warn "Could not load doctrine goals" error=e
        0
    end
    @info "Goal ledger initialized" n_doctrine_goals=n_doctrine_goals
    
    # Event loop
    for i in 1:cycles
        candidates = make_capability_candidates()
        
        # Wrapper for execute_capability
        exec_wrapper = (cap_id) -> execute_capability(cap_id)
        
        # Step once
        kernel_result, action, result = Kernel.step_once(
            kernel,
            candidates,
            exec_wrapper,
            default_permission_handler
        )
        
        # Handle fail-closed case: if kernel_result is nothing, action was denied
        if kernel_result === nothing
            @warn "Action denied by permission handler (fail-closed)" action=action.capability_id risk=action.risk
            # Keep using the original kernel (action was not executed)
            event = Dict(
                "timestamp" => string(now()),
                "cycle" => kernel.cycle[],
                "type" => "action_denied",
                "action_id" => action.capability_id,
                "success" => false,
                "risk" => action.risk,
                "confidence" => action.confidence,
                "predicted_reward" => action.predicted_reward,
                "denied" => true
            )
            save_event(event)
            continue  # Skip to next cycle without executing
        else
            kernel = kernel_result  # Update kernel with new state
        end
        
        # Log event for successful execution
        event = Dict(
            "timestamp" => string(now()),
            "cycle" => kernel.cycle[],
            "type" => "action_executed",
            "action_id" => action.capability_id,
            "success" => get(result, "success", false),
            "risk" => action.risk,
            "confidence" => action.confidence,
            "predicted_reward" => action.predicted_reward
        )
        save_event(event)
        
        # Periodic summary
        if i % 5 == 0 || i == cycles
            stats = Kernel.get_kernel_stats(kernel)
            @info "Cycle $i summary" stats
        end
    end
    
    # Flush final state
    final_stats = Kernel.get_kernel_stats(kernel)
    save_kernel_state(kernel)  # Pass kernel state, not the stats Dict
    
    @info "Event loop complete" cycles=kernel.cycle[] final_confidence=final_stats["confidence"] final_energy=final_stats["energy"]
    
    return kernel
end

# ============================================================================
# CLI Entry Point
# ============================================================================

if abspath(PROGRAM_FILE) == @__FILE__
    # Parse command-line args
    local cycles = 20
    local unsafe = false
    local registry_path = "registry/capability_registry.json"
    local fast_mode = false
    
    local i = 1
    while i <= length(ARGS)
        local arg = ARGS[i]
        if arg == "--cycles"
            i += 1
            cycles = parse(Int, ARGS[i])
        elseif arg == "--unsafe"
            unsafe = true
        elseif arg == "--registry"
            i += 1
            registry_path = ARGS[i]
        elseif arg == "--fast"
            fast_mode = true
        end
        i += 1
    end
    
    # Use faster sleep in fast mode for quick testing
    if fast_mode
        @info "Fast mode enabled - using 0.1s cycle delay"
        ENV["ITHERIS_FAST_MODE"] = "true"
    end
    
    run_harness(cycles; registry_path=registry_path)
end
