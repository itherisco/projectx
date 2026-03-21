"""
# ConsciousnessTelemetry.jl

SOVEREIGN TELEMETRY - All telemetry piped through IPC bridge.
Julia NEVER acts as a network server.

This module provides telemetry forwarding to Rust Warden via Unix Socket IPC.
All consciousness metrics are sent to /run/itheris/itheris.sock for external consumption.
"""
module ConsciousnessTelemetry

using JSON
using Sockets
using Dates

# Import ConsciousnessMetrics module
using ..ConsciousnessMetrics

# ============================================================================
# SOVEREIGN: Unix Socket IPC Configuration
# ============================================================================

const SOCKET_PATH = "/run/itheris/itheris.sock"

"""
SovereignTelemetry - Telemetry pipe through IPC bridge
Julia NEVER acts as a server - all telemetry goes to Rust Warden
"""
mutable struct SovereignTelemetry
    # IPC configuration
    socket_path::String
    
    # Telemetry state
    is_connected::Bool
    
    # Telemetry configuration
    broadcast_interval_ms::Int
    include_history::Bool
    max_history_per_message::Int
    
    # Metrics reference
    metrics_ref::Union{Ref{ConsciousnessMetrics}, Nothing}
    context_ref::Union{Ref{ContextTracker}, Nothing}
    
    # Callbacks (for local processing)
    on_telemetry_sent::Union{Function, Nothing}
    
    function SovereignTelemetry(;
        socket_path::String="/run/itheris/itheris.sock",
        broadcast_interval_ms::Int=1000,
        include_history::Bool=false,
        max_history_per_message::Int=10
    )
        new(
            socket_path,
            false,
            broadcast_interval_ms,
            include_history,
            max_history_per_message,
            nothing,
            nothing,
            nothing
        )
    end
end

"""
TelemetryClient - DEPRECATED: Use SovereignTelemetry instead
Julia should never connect to external servers for telemetry.
This struct remains for API compatibility but is not used.
"""
mutable struct TelemetryClient
    # DEPRECATED - kept for API compatibility only
    host::String
    port::Int
    
    # Marked as unused - all connections go through IPC bridge
    socket::Nothing  # Always nothing - no direct connections
    is_connected::Bool
    reconnect_attempts::Int
    max_reconnect_attempts::Int
    on_message::Union{Function, Nothing}
    on_connect::Union{Function, Nothing}
    on_disconnect::Union{Function, Nothing}
    
    function TelemetryClient(;
        host::String="127.0.0.1",
        port::Int=8080,
        max_reconnect_attempts::Int=5
    )
        new(
            host,
            port,
            nothing,  # Always nothing - no network connections
            false,
            0,
            max_reconnect_attempts,
            nothing,
            nothing,
            nothing
        )
    end
end

# ============================================================================
# SOVEREIGN: Telemetry via IPC Bridge
# ============================================================================

"""
Send telemetry through Unix Socket IPC to Rust Warden
"""
function send_via_ipc(socket_path::String, telemetry_data::Dict)::Bool
    try
        # Connect to Unix socket
        socket = Sockets.connect(SocketPath(socket_path))
        
        # Build telemetry command
        command = Dict(
            "action" => "CONSCIOUSNESS_TELEMETRY",
            "payload" => telemetry_data,
            "source" => "julia_brain"
        )
        
        # Send
        json_payload = JSON.json(command)
        write(socket, json_payload * "\n")
        
        # Read acknowledgment
        response = readline(socket)
        close(socket)
        
        return true
    catch e
        @warn "Failed to send telemetry via IPC: $e"
        return false
    end
end

"""
    start_sovereign_telemetry!(telemetry::SovereignTelemetry, metrics, context_tracker)

Start SOVEREIGN telemetry - pipes through IPC bridge to Rust Warden.
Julia NEVER acts as a network server.
"""
function start_sovereign_telemetry!(
    telemetry::SovereignTelemetry,
    metrics::ConsciousnessMetrics,
    context_tracker::ContextTracker
)
    # Set refs
    telemetry.metrics_ref = Ref(metrics)
    telemetry.context_ref = Ref(context_tracker)
    
    # Test IPC connection
    try
        test_cmd = Dict("action" => "PING", "source" => "julia_brain")
        socket = Sockets.connect(SocketPath(telemetry.socket_path))
        write(socket, JSON.json(test_cmd) * "\n")
        close(socket)
        telemetry.is_connected = true
        @info "Consciousness Telemetry: Connected to IPC bridge at $(telemetry.socket_path)"
    catch e
        telemetry.is_connected = false
        @warn "Consciousness Telemetry: IPC bridge not available - telemetry disabled"
    end
end

