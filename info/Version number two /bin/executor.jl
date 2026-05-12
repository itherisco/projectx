#!/usr/bin/env julia
using Pkg
Pkg.activate(".")

using ZMQ, JSON, UUIDs, Dates, ITHERIS

function load_config(path="executor_config.json")
    try
        return JSON.parsefile(path)
    catch e
        @error "Failed to load executor config file." exception=e
        return Dict()
    end
end

function main()
    config = load_config()
    if isempty(config)
        println("Executor exiting due to missing or invalid config.")
        return
    end

    ctx = Context()
    sock = Socket(ctx, SUB)
    connect(sock, "tcp://127.0.0.1:5567")
    setsockopt(sock, SUBSCRIBE, "BRAIN_INTENT")

    println("Execution Daemon Initialized. Awaiting authorized intents...")

    while true
        try
            topic_raw, payload_raw = recv_multipart(sock)
            intent_data = JSON.parse(String(payload_raw))
            
            action = get(intent_data, "action", "unknown")
            
            if haskey(config, action)
                command = config[action]
                @info "Executing command for action: $action"
                println("  Command: `$command`")
                
                # Execute the command
                process = run(`sh -c $command`, wait=false)
                wait(process)
                
                println("  --> EXECUTION COMPLETE (exit code: $(process.exitcode))")
            else
                @warn "No command configured for action: $action"
            end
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
