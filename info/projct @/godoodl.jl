using Random, JSON, Dates, Statistics, LinearAlgebra, Serialization

# ======================================================================================
# 1. CONFIGURATION & PERSISTENCE
# ======================================================================================
const CONFIG = Dict{String, Any}(
    "WORLD_SIZE" => 80, 
    "MAX_AGE" => 150, 
    "initial_population_size" => 60, 
    "pop_cap" => 200, 
    "mutation_rate" => 0.05, 
    "mutation_scale" => 0.05, 
    "repro_threshold" => 25, 
    "learning_rate" => 0.005,        # Plasticity speed
    "save_interval" => 1000, 
    "input_file" => "brain_input.json", 
    "state_file" => "itheris_core.jls"
)

@enum SpeciesType Seed Wolf Microglia
@enum SeasonType GREEN ARID STORM
@enum StructureType NONE SENSORY_HUB ENERGY_CORE NEURAL_PATH

mutable struct Monument
    type::StructureType
    owner_tag::Float64
    integrity::Float64
    activity::Float64
end

mutable struct Agent
    id::Int
    species::SpeciesType
    pos::Int
    energy::Int
    age::Int
    memory::Vector{Float64}
    brain::Matrix{Float32}
    genome::Vector{Float32}
    culture_tag::Float64
    prediction::Vector{Float64}
end

mutable struct Environment
    food::Vector{Int}
    season::SeasonType
    season_timer::Int
    tick::Int
    structures::Dict{Int, Monument}
    global_workspace::Float64
    external_signal::Float64
    external_data_stream::Float64
    global_library::Float64
end

# --- SYSTEM UTILITIES ---
function fibonacci(n::Int)
    n <= 0 && return 0
    n == 1 && return 1
    a, b = 0, 1
    for _ in 2:n; a, b = b, a + b; end
    return b
end

function save_state(env, pop)
    serialize(CONFIG["state_file"], (env, pop))
    println("\n[SYSTEM] Persistence Checkpoint: Tick $(env.tick)")
end

function poll_external_input!(env::Environment)
    if isfile(CONFIG["input_file"])
        try
            data = JSON.parsefile(CONFIG["input_file"])
            if haskey(data, "signal"); env.external_data_stream = Float64(data["signal"]); end
        catch; end
    end
end

# ======================================================================================
# 2. NEURAL ENGINE (Plasticity + Sanitization)
# ======================================================================================
activ(x) = tanh(x)

function sanitize_agent!(agent::Agent)
    agent.brain .= map(x -> isfinite(x) ? clamp(x, -5.0f0, 5.0f0) : 0.0f0, agent.brain)
end

