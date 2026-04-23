# ============================================================================
# BrainReconIntegration.jl - Bridge between Brain and ReconEngine
# ============================================================================
#
# This module provides the integration between the Itheris Brain and the
# ReconEngine for active asset discovery. It handles:
#   - Loading the ReconEngine lego
#   - Processing /api/task/recon requests from the Rust API
#   - Logging discoveries to the journal
#
# Usage:
#   include("brain/BrainReconIntegration.jl")
#   using .BrainReconIntegration
#   results = run_recon("example.com")
#
# ============================================================================

module BrainReconIntegration

using JSON
using Dates

# Try to include the ReconEngine
const RECON_ENGINE_PATH = "./legos/ReconEngine.jl"

# ============================================================================
# ReconEngine Loading
# ============================================================================

"""
Check if ReconEngine is available.
"""
function is_recon_available()::Bool
    try
        if isfile(RECON_ENGINE_PATH)
            return true
        end
    catch
    end
    return false
end

"""
Load the ReconEngine module.
"""
function load_recon_engine()
    if is_recon_available()
        try
            include(RECON_ENGINE_PATH)
            return true
        catch e
            println("⚠️ Failed to load ReconEngine: $e")
            return false
        end
    else
        println("⚠️ ReconEngine not found at $RECON_ENGINE_PATH")
        return false
    end
end

# ============================================================================
# Recon Task Processing
# ============================================================================

"""
Process a recon task from the Warden.
Expected input: Dict with "target" key.
"""
function process_recon_task(task::Dict)::Dict
    target = get(task, "target", "")
    
    if isempty(target)
        return Dict(
            "status" => "error",
            "reason" => "No target specified"
        )
    end
    
    println("🎯 Processing recon task for target: $target")
    
    # Load and run ReconEngine
    if load_recon_engine()
        try
            # Run the discovery
            results = ReconEngine.start_discovery(target)
            
            return Dict(
                "status" => "success",
                "target" => target,
                "findings" => results,
                "open_ports" => length(results),
                "timestamp" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
            )
        catch e
            return Dict(
                "status" => "error",
                "reason" => "Recon failed: $e"
            )
        end
    else
        return Dict(
            "status" => "error",
            "reason" => "ReconEngine not available"
        )
    end
end

"""
Quick scan - simple interface for quick reconnaissance.
"""
function quick_recon(target::String)::Vector{Dict}
    if load_recon_engine()
        return ReconEngine.start_discovery(target)
    else
        return []
    end
end

# ============================================================================
# API Endpoint Handler
# ============================================================================

"""
Handle the /api/task/recon endpoint.
This would be called from the main API handler.
"""
function handle_recon_api(payload::String)::Dict
    try
        task = JSON.parse(payload)
        return process_recon_task(task)
    catch e
        return Dict(
            "status" => "error",
            "reason" => "Invalid JSON: $e"
        )
    end
end

# ============================================================================
# Export
# ============================================================================

export is_recon_available, load_recon_engine
export process_recon_task, handle_recon_api, quick_recon

end # module BrainReconIntegration
