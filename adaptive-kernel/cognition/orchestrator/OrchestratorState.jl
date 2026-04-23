"""
# OrchestratorState.jl - State Management for Cognitive Orchestrator
#
# Manages the internal state of the cognitive orchestrator including:
# - Energy levels and cognitive modes
# - Cycle timing and performance metrics
# - Active goals and world model
# - Sensory buffers and IPC state

module OrchestratorState

using Dates
using UUIDs

# Import types from cognition module
include(joinpath(@__DIR__, "..", "types.jl"))
using ..CognitionTypes

# ============================================================================
# STATE STRUCTURES
# ============================================================================

"""
    OrchestratorState - Complete state container for cognitive orchestration

Tracks all state needed for OODA cycle execution, health monitoring,
and dream state transitions.

# Fields
- `energy::Float32`: Current energy level (0.0-1.0)
- `mode::Symbol`: Cognitive mode (:active, :idle, :dreaming, :recovery, :emergency)
- `cycle_count::UInt64`: Total cycles executed
- `cycle_start_time::Float64`: Unix timestamp when current mode started
- `last_activity_time::Float64`: Last time sensory input was received
- `dream_start_time::Float64`: When dream state began
- `active_goals::Vector{Goal}`: Currently active goals
- `world_model::Dict{String, Any}`: Internal world representation
- `sensory_buffer::Vector{Dict{String, Any}}`: Buffered sensory input
- `avg_cycle_time_ms::Float32`: Running average cycle time
- `max_cycle_time_ms::Float32`: Maximum cycle time seen
- `last_error::Union{String, Nothing}`: Last error message
- `consecutive_errors::Int`: Count of consecutive cycle errors
- `slow_cycles_count::Int`: Count of consecutive slow cycles
"""
mutable struct OrchestratorState
    # Core state
    energy::Float32
    mode::Symbol
    cycle_count::UInt64
    cycle_start_time::Float64
    
    # Activity tracking
    last_activity_time::Float64
    dream_start_time::Float64
    
    # Cognitive state
    active_goals::Vector{Any}  # Using Any for flexibility with Goal type
    world_model::Dict{String, Any}
    sensory_buffer::Vector{Dict{String, Any}}
    
    # Performance metrics
    avg_cycle_time_ms::Float32
    max_cycle_time_ms::Float32
    cycle_times_history::Vector{Float32}  # Last N cycle times
    
    # Error tracking
    last_error::Union{String, Nothing}
    consecutive_errors::Int
    slow_cycles_count::Int
    
    # IPC state
    ipc_connected::Bool
    last_ipc_ping::Float64
    
    # Failover state
    failover_level::Int  # 0=normal, 1=degraded, 2=emergency
    degraded_components::Set{Symbol}
    
    function OrchestratorState()
        now_time = time()
        new(
            1.0f0,                           # energy
            :active,                        # mode
            0x0,                            # cycle_count
            now_time,                       # cycle_start_time
            now_time,                       # last_activity_time
            0.0,                            # dream_start_time
            [],                             # active_goals
            Dict{String, Any}(),            # world_model
            Dict{String, Any}[],            # sensory_buffer
            0.0f0,                          # avg_cycle_time_ms
            0.0f0,                          # max_cycle_time_ms
            Float32[],                      # cycle_times_history
            nothing,                        # last_error
            0,                              # consecutive_errors
            0,                              # slow_cycles_count
            false,                          # ipc_connected
            0.0,                            # last_ipc_ping
            0,                              # failover_level
            Set{Symbol}()                   # degraded_components
        )
    end
end

"""
    SystemState - Snapshot of system resources and health

Captured during each OBSERVE phase for goal generation.
"""
struct SystemState
    timestamp::DateTime
    cpu_usage::Float64
    memory_usage::Float64
    memory_available::Float64
    disk_usage::Float64
    load_average::Vector{Float64}
    process_count::Int
    network_io::Dict{String, Float64}
    
    function SystemState()
        new(
            now(),
            Sys.cpu_load() isa Vector ? mean(Sys.cpu_load()) : 0.0,
            (Sys.total_memory() - Sys.free_memory()) / Sys.total_memory(),
            Sys.free_memory() / (1024^3),  # GB
            0.0,  # Would need disk stat call
            Sys.loadavg(),
            0,    # Would need process count
            Dict{String, Float64}()
        )
    end
end

"""
    GoalState - Tracking for individual goal lifecycle
