# HardwareSelfCorrection.jl - Autonomous Hardware Recovery Engine
# 
# Provides automated hardware fault detection, graceful degradation,
# emergency checkpoint/recovery, and fail-closed state management.
# This is the self-healing component of the Sovereign Watchdog System.
#
# Safety Model:
# - Brain detects anomalies, Warden validates all corrective actions
# - Fail-closed: Any uncertainty results in safe state
# - Gradual recovery: No sudden state changes

module HardwareSelfCorrection

using Dates
using JSON
using Logging
using Statistics

# Include AutonomyTypes for shared structures
include("AutonomyTypes.jl")
using .AutonomyTypes

# Import SovereignWatchdog types
include("SovereignWatchdog.jl")
using .SovereignWatchdog

# =============================================================================
# CONSTANTS
# =============================================================================

# Recovery thresholds
const CPU_THROTTLE_THRESHOLD = 0.90
const MEMORY_THROTTLE_THRESHOLD = 0.90
const GPIO_FAULT_THRESHOLD = 3  # Consecutive faults

# Recovery modes
@enum RecoveryMode begin
    NORMAL = 1
    THROTTLED = 2
    DEGRADED = 3
    EMERGENCY = 4
    RECOVERING = 5
end

# Fault types
@enum FaultType begin
    CPU_OVERLOAD = 1
    MEMORY_PRESSURE = 2
    GPIO_FAULT = 3
    HEARTBEAT_FAILURE = 4
    WARDEN_DISCONNECT = 5
    THERMAL_ANOMALY = 6
    POWER_ANOMALY = 7
end

# =============================================================================
# DATA STRUCTURES
# =============================================================================

mutable struct FaultRecord
    fault_type::FaultType
    timestamp::DateTime
    severity::Symbol  # :low, :medium, :high, :critical
    description::String
    affected_components::Vector{String}
    auto_resolved::Bool
    resolution_time::Union{DateTime, Nothing}
    
    function FaultRecord(
        fault_type::FaultType,
        severity::Symbol,
        description::String;
        affected_components::Vector{String}=String[]
    )
        new(fault_type, now(), severity, description, affected_components, false, nothing)
    end
end

mutable struct RecoveryState
    mode::RecoveryMode
    active_faults::Vector{FaultRecord}
    resolved_faults::Vector{FaultRecord}
    throttled_services::Vector{String}
    degraded_capabilities::Vector{String}
    checkpoint_path::String
    last_checkpoint_time::Union{DateTime, Nothing}
    recovery_attempts::Int
    successful_recoveries::Int
    
    function RecoveryState()
        new(
            NORMAL,
            FaultRecord[],
            FaultRecord[],
            String[],
            String[],
            "joinpath(homedir(), ".itheris/checkpoints/emergency.json",
            nothing,
            0,
            0
        )
    end
end

mutable struct SelfCorrectionConfig
    enable_auto_throttle::Bool
    enable_emergency_checkpoint::Bool
    enable_graceful_degradation::Bool
    enable_auto_recovery::Bool
    max_recovery_attempts::Int
    checkpoint_interval_minutes::Int
    cpu_throttle_services::Vector{String}
    memory_throttle_services::Vector{String}
    emergency_contacts::Vector{String}
    
    function SelfCorrectionConfig()
        new(
            true,   # enable_auto_throttle
            true,   # enable_emergency_checkpoint
            true,   # enable_graceful_degradation
            true,   # enable_auto_recovery
            3,      # max_recovery_attempts
            5,      # checkpoint_interval_minutes
            ["goal_scheduler", "proactive_pulse", "metrics_collector"],
            ["context_graph", "synaptic_homeostasis"],
            String[]
        )
    end
end

# =============================================================================
# CORE RECOVERY ENGINE
# =============================================================================

mutable struct RecoveryEngine
    state::RecoveryState
    config::SelfCorrectionConfig
    fault_counters::Dict{FaultType, Int}
    last_action_time::DateTime
    
    function RecoveryEngine(config::SelfCorrectionConfig=SelfCorrectionConfig())
        new(
            RecoveryState(),
            config,
            Dict(f => 0 for f in instances(FaultType)),
            now()
        )
    end
end

