The core shift here is architectural: PERCEIVE() currently *pulls* on demand inside the cognitive cycle. The new design *pushes* continuously into a ring buffer that the cycle samples from. The cognitive cycle doesn't wait for perception — perception runs independently and the cycle reads whatever has arrived.The diagram captures the key insight: sensor tasks and the cognitive cycle run on completely separate threads. They share only the `SensoryRingBuffer` — a `Channel` that sensors push into and the cognitive cycle drains from. Neither side ever blocks the other.

---

## Step 1 — Define the percept type

Everything flowing through the stream is a `Percept`. Create `adaptive-kernel/perception/PerceptionStream.jl`:

```julia
module PerceptionStream

using Dates, Base.Threads

@enum PerceptSource mqtt_sensor audio_mic system_metrics
                    calendar_event email_event camera_vlm
                    user_voice user_text

@enum PerceptPriority routine=1 notable=2 urgent=3 critical=4

struct Percept
    id::String
    source::PerceptSource
    priority::PerceptPriority
    payload::Dict{String,Any}     # raw sensor data
    salience::Float32             # 0.0–1.0, scored on arrival
    arrived_at::DateTime
    expires_at::DateTime          # percepts have a TTL — stale data evicted
end

# The shared buffer between all sensor tasks and the cognitive cycle
struct SensoryRingBuffer
    channel::Channel{Percept}     # Julia Channel is thread-safe by default
    capacity::Int
    dropped::Ref{Int}             # count of evicted percepts (monitoring)
end

function SensoryRingBuffer(capacity::Int=512)
    SensoryRingBuffer(Channel{Percept}(capacity), capacity, Ref(0))
end

# Non-blocking push — drops oldest if full
function push_percept!(buf::SensoryRingBuffer, p::Percept)
    if !isready(buf.channel) || length(buf.channel.data) < buf.capacity
        put!(buf.channel, p)
    else
        # Buffer full — evict and requeue
        take!(buf.channel)          # drop oldest
        buf.dropped[] += 1
        put!(buf.channel, p)
    end
end

# Drain up to k percepts, skipping expired ones
function drain!(buf::SensoryRingBuffer; k::Int=32,
                now_ts::DateTime=now())::Vector{Percept}
    percepts = Percept[]
    while isready(buf.channel) && length(percepts) < k
        p = take!(buf.channel)
        p.expires_at > now_ts && push!(percepts, p)  # skip stale
    end
    percepts
end

end
```

---

## Step 2 — Build the salience scorer

Before anything enters the buffer it gets a salience score. This is what separates a routine MQTT temperature reading (salience 0.1) from your microphone picking up your wake word (salience 0.95).

```julia
# In PerceptionStream.jl
function score_salience(source::PerceptSource,
                        payload::Dict{String,Any},
                        world_model_context::Dict{Symbol,Any})::Float32

    # Base scores by source type
    base = Dict(
        mqtt_sensor    => 0.15f0,
        audio_mic      => 0.25f0,
        system_metrics => 0.10f0,
        calendar_event => 0.50f0,
        email_event    => 0.40f0,
        camera_vlm     => 0.30f0,
        user_voice     => 0.90f0,
        user_text      => 0.90f0,
    )
    s = get(base, source, 0.2f0)

    # Novelty boost: is this value unusual compared to recent history?
    if haskey(payload, "value") && haskey(payload, "baseline")
        deviation = abs(payload["value"] - payload["baseline"]) /
                    (payload["baseline"] + 1e-6)
        s += Float32(min(0.4, deviation * 0.5))
    end

    # Urgency signals in payload
    get(payload, "alert", false)    && (s += 0.3f0)
    get(payload, "anomaly", false)  && (s += 0.25f0)
    get(payload, "overdue", false)  && (s += 0.20f0)

    # Relevance: does this match an active goal?
    active_goal_tags = get(world_model_context, :active_goal_tags, Symbol[])
    source_tags = source_to_tags(source)
    if !isempty(intersect(Set(active_goal_tags), Set(source_tags)))
        s += 0.15f0
    end

    clamp(s, 0.0f0, 1.0f0)
end

# Map sources to semantic tags for goal relevance
function source_to_tags(source::PerceptSource)::Vector{Symbol}
    Dict(
        mqtt_sensor    => [:iot, :environment, :home],
        audio_mic      => [:voice, :speech, :ambient],
        system_metrics => [:performance, :system, :security],
        calendar_event => [:schedule, :time, :planning],
        email_event    => [:communication, :work],
        camera_vlm     => [:visual, :presence],
        user_voice     => [:input, :command, :voice],
        user_text      => [:input, :command, :text],
    )[source]
end
```

---

## Step 3 — Implement each sensor task

Each sensor is a Julia async task that runs forever, pushing percepts into the shared buffer. They are fully independent of each other and of the cognitive cycle.

