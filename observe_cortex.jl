#!/usr/bin/env julia
"""
Observe the Cortex State - Monitor Experience[] array and DreamBuffer values

This script connects to inspect the brain's internal state after stimulation.
"""

using Sockets
using JSON3
using Dates

# Find the correct socket path
SOCKET_PATH_ACTIONS = "/run/itheris/itheris_actions.sock"
if !isdir(dirname(SOCKET_PATH_ACTIONS))
    home = get(ENV, "HOME", "/tmp")
    SOCKET_PATH_ACTIONS = joinpath(home, ".itheris", "run", "itheris_actions.sock")
end

"""
    query_cortex_state() -> Dict

Query the brain's state via IPC to observe Experience buffer.
"""
function query_cortex_state()::Dict
    if !ispath(SOCKET_PATH_ACTIONS)
        println("[QUERY] Socket not found: $SOCKET_PATH_ACTIONS")
        return Dict()
    end
    
    try
        conn = Sockets.connect(SOCKET_PATH_ACTIONS)
        
        # Query for brain state/stats
        payload = Dict{String, Any}(
            "intent" => "query_status",
            "target" => "brain_state",
            "requested_by" => "state_observer",
            "params" => Dict{String, Any}(
                "query" => "experience_buffer"
            )
        )
        
        json_payload = JSON3.write(payload)
        write(conn, json_payload * "\n")
        flush(conn)
        
        response_line = readline(conn)
        response = JSON3.read(response_line)
        close(conn)
        
        return response
    catch e
        println("[QUERY] Error: $e")
        return Dict()
    end
end

"""
    send_goal(goal_text::String) -> Bool

Send a goal directly to trigger processing.
"""
function send_goal(goal_text::String)::Bool
    if !ispath(SOCKET_PATH_ACTIONS)
        println("[GOAL] Socket not found: $SOCKET_PATH_ACTIONS")
        return false
    end
    
    try
        conn = Sockets.connect(SOCKET_PATH_ACTIONS)
        
        payload = Dict{String, Any}(
            "intent" => "user_message",
            "target" => "warden",
            "requested_by" => "cortex_wake",
            "params" => Dict{String, Any}(
                "text" => goal_text,
                "source" => "goal_injection"
            ),
            "priority" => 5.0f0,
            "reward" => 0.9f0,
            "risk" => 0.1f0
        )
        
        json_payload = JSON3.write(payload)
        write(conn, json_payload * "\n")
        flush(conn)
        
        response_line = readline(conn)
        println("[GOAL] Sent: $goal_text")
        println("[GOAL] Response: $response_line")
        
        close(conn)
        return true
    catch e
        println("[GOAL] Error: $e")
        return false
    end
end

# ============================================================================
# MAIN
# ============================================================================

println("\n" * "="^60)
println("🔍 OBSERVING CORTEX STATE")
println("="^60 * "\n")

# Send a goal to the brain
goal = "Analyze the current system state and propose an optimization strategy"
send_goal(goal)

println("\n[INFO] Goal sent to Julia Brain. The cognitive loop will process this.")
println("[INFO] In offline mode, the brain uses local inference without Warden approval.")
println("\nTo observe Experience[] mutation, look for:")
println("  - cognitive_cycle metrics in logs")
println("  - consciousness_telemetry messages")
println("  - forward_pass execution in cognitive loop")