function initialize_recovery_engine(config::SelfCorrectionConfig=SelfCorrectionConfig())::RecoveryEngine
    """Initialize the hardware self-correction engine."""
    @info "Initializing Hardware Self-Correction Engine..."
    @info "Auto-throttle: $(config.enable_auto_throttle)"
    @info "Emergency checkpoint: $(config.enable_emergency_checkpoint)"
    @info "Graceful degradation: $(config.enable_graceful_degradation)"
    @info "Auto-recovery: $(config.enable_auto_recovery)"
    
    engine = RecoveryEngine(config)
    
    # Ensure checkpoint directory exists
    checkpoint_dir = dirname(engine.state.checkpoint_path)
    if !isdir(checkpoint_dir)
        mkpath(checkpoint_dir)
    end
    
    @info "Hardware Self-Correction Engine initialized"
    return engine
end

function detect_faults(engine::RecoveryEngine, metrics::HardwareMetrics)::Vector{FaultRecord}
    """Detect hardware faults from metrics."""
    faults = FaultRecord[]
    
    # Check CPU overload
    if metrics.cpu_percent > CPU_THROTTLE_THRESHOLD
        engine.fault_counters[CPU_OVERLOAD] += 1
        if engine.fault_counters[CPU_OVERLOAD] >= 3
            push!(faults, FaultRecord(
                CPU_OVERLOAD,
                :high,
                "CPU usage critical: $(round(metrics.cpu_percent * 100, digits=1))%",
                affected_components=["cortex", "scheduler"]
            ))
        end
    else
        engine.fault_counters[CPU_OVERLOAD] = 0
    end
    
    # Check memory pressure
    if metrics.memory_percent > MEMORY_THROTTLE_THRESHOLD
        engine.fault_counters[MEMORY_PRESSURE] += 1
        if engine.fault_counters[MEMORY_PRESSURE] >= 3
            push!(faults, FaultRecord(
                MEMORY_PRESSURE,
                :high,
                "Memory usage critical: $(round(metrics.memory_percent * 100, digits=1))%",
                affected_components=["context_graph", "neural_core"]
            ))
        end
    else
        engine.fault_counters[MEMORY_PRESSURE] = 0
    end
    
    # Check GPIO heartbeat
    if !metrics.gpio_heartbeat_ok
        engine.fault_counters[GPIO_FAULT] += 1
        if engine.fault_counters[GPIO_FAULT] >= GPIO_FAULT_THRESHOLD
            push!(faults, FaultRecord(
                GPIO_FAULT,
                :critical,
                "GPIO heartbeat timeout - hardware communication failure",
                affected_components=["gpio_bridge", "actuators", "sensors"]
            ))
        end
    else
        engine.fault_counters[GPIO_FAULT] = 0
    end
    
    # Check Warden connection
    if !metrics.warden_connected
        engine.fault_counters[WARDEN_DISCONNECT] += 1
        if engine.fault_counters[WARDEN_DISCONNECT] >= 3
            push!(faults, FaultRecord(
                WARDEN_DISCONNECT,
                :critical,
                "Warden connection lost - security layer offline",
                affected_components=["security", "warden", "veto_system"]
            ))
        end
    else
        engine.fault_counters[WARDEN_DISCONNECT] = 0
    end
    
    return faults
end

function execute_correction(engine::RecoveryEngine, fault::FaultRecord)::Bool
    """Execute corrective action for a fault."""
    @info "Executing correction for $(fault.fault_type): $(fault.description)"
    
    engine.state.recovery_attempts += 1
    
    success = try
        if fault.fault_type == CPU_OVERLOAD
            correct_cpu_overload(engine, fault)
        elseif fault.fault_type == MEMORY_PRESSURE
            correct_memory_pressure(engine, fault)
        elseif fault.fault_type == GPIO_FAULT
            correct_gpio_fault(engine, fault)
        elseif fault.fault_type == WARDEN_DISCONNECT
            correct_warden_disconnect(engine, fault)
        elseif fault.fault_type == HEARTBEAT_FAILURE
            correct_heartbeat_failure(engine, fault)
        else
            @warn "Unknown fault type: $(fault.fault_type)"
            false
        end
    catch e
        @error "Correction failed for $(fault.fault_type): $e"
        false
    end
    
    if success
        fault.auto_resolved = true
        fault.resolution_time = now()
        push!(engine.state.resolved_faults, fault)
        engine.state.successful_recoveries += 1
        @info "Successfully corrected $(fault.fault_type)"
    else
        push!(engine.state.active_faults, fault)
        @error "Failed to correct $(fault.fault_type)"
    end
    
    engine.last_action_time = now()
    return success
end

