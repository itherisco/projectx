"""
MQTTSensor — MQTT sensor for Itheris perception pipeline

Continuously listens to MQTT topics and pushes Percepts into the shared
SensoryRingBuffer when messages arrive.
"""
module MQTTSensor

using ..PerceptionStream
using JSON3, UUIDs, Dates

export start_mqtt_sensor!

"""
    start_mqtt_sensor!(buf::SensoryRingBuffer,
                       broker::String, port::Int,
                       topics::Vector{String},
                       world_ctx::Dict)

Start the MQTT sensor task. Runs indefinitely, pushing percepts into the buffer
when MQTT messages arrive.
"""
function start_mqtt_sensor!(buf::SensoryRingBuffer,
                            broker::String, port::Int,
                            topics::Vector{String},
                            world_ctx::Dict)

    Threads.@spawn begin
        @info "MQTT sensor starting" broker=broker topics=topics
        
        # Placeholder for actual MQTT client - in production would use MQTT.jl
        # For now, simulate the sensor loop
        _mqtt_sensor_loop(buf, broker, port, topics, world_ctx)
    end
end

function _mqtt_sensor_loop(buf::SensoryRingBuffer,
                           broker::String, port::Int,
                           topics::Vector{String},
                           world_ctx::Dict)
    # Simulated MQTT client for demonstration
    # In production, replace with actual MQTT.Client() usage
    
    @info "MQTT sensor online" broker=broker topics=topics
    
    # This is a placeholder - in production would be:
    # client = MQTT.Client()
    # MQTT.connect(client, broker, port)
    # MQTT.subscribe(client, [(t, MQTT.QOS_1) for t in topics]...)
    # while true
    #     msg = MQTT.receive(client)
    #     ...
    # end
    
    # For now, simulate sensor activity periodically
    while true
        try
            # Simulate receiving an MQTT message
            # In production, this would block on MQTT.receive()
            sleep(5)  # Poll every 5 seconds
            
            # Simulated payload - replace with actual MQTT message parsing
            payload = Dict{String,Any}(
                "topic"   => "home/temperature",
                "value"   => 22.5,
                "baseline" => 21.0,
                "raw"     => "{ \"temp\": 22.5 }",
            )
            
            salience = score_salience(mqtt_sensor, payload, world_ctx)
            p = Percept(
                id         = string(uuid4()),
                source     = mqtt_sensor,
                priority   = salience > 0.7 ? urgent : routine,
                payload    = payload,
                salience   = salience,
                arrived_at = now(),
                expires_at = now() + Second(30),   # MQTT data expires fast
            )
            push_percept!(buf, p)
            
        catch e
            @warn "MQTT sensor error, retrying in 2s" error=e
            sleep(2)
        end
    end
end

end # module MQTTSensor