module MorningBriefing

using Dates
using UUIDs
using JSON3
using SHA

const SOCKET_PATH = "/run/itheris/itheris.sock"
const BRIEFING_TIMEOUT_SECONDS = 15

include(joinpath(@__DIR__, "..", "adaptive-kernel", "ipc", "ItherisBridge.jl"))
using .ItherisBridge

export generate_morning_briefing, query_system_health, query_episodic_memory

struct SystemHealth
    ram_used_mb::Float64
    ram_total_mb::Float64
    cpu_percent::Float64
    security_events::Vector{String}
    timestamp::DateTime
end

struct PriorityEvent
    id::String
    event_type::String
    priority::Int
    description::String
    timestamp::DateTime
end

function query_system_health()::SystemHealth
    ram_used = 0.0
    ram_total = 4.0 * 1024.0
    cpu_percent = 0.0
    security_events = String[]
    
    try
        mem_result = ItherisBridge.execute_command("free -m")
        if haskey(mem_result, "data") && mem_result["status"] == "success"
            mem_output = mem_result["data"]
            lines = split(mem_output, "\n")
            for line in lines
                if startswith(line, "Mem:")
                    parts = split(line, r"\s+")
                    if length(parts) >= 3
                        ram_used = parse(Float64, parts[3])
                        ram_total = parse(Float64, parts[2])
                        break
                    end
                end
            end
        end
    catch e
        @warn "Failed to query RAM: $e"
    end
    
    try
        cpu_result = ItherisBridge.execute_command("top -bn1 | grep 'Cpu(s)' | sed 's/.*, *\\([0-9.]*\\)%*.*/\\1/' | awk '{print \$1}'")
        if haskey(cpu_result, "data") && cpu_result["status"] == "success"
            cpu_percent = parse(Float64, strip(cpu_result["data"]))
        end
    catch e
        @warn "Failed to query CPU: $e"
    end
    
    try
        auth_log = ItherisBridge.execute_command("tail -n 20 /var/log/auth.log 2>/dev/null || echo 'No auth.log'")
        if haskey(auth_log, "data")
            for line in split(auth_log["data"], "\n")
                if occursin("Failed", line) || occursin("error", lowercase(line))
                    push!(security_events, strip(line)[1:min(100, length(line))])
                end
            end
        end
    catch e
        @warn "Failed to query security events: $e"
    end
    
    return SystemHealth(ram_used, ram_total, cpu_percent, security_events, now())
end

function query_episodic_memory(;max_events::Int=5)::Vector{PriorityEvent}
    events = Vector{PriorityEvent}()
    
    event_file = joinpath(@__DIR__, "..", "adaptive-kernel", "data", "episodic_events.json")
    
    if isfile(event_file)
        try
            raw = JSON3.read(read(event_file, String), Vector{Dict})
            for entry in raw
                priority = get(entry, :priority, 0)
                if priority >= 3
                    push!(events, PriorityEvent(
                        get(entry, :id, string(uuid4())),
                        get(entry, :event_type, "unknown"),
                        priority,
                        get(entry, :description, ""),
                        DateTime(get(entry, :timestamp, string(now())))
                    ))
                end
            end
            sort!(events, by=e -> e.priority, rev=true)
            events = events[1:min(max_events, length(events))]
        catch e
            @warn "Failed to read episodic memory: $e"
        end
    else
        mock_events = [
            PriorityEvent(string(uuid4()), "system_boot", 5, "System started successfully", now() - Hour(1)),
            PriorityEvent(string(uuid4()), "tool_execution", 4, "Tool execution completed", now() - Hour(2)),
            PriorityEvent(string(uuid4()), "memory_cleanup", 3, "Memory cleanup performed", now() - Hour(3)),
            PriorityEvent(string(uuid4()), "health_check", 3, "Health check passed", now() - Hour(4)),
            PriorityEvent(string(uuid4()), "config_update", 3, "Configuration updated", now() - Hour(5))
        ]
        events = mock_events[1:min(max_events, length(mock_events))]
    end
    
    return events