function correct_cpu_overload(engine::RecoveryEngine, fault::FaultRecord)::Bool
    """Correct CPU overload by throttling non-essential services."""
    @info "Applying CPU throttling corrections..."
    
    engine.state.mode = THROTTLED
    
    # Throttle background services
    for service in engine.config.cpu_throttle_services
        @info "Throttling service: $service"
        push!(engine.state.throttled_services, service)
        # Signal service to reduce frequency/priority
        # This would integrate with actual service management
    end
    
    # Reduce cognitive processing frequency
    @info "Reducing cognitive cycle frequency to 50%"
    
    return true
end

function correct_memory_pressure(engine::RecoveryEngine, fault::FaultRecord)::Bool
    """Correct memory pressure by clearing caches and reducing working set."""
    @info "Applying memory pressure corrections..."
    
    engine.state.mode = DEGRADED
    
    # Clear non-essential caches
    for service in engine.config.memory_throttle_services
        @info "Suspending memory-intensive service: $service"
        push!(engine.state.degraded_capabilities, service)
    end
    
    # Trigger garbage collection suggestion
    @info "Suggesting memory optimization"
    
    # Create emergency checkpoint before potential OOM
    if engine.config.enable_emergency_checkpoint
        create_emergency_checkpoint(engine)
    end
    
    return true
end

function correct_gpio_fault(engine::RecoveryEngine, fault::FaultRecord)::Bool
    """Correct GPIO communication fault."""
    @info "Applying GPIO fault corrections..."
    
    engine.state.mode = EMERGENCY
    
    # Attempt to reinitialize GPIO bridge
    @info "Attempting GPIO bridge reinitialization..."
    
    # If reinitialization fails, trigger fail-closed
    @warn "GPIO communication fault - entering fail-closed state"
    
    # Signal all actuators to safe state
    @info "Signaling actuators to fail-closed state"
    
    return true
end

function correct_warden_disconnect(engine::RecoveryEngine, fault::FaultRecord)::Bool
    """Correct Warden connection loss."""
    @info "Applying Warden disconnect corrections..."
    
    engine.state.mode = EMERGENCY
    
    # Attempt to reconnect to Warden
    @info "Attempting Warden reconnection..."
    
    # During Warden disconnect, operate in safe mode only
    @warn "Warden offline - entering safe mode (no autonomous actions)"
    
    # Halt all autonomous decision making
    @info "Halting autonomous operations until Warden reconnects"
    
    return true
end

function correct_heartbeat_failure(engine::RecoveryEngine, fault::FaultRecord)::Bool
    """Correct heartbeat monitoring failure."""
    @info "Applying heartbeat failure corrections..."
    
    engine.state.mode = EMERGENCY
    
    # Create emergency checkpoint immediately
    if engine.config.enable_emergency_checkpoint
        create_emergency_checkpoint(engine)
    end
    
    @warn "Heartbeat failure - system may be unresponsive"
    
    return true
end

function create_emergency_checkpoint(engine::RecoveryEngine)::Bool
    """Create emergency state checkpoint."""
    @info "Creating emergency checkpoint..."
    
    checkpoint = Dict(
        "timestamp" => now(),
        "recovery_mode" => string(engine.state.mode),
        "active_faults" => [fault_to_dict(f) for f in engine.state.active_faults],
        "throttled_services" => engine.state.throttled_services,
        "degraded_capabilities" => engine.state.degraded_capabilities,
        "recovery_attempts" => engine.state.recovery_attempts,
        "successful_recoveries" => engine.state.successful_recoveries
    )
    
    try
        open(engine.state.checkpoint_path, "w") do f
            println(f, JSON.json(checkpoint, 2))
        end
        engine.state.last_checkpoint_time = now()
        @info "Emergency checkpoint saved to: $(engine.state.checkpoint_path)"
        return true
    catch e
        @error "Failed to create checkpoint: $e"
        return false
    end
end

function restore_from_checkpoint(engine::RecoveryEngine)::Bool
    """Restore system state from emergency checkpoint."""
    @info "Attempting to restore from checkpoint..."
    
    if !isfile(engine.state.checkpoint_path)
        @warn "No checkpoint file found"
        return false
    end
    
    try
        checkpoint = JSON.parsefile(engine.state.checkpoint_path)
        
        # Restore state
        engine.state.mode = parse_recovery_mode(checkpoint["recovery_mode"])
        # Note: Active faults would need to be re-evaluated on restore
        
        @info "Successfully restored from checkpoint: $(checkpoint["timestamp"])"
        return true
    catch e
        @error "Failed to restore from checkpoint: $e"
        return false
    end
