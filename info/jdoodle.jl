# ============================================================
# ITHERIS SOVEREIGN v4.1 — STABLE ASYNC JARVIS ARCHITECTURE
# ============================================================

using Pkg
# First, let's make sure all required packages are installed
for pkg in ["Random", "Dates", "UUIDs", "Logging", "Serialization", "JSON", "ZMQ"]
    if !haskey(Pkg.dependencies(), Symbol(pkg))
        Pkg.add(pkg)
    end
end

using Random, Dates, UUIDs, Logging, Serialization, JSON, ZMQ

# =============================================================
# GLOBAL CONFIG
# =============================================================

const MESH_ADDR = "tcp://127.0.0.1:5555"  # Fixed: removed extra spaces
const MEMORY_FILE = "itheris_memory.bin"

const CONFIDENCE_THRESHOLD = 0.85
const MAX_ACTION_RISK = 0.7
const SITUATION_BUFFER_SIZE = 10

# =============================================================
# WORLD STATE
# =============================================================

mutable struct WorldState
    recent_events::Vector{Dict}  # Fixed: :: instead of ::
end

WorldState() = WorldState(Dict[])

function add_event!(ws::WorldState, event::Dict)  # Fixed: :: instead of ::
    push!(ws.recent_events, event)
    if length(ws.recent_events) > SITUATION_BUFFER_SIZE
        # Fixed: more efficient slicing
        start_idx = length(ws.recent_events) - SITUATION_BUFFER_SIZE + 1
        ws.recent_events = ws.recent_events[start_idx:end]
    end
end

# =============================================================
# GOALS
# =============================================================

mutable struct Goal
    id::String                    # Fixed: :: instead of ::
    description::String           # Fixed: :: instead of ::
    priority::Float32             # Fixed: :: instead of ::
    decay::Float32                # Fixed: :: instead of ::
    success_score::Float32        # Fixed: :: instead of ::
    created_at::DateTime          # Fixed: :: instead of ::
end

function goal_weight(g::Goal)     # Fixed: :: instead of ::
    age = max(1f0, Float32(Dates.value(now() - g.created_at) / 1000))
    g.priority * exp(-g.decay * age) * (1f0 + g.success_score)
end

# =============================================================
# MEMORY CORE
# =============================================================

mutable struct MemoryCore
    events::Vector{Dict}          # Fixed: :: instead of ::
    goals::Vector{Goal}           # Fixed: :: instead of ::
    world::WorldState             # Fixed: :: instead of ::
end

function MemoryCore()
    MemoryCore(Dict[], Goal[], WorldState())
end

function load_memory()
    isfile(MEMORY_FILE) || return MemoryCore()
    try
        open(MEMORY_FILE) do io
            deserialize(io)
        end
    catch
        MemoryCore()
    end
end

function save_memory(mem::MemoryCore)  # Fixed: :: instead of ::
    open(MEMORY_FILE, "w") do io
        serialize(io, mem)
    end
end

const MEMORY = load_memory()

# =============================================================
# MESSAGE FORMAT
# =============================================================

packet(sender, target, type, payload) = Dict(
    "id" => string(uuid4()), 
    "time" => string(now()), 
    "sender" => sender, 
    "target" => target, 
    "type" => type, 
    "payload" => payload
)

# =============================================================
# BACKBONE (ROUTER)
# =============================================================

function run_backbone()
    ctx = Context()
    router = Socket(ctx, ROUTER)
    bind(router, MESH_ADDR)

    @info "[BACKBONE] Online"

    try
        while true
            msg = recv_multipart(router)
            data = JSON.parse(String(msg[end]))

            type = data["type"]

            if type == "MEMORY"
                push!(MEMORY.events, data["payload"])
                save_memory(MEMORY)
                continue
            end

            if type == "WORLD"
                add_event!(MEMORY.world, data["payload"])
                save_memory(MEMORY)
                continue
            end

            if type == "REINFORCE"
                for g in MEMORY.goals
                    if g.description == data["payload"]["goal"]
                        g.success_score += data["payload"]["reward"]
                        break  # Optimization: exit loop once found
                    end
                end
                save_memory(MEMORY)
                continue
            end

            # ROUTE MESSAGE
            send_multipart(router, [
                Vector{UInt8}(data["target"]), 
                UInt8[], 
                JSON.json(data)
            ])
        end
    finally
        close(router)
        close(ctx)
    end