"""
    start_telemetry_server!(server::TelemetryServer, metrics, context_tracker) - DEPRECATED

Use start_sovereign_telemetry! instead.
This function now redirects to sovereign telemetry.
"""
function start_telemetry_server!(
    server::TelemetryServer,
    metrics::ConsciousnessMetrics,
    context_tracker::ContextTracker
)
    # Redirect to sovereign telemetry
    @warn "start_telemetry_server! is deprecated. Use SovereignTelemetry with start_sovereign_telemetry!"
    
    # Create sovereign telemetry and start it
    sovereign = SovereignTelemetry(
        socket_path=SOCKET_PATH,
        broadcast_interval_ms=server.broadcast_interval_ms,
        include_history=server.include_history,
        max_history_per_message=server.max_history_per_message
    )
    
    start_sovereign_telemetry!(sovereign, metrics, context_tracker)
    
    # Update old server state for compatibility
    server.is_running = sovereign.is_connected
end

"""
    stop_telemetry_server!(server::TelemetryServer) - DEPRECATED

Use stop_sovereign_telemetry! instead.
"""
function stop_telemetry_server!(server::TelemetryServer)
    @warn "stop_telemetry_server! is deprecated. Use SovereignTelemetry."
    server.is_running = false
end

"""
    stop_sovereign_telemetry!(telemetry::SovereignTelemetry)

Stop sovereign telemetry gracefully.
"""
function stop_sovereign_telemetry!(telemetry::SovereignTelemetry)
    telemetry.is_connected = false
    @info "Consciousness Telemetry: Stopped"
end

"""
    broadcast_metrics(telemetry::SovereignTelemetry)

SOVEREIGN: Broadcast metrics through IPC bridge to Rust Warden.
Julia NEVER acts as a network server.
"""
function broadcast_metrics(telemetry::SovereignTelemetry)
    if !telemetry.is_connected
        return
    end
    
    # Get current snapshot
    if telemetry.metrics_ref === nothing || telemetry.metrics_ref[] === nothing
        return
    end
    
    metrics = telemetry.metrics_ref[]
    snapshot = metrics.current_snapshot
    
    if snapshot === nothing
        return
    end
    
    # Build message
    message = build_telemetry_message(snapshot, telemetry)
    
    # Send through IPC bridge
    send_via_ipc(telemetry.socket_path, message)
    
    # Call callback if set
    if telemetry.on_telemetry_sent !== nothing
        try
            telemetry.on_telemetry_sent(message)
        catch e
            @warn "Telemetry callback error: $e"
        end
    end
end

"""
    build_telemetry_message(snapshot::ConsciousnessSnapshot, server::TelemetryServer) -> String

Build JSON message for telemetry broadcast.
"""
function build_telemetry_message(
    snapshot::ConsciousnessSnapshot,
    server::TelemetryServer
)::String
    data = Dict(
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
        ),
        "status" => get_all_metric_statuses(snapshot)
    )
    
    return JSON.json(data)
end

"""
    get_all_metric_statuses(snapshot::ConsciousnessSnapshot) -> Dict

Get status for all metrics.
"""
function get_all_metric_statuses(snapshot::ConsciousnessSnapshot)::Dict
    return Dict(
        "phi" => string(get_metric_status(:phi, snapshot.phi)),
        "gws" => string(get_metric_status(:gws, snapshot.gws)),
        "wmc" => string(get_metric_status(:wmc, snapshot.wmc)),
        "sma" => string(get_metric_status(:sma, snapshot.sma)),
        "ccs" => string(get_metric_status(:ccs, snapshot.ccs)),
        "cdi" => string(get_metric_status(:cdi, snapshot.cdi)),
        "tcs" => string(get_metric_status(:tcs, snapshot.tcs))
    )
end

"""
    connect_client!(client::TelemetryClient) -> Bool - DEPRECATED

Julia should never connect to external telemetry servers.
Use SovereignTelemetry with IPC bridge instead.
"""
function connect_client!(client::TelemetryClient)::Bool
    @warn "connect_client! is deprecated. Use SovereignTelemetry with start_sovereign_telemetry!"
    client.is_connected = false
    return false
end

"""
    disconnect_client!(client::TelemetryClient) - DEPRECATED

Use SovereignTelemetry instead.
"""
function disconnect_client!(client::TelemetryClient)
    client.is_connected = false
    
    if client.on_disconnect !== nothing
        client.on_disconnect()
    end
end

"""
    receive_message(client::TelemetryClient) - DEPRECATED

Julia should never receive messages from network servers.
"""
function receive_message(client::TelemetryClient)::Union{Dict, Nothing}
    return nothing
end

"""
    send_command(client::TelemetryClient, command::Dict) - DEPRECATED

Use SovereignTelemetry instead.
"""
function send_command(client::TelemetryClient, command::Dict)::Bool
    return false
end

"""
    request_snapshot(client::TelemetryClient)

Request current metrics snapshot from server.
"""
function request_snapshot(client::TelemetryClient)
    return send_command(client, Dict("type" => "get_snapshot"))
