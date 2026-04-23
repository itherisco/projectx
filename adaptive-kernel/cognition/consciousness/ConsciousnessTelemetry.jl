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
using ..kernel.ipc.SocketConnector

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
        # Following the pattern: {"intent": "string", "target": "string", "params": object}
        command = Dict(
            "intent" => "CONSCIOUSNESS_TELEMETRY",
            "target" => "telemetry",
            "params" => Dict(
                "payload" => telemetry_data,
                "source" => "julia_brain"
            )
        )
        
        # Create a temporary SocketState for this operation
        socket_state = SocketConnector.SocketState()
        
        # Send via SocketConnector (which handles connection, sending, and response)
        response = SocketConnector.send_action(command, socket_state)
        
        # Check if successful (status should be "sanctioned" or similar)
        return get(response, "status", "error") == "sanctioned"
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
    
    # Test IPC connection using SocketConnector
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
    build_telemetry_message(snapshot::ConsciousnessSnapshot, telemetry::SovereignTelemetry) -> String

Build JSON message for telemetry broadcast.
"""
function build_telemetry_message(
    snapshot::ConsciousnessSnapshot,
    telemetry::SovereignTelemetry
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

# ============================================================================
# CONSCIOUSNESS METRICS CALCULATIONS
# ============================================================================

struct ConsciousnessSnapshot
    timestamp::DateTime
    phi::Float32           # Integrated information
    mcai::Float32          # Meta-cognitive awareness
    coherence::Float32
    synergy::Float32
    prediction_error::Float32
    cycle_number::Int64
    context_turn_count::Int
    working_memory_size::Int
    num_proposals::Int
    conflict_rounds::Int
    gws::Float32
    ife::Float32
    wmc::Float32
    bci::Float32
    sma::Float32
    ccs::Float32
    kba::Float32
    cdi::Float32
    tcs::Float32
end

"""
    calculate_phi(proposals, decision_cycle)::Float32

Calculate Integrated Information (Φ) metric based on proposal confidences
decision coherence, and information synergy.
"""
function calculate_phi(proposals::Vector, decision_cycle)::Float32
    isempty(proposals) && return 0.0f0
    
    confidences = Float32[p.confidence for p in proposals]
    n = length(confidences)
    
    # Coherence (C): entropy of confidence distribution
    coherence = if n > 1
        entropy_term = -sum(c * log(c + 1f-6) for c in confidences if c > 0)
        max_entropy = log(Float32(n))
        1.0f0 - (entropy_term / max_entropy)
    else
        0.5f0
    end
    
    # Information (I): variance in proposals
    proposal_variance = var(confidences)
    information = proposal_variance * coherence
    
    # Synergy (S): how unified the decision is
    decisions = [p.decision for p in proposals]
    mean_decision = mean(decisions)
    synergy = 1.0f0 - abs(decision_cycle.committed_decision.decision - mean_decision)
    
    sqrt(information * coherence * max(synergy, 0.1f0))
end

"""
    calculate_mcai(self_model_accuracy, decision_history)::Float32

Calculate Meta-Cognitive Awareness Index (MCAI) - correlation between
predicted confidence and actual outcomes.
"""
function calculate_mcai(self_model_accuracy::Float32, decision_history::Vector)::Float32
    length(decision_history) < 10 && return 0.5f0
    
    predicted = Float32[d.predicted_confidence for d in decision_history]
    actual = Float32[d.actual_success ? 1.0f0 : 0.0f0 for d in decision_history]
    
    mean_p = mean(predicted)
    mean_a = mean(actual)
    
    numerator = sum((p - mean_p) * (a - mean_a) for (p, a) in zip(predicted, actual))
    denom_p = sqrt(sum((p - mean_p)^2 for p in predicted))
    denom_a = sqrt(sum((a - mean_a)^2 for a in actual))
    
    correlation = numerator / (denom_p * denom_a + 1f-6)
    (correlation + 1.0f0) / 2.0f0  # Normalize to [0, 1]
end

"""
    record_snapshot!(ctx)

