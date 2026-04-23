#!/usr/bin/env julia
# harness/continuous_run.jl - Continuous perception pipeline with interrupt handling
#
# This file implements the push-based perception architecture where:
# 1. Sensor tasks run independently and push percepts into a shared ring buffer
# 2. The cognitive cycle samples from the buffer (not waiting for perception)
# 3. High-salience events trigger immediate interrupt cycles

using JSON
using Dates
using Statistics

# Include core modules
include("../kernel/Kernel.jl")
include("../persistence/Persistence.jl")
include("../memory/GoalLedger.jl")
include("../cognition/Integrator.jl")
include("../perception/PerceptionStream.jl")
include("../perception/Sensors.jl")

using .Kernel
using .Persistence
using .GoalLedger
using .Integrator
using .PerceptionStream

# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    ItherisConfig - Configuration for continuous perception pipeline
"""
mutable struct ItherisConfig
    # Perception buffer
    sensory_buffer_capacity::Int
    
    # Cognitive cycle
    target_cycle_hz::Float64
    
    # MQTT settings
    mqtt_broker::String
    mqtt_port::Int
    mqtt_topics::Vector{String}
    
    # Audio settings
    wake_word::String
    
    # Calendar settings (placeholder)
    calendar_client::Any
    
    # World model context (updated each cycle)
    world_ctx::Dict{Symbol,Any}
    
    function ItherisConfig(;
        sensory_buffer_capacity::Int=512,
        target_cycle_hz::Float64=0.5,
        mqtt_broker::String="localhost",
        mqtt_port::Int=1883,
        mqtt_topics::Vector{String}=["home/#", "sensors/#"],
        wake_word::String="hey-itheris",
        calendar_client::Any=nothing
    )
        new(
            sensory_buffer_capacity,
            target_cycle_hz,
            mqtt_broker,
            mqtt_port,
            mqtt_topics,
            wake_word,
            calendar_client,
            Dict{Symbol,Any}(:active_goal_tags => Symbol[])
        )
    end
end

# ============================================================================
# MAIN CONTINUOUS LOOP
# ============================================================================

"""
    run_itheris!(config::ItherisConfig; verbose::Bool=true)

Run the continuous perception pipeline with sensor tasks and interrupt handling.
"""
function run_itheris!(config::ItherisConfig; verbose::Bool=true)
    verbose && println("=" ^ 60)
    verbose && println("🧠 ITHERIS - Continuous Perception Pipeline")
    verbose && println("=" ^ 60)
    verbose && println("Timestamp: $(now())")
    verbose && println("Target cycle: $(config.target_cycle_hz) Hz")
    verbose && println("Buffer capacity: $(config.sensory_buffer_capacity)")
    verbose && println("=" ^ 60)
    
    # Create the shared sensory ring buffer
    sensory_buffer = SensoryRingBuffer(config.sensory_buffer_capacity)
    
    # Initialize world model context
    world_ctx = config.world_ctx
    
    verbose && println("\n[Perception] Starting sensor tasks...")
    
    # Start all sensor tasks
    MQTTSensor.start_mqtt_sensor!(
        sensory_buffer,
        config.mqtt_broker,
        config.mqtt_port,
        config.mqtt_topics,
        world_ctx
    )
    verbose && println("[Perception] ✓ MQTT sensor started")
    
    AudioSensor.start_audio_sensor!(
        sensory_buffer,
        config.wake_word,
        world_ctx
    )
    verbose && println("[Perception] ✓ Audio sensor started")
    
    SystemSensor.start_system_sensor!(sensory_buffer, world_ctx)
    verbose && println("[Perception] ✓ System sensor started")
    
    # Calendar sensor (if client available)
    if config.calendar_client !== nothing
        CalendarSensor.start_calendar_sensor!(
            sensory_buffer,
            config.calendar_client,
            world_ctx
        )
        verbose && println("[Perception] ✓ Calendar sensor started")
    end
    
    verbose && println("\n[Perception] All sensors online. Starting cognitive loop.")
    verbose && println("=" ^ 60)
    
    # Monitoring task — log buffer stats every 60s
    monitor_task = Threads.@spawn begin
        while true
            sleep(60)
            @info "Perception buffer" \
                  pending=length(sensory_buffer.channel.data) \
                  dropped=sensory_buffer.dropped[]
        end
    end
    
    # Main cognitive loop
    cycle_period = 1.0 / config.target_cycle_hz
    cycle_count = 0
    
    while true
        cycle_start = time()
        cycle_count += 1
        
        # === Run cognitive cycle using continuous perception ===
        # Drain the buffer and get attended percepts
        attended = attend!(sensory_buffer, world_ctx)
        
        if isempty(attended)
            # No percepts to process, sleep and continue
            elapsed = time() - cycle_start
            sleep_time = max(0.0, cycle_period - elapsed)
            sleep(sleep_time)
            continue
        end
        
        # Check for high-salience interrupts
        interrupts = get_interrupt_percepts(attended)
        
        if verbose && cycle_count % 10 == 0
            max_salience = maximum(p.salience for p in attended)
            sources = unique(p.source for p in attended)
            @info "Cycle $cycle_count" percepts=length(attended) max_salience=max_salience sources=sources
        end
        
        # Process the attended percepts (integration with Kernel would go here)
        # In a full implementation, this would call:
        # - update_world_model!(ctx, attended)
        # - generate_goals!(ctx)
        # - infer_actions!(ctx, goals)
        # - kernel_approval!(ctx, actions)
        # - execute!(ctx, decision)
        # - reflect!(ctx, result, attended)
        # - learn!(ctx, result)
        
        # Handle interrupt cycles - high salience events trigger immediate processing
        if !isempty(interrupts)
            @info "High-salience interrupt detected" n=length(interrupts)
            # In full implementation: run extra cycle immediately with interrupt percepts
        end
        
        # Sleep for remainder of cycle period (non-blocking)
        elapsed = time() - cycle_start
        sleep_time = max(0.0, cycle_period - elapsed)
        sleep(sleep_time)
    end
end

# ============================================================================
# CLI Entry Point
# ============================================================================

function main()
    # Parse command-line args
    cycles = 20
    buffer_size = 512
    cycle_hz = 0.5
    mqtt_broker = "localhost"
    mqtt_port = 1883
    
    for i in 1:length(ARGS)
        if ARGS[i] == "--cycles" && i < length(ARGS)
            cycles = parse(Int, ARGS[i+1])
        elseif ARGS[i] == "--buffer" && i < length(ARGS)
            buffer_size = parse(Int, ARGS[i+1])
        elseif ARGS[i] == "--hz" && i < length(ARGS)
            cycle_hz = parse(Float64, ARGS[i+1])
        elseif ARGS[i] == "--mqtt-broker" && i < length(ARGS)
            mqtt_broker = ARGS[i+1]
        elseif ARGS[i] == "--mqtt-port" && i < length(ARGS)
            mqtt_port = parse(Int, ARGS[i+1])
        end
    end
    
    # Create configuration
    config = ItherisConfig(
        sensory_buffer_capacity=buffer_size,
        target_cycle_hz=cycle_hz,
        mqtt_broker=mqtt_broker,
        mqtt_port=mqtt_port
    )
    
    # Initialize persistence
    init_persistence()
    
    # Run continuous pipeline
    run_itheris!(config)
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end

export run_itheris!, ItherisConfig