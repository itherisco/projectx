#!/usr/bin/env julia
"""
Minimal heartbeat-only test for ITHERIS
Avoids all cognitive modules to test heartbeat mechanism
"""

using Pkg
using Dates
using Sockets
using JSON

Pkg.activate(@__DIR__)

println("=" ^ 60)
println("🧠 ITHERIS Minimal Heartbeat Test")
println("=" ^ 60)
println("Timestamp: $(now())")
println("=" ^ 60)

global julia_energy = 1.0
global cycle_count = 0
sock_path = get(ENV, "ITHERIS_SOCKET_PATH", "/run/itheris/itheris.sock")

try
    while true
        global cycle_count += 1
        println("\n[Heartbeat] Cycle $(cycle_count) - energy: $(julia_energy)")
        
        if ispath(sock_path)
            try
                socket = Sockets.connect(sock_path)
                global cycle_count
                global julia_energy
                heartbeat_msg = JSON.json(Dict(
                    "intent" => "heartbeat",
                    "target" => "warden",
                    "params" => Dict(
                        "energy" => julia_energy,
                        "cycle" => cycle_count
                    )
                ))
                write(socket, heartbeat_msg * "\n")
                flush(socket)
                close(socket)
                println("[Heartbeat] ✅ Sent to Rust daemon")
            catch e
                println("[Heartbeat] ❌ Send failed: $e")
            end
        else
            println("[Heartbeat] ⚠️ Socket not ready: $sock_path")
        end
        
        global julia_energy = min(1.0, julia_energy + 0.01)
        
        sleep(30)
    end
catch e
    if e isa InterruptException
        println("\n[Heartbeat] Shutting down...")
    else
        println("[Heartbeat] Error: $e")
    end
end

println("[Heartbeat] Done")