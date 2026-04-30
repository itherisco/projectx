"""
# ConsciousnessTelemetry.jl

SOVEREIGN TELEMETRY - All telemetry piped through IPC bridge.
Julia NEVER acts as a network server.

This module provides telemetry forwarding to Rust Warden via Unix Socket IPC.
All consciousness metrics are sent to /run/itheris/itheris.sock for external consumption.
"""
module ConsciousnessTelemetry

using JSON
using Dates
using ..SocketConnector
using ..ConsciousnessMetrics

# ============================================================================
# TYPES
# ============================================================================

mutable struct SovereignTelemetry
    socket_path::String
    broadcast_interval_ms::Int
    include_history::Bool
    max_history_per_message::Int
    is_connected::Bool
    metrics_ref::Union{Ref, Nothing}
    context_ref::Union{Ref, Nothing}
    on_telemetry_sent::Union{Function, Nothing}

    function SovereignTelemetry(;
        socket_path::String="/tmp/itheris.sock",
        broadcast_interval_ms::Int=1000,
        include_history::Bool=true,
        max_history_per_message::Int=10,
        on_telemetry_sent=nothing
    )
        new(socket_path, broadcast_interval_ms, include_history, 
            max_history_per_message, false, nothing, nothing, on_telemetry_sent)
    end
end

mutable struct TelemetryServer
    port::Int
    broadcast_interval_ms::Int
    is_running::Bool
    
    TelemetryServer(;port=8080, broadcast_interval_ms=1000) = new(port, broadcast_interval_ms, false)
end

mutable struct TelemetryClient
    is_connected::Bool
    on_disconnect::Union{Function, Nothing}
    
    TelemetryClient() = new(false, nothing)
end

# ============================================================================
# ATTENTION DECAY - User must interact or ITHERIS dies
# ============================================================================

const ATTENTION_DECAY = 0.02    # 2% per second  
const ATTENTION_MIN = 0.0       
const ATTENTION_RECOVERY = 0.3   

mutable struct AttentionTracker
    level::Float64
    last_action::Float64
    
    AttentionTracker() = new(1.0, time())
end

function decay!(att::AttentionTracker)
    dt = time() - att.last_action
    att.level = max(ATTENTION_MIN, att.level - ATTENTION_DECAY * dt)
    att.last_action = time()
end

function require_attention!(att::AttentionTracker)::Bool
    decay!(att)
    return att.level > ATTENTION_MIN
end

function ping!(att::AttentionTracker)
    att.level = min(1.0, att.level + ATTENTION_RECOVERY)
    att.last_action = time()
end

# ============================================================================
# SOVEREIGN: Telemetry via IPC Bridge
# ============================================================================

"""
Send telemetry through Unix Socket IPC to Rust Warden
"""
function send_via_ipc(socket_path::String, telemetry_data::Dict)::Bool
    try
        # Build telemetry command in Warden-compatible format
        command = Dict(
            "intent" => "CONSCIOUSNESS_TELEMETRY",
            "target" => "telemetry",
            "params" => Dict(
                "payload" => telemetry_data,
                "source" => "julia_brain"
            )
        )
        
        socket_state = SocketConnector.SocketState()
        response = SocketConnector.send_action(command, socket_state)
        return get(response, "status", "error") == "sanctioned"
    catch e
        @warn "Failed to send telemetry via IPC: $e"
        return false
    end
end

"""
    start_sovereign_telemetry!(telemetry::SovereignTelemetry, metrics, context_tracker)
"""
function start_sovereign_telemetry!(
    telemetry::SovereignTelemetry,
    metrics::ConsciousnessMetrics.ConsciousnessMetrics,
    context_tracker::ConsciousnessMetrics.ContextTracker
)
    telemetry.metrics_ref = Ref(metrics)
    telemetry.context_ref = Ref(context_tracker)
    
    try
        test_cmd = Dict(
            "intent" => "PING",
            "target" => "telemetry",
            "params" => Dict("source" => "julia_brain")
        )
        socket_state = SocketConnector.SocketState()
        response = SocketConnector.send_action(test_cmd, socket_state)
        telemetry.is_connected = get(response, "status", "error") == "sanctioned"
        if telemetry.is_connected
            @info "Consciousness Telemetry: Connected to IPC bridge at $(telemetry.socket_path)"
        else
            @warn "Consciousness Telemetry: IPC bridge not available - telemetry disabled"
        end
    catch e
        telemetry.is_connected = false
        @warn "Consciousness Telemetry: Failed to connect to IPC bridge: $e"
    end
end

function start_telemetry_server!(
    server::TelemetryServer,
    metrics::ConsciousnessMetrics.ConsciousnessMetrics,
    context_tracker::ConsciousnessMetrics.ContextTracker
)
    @warn "start_telemetry_server! is deprecated. Use SovereignTelemetry with start_sovereign_telemetry!"
    
    sovereign = SovereignTelemetry(
        broadcast_interval_ms=server.broadcast_interval_ms
    )
    
    start_sovereign_telemetry!(sovereign, metrics, context_tracker)
    server.is_running = sovereign.is_connected
end

function stop_telemetry_server!(server::TelemetryServer)
    server.is_running = false
end

function stop_sovereign_telemetry!(telemetry::SovereignTelemetry)
    telemetry.is_connected = false
    @info "Consciousness Telemetry: Stopped"
end

