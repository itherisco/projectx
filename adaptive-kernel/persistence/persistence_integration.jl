#!/usr/bin/env julia
# persistence_integration.jl - Integration hook for PersistenceLayer
#
# Add this to run.jl after module loading to enable warm boot restoration:
#   include("persistence/persistence_integration.jl")

using JSON
using SHA

const CONSTITUTION_PATH = joinpath(dirname(@__DIR__), "brain", "itheris_core", "constitution.json")

"""
    compute_constitution_hash()::String

Compute SHA256 hash of constitution.json for drift detection.
"""
function compute_constitution_hash()::String
    if !isfile(CONSTITUTION_PATH)
        return ""
    end
    content = read(CONSTITUTION_PATH, String)
    return bytes2hex(SHA.sha256(content))
end

"""
    verify_constitution_on_boot(cortex_db::Union{PersistenceLayer.CortexDB, Nothing})

Verify constitution file hasn't drifted; auto-resolve on headless boot.
"""
function verify_constitution_on_boot(cortex_db)
    if cortex_db === nothing
        return
    end
    
    file_hash = compute_constitution_hash()
    if isempty(file_hash)
        return
    end
    
    drift_status = PersistenceLayer.check_constitution_drift(cortex_db, file_hash)
    
    if drift_status == :SYNCED
        @debug "[CONSTITUTION] Hash verified - no drift"
    elseif drift_status == :INITIAL
        @info "[CONSTITUTION] Initial boot - seeding fresh constitution"
        seed_constitution_to_persistence!(cortex_db)
        PersistenceLayer.record_constitution_hash!(cortex_db, file_hash, "INITIAL")
    elseif drift_status == :DRIFTED
        # Check if running interactively
        is_interactive = (get(ENV, "TERM", "") != "" || stdin isa Base.TTY) &&
                       get(ENV, "SKIP_TUI", "false") == "false"
        
        if is_interactive
            @warn "[CONSTITUTION] Drift detected - interactive mode, manual review recommended"
        else
            # Headless: auto-DEFER to protect database truth
            @info "[CONSTITUTION] Drift detected in headless mode - auto-deferring to database truth"
            goals = load_constitution_from_file()
            PersistenceLayer.resolve_constitution_drift!(cortex_db, goals, file_hash, :DEFER)
        end
    end
end

"""
    load_constitution_from_file()::Vector{Dict{String, Any}}

Load constitutional goals from JSON file for persistence.
"""
function load_constitution_from_file()::Vector{Dict{String, Any}}
    if !isfile(CONSTITUTION_PATH)
        @warn "[CONSTITUTION] No constitution.json found at $CONSTITUTION_PATH"
        return Dict{String, Any}[]
    end
    
    try
        content = read(CONSTITUTION_PATH, String)
        data = JSON.parse(content)
        return get(data, "constitutional_mandates", Dict{String, Any}[])
    catch e
        @error "[CONSTITUTION] Failed to parse constitution.json" error=e
        return Dict{String, Any}[]
    end
end

# Initialize PersistenceLayer at engine boot
function init_cortex_persistence()
    db_path = joinpath(homedir(), ".itheris", "cortex_history.db")
    
    try
        db = PersistenceLayer.init_database(db_path)
        println("[PERSISTENCE] Cortex history database initialized")
        return db
    catch e
        @warn "[PERSISTENCE] Failed to initialize persistence layer" error=e
        return nothing
    end
end

"""
    persist_dream_cycle!(cortex_db::Union{PersistenceLayer.CortexDB, Nothing}, 
                         brain_core::Union{BrainCore, Nothing}, dream_loss::Float32)

Hook for Phase 3 persistence - call after dream cycle consolidation.
Should be integrated into DreamBuffer or consolidation function.
"""
function persist_dream_cycle!(cortex_db, brain_core, dream_loss::Float32)
    if cortex_db === nothing || brain_core === nothing
        return
    end
    
    try
        PersistenceLayer.save_cortex_state!(cortex_db, brain_core, dream_loss)
    catch e
        @warn "[PERSISTENCE] Failed to save dream cycle state" error=e
    end
end

"""
    seed_constitution_to_persistence!(cortex_db::Union{PersistenceLayer.CortexDB, Nothing})

Seed constitutional goals from constitution.json into persistence layer.
Called on cold boot to establish initial goals.
"""
function seed_constitution_to_persistence!(cortex_db)
    if cortex_db === nothing
        return
    end
    
    goals = load_constitution_from_file()
    if !isempty(goals)
        try
            PersistenceLayer.save_constitutional_goals!(cortex_db, goals, 0.0f0)
            @info "[CONSTITUTION] Seeded $(length(goals)) constitutional mandates into persistence"
        catch e
            @warn "[CONSTITUTION] Failed to seed goals" error=e
        end
    end
end

"""
    warm_boot_restore!(cortex_db::Union{PersistenceLayer.CortexDB, Nothing},
                       brain_core::Union{BrainCore, Nothing})

Attempt warm boot restoration of cognitive state.
Returns true if restoration succeeded.
"""
function warm_boot_restore!(cortex_db, brain_core)
    if cortex_db === nothing || brain_core === nothing
        return false
    end
    
    historical_state = PersistenceLayer.load_latest_cortex_state!(cortex_db)
    if historical_state === nothing
        @info "[BOOT] No historical state to restore - fresh initialization"
        return false
    end
    
    # Restore drives (metrics)
    for (key, value) in historical_state.metrics
        brain_core.memory.drives[key] = value
    end
    
    # Restore affective state
    for (key, value) in historical_state.affect
        brain_core.memory.emotional_state[key] = value
    end
    
    # Restore dream buffer (if compatible size) - requires non-empty tensor
    if length(historical_state.dream_buffer) > 0 && length(brain_core.dream_buffer.input_buffer) == length(historical_state.dream_buffer)
        brain_core.dream_buffer.input_buffer .= historical_state.dream_buffer
    end
    
    @info "[BOOT] Warm restoration complete. Long-term memory chains integrated seamlessly."
    return true
end