Record a consciousness snapshot to the context's history.
"""
function record_snapshot!(ctx::Dict)
    history = get(ctx, :consciousness_history, nothing)
    history === nothing && return nothing
    
    proposals = get(ctx, :current_proposals, [])
    decision = get(ctx, :last_decision, nothing)
    decision_cycle = get(ctx, :decision_cycle, nothing)
    
    phi = decision_cycle !== nothing ? calculate_phi(proposals, decision_cycle) : 0.3f0
    
    decision_history = get(ctx, :decision_history, [])
    mcai = length(decision_history) >= 10 ? calculate_mcai(0.7f0, decision_history[end-9:end]) : 0.5f0
    
    snapshot = ConsciousnessSnapshot(
        now(),
        phi,
        mcai,
        get(ctx, :last_coherence, 0.5f0),
        get(ctx, :last_synergy, 0.5f0),
        get(ctx, :last_prediction_error, 0.1f0),
        get(ctx, :cycle_count, 0),
        get(ctx, :turn_count, 0),
        get(ctx, :working_memory_size, 0),
        length(proposals),
        get(ctx, :conflict_rounds, 0),
        get(ctx, :gws, 0.5f0),
        get(ctx, :ife, 0.5f0),
        get(ctx, :wmc, 0.5f0),
        get(ctx, :bci, 0.5f0),
        get(ctx, :sma, 0.5f0),
        get(ctx, :ccs, 0.5f0),
        get(ctx, :kba, 0.5f0),
        get(ctx, :cdi, 0.5f0),
        get(ctx, :tcs, 0.5f0)
    )
    
    push!(history, snapshot)
    length(history) > 1000 && popfirst!(history)
    
    # Alert if metrics drop below thresholds
    phi < 0.2f0 && @warn "Low Φ detected - degraded integration"
    mcai < 0.4f0 && @warn "Low MCAI - poor self-awareness"
    
    snapshot
end

# ============================================================================
# TERMINAL DASHBOARD UI
# ============================================================================

"""
    show_dashboard(ctx)

Display a terminal dashboard showing consciousness metrics.
"""
function show_dashboard(ctx::Dict)
    history = get(ctx, :consciousness_history, nothing)
    if history === nothing || isempty(history)
        println("\n╔════════════════════════════════════════════════╗")
        println("║     ITHERIS CONSCIOUSNESS METRICS              ║")
        println("╠════════════════════════════════════════════════╣")
        println("║  No consciousness history available yet          ║")
        println("╚════════════════════════════════════════════════╝")
        return
    end
    
    last_10 = length(history) >= 10 ? history[end-9:end] : history
    current = last(history)
    
    println("\n╔════════════════════════════════════════════════╗")
    println("║     ITHERIS CONSCIOUSNESS METRICS              ║")
    println("╠════════════════════════════════════════════════╣")
    println("║  Φ (Phi):        $(rpad(round(current.phi, digits=2), 10)) ║")
    println("║  MCAI:            $(rpad(round(current.mcai, digits=2), 10)) ║")
    println("║  Coherence:       $(rpad(round(current.coherence, digits=2), 10)) ║")
    println("║  Synergy:         $(rpad(round(current.synergy, digits=2), 10)) ║")
    println("║  Pred Error:      $(rpad(round(current.prediction_error, digits=2), 10)) ║")
    println("╠════════════════════════════════════════════════╣")
    println("║  10-cycle trends:                                ║")
    phi_trend = [s.phi for s in last_10]
    mcai_trend = [s.mcai for s in last_10]
    println("║  Φ:    $(sparkline(phi_trend))                     ║")
    println("║  MCAI: $(sparkline(mcai_trend))                     ║")
    println("╠════════════════════════════════════════════════╣")
    println("║  Cycle: $(rpad(current.cycle_number, 5))  Proposals: $(rpad(current.num_proposals, 3))         ║")
    println("╚════════════════════════════════════════════════╝")
end

"""
    sparkline(values)

Create a unicode sparkline bar chart from values.
"""
function sparkline(values::Vector{Float32})::String
    isempty(values) && return ""
    chars = ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█']
    min_v, max_v = extrema(values)
    range = max_v - min_v + 1f-6
    join([chars[clamp(Int(floor((v - min_v) / range * 7)) + 1, 1, 8)] for v in values])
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
    # Dashboard and metrics
    ConsciousnessSnapshot,
    calculate_phi,
    calculate_mcai,
    record_snapshot!,
    show_dashboard,
    sparkline

# Global attention tracker
const GLOBAL_ATTENTION = Ref{AttentionTracker}(AttentionTracker())

export AttentionTracker, decay!, require_attention!, ping!, GLOBAL_ATTENTION

end # module