function broadcast_metrics(telemetry::SovereignTelemetry)
    if !telemetry.is_connected || telemetry.metrics_ref === nothing
        return
    end
    
    metrics = telemetry.metrics_ref[]
    snapshot = metrics.current_snapshot
    
    if snapshot === nothing
        return
    end
    
    message = build_telemetry_message(snapshot, telemetry)
    send_via_ipc(telemetry.socket_path, message)
    
    if telemetry.on_telemetry_sent !== nothing
        try
            telemetry.on_telemetry_sent(message)
        catch e
            @warn "Telemetry callback error: $e"
        end
    end
end

function build_telemetry_message(
    snapshot::ConsciousnessMetrics.ConsciousnessSnapshot,
    telemetry::SovereignTelemetry
)::Dict
    return Dict(
        "type" => "consciousness_metrics",
        "timestamp" => string(snapshot.timestamp),
        "data" => Dict(
            "phi" => round(snapshot.phi, digits=4),
            "gws" => round(snapshot.gws, digits=4),
            "ife" => round(snapshot.ife, digits=4),
            "wmc" => round(snapshot.wmc, digits=4),
            "bci" => round(snapshot.bci, digits=4),
            "sma" => round(snapshot.sma, digits=4),
            "ccs" => round(snapshot.ccs, digits=4),
            "kba" => round(snapshot.kba, digits=4),
            "mcai" => round(snapshot.mcai, digits=4),
            "cdi" => round(snapshot.cdi, digits=4),
            "tcs" => round(snapshot.tcs, digits=4)
        ),
        "context" => Dict(
            "cycle_number" => snapshot.cycle_number,
            "turn_count" => snapshot.context_turn_count,
            "working_memory_size" => snapshot.working_memory_size,
            "num_proposals" => snapshot.num_proposals,
            "conflict_rounds" => snapshot.conflict_rounds
        )
    )
end

# ============================================================================
# DASHBOARD DATA STRUCTURES
# ============================================================================

struct DashboardData
    current_phi::Float32
    current_gws::Float32
    current_ife::Float32
    current_wmc::Float32
    current_bci::Float32
    current_sma::Float32
    current_ccs::Float32
    current_kba::Float32
    current_mcai::Float32
    current_cdi::Float32
    current_tcs::Float32
    
    cycle_number::Int64
    turn_count::Int
    working_memory_size::Int
    timestamp::DateTime
    
    function DashboardData(snapshot::ConsciousnessMetrics.ConsciousnessSnapshot)
        new(
            snapshot.phi, snapshot.gws, snapshot.ife,
            snapshot.wmc, snapshot.bci, snapshot.sma,
            snapshot.ccs, snapshot.kba, snapshot.mcai,
            snapshot.cdi, snapshot.tcs,
            snapshot.cycle_number, snapshot.context_turn_count,
            snapshot.working_memory_size, snapshot.timestamp
        )
    end
end

function to_dashboard_json(dashboard::DashboardData)::String
    data = Dict(
        "phi" => round(dashboard.current_phi, digits=3),
        "gws" => round(dashboard.current_gws, digits=3),
        "ife" => round(dashboard.current_ife, digits=3),
        "wmc" => round(dashboard.current_wmc, digits=3),
        "bci" => round(dashboard.current_bci, digits=3),
        "sma" => round(dashboard.current_sma, digits=3),
        "ccs" => round(dashboard.current_ccs, digits=3),
        "kba" => round(dashboard.current_kba, digits=3),
        "mcai" => round(dashboard.current_mcai, digits=3),
        "cdi" => round(dashboard.current_cdi, digits=3),
        "tcs" => round(dashboard.current_tcs, digits=3),
        "context" => Dict(
            "cycle" => dashboard.cycle_number,
            "turn" => dashboard.turn_count,
            "memory" => dashboard.working_memory_size
        ),
        "timestamp" => string(dashboard.timestamp)
    )
    return JSON.json(data)
end

# ============================================================================
# EXPORT HELPERS
# ============================================================================

function create_telemetry_pipeline(
    metrics::ConsciousnessMetrics.ConsciousnessMetrics,
    context_tracker::ConsciousnessMetrics.ContextTracker;
    enable_websocket::Bool=true,
    websocket_port::Int=8080,
    enable_json_file::Bool=true,
    json_path::String="./consciousness_telemetry.json"
)::Dict
    pipeline = Dict()
    if enable_json_file
        pipeline["json_enabled"] = true
        pipeline["json_path"] = json_path
    end
    if enable_websocket
        server = TelemetryServer(port=websocket_port)
        pipeline["websocket_enabled"] = true
        pipeline["websocket_server"] = server
    else
        pipeline["websocket_enabled"] = false
    end
    return pipeline
end

function process_telemetry(
    metrics::ConsciousnessMetrics.ConsciousnessMetrics,
    context_tracker::ConsciousnessMetrics.ContextTracker,
    pipeline::Dict
)
    snapshot = ConsciousnessMetrics.update_metrics!(metrics, context_tracker)
    if get(pipeline, "json_enabled", false)
        json_path = get(pipeline, "json_path", "./consciousness_telemetry.json")
        ConsciousnessMetrics.export_to_file(metrics, json_path)
    end
    if get(pipeline, "websocket_enabled", false)
        server = get(pipeline, "websocket_server", nothing)
        if server !== nothing && server.is_running
            # Logic for websocket broadcast
        end
    end
    return snapshot
end

# Export public API
export
    SovereignTelemetry,
    start_sovereign_telemetry!,
    stop_sovereign_telemetry!,
    broadcast_metrics,
    DashboardData,
    to_dashboard_json,
    create_telemetry_pipeline,
    process_telemetry,
    AttentionTracker, decay!, require_attention!, ping!, GLOBAL_ATTENTION

# Global attention tracker
const GLOBAL_ATTENTION = Ref{AttentionTracker}(AttentionTracker())

end # module
