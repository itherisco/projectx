#!/usr/bin/env julia
using Pkg
Pkg.activate(".")

using ZMQ, JSON, UUIDs, Dates, ITHERIS

function load_config(path="config/executor_config.json")
    try
        return JSON.parsefile(path)
    catch e
        @error "Failed to load executor config file." exception=e
        return Dict()
    end
end

function log_execution(action, command, exit_code)
    log_entry = Dict(
        "type" => "EXECUTION",
        "action" => action,
        "command" => command,
        "exit_code" => exit_code,
        "timestamp" => string(now())
    )
    open("log/audit.log", "a") do f
        write(f, JSON.json(log_entry) * "\n")
    end
end

function main()
    config = load_config()
    if isempty(config)
        println("Executor exiting due to missing or invalid config.")
        return
    end

    mkpath("log")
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
                command_parts = config[action]
                if isa(command_parts, Vector)
                    command = `$(command_parts)`
                    @info "Executing command for action: $action"
                    println("  Command: `$command`")
                    
                    # Execute the command
                    process = run(command, wait=false)
                    wait(process)
                    exit_code = process.exitcode
                    
                    println("  --> EXECUTION COMPLETE (exit code: $exit_code)")
                    log_execution(action, command_parts, exit_code)
                else
                    @warn "Invalid command format for action: $action. Must be an array of strings."
                    log_execution(action, "INVALID_CONFIG", -1)
                end
            else
                @warn "No command configured for action: $action"
                log_execution(action, "NOT_CONFIGURED", -1)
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
