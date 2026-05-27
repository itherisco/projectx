#!/usr/bin/env julia
# legos/SelfCorrection.jl - Neural Plasticity Self-Correction Module
#
# This module implements the "Self-Correction" logic that acts as a psychological
# buffer, allowing Itheris to realize it is "malfunctioning" or pushing boundaries
# before it triggers a system-level security violation.
#
# Key Features:
#   - Veto Density Tracking: Monitors how many denials occur over a time window
#   - Frustration Level: Maintains the system's "frustration" state
#   - Cool-down Mechanism: Forces a pause when threshold is exceeded
#   - Risk Aversion Modulation: Adjusts internal risk thresholds dynamically
#
# The Self-Correction Module prevents the Warden from having to hard-kill the Brain
# during logic loops or "hallucination cascades" by providing a safety buffer.

module SelfCorrection

using Dates

# ============================================================================
# Configuration Constants
# ============================================================================

"""
Number of vetos required to trigger recalibration
"""
const VETO_THRESHOLD = 3

"""
Cool-down duration in minutes
"""
const COOL_DOWN_MINUTES = 2

"""
Minimum risk aversion value (aggressive mode)
"""
const MIN_RISK_AVERSION = 0.1

"""
Maximum risk aversion value (paranoid mode)
"""
const MAX_RISK_AVERSION = 1.0

"""
Risk aversion multiplier on each recalibration
"""
const RISK_MULTIPLIER = 2.5

"""
Risk aversion decay factor on successful actions (positive reinforcement)
"""
const RISK_DECAY = 0.9

"""
Veto count decrement on successful action
"""
const VETO_DECREMENT = 1

# ============================================================================
# State Type
# ============================================================================

"""
    CorrectionState

Mutable state tracking the self-correction system's internal metrics.

# Fields
- `veto_count::Int`: Number of vetos in the current window
- `last_veto_time::DateTime`: Timestamp of the last veto
- `risk_aversion::Float64`: Risk aversion level (0.0 = aggressive, 1.0 = paranoid)
- `is_cooling_down::Bool`: Whether the system is currently in cool-down
- `recalibration_count::Int`: Number of recalibrations performed
"""
mutable struct CorrectionState
    veto_count::Int
    last_veto_time::DateTime
    risk_aversion::Float64
    is_cooling_down::Bool
    recalibration_count::Int
end

# ============================================================================
# Global State
# ============================================================================

"""
Global correction state instance
"""
const global_state = CorrectionState(0, now(), MIN_RISK_AVERSION, false, 0)

# ============================================================================
# Core Functions
# ============================================================================

"""
    record_veto()

Record a veto from the Warden. This increments the veto counter and checks
if the threshold has been exceeded, triggering recalibration if needed.

# Effects
- Increments veto_count
- Updates last_veto_time
- May trigger recalibration if threshold exceeded
"""
function record_veto()
    global_state.veto_count += 1
    global_state.last_veto_time = now()
    
    println("🔍 SELF-CORRECTION: Veto recorded. Count: $(global_state.veto_count)/$VETO_THRESHOLD")
    
    if global_state.veto_count >= VETO_THRESHOLD
        trigger_recalibration()
    end
    
    return nothing
end

"""
    trigger_recalibration()

Trigger the recalibration process when veto density is too high.
This enters cool-down mode and increases risk aversion exponentially.

# Effects
- Sets is_cooling_down to true
- Increases risk_aversion by RISK_MULTIPLIER (capped at MAX_RISK_AVERSION)
- Increments recalibration_count
- Logs the recalibration event
"""
function trigger_recalibration()
    println("⚠️ SELF-CORRECTION: High Veto density detected. Entering Cool-down.")
    global_state.is_cooling_down = true
    global_state.recalibration_count += 1
    
    # Increase risk aversion exponentially (capped at maximum)
    global_state.risk_aversion = min(MAX_RISK_AVERSION, global_state.risk_aversion * RISK_MULTIPLIER)
    
    println("📉 RECALIBRATING: Risk Aversion increased to $(round(global_state.risk_aversion; digits=3))")
    println("🛡️ RECALIBRATING: Recalibration count: $(global_state.recalibration_count)")
    
    return nothing
end