"""
mutable struct GoalState
    id::UUID
    description::String
    priority::Float64
    created_at::DateTime
    status::Symbol  # :pending, :active, :completed, :failed, :abandoned
    progress::Float64  # 0.0-1.0
    attempts::Int
    last_attempt::Union{DateTime, Nothing}
    dependencies::Vector{UUID}
    metadata::Dict{String, Any}
    
    function GoalState(description::String, priority::Float64)
        new(
            uuid4(),
            description,
            priority,
            now(),
            :pending,
            0.0,
            0,
            nothing,
            UUID[],
            Dict{String, Any}()
        )
    end
end

# ============================================================================
# STATE MANAGEMENT FUNCTIONS
# ============================================================================

"""
    update_cycle_timing!(state::OrchestratorState, cycle_time_ms::Float32)

Update cycle timing metrics with new measurement.
"""
function update_cycle_timing!(state::OrchestratorState, cycle_time_ms::Float32)
    # Add to history (keep last 100)
    push!(state.cycle_times_history, cycle_time_ms)
    if length(state.cycle_times_history) > 100
        popfirst!(state.cycle_times_history)
    end
    
    # Update running average
    if !isempty(state.cycle_times_history)
        state.avg_cycle_time_ms = sum(state.cycle_times_history) / length(state.cycle_times_history)
    end
    
    # Update max
    if cycle_time_ms > state.max_cycle_time_ms
        state.max_cycle_time_ms = cycle_time_ms
    end
end

"""
    record_error!(state::OrchestratorState, error_msg::String)

Record an error and update error tracking.
"""
function record_error!(state::OrchestratorState, error_msg::String)
    state.last_error = error_msg
    state.consecutive_errors += 1
end

"""
    clear_error!(state::OrchestratorState)

Clear error state after successful cycle.
"""
function clear_error!(state::OrchestratorState)
    state.consecutive_errors = 0
    state.slow_cycles_count = 0
end

"""
    set_mode!(state::OrchestratorState, mode::Symbol)

Change cognitive mode and update timestamps.
"""
function set_mode!(state::OrchestratorState, mode::Symbol)
    old_mode = state.mode
    state.mode = mode
    state.cycle_start_time = time()
    
    # Update activity time if entering active mode
    if mode == :active
        state.last_activity_time = time()
    end
    
    # Track dream start time
    if mode == :dreaming
        state.dream_start_time = time()
    end
    
    return old_mode
end

"""
    update_energy!(state::OrchestratorState, delta::Float32)

Update energy level with bounds checking.
"""
function update_energy!(state::OrchestratorState, delta::Float32)
    state.energy = clamp(state.energy + delta, 0.0f0, 1.0f0)
    
    # Auto-transition modes based on energy
    if state.energy < 0.15f0 && state.mode != :emergency
        set_mode!(state, :emergency)
    elseif state.energy < 0.30f0 && state.mode == :active
        set_mode!(state, :recovery)
    end
end

"""
    add_sensory_input!(state::OrchestratorState, input::Dict{String, Any})

Add sensory input to buffer and mark activity.
"""
function add_sensory_input!(state::OrchestratorState, input::Dict{String, Any})
    push!(state.sensory_buffer, input)
    state.last_activity_time = time()
    
    # Wake from idle/dreaming if new input arrives
    if state.mode in (:idle, :dreaming)
        set_mode!(state, :active)
    end
    
    # Limit buffer size
    if length(state.sensory_buffer) > 100
        # Keep most recent 50
        state.sensory_buffer = state.sensory_buffer[end-49:end]
    end
end

"""
    get_sensory_input(state::OrchestratorState) -> Vector{Dict{String, Any}}

Get and clear sensory buffer contents.
"""
function get_sensory_input(state::OrchestratorState)::Vector{Dict{String, Any}}
    input = copy(state.sensory_buffer)
    empty!(state.sensory_buffer)
    return input
end

"""
    update_ipc_status!(state::OrchestratorState, connected::Bool)

Update IPC connection status.
"""
function update_ipc_status!(state::OrchestratorState, connected::Bool)
    state.ipc_connected = connected
    if connected
        state.last_ipc_ping = time()
    end
end

"""
    set_failover_level!(state::OrchestratorState, level::Int)