end

"""
    subscribe_to_events(client::TelemetryClient, event_types::Vector{String})

Subscribe to specific event types.
"""
function subscribe_to_events(client::TelemetryClient, event_types::Vector{String})
    return send_command(client, Dict(
        "type" => "subscribe",
        "events" => event_types
    ))
end

# ============================================================================
# DASHBOARD DATA STRUCTURES
# ============================================================================

"""
    DashboardData - Pre-computed data for dashboard visualization
"""
struct DashboardData
    # Current values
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
    
    # Status colors
    phi_color::String
    gws_color::String
    wmc_color::String
    sma_color::String
    ccs_color::String
    cdi_color::String
    tcs_color::String
    
    # Context info
    cycle_number::Int64
    turn_count::Int
    working_memory_size::Int
    timestamp::DateTime
    
    function DashboardData(snapshot::ConsciousnessSnapshot)
        new(
            snapshot.phi,
            snapshot.gws,
            snapshot.ife,
            snapshot.wmc,
            snapshot.bci,
            snapshot.sma,
            snapshot.ccs,
            snapshot.kba,
            snapshot.mcai,
            snapshot.cdi,
            snapshot.tcs,
            get_status_color(get_metric_status(:phi, snapshot.phi)),
            get_status_color(get_metric_status(:gws, snapshot.gws)),
            get_status_color(get_metric_status(:wmc, snapshot.wmc)),
            get_status_color(get_metric_status(:sma, snapshot.sma)),
            get_status_color(get_metric_status(:ccs, snapshot.ccs)),
            get_status_color(get_metric_status(:cdi, snapshot.cdi)),
            get_status_color(get_metric_status(:tcs, snapshot.tcs)),
            snapshot.cycle_number,
            snapshot.context_turn_count,
            snapshot.working_memory_size,
            snapshot.timestamp
        )
    end
end

"""
    to_dashboard_json(dashboard::DashboardData) -> String

Convert dashboard data to JSON.
"""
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
        "colors" => Dict(
            "phi" => dashboard.phi_color,
            "gws" => dashboard.gws_color,
            "wmc" => dashboard.wmc_color,
            "sma" => dashboard.sma_color,
            "ccs" => dashboard.ccs_color,
            "cdi" => dashboard.cdi_color,
            "tcs" => dashboard.tcs_color
        ),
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

"""
    create_telemetry_pipeline(
        metrics::ConsciousnessMetrics,
        context_tracker::ContextTracker;
        enable_websocket::Bool=true,
        websocket_port::Int=8080,
        enable_json_file::Bool=true,
        json_path::String="./consciousness_telemetry.json"
) -> Dict

Create a complete telemetry pipeline with WebSocket and JSON export.
"""
function create_telemetry_pipeline(
    metrics::ConsciousnessMetrics,
    context_tracker::ContextTracker;
    enable_websocket::Bool=true,
    websocket_port::Int=8080,
    enable_json_file::Bool=true,
    json_path::String="./consciousness_telemetry.json"
)::Dict
    
    pipeline = Dict()
    
    # JSON file export
    if enable_json_file
        # Will be called by run_metrics_cycle!
        pipeline["json_enabled"] = true
        pipeline["json_path"] = json_path
    end
    
    # WebSocket server
    if enable_websocket
        server = TelemetryServer(
            port=websocket_port,
            broadcast_interval_ms=1000
        )
        pipeline["websocket_enabled"] = true
        pipeline["websocket_server"] = server
    else
        pipeline["websocket_enabled"] = false
    end
    
    return pipeline
end

"""
    process_telemetry(
    metrics::ConsciousnessMetrics,
    context_tracker::ContextTracker,
    pipeline::Dict
)

Process telemetry for current cycle.
"""
function process_telemetry(
    metrics::ConsciousnessMetrics,
    context_tracker::ContextTracker,
    pipeline::Dict
)
    # Run metrics cycle
    snapshot = update_metrics!(metrics, context_tracker)
    
    # JSON export
    if get(pipeline, "json_enabled", false)
        json_path = get(pipeline, "json_path", "./consciousness_telemetry.json")
        export_to_file(metrics, json_path)
    end
    
    # WebSocket broadcast
    if get(pipeline, "websocket_enabled", false)
        server = get(pipeline, "websocket_server", nothing)
        if server !== nothing && server.is_running
            broadcast_metrics(server)
        end
    end
    
    return snapshot
end

# Export public API
export
    TelemetryServer,
    TelemetryClient,
    start_telemetry_server!,
    stop_telemetry_server!,
    broadcast_metrics,
    connect_client!,
    disconnect_client!,
    receive_message,
    send_command,
    request_snapshot,
    subscribe_to_events,
    DashboardData,
    to_dashboard_json,
    create_telemetry_pipeline,
    process_telemetry

end # module