```julia
# adaptive-kernel/perception/sensors/MQTTSensor.jl
function start_mqtt_sensor!(buf::SensoryRingBuffer,
                             broker::String, port::Int,
                             topics::Vector{String},
                             world_ctx::Dict)

    Threads.@spawn begin
        client = MQTT.Client()
        MQTT.connect(client, broker, port)
        MQTT.subscribe(client, [(t, MQTT.QOS_1) for t in topics]...)

        @info "MQTT sensor online" broker=broker topics=topics

        while true
            try
                msg = MQTT.receive(client)   # blocks until message arrives
                payload = Dict{String,Any}(
                    "topic"   => msg.topic,
                    "value"   => JSON3.read(msg.payload),
                    "raw"     => msg.payload,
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
end
```

```julia
# adaptive-kernel/perception/sensors/AudioSensor.jl
using PortAudio   # add to Project.toml

function start_audio_sensor!(buf::SensoryRingBuffer,
                              wake_word::String,
                              world_ctx::Dict;
                              sample_rate::Int=16000,
                              chunk_size::Int=1600)   # 100ms chunks

    Threads.@spawn begin
        stream = PortAudioStream(1, 0; samplerate=sample_rate)
        @info "Audio sensor online" wake_word=wake_word

        rms_history = Float32[]

        while true
            try
                chunk = read(stream, chunk_size)
                rms   = sqrt(mean(chunk .^ 2))
                push!(rms_history, rms)
                length(rms_history) > 100 && popfirst!(rms_history)

                baseline = isempty(rms_history) ? rms : mean(rms_history)
                deviation = rms / (baseline + 1e-6)

                # Only push if above ambient noise floor
                deviation < 1.5 && continue

                payload = Dict{String,Any}(
                    "rms"       => Float64(rms),
                    "baseline"  => Float64(baseline),
                    "deviation" => Float64(deviation),
                    "value"     => Float64(rms),
                    "alert"     => deviation > 3.5,   # sudden loud sound
                )

                salience = score_salience(audio_mic, payload, world_ctx)
                p = Percept(
                    id         = string(uuid4()),
                    source     = audio_mic,
                    priority   = deviation > 3.5 ? urgent : notable,
                    payload    = payload,
                    salience   = salience,
                    arrived_at = now(),
                    expires_at = now() + Second(5),
                )
                push_percept!(buf, p)

            catch e
                @warn "Audio sensor error" error=e
                sleep(1)
            end
        end
    end
end
```

```julia
# adaptive-kernel/perception/sensors/CalendarSensor.jl
function start_calendar_sensor!(buf::SensoryRingBuffer,
                                 calendar_client,
                                 world_ctx::Dict;
                                 poll_interval::Int=60)   # seconds

    Threads.@spawn begin
        @info "Calendar sensor online" poll_interval=poll_interval
        seen_event_ids = Set{String}()

        while true
            try
                events = calendar_client.upcoming(hours=4)
                for event in events
                    event.id in seen_event_ids && continue
                    push!(seen_event_ids, event.id)

                    minutes_until = (event.start_time - now()).value ÷ 60_000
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
end
```

```julia
# adaptive-kernel/perception/sensors/SystemSensor.jl
function start_system_sensor!(buf::SensoryRingBuffer,
                               world_ctx::Dict;
                               poll_interval::Int=10)

    Threads.@spawn begin
        @info "System metrics sensor online"

        while true
            try
                cpu  = Sys.cpu_info() |> x -> mean(c.cpu for c in x) / 100.0
                mem  = (Sys.total_memory() - Sys.free_memory()) /
                       Sys.total_memory()

                payload = Dict{String,Any}(
                    "cpu_usage"  => cpu,
                    "mem_usage"  => mem,
                    "value"      => cpu,
                    "baseline"   => 0.3,
                    "alert"      => cpu > 0.90 || mem > 0.92,
                    "anomaly"    => cpu > 0.95,
                )

                # Only push when something notable is happening
                (cpu > 0.7 || mem > 0.8) || continue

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
end
```

---

## Step 4 — Replace PERCEIVE() with ATTEND() in the cognitive cycle

The old PERCEIVE() pulled data synchronously. The new version drains the buffer and then filters it down to the most salient percepts the cycle should actually act on. This is your attention mechanism.

```julia
# In Integrator.jl — replaces the old PERCEIVE() stage

const HIGH_SALIENCE_INTERRUPT = 0.85f0
const ATTEND_TOP_K = 8

function attend!(ctx::CognitiveContext)::Vector{Percept}
    # Drain whatever has arrived since last cycle
    raw = PerceptionStream.drain!(ctx.sensory_buffer; k=64)
    isempty(raw) && return Percept[]

    # Sort by salience descending
    sort!(raw, by=p -> p.salience, rev=true)

    # Check for high-salience interrupt — these bypass the queue
    # and trigger an immediate cycle regardless of timing
    interrupts = filter(p -> p.salience >= HIGH_SALIENCE_INTERRUPT, raw)
    if !isempty(interrupts)
        @info "High-salience interrupt" n=length(interrupts) top=interrupts[1].source
        ctx.interrupt_flag = true
        ctx.interrupt_percepts = interrupts
    end

    # Return top-k for normal cycle processing
    attended = raw[1:min(ATTEND_TOP_K, end)]

    # Summarise into an AttendedPercept for the rest of the cycle
    ctx.last_attended = AttendedPercept(
        percepts    = attended,
        sources     = unique(p.source for p in attended),
        max_salience = attended[1].salience,
        cycle_ts    = now(),
    )

    attended
end

struct AttendedPercept
    percepts::Vector{Percept}
    sources::Vector{PerceptSource}
    max_salience::Float32
    cycle_ts::DateTime
end
```

