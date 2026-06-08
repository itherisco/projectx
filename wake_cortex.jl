#!/usr/bin/env julia
"""
Wake Up the Cortex - Inject an Observation/Goal through the IPC bridge

This script sends a stimulus to the Rust Warden via Unix Domain Socket,
which triggers the PerceptionStream to create an Experience and execute
the forward pass, causing TD error and weight mutation.
"""

using Sockets
using JSON3
using Dates

# Socket path for actions (matches SocketConnector.jl)
SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", joinpath("/run/itheris", "itheris.sock"))
SOCKET_PATH_ACTIONS = joinpath(dirname(SOCKET_PATH), "itheris_actions.sock")

# Fallback to user-writable path
if !isdir(dirname(SOCKET_PATH_ACTIONS))
    home = get(ENV, "HOME", "/tmp")
    SOCKET_PATH_ACTIONS = joinpath(home, ".itheris", "run", "itheris_actions.sock")
end

"""
    send_perception(perception::Dict{String, Any}) -> Bool

Send a perception/observation to the Warden via the Actions socket.
This triggers the PerceptionStream pipeline and creates an Experience.
"""
function send_perception(perception::Dict{String, Any})::Bool
    # Wait for socket to exist
    for attempt in 1:10
        if ispath(SOCKET_PATH_ACTIONS)
            break
        end
        println("[WAKE] Waiting for Warden socket at $SOCKET_PATH_ACTIONS (attempt $attempt/10)")
        sleep(1.0)
    end
    
    if !ispath(SOCKET_PATH_ACTIONS)
        println("[WAKE] ERROR: Warden socket not found at $SOCKET_PATH_ACTIONS")
        return false
    end
    
    # Connect and send perception
    try
        conn = Sockets.connect(SOCKET_PATH_ACTIONS)
        println("[WAKE] Connected to Warden at $SOCKET_PATH_ACTIONS")
        
        # Build the observation payload with LEP metrics
        payload = Dict{String, Any}(
            "intent" => "perception_update",
            "target" => "warden",
            "params" => perception,
            "priority" => 5.0f0,   # REQUIRED LEP METRIC
            "reward" => 0.85f0,   # REQUIRED LEP METRIC
            "risk" => 0.05f0,     # REQUIRED LEP METRIC
            "requested_by" => "wake_cortex"
        )
        
        # Send JSON payload
        json_payload = JSON3.write(payload)
        println("[WAKE] Sending perception: $json_payload")
        write(conn, json_payload * "\n")
        flush(conn)
        
        # Read response
        response_line = readline(conn)
        response = JSON3.read(response_line)
        
        println("[WAKE] Response: $(JSON3.write(response))")
        close(conn)
        
        # Check if successfully relayed
        status = get(response, "status", "")
        if status == "sanctioned"
            println("[WAKE] ✅ Perception accepted by Warden")
            return true
        else
            println("[WAKE] ⚠️ Perception response: $(get(response, "reason", ""))")
            return false
        end
    catch e
        println("[WAKE] ERROR: Failed to send perception: $e")
        return false
    end
end

"""
    send_goal(goal::Dict{String, Any}) -> Bool

Send a goal to the Warden via the Actions socket.
"""
function send_goal(goal::Dict{String, Any})::Bool
    payload = Dict{String, Any}(
        "intent" => "user_message",
        "target" => "warden",
        "params" => goal,
        "priority" => 5.0f0,
        "reward" => 0.9f0,
        "risk" => 0.1f0,
        "requested_by" => "wake_cortex"
    )
    return send_perception(payload)
end

# ============================================================================
# MAIN - Wake the Cortex
# ============================================================================

println("\n" * "="^60)
println("🧠 WAKING UP THE CORTEX")
println("="^60 * "\n")

# Check if running in daemon mode (Warden already handling IPC)
daemon_mode = get(ENV, "ITHERIS_DAEMON_MODE", "") == "true"

# Build a stimulating observation - this will push the system out of equilibrium
stimulus = Dict{String, Any}(
    "perception" => Dict{String, Any}(
        "cpu_load" => 0.75,           # High CPU - triggers anomaly detection
        "memory_usage" => 0.85,       # High memory - metabolic pressure
        "disk_io" => 0.3,             # Moderate disk activity
        "network_latency" => 0.12,    # Some network latency
        "overall_severity" => 0.7,    # Significant system severity
        "threats" => ["high_cpu", "memory_pressure"],
        "file_count" => 150,
        "process_count" => 120,
        "source" => "cortex_wake_stimulus"
    ),
    "observation_type" => "system_state",
    "timestamp" => string(Dates.now())
)

println("[WAKE] Stimulus payload prepared:")
println("  cpu_load: $(stimulus["perception"]["cpu_load"])")
println("  memory_usage: $(stimulus["perception"]["memory_usage"])")
println("  overall_severity: $(stimulus["perception"]["overall_severity"])")
println()

# Send the stimulus
success = send_perception(stimulus)

if success
    println("\n🧠 CORTEX ACTIVATED - Experience will be processed through:")
    println("  1. PerceptionStream (convert to Experience)")
    println("  2. BrainCore memory.experiences array (push!)")
    println("  3. Forward pass (execute TD learning)")
    println("  4. DreamBuffer mutation (observe non-zero values)")
else
    println("\n⚠️ Failed to activate cortex - check if Warden is running")
    println("   Try: cargo run --release in itheris-daemon/")
end