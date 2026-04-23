"""
CalendarSensor — Calendar event sensor for Itheris perception pipeline

Continuously polls calendar for upcoming events and pushes Percepts into
the shared SensoryRingBuffer when new events are detected.
"""
module CalendarSensor

using ..PerceptionStream
using UUIDs, Dates

export start_calendar_sensor!

"""
    start_calendar_sensor!(buf::SensoryRingBuffer,
                           calendar_client,
                           world_ctx::Dict;
                           poll_interval::Int=60)

Start the calendar sensor task. Runs indefinitely, pushing percepts into the buffer
when new calendar events are detected.

# Arguments
- `buf`: The shared sensory ring buffer
- `calendar_client`: Calendar client for fetching events
- `world_ctx`: World model context for salience scoring
- `poll_interval`: Polling interval in seconds (default 60)
"""
function start_calendar_sensor!(buf::SensoryRingBuffer,
                                calendar_client,
                                world_ctx::Dict;
                                poll_interval::Int=60)   # seconds

    Threads.@spawn begin
        @info "Calendar sensor online" poll_interval=poll_interval
        _calendar_sensor_loop(buf, calendar_client, world_ctx, poll_interval)
    end
end

function _calendar_sensor_loop(buf::SensoryRingBuffer,
                               calendar_client,
                               world_ctx::Dict,
                               poll_interval::Int)
    
    seen_event_ids = Set{String}()
    
    @info "Calendar sensor running" poll_interval=poll_interval
    
    while true
        try
            # In production, fetch from actual calendar:
            # events = calendar_client.upcoming(hours=4)
            
            # Simulated calendar events for demonstration
            # In production, replace with calendar_client.upcoming()
            events = _get_simulated_events()
            
            for event in events
                event.id in seen_event_ids && continue
                push!(seen_event_ids, event.id)

                minutes_until = event.minutes_until
                payload = Dict{String,Any}(
                    "title"         => event.title,
                    "minutes_until" => minutes_until,
                    "attendees"     => event.attendees,
                    "alert"         => minutes_until <= 15,
                    "overdue"       => minutes_until < 0,
                )

                salience = score_salience(calendar_event, payload, world_ctx)
                p = Percept(
                    id         = string(uuid4()),
                    source     = calendar_event,
                    priority   = minutes_until <= 15 ? urgent : notable,
                    payload    = payload,
                    salience   = salience,
                    arrived_at = now(),
                    expires_at = event.start_time + Minute(5),
                )
                push_percept!(buf, p)
            end
        catch e
            @warn "Calendar sensor error" error=e
        end
        sleep(poll_interval)
    end
end

# Simulated event structure for demonstration
struct SimEvent
    id::String
    title::String
    start_time::DateTime
    attendees::Vector{String}
    minutes_until::Int
end

function _get_simulated_events()
    # Generate simulated events for demonstration
    now_time = now()
    [
        SimEvent(
            "evt-001",
            "Team Standup",
            now_time + Minute(30),
            ["team@company.com"],
            30
        ),
        SimEvent(
            "evt-002",
            "1:1 with Manager",
            now_time + Hour(2),
            ["manager@company.com"],
            120
        ),
    ]
end

end # module CalendarSensor