using ZMQ, JSON, UUIDs, Dates

include("execution_contract.jl")

function main()
    ctx = Context()
    sock = Socket(ctx, SUB)
    connect(sock, "tcp://127.0.0.1:5567")
    setsockopt(sock, SUBSCRIBE, "BRAIN_INTENT")

    println("Execution Daemon Initialized. Awaiting authorized intents...")

    while true
        try
            topic_raw, payload_raw = recv_multipart(sock)
            intent_data = JSON.parse(String(payload_raw))
            
            @info "Received Intent:"
            println("  Action: $(get(intent_data, "action", "N/A"))")
            println("  Confidence: $(round(get(intent_data, "confidence", 0.0), digits=3))")
            println("  Cycle: $(get(intent_data, "cycle", "N/A"))")

            # In a real scenario, this would dispatch to a function
            # that performs the actual system-level action.
            println("  --> SIMULATING EXECUTION of $(get(intent_data, "action", "N/A"))")
            println("-"^40)

        catch e
            if isa(e, InterruptException)
                println("\nShutting down executor.")
                break
            else
                @warn "Error in executor loop" exception=e
            end
        end
    end

    close(sock)
    close(ctx)
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