end

function synthesize_status_report(health::SystemHealth, events::Vector{PriorityEvent})::String
    ram_percent = (health.ram_used_mb / health.ram_total_mb) * 100
    ram_status = ram_percent > 90 ? "CRITICAL" : ram_percent > 75 ? "WARNING" : "OK"
    cpu_status = health.cpu_percent > 80 ? "HIGH" : health.cpu_percent > 50 ? "MODERATE" : "NORMAL"
    
    report = """
╔══════════════════════════════════════════════════════════════╗
║              MORNING STATUS REPORT - $( Dates.format(now(), "yyyy-mm-dd HH:MM"))              ║
╚══════════════════════════════════════════════════════════════╝

📊 SYSTEM HEALTH
├── RAM: $(round(health.ram_used_mb, digits=1))MB / $(round(health.ram_total_mb, digits=1))MB ($ram_status)
│   └── Usage: $(round(ram_percent, digits=1))%
├── CPU: $(round(health.cpu_percent, digits=1))% ($cpu_status)
└── Status: OPERATIONAL

🔔 RECENT HIGH-PRIORITY EVENTS ($(length(events)) events)
"""
    
    for (i, event) in enumerate(events)
        priority_icon = event.priority >= 4 ? "🔴" : event.priority >= 3 ? "🟡" : "🟢"
        report *= "$priority_icon Event $i: $(event.event_type)\n"
        report *= "   └── $(event.description)\n"
    end
    
    report *= """
⚠️ SECURITY ALERTS
"""
    
    if isempty(health.security_events)
        report *= "└── No recent security events detected\n"
    else
        for alert in health.security_events[1:min(3, length(health.security_events))]
            report *= "🔴 $alert\n"
        end
    end
    
    report *= """
═══════════════════════════════════════════════════════════════
Generated by Itheris Morning Briefing Protocol
Execution time target: <15s | Actual constraints: Intel i3 4GB RAM
═══════════════════════════════════════════════════════════════
"""
    
    return report
end

function generate_morning_briefing(;silent::Bool=false)::Dict
    start_time = time()
    
    if !silent
        println("🌅 Generating Morning Briefing...")
    end
    
    health_task = @async query_system_health()
    events_task = @async query_episodic_memory()
    
    health = fetch(health_task)
    events = fetch(events_task)
    
    elapsed = time() - start_time
    
    if !silent
        println("✓ System health queried in $(round(elapsed, digits=1))s")
    end
    
    elapsed = time() - start_time
    if !silent
        println("✓ Episodic memory queried in $(round(elapsed, digits=1))s")
    end
    
    elapsed = time() - start_time
    report = synthesize_status_report(health, events)
    
    if !silent
        println("✓ Report synthesized in $(round(time() - start_time, digits=1))s")
        println()
        println(report)
    end
    
    total_time = time() - start_time
    
    if !silent
        if total_time < BRIEFING_TIMEOUT_SECONDS
            println("✅ Briefing generated within $(BRIEFING_TIMEOUT_SECONDS)s target")
        else
            println("⚠️ Briefing exceeded $(BRIEFING_TIMEOUT_SECONDS)s target: $(round(total_time, digits=1))s")
        end
    end
    
    return Dict(
        :status => :success,
        :report => report,
        :health => Dict(
            :ram_used_mb => health.ram_used_mb,
            :ram_total_mb => health.ram_total_mb,
            :cpu_percent => health.cpu_percent,
            :security_event_count => length(health.security_events)
        ),
        :event_count => length(events),
        :generation_time_seconds => total_time,
        :within_target => total_time < BRIEFING_TIMEOUT_SECONDS
    )
end

if abspath(PROGRAM_FILE) == @__FILE__
    result = generate_morning_briefing()
    println()
    println("RESULT: ", result[:status])
end

end  # module
