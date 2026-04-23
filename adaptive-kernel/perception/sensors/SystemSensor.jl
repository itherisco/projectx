"""
SystemSensor — System metrics sensor for Itheris perception pipeline

Continuously monitors system metrics (CPU, memory) and pushes Percepts
into the shared SensoryRingBuffer when notable events are detected.
"""
module SystemSensor

using ..PerceptionStream
using UUIDs, Dates

export start_system_sensor!

"""
    start_system_sensor!(buf::SensoryRingBuffer,
                         world_ctx::Dict;
                         poll_interval::Int=10)

Start the system metrics sensor task. Runs indefinitely, pushing percepts into 
the buffer when notable system metrics are detected.

# Arguments
- `buf`: The shared sensory ring buffer
- `world_ctx`: World model context for salience scoring
- `poll_interval`: Polling interval in seconds (default 10)
"""
function start_system_sensor!(buf::SensoryRingBuffer,
                              world_ctx::Dict;
                              poll_interval::Int=10)

    Threads.@spawn begin
        @info "System metrics sensor online" poll_interval=poll_interval
        _system_sensor_loop(buf, world_ctx, poll_interval)
    end
end

function _system_sensor_loop(buf::SensoryRingBuffer,
                             world_ctx::Dict,
                             poll_interval::Int)
    
    @info "System sensor running" poll_interval=poll_interval
    
    while true
        try
            # Get system metrics using Sys module
            cpu_info = Sys.cpu_info()
            cpu = isempty(cpu_info) ? 0.0 : mean(c.cpu for c in cpu_info) / 100.0
            
            total_mem = Sys.total_memory()
            free_mem = Sys.free_memory()
            mem = (total_mem - free_mem) / total_mem

            payload = Dict{String,Any}(
                "cpu_usage"  => cpu,
                "mem_usage"  => mem,
                "value"      => cpu,
                "baseline"   => 0.3,
                "alert"      => cpu > 0.90 || mem > 0.92,
                "anomaly"    => cpu > 0.95,
            )

            # Only push when something notable is happening
            (cpu > 0.7 || mem > 0.8) || begin
                sleep(poll_interval)
                continue
            end

            salience = score_salience(system_metrics, payload, world_ctx)
            p = Percept(
                id         = string(uuid4()),
                source     = system_metrics,
                priority   = cpu > 0.9 ? urgent : routine,
                payload    = payload,
                salience   = salience,
                arrived_at = now(),
                expires_at = now() + Second(poll_interval * 2),
            )
            push_percept!(buf, p)

        catch e
            @warn "System sensor error" error=e
        end
        sleep(poll_interval)
    end
end

end # module SystemSensor