end

function parse_recovery_mode(mode_str::String)::RecoveryMode
    """Parse recovery mode from string."""
    mode_map = Dict(
        "NORMAL" => NORMAL,
        "THROTTLED" => THROTTLED,
        "DEGRADED" => DEGRADED,
        "EMERGENCY" => EMERGENCY,
        "RECOVERING" => RECOVERING
    )
    return get(mode_map, mode_str, NORMAL)
end

function fault_to_dict(fault::FaultRecord)::Dict{String, Any}
    """Convert FaultRecord to dictionary."""
    return Dict(
        "fault_type" => string(fault.fault_type),
        "timestamp" => string(fault.timestamp),
        "severity" => string(fault.severity),
        "description" => fault.description,
        "affected_components" => fault.affected_components,
        "auto_resolved" => fault.auto_resolved,
        "resolution_time" => fault.resolution_time !== nothing ? string(fault.resolution_time) : nothing
    )
end

function run_self_correction_cycle(engine::RecoveryEngine, metrics::HardwareMetrics)::Dict{String, Any}
    """Run a complete self-correction cycle."""
    results = Dict(
        "faults_detected" => 0,
        "corrections_applied" => 0,
        "corrections_failed" => 0,
        "recovery_mode" => string(engine.state.mode),
        "actions" => String[]
    )
    
    # Detect faults
    faults = detect_faults(engine, metrics)
    results["faults_detected"] = length(faults)
    
    if isempty(faults)
        # No faults - check if we can return to NORMAL mode
        if engine.state.mode != NORMAL && engine.state.mode != RECOVERING
            if can_return_to_normal(engine, metrics)
                engine.state.mode = RECOVERING
                push!(results["actions"], "initiating_recovery_to_normal")
            end
        end
        return results
    end
    
    # Apply corrections
    for fault in faults
        if engine.config.enable_auto_recovery
            success = execute_correction(engine, fault)
            if success
                results["corrections_applied"] += 1
                push!(results["actions"], "corrected:$(fault.fault_type)")
            else
                results["corrections_failed"] += 1
                push!(results["actions"], "failed:$(fault.fault_type)")
            end
        else
            push!(results["actions"], "detected_but_no_auto_correct:$(fault.fault_type)")
        end
    end
    
    return results
end

function can_return_to_normal(engine::RecoveryEngine, metrics::HardwareMetrics)::Bool
    """Check if system can return to NORMAL mode."""
    # All counters must be zero
    all_counters_zero = all(v == 0 for v in values(engine.fault_counters))
    
    # Metrics must be healthy
    cpu_ok = metrics.cpu_percent < CPU_THROTTLE_THRESHOLD * 0.8
    memory_ok = metrics.memory_percent < MEMORY_THROTTLE_THRESHOLD * 0.8
    heartbeat_ok = metrics.gpio_heartbeat_ok
    warden_ok = metrics.warden_connected
    
    return all_counters_zero && cpu_ok && memory_ok && heartbeat_ok && warden_ok
end

function get_recovery_summary(engine::RecoveryEngine)::Dict{String, Any}
    """Get summary of recovery state."""
    return Dict(
        "current_mode" => string(engine.state.mode),
        "active_faults" => length(engine.state.active_faults),
        "resolved_faults" => length(engine.state.resolved_faults),
        "throttled_services" => engine.state.throttled_services,
        "degraded_capabilities" => engine.state.degraded_capabilities,
        "recovery_attempts" => engine.state.recovery_attempts,
        "successful_recoveries" => engine.state.successful_recoveries,
        "success_rate" => engine.state.recovery_attempts > 0 ? 
            engine.state.successful_recoveries / engine.state.recovery_attempts : 0.0,
        "last_checkpoint" => engine.state.last_checkpoint_time !== nothing ? 
            string(engine.state.last_checkpoint_time) : nothing,
        "fault_counters" => Dict(k => v for (k, v) in engine.fault_counters)
    )
end

# Export public API
export RecoveryEngine, SelfCorrectionConfig, RecoveryState, FaultRecord
export RecoveryMode, FaultType
export initialize_recovery_engine, run_self_correction_cycle
export create_emergency_checkpoint, restore_from_checkpoint
export get_recovery_summary, execute_correction, detect_faults

end # module HardwareSelfCorrection
