# ==============================================================================
# Utility: Mock Daemon Stress Tester (Extended Validation)
# Purpose: Simulates high-frequency IPC signaling to validate mmap stability
# ==============================================================================

using Sockets, JSON3

const SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", joinpath(homedir(), ".itheris", "run", "itheris.sock"))

function run_stress_validation(burst_count::Int)
    @info "🤖 Initializing Mock Daemon Test Harness..."
    
    # Pre-flight cleanup of old socket files
    rm(SOCKET_PATH, force=true)
    mkpath(dirname(SOCKET_PATH))
    
    # Bind to the socket path and wait for the Julia brain to connect
    server = listen(SOCKET_PATH)
    @info "📡 Waiting for Julia Kernel connection on $SOCKET_PATH..."
    
    conn = accept(server)
    @info "🧠 Julia Brain link established. Commencing burst test ($burst_count cycles)..."
    
    try
        for i in 1:burst_count
            @info "📤 Sending Burst Signal [$i/$burst_count]"
            
            # Construct a standardized payload
            payload = (
                type = "TRIGGER_DREAM",
                payload = (sequence_id = i, load_factor = 0.95)
            )
            
            # Stream line-delimited JSON
            println(conn, JSON3.write(payload))
            flush(conn)
            
            # Await the brain's telemetry acknowledgment
            if !eof(conn)
                response = readline(conn)
                parsed_resp = JSON3.read(response)
                @info "📥 Telemetry Received" status=parsed_resp.status task=parsed_resp.task success=parsed_resp.success
            end
            
            # Short sleep to push memory reclamation limits
            sleep(0.2) 
        end
        
        # Gracefully signal the brain to stop
        @info "📤 Sending final SHUTDOWN signal..."
        println(conn, JSON3.write((type = "SHUTDOWN",)))
        flush(conn)
        
    catch e
        @error "[TEST ERROR] Pipeline interrupted" exception=e
    finally
        close(conn)
        close(server)
        rm(SOCKET_PATH, force=true)
        @info "🏁 Validation test harness complete. Socket destroyed cleanly."
    end
end

# Run a 10-cycle burst test
run_stress_validation(10)