function apply_plasticity!(agent::Agent, inputs::Vector{Float32}, outputs::Vector{Float32}, reward::Float32)
    if abs(reward) > 0.05
        update = Float32(CONFIG["learning_rate"]) * reward .* (outputs * inputs')
        agent.brain .+= update
        sanitize_agent!(agent)
    end
end

function neural_step!(agent::Agent, env::Environment)
    try
        # 10 Sensory Inputs
        inputs = Float32[
            env.food[agent.pos] / 15.0, 
            agent.energy / 100.0, 
            haskey(env.structures, agent.pos) ? 1.0 : 0.0, 
            env.global_workspace, 
            env.external_signal, 
            env.external_data_stream, 
            agent.memory[1], 
            agent.memory[2], 
            agent.pos / CONFIG["WORLD_SIZE"], 
            1.0f0 # Bias
        ]

        outputs = activ.(agent.brain * inputs)
        agent.memory[1] = outputs[9]
        agent.memory[2] = outputs[10]
        return inputs, outputs
    catch
        sanitize_agent!(agent)
        return zeros(Float32, 10), zeros(Float32, 10)
    end
end

# ======================================================================================
# 3. WORLD DYNAMICS
# ======================================================================================
function update_env!(env::Environment)
    env.tick += 1
    env.external_signal = sin(env.tick / 50.0)

    # Season Cycles
    env.season_timer += 1
    if env.season_timer > 300
        env.season_timer = 0
        env.season = SeasonType(mod(Int(env.season) + 1, 3))
    end

    # Natural Growth
    growth_chance = env.season == GREEN ? 0.03 : 0.01
    for i in 1:length(env.food)
        if rand() < growth_chance; env.food[i] = min(env.food[i] + 1, 15); end
    end

    # Structure Decay & Effects
    for (pos, m) in env.structures
        m.integrity -= 0.02
        if m.type == ENERGY_CORE; env.food[pos] = min(env.food[pos] + 2, 15); end
        if m.integrity <= 0; delete!(env.structures, pos); end
    end
end

# ======================================================================================
# 4. MAIN LOOP
# ======================================================================================
function run_simulation()
    # Persistence Check
    if isfile(CONFIG["state_file"])
        env, population = deserialize(CONFIG["state_file"])
        println("Itheris Core Online. Session Resumed.")
    else
        env = Environment(fill(10, 80), GREEN, 0, 0, Dict{Int, Monument}(), 0.0, 0.0, 0.0, 0.0)
        population = [Agent(i, Seed, rand(1:80), 100, 0, [0.0, 0.0], rand(Float32, 10, 10) .- 0.5f0, rand(Float32, 10), rand(), [0.0, 0.0]) for i in 1:CONFIG["initial_population_size"]]
        println("Genesis Complete.")
    end

    while env.tick < 1000000
        poll_external_input!(env)
        babies = Agent[]
        ws_sum, ws_count = 0.0, 0
        network_nodes = [pos for (pos, m) in env.structures if m.type == NEURAL_PATH]

        for agent in population
            prev_energy = agent.energy
            inputs, out = neural_step!(agent, env)

            # 1. MOVE & TELEPORT
            if haskey(env.structures, agent.pos) && env.structures[agent.pos].type == NEURAL_PATH && out[6] > 0.4
                if !isempty(network_nodes)
                    agent.pos = rand(network_nodes)
                    agent.energy -= 2
                end
            elseif abs(out[1]) > 0.3
                agent.pos = mod1(agent.pos + (out[1] > 0 ? 1 : -1), CONFIG["WORLD_SIZE"])
                agent.energy -= 1
            end

            # 2. EAT & HUNT
            if out[2] > 0.2
                if agent.species == Wolf
                    prey = findfirst(a -> a.pos == agent.pos && a.species == Seed, population)
                    if prey !== nothing; agent.energy += 40; population[prey].energy = -100; end
                elseif env.food[agent.pos] > 0
                    env.food[agent.pos] -= 1; agent.energy += 12
                end
            end

            # 3. BROADCAST (Neural Workspace)
            if haskey(env.structures, agent.pos) && env.structures[agent.pos].type == NEURAL_PATH && out[7] > 0.5
                ws_sum += out[8]
                ws_count += 1
            end

            # 4. BUILD
            if out[4] > 0.7 && agent.energy > 35
                stype = out[5] > 0.0 ? NEURAL_PATH : ENERGY_CORE
                env.structures[agent.pos] = Monument(stype, agent.culture_tag, 50.0, 1.0)
                agent.energy -= 25
                env.global_library += 0.01
            end

            # 5. REPRODUCE (With Fibonacci Cost)
            if out[3] > 0.6 && agent.energy > CONFIG["repro_threshold"] && length(population) < CONFIG["pop_cap"]
                cost = fibonacci(div(agent.age, 10) + 1) * 2
                if agent.energy > cost + 10
                    child_brain = copy(agent.brain)
                    if rand() < CONFIG["mutation_rate"]; child_brain .+= (rand(Float32, 10, 10) .- 0.5f0) .* CONFIG["mutation_scale"]; end
                    push!(babies, Agent(rand(Int), agent.species, agent.pos, 30, 0, [0.0, 0.0], child_brain, copy(agent.genome), agent.culture_tag, [0.0, 0.0]))
                    agent.energy -= cost
                end
            end

            # 6. PLASTICITY (In-life Learning)
            reward = Float32((agent.energy - prev_energy) / 20.0)
            apply_plasticity!(agent, inputs, out, reward)

            # METABOLISM
            brain_cost = floor(Int, sum(abs.(agent.brain)) * 0.02)
            agent.energy -= (1 + brain_cost)
            agent.age += 1
        end

        # Collective Thought Update
        env.global_workspace = ws_count > 0 ? ws_sum / ws_count : env.global_workspace * 0.9

        append!(population, babies)
        filter!(a -> a.energy > 0 && a.age < CONFIG["MAX_AGE"], population)
 # ... existing code ...
        append!(population, babies)
        filter!(a -> a.energy > 0 && a.age < CONFIG["MAX_AGE"], population)

        # === ADD THIS CODE BLOCK ===
        if isempty(population)
            println("\n[SYSTEM] ⚠️ EXTINCTION EVENT DETECTED at Tick $(env.tick)")
            println("[SYSTEM] Initiating Emergency Reseeding...")
            # Respawn 10 new agents to restart the cycle
            for i in 1:10
                new_agent = Agent(rand(Int), Seed, rand(1:CONFIG["WORLD_SIZE"]), 100, 0, [0.0, 0.0], rand(Float32, 10, 10) .- 0.5f0, rand(Float32, 10), rand(), [0.0, 0.0])
                push!(population, new_agent)
            end
            # Regrow some food so they don't starve immediately
            env.food .= 10
        end
        # ===========================

        update_env!(env)
        # ... rest of loop ...

        update_env!(env)

        if env.tick % 100 == 0
            println("Tick: $(env.tick) | Pop: $(length(population)) | itheris: $(round(env.external_data_stream, digits=2)) | Workspace: $(round(env.global_workspace, digits=2))")
        end
        if env.tick % CONFIG["save_interval"] == 0; save_state(env, population); end
        sleep(0.001) 
    end
end

run_simulation()
       