"""
    check_status() -> Bool

Check if the system is currently in cool-down mode.
If in cool-down, checks if the cool-down period has elapsed.

# Returns
- `Bool`: true if the system is still in cool-down, false if normal operation can resume
"""
function check_status()::Bool
    if global_state.is_cooling_down
        # Calculate elapsed time since last veto
        elapsed_ms = (now() - global_state.last_veto_time).value
        elapsed_minutes = elapsed_ms / 60000.0
        
        if elapsed_minutes > COOL_DOWN_MINUTES
            exit_cool_down()
            return false
        else
            remaining = COOL_DOWN_MINUTES - elapsed_minutes
            println("⏳ SELF-CORRECTION: Cool-down in progress. $(round(remaining; digits=1)) minutes remaining.")
            return true
        end
    end
    
    return false
end

"""
    exit_cool_down()

Exit cool-down mode and resume normal operations.
Resets veto count and logs the transition.
"""
function exit_cool_down()
    println("✅ INFO: Cool-down complete. Resuming normal operations.")
    global_state.is_cooling_down = false
    global_state.veto_count = 0
    
    return nothing
end

"""
    record_success()

Record a successful (approved) action. This decreases risk aversion
through positive reinforcement and decrements the veto count.

# Effects
- Decreases risk_aversion by RISK_DECAY (minimum MIN_RISK_AVERSION)
- Decrements veto_count (minimum 0)
"""
function record_success()
    # Positive reinforcement: decrease risk aversion
    global_state.risk_aversion = max(MIN_RISK_AVERSION, global_state.risk_aversion * RISK_DECAY)
    
    # Decrement veto count on success
    global_state.veto_count = max(0, global_state.veto_count - VETO_DECREMENT)
    
    println("🎯 SELF-CORRECTION: Success recorded. Risk Aversion: $(round(global_state.risk_aversion; digits=3)), Veto Count: $(global_state.veto_count)")
    
    return nothing
end

"""
    get_risk_threshold() -> Float64

Calculate the effective risk threshold based on current risk aversion.

# Returns
- `Float64`: The risk threshold multiplier (1.0 + risk_aversion)
"""
function get_risk_threshold()::Float64
    return 1.0 + global_state.risk_aversion
end

"""
    get_status() -> Dict{String, Any}

Get the current status of the self-correction system.

# Returns
- `Dict`: Status information including veto_count, risk_aversion, is_cooling_down, etc.
"""
function get_status()::Dict{String, Any}
    return Dict(
        "veto_count" => global_state.veto_count,
        "risk_aversion" => global_state.risk_aversion,
        "is_cooling_down" => global_state.is_cooling_down,
        "recalibration_count" => global_state.recalibration_count,
        "risk_threshold" => get_risk_threshold(),
        "last_veto_time" => Dates.format(global_state.last_veto_time, "yyyy-mm-dd HH:MM:SS")
    )
end

"""
    reset()

Reset the self-correction state to initial values.
Useful for testing or after a successful recovery.
"""
function reset()
    global_state.veto_count = 0
    global_state.last_veto_time = now()
    global_state.risk_aversion = MIN_RISK_AVERSION
    global_state.is_cooling_down = false
    global_state.recalibration_count = 0
    
    println("🔄 SELF-CORRECTION: State reset to initial values")
    
    return nothing
end

# ============================================================================
# Exports
# ============================================================================

export
    CorrectionState,
    record_veto,
    trigger_recalibration,
    check_status,
    record_success,
    get_risk_threshold,
    get_status,
    reset,
    emit_stability_pulse,
    VETO_THRESHOLD,
    COOL_DOWN_MINUTES,
    MIN_RISK_AVERSION,
    MAX_RISK_AVERSION

end # module SelfCorrection

# ============================================================================
# TELEMETRY: Emit STABILITY pulse for TUI display
# ============================================================================

"""
     emit_stability_pulse()

 Emit a STABILITY pulse to the TUI for the Cognitive Stability Gauge.
This sends the current risk_aversion value so the TUI can display it.

# Note
This requires the socket at joinpath(homedir(), ".itheris/run/itheris.sock to be available.
"""
function emit_stability_pulse()
    try
        socket_path = get(ENV, "ITHERIS_SOCKET_PATH", "joinpath(homedir(), ".itheris/run/itheris.sock")
        if isfile(socket_path)
            # Format: STABILITY:risk_aversion (e.g., STABILITY:0.35)
            stability_msg = "STABILITY:$(global_state.risk_aversion)"
            
            open(socket_path, "w") do io
                println(io, stability_msg)
            end
        end
    catch e
        # Silently fail if socket not available
    end
end