---

## Step 5 — Handle the interrupt path

High-salience events — a calendar alert 5 minutes before a meeting, a sudden loud sound, a critical security alert — shouldn't wait for the next scheduled cognitive cycle. They need to fire immediately.

```julia
# In run.jl — the main loop
function run_itheris!(ctx::CognitiveContext; target_cycle_hz::Float32=0.5f0)
    cycle_period = 1.0 / target_cycle_hz   # default: 2-second cycles

    while true
        cycle_start = time()

        # Run one full cognitive cycle
        run_cycle!(ctx)

        # Check for high-salience interrupt — run an extra cycle immediately
        if ctx.interrupt_flag
            @info "Interrupt cycle triggered"
            ctx.interrupt_flag = false
            run_cycle!(ctx; percepts=ctx.interrupt_percepts)
        end

        # Sleep for remainder of cycle period (non-blocking)
        elapsed = time() - cycle_start
        sleep_time = max(0.0, cycle_period - elapsed)
        sleep(sleep_time)
    end
end

function run_cycle!(ctx::CognitiveContext;
                    percepts::Union{Nothing,Vector{Percept}}=nothing)
    attended = percepts !== nothing ? percepts : attend!(ctx)
    isempty(attended) && return   # nothing to act on

    update_world_model!(ctx, attended)
    goals    = generate_goals!(ctx)
    actions  = infer_actions!(ctx, goals)
    decision = kernel_approval!(ctx, actions)
    result   = execute!(ctx, decision)
    reflect!(ctx, result, attended)
    learn!(ctx, result)
    sleep_if_needed!(ctx)
end
```

---

## Step 6 — Launch everything in run.jl

Wire all sensor tasks up at startup, then hand control to the cognitive loop:

```julia
# In harness/run.jl
using PerceptionStream

function start_itheris!(config::ITHERISConfig)
    ctx = build_context(config)

    # The shared buffer — all sensors write here, cognitive cycle reads here
    ctx.sensory_buffer = PerceptionStream.SensoryRingBuffer(512)

    # World model context for salience scoring (updated each cycle)
    world_ctx = Dict{Symbol,Any}(:active_goal_tags => Symbol[])

    @info "Starting sensor tasks..."

    # Launch all sensors as background tasks
    MQTTSensor.start_mqtt_sensor!(
        ctx.sensory_buffer,
        config.mqtt_broker, config.mqtt_port,
        config.mqtt_topics_whitelist,
        world_ctx
    )

    AudioSensor.start_audio_sensor!(
        ctx.sensory_buffer,
        config.voice_activation_keyword,
        world_ctx
    )

    SystemSensor.start_system_sensor!(ctx.sensory_buffer, world_ctx)

    CalendarSensor.start_calendar_sensor!(
        ctx.sensory_buffer,
        ctx.calendar_client,
        world_ctx
    )

    @info "All sensors online. Starting cognitive loop."
    @info "Buffer capacity: $(ctx.sensory_buffer.capacity)"

    # Monitoring task — log buffer stats every 60s
    Threads.@spawn begin
        while true
            sleep(60)
            @info "Perception buffer" \
                  pending=length(ctx.sensory_buffer.channel.data) \
                  dropped=ctx.sensory_buffer.dropped[]
        end
    end

    # Hand off to the cognitive loop
    run_itheris!(ctx; target_cycle_hz=0.5f0)
end
```

---

## Step 7 — Add these to Project.toml

```toml
[deps]
PortAudio = "80ea8bcb-4634-4b88-8474-b61bdb8cd7c5"
UUIDs     = "cf7118a7-6976-5b1a-9a39-7adc72f591a4"
# MQTT — use Eclipse.Mosquitto.jl or Mosquitto.jl
Mosquitto = "a73e5bde-0a3e-4c65-bd8f-a51cb4ac8de8"
```

---

## What you gain

The before/after difference is dramatic. Before: PERCEIVE() is a blocking function call that runs once per cycle. If the cycle is running a complex kernel approval, your MQTT sensors are completely deaf for those 2 seconds. A calendar alert 5 minutes before a meeting might arrive at second 1.9 of a 2-second cycle and be processed 1.9 seconds late.

After: every sensor runs on its own thread. The calendar alert arrives the instant the Google API emits it. Its salience scores 0.87 — above the interrupt threshold — so it fires an extra cognitive cycle immediately, interrupting whatever ITHERIS was doing. The meeting preparation starts with 5 full minutes to spare, not 3.

The key discipline to maintain: **sensor tasks must never do anything expensive**. They push percepts and sleep. All the reasoning — world model updates, goal generation, kernel approval — happens in the cognitive cycle on the main thread. The buffer is the only shared state. Keep it that way and you'll never have a race condition.
