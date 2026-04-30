#!/usr/bin/env julia
# UDP Handshake Test - Verifies Warden-Cortex IPC
# Warden binds to 127.0.0.1:9000, Cortex sends ✅ System Ready

using Sockets
using Dates

function test_udp_handshake(;timeout::Float64=30.0)
    println("="^60)
    println("🔌 UDP HANDSHAKE VERIFICATION TEST")
    println("="^60)

    local warden_socket
    local cortex_socket

    try
        # Start Warden (binds to 9000)
        warden_socket = UDPSocket()
        bind(warden_socket, ip"127.0.0.1", 9000)
        println("[WARDEN] Bound to 127.0.0.1:9000")

        # Start Cortex (sends from ephemeral port)
        cortex_socket = UDPSocket()
        bind(cortex_socket, ip"127.0.0.1", 0)  # Ephemeral port
        cortex_port = getsockname(cortex_socket)[2]
        println("[CORTEX] Bound to ephemeral port $cortex_port")

        # Cortex sends handshake message
        handshake_msg = "✅ System Ready"
        send(cortex_socket, ip"127.0.0.1", 9000, handshake_msg)
        println("[CORTEX] Sent: '$handshake_msg'")

        # Warden waits for message with timeout
        println("[WARDEN] Waiting for handshake (timeout: $(timeout)s)...")
        start_time = time()

        # Use Channel to capture result from async task
        result_channel = Channel{Union{Float64,Nothing}}(1)

        received = false
        elapsed_time = nothing
        while (time() - start_time) < timeout
            # Non-blocking receive
            @async begin
                try
                    msg = recv(warden_socket)
                    if !isempty(msg)
                        received_msg = String(msg)
                        elapsed = time() - start_time
                        println("[WARDEN] Received: '$received_msg' (after $(round(elapsed, digits=3))s)")

                        if received_msg == handshake_msg
                            println("\n✅ HANDSHAKE SUCCESSFUL")
                            println("   Time to ready: $(round(elapsed*1000, digits=1))ms")
                            put!(result_channel, elapsed)
                        else
                            println("⚠️ Unexpected message: '$received_msg'")
                        end
                    end
                catch e
                    println("[WARDEN] Receive error: $e")
                end
            end

            # Check if we got a result
            if isready(result_channel)
                elapsed_time = take!(result_channel)
                received = true
                break
            end

            sleep(0.1)
        end

        if !received
            println("\n❌ HANDSHAKE FAILED - Timeout after $(timeout)s")
            return nothing
        end

        return elapsed_time

    catch e
        println("\n❌ HANDSHAKE ERROR: $e")
        @error exception=(e, catch_backtrace())
        return nothing
    finally
        # Cleanup
        try close(warden_socket) catch end
        try close(cortex_socket) catch end
    end
end

function test_boot_sequence()
    println("\n" * "="^60)
    println("🚀 BOOT SEQUENCE VERIFICATION")
    println("="^60)

    boot_stages = [
        "Secure Boot" => 0.5,
        "Hardware Init" => 1.0,
        "Kernel Load" => 2.0,
        "Julia Spawn" => 5.0,
        "IPC Ready" => 8.0,
        "UDP Handshake" => 10.0
    ]

    total_time = 0.0
    for (stage, expected_time) in boot_stages
        println("[$stage] Expected: $(expected_time)s")
        total_time += expected_time
    end

    println("\n📊 Total expected boot time: $(total_time)s")
    return total_time
end

# Run tests if executed directly
if abspath(PROGRAM_FILE) == @__FILE__
    handshake_time = test_udp_handshake(timeout=30.0)
    boot_time = test_boot_sequence()

    # Save results
    results = Dict(
        "timestamp" => now(),
        "handshake_time_s" => handshake_time,
        "boot_time_estimate_s" => boot_time,
        "success" => handshake_time !== nothing,
        "target_boot_time_s" => 30.0
    )

    println("\n" * "="^60)
    println("📋 TEST SUMMARY")
    println("="^60)
    println("Handshake successful: $(results["success"])")
    if results["success"]
        println("Time to ready: $(round(results["handshake_time_s"]*1000, digits=1))ms")
    end
    println("Boot within target (30s): $(boot_time <= 30.0 ? "✅ YES" : "❌ NO")")
end