end

# =============================================================
# SCOUT — PERCEPTION
# =============================================================

function run_scout()
    ctx = Context()
    sock = Socket(ctx, DEALER)
    set_identity(sock, "SCOUT")
    connect(sock, MESH_ADDR)

    @info "[SCOUT] Active"

    try
        while true
            sleep(0.4)
            rand() < 0.1 || continue

            signal = Dict("severity" => rand())
            send(sock, JSON.json(packet("SCOUT", "STRATEGIST", "SENSE", signal)))
            send(sock, JSON.json(packet("SCOUT", "BACKBONE", "WORLD", signal)))
        end
    finally
        close(sock)
        close(ctx)
    end
end

# =============================================================
# STRATEGIST — THINKING
# =============================================================

function decide(payload, goal::Goal, ws::WorldState)  # Fixed: :: instead of ::
    sev = payload["severity"]
    density = count(e -> get(e, "severity", 0) > 0.5, ws.recent_events) / max(1, length(ws.recent_events))

    risk = sev * (1 + density) / 2
    confidence = clamp(sev * 0.6 + goal_weight(goal) * 0.3, 0, 1)

    action = sev > 0.6 ? "BLOCK" : "MONITOR"

    Dict(
        "action" => action, 
        "risk" => risk, 
        "confidence" => confidence, 
        "goal" => goal.description
    )
end

function run_strategist()
    ctx = Context()
    sock = Socket(ctx, DEALER)
    set_identity(sock, "STRATEGIST")
    connect(sock, MESH_ADDR)

    @info "[STRATEGIST] Online"

    try
        while true
            msg = JSON.parse(String(recv(sock)))

            isempty(MEMORY.goals) && continue
            goal_idx = argmax(goal_weight.(MEMORY.goals))
            goal = MEMORY.goals[goal_idx]

            decision = decide(msg["payload"], goal, MEMORY.world)
            target = decision["confidence"] > CONFIDENCE_THRESHOLD ? "EXECUTOR" : "GOVERNOR"

            send(sock, JSON.json(packet("STRATEGIST", target, "DECISION", decision)))
            send(sock, JSON.json(packet("STRATEGIST", "BACKBONE", "MEMORY", decision)))
        end
    finally
        close(sock)
        close(ctx)
    end
end

# =============================================================
# GOVERNOR — HUMAN CHECK
# =============================================================

function run_governor()
    ctx = Context()
    sock = Socket(ctx, DEALER)
    set_identity(sock, "GOVERNOR")
    connect(sock, MESH_ADDR)

    try
        while true
            msg = JSON.parse(String(recv(sock)))
            d = msg["payload"]

            println("\n⚠ APPROVAL REQUIRED → ", d)
            print("Approve? (y/n): ")
            input = readline()
            if input == "y"
                send(sock, JSON.json(packet("GOVERNOR", "EXECUTOR", "APPROVED", d)))
            end
        end
    finally
        close(sock)
        close(ctx)
    end
end

# =============================================================
# EXECUTOR — ACTION + LEARNING
# =============================================================

function run_executor()
    ctx = Context()
    sock = Socket(ctx, DEALER)
    set_identity(sock, "EXECUTOR")
    connect(sock, MESH_ADDR)

    try
        while true
            msg = JSON.parse(String(recv(sock)))
            d = msg["payload"]

            success = rand() > 0.1
            reward = success ? 0.1f0 : -0.05f0

            send(sock, JSON.json(packet("EXECUTOR", "BACKBONE", "REINFORCE", 
                Dict("goal" => d["goal"], "reward" => reward)
            )))
        end
    finally
        close(sock)
        close(ctx)
    end
end

# =============================================================
# BOOT
# =============================================================

function launch()
    @info "=== ITHERIS SOVEREIGN STABLE ONLINE ==="

    push!(MEMORY.goals, Goal(
        string(uuid4()), 
        "Preserve system integrity", 
        1f0, 1e-6f0, 0f0, now()
    ))

    @async run_backbone()
    sleep(0.2)
    @async run_scout()
    @async run_strategist()
    @async run_executor()
    @async run_governor()

    wait(Condition()) # keep alive
end

# Only launch if this file is run directly
if abspath(PROGRAM_FILE) == @__FILE__
    launch()
end