Set failover level and degraded components.
"""
function set_failover_level!(state::OrchestratorState, level::Int, components::Set{Symbol}=Set{Symbol}())
    state.failover_level = level
    state.degraded_components = components
    
    if level >= 2
        set_mode!(state, :emergency)
    elseif level >= 1
        if state.mode == :active
            set_mode!(state, :recovery)
        end
    end
end

# ============================================================================
# WORLD MODEL FUNCTIONS
# ============================================================================

"""
    update_world_model(current_model::Dict, perception::Dict) -> Dict{String, Any}

Update world model with new perception data.
"""
function update_world_model(current_model::Dict{String, Any}, perception::Dict{String, Any})::Dict{String, Any}
    model = copy(current_model)
    
    # Merge perception into model
    for (key, value) in perception
        if key == "entities"
            # Special handling for entity updates
            current_entities = get(model, "entities", Dict{String, Any}())
            model["entities"] = merge(current_entities, value)
        elseif key == "events"
            # Append events
            current_events = get(model, "events", Any[])
            model["events"] = vcat(current_events, value)
            # Keep only last 100 events
            if length(model["events"]) > 100
                model["events"] = model["events"][end-99:end]
            end
        else
            model[key] = value
        end
    end
    
    # Add timestamp
    model["last_updated"] = now()
    
    return model
end

"""
    extract_world_state(observation::Dict) -> Dict{String, Any}

Extract structured world state from observation for goal generation.
"""
function extract_world_state(observation::Dict{String, Any})::Dict{String, Any}
    return Dict{String, Any}(
        "system" => try SystemState() catch e; Dict{String, Any}() end,
        "perception" => get(observation, "perception", Dict{String, Any}()),
        "world_model" => get(observation, "world_model", Dict{String, Any}()),
        "timestamp" => now()
    )
end

# ============================================================================
# GOAL MANAGEMENT FUNCTIONS
# ============================================================================

"""
    merge_goals(existing::Vector, new_goals::Vector) -> Vector

Merge new goals with existing, avoiding duplicates.
"""
function merge_goals(existing::Vector, new_goals::Vector)::Vector
    # Simple merge - in production, would check for duplicates by ID
    result = copy(existing)
    
    for new_goal in new_goals
        # Check if goal with same description already exists
        is_duplicate = false
        for existing_goal in existing
            if get(existing_goal, :description, "") == get(new_goal, :description, "")
                is_duplicate = true
                break
            end
        end
        
        if !is_duplicate
            push!(result, new_goal)
        end
    end
    
    # Limit total goals
    if length(result) > 20
        # Sort by priority and keep top 20
        # Note: This is simplified - would need proper priority access
        result = result[1:20]
    end
    
    return result
end

"""
    prioritize_goals!(goals::Vector)

Sort goals by priority (highest first).
"""
function prioritize_goals!(goals::Vector)
    # Sort in place by priority field
    sort!(goals, by=g -> get(g, :priority, 0.0), rev=true)
end

"""
    update_goal_memory!(state::OrchestratorState, plan, result)

Update goal state based on execution result.
"""
function update_goal_memory!(state::OrchestratorState, plan, result::Dict{String, Any})
    # Find matching goal in active goals
    for (i, goal) in enumerate(state.active_goals)
        if get(goal, :id, "") == get(plan, :goal_id, "")
            # Update goal based on result
            if result["success"]
                goal.status = :completed
                goal.progress = 1.0
            else
                goal.attempts += 1
                if goal.attempts >= 3
                    goal.status = :failed
                end
            end
            goal.last_attempt = now()
            state.active_goals[i] = goal
            break
        end
    end
end

"""
    observe_system_state() -> Dict{String, Any}

Observe current system state.
"""
function observe_system_state()::Dict{String, Any}
    try
        return Dict{String, Any}(
            "type" => "system_observation",
            "cpu_load" => Sys.cpu_load(),
            "free_memory_gb" => Sys.free_memory() / (1024^3),
            "total_memory_gb" => Sys.total_memory() / (1024^3),
            "timestamp" => now(),
            "uptime" => Sys.uptime()
        )
    catch e
        return Dict{String, Any}(
            "type" => "system_observation",
            "error" => "Failed to observe: $e",
            "timestamp" => now()
        )
    end
end

end # module OrchestratorState
