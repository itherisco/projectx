using JSON
using Dates

# ItherisCore.jl - The "Brain" (Pure Thought)

# Dynamic Registry for Lego Bricks
function load_legos(path="./legos/")
    legos = Dict{String, Any}()
    if !isdir(path)
        mkdir(path)
    end

    for file in readdir(path)
        if endswith(file, ".json")
            lego_data = JSON.parsefile(joinpath(path, file))
            legos[lego_data["name"]] = lego_data
            println("🧩 Loaded Lego: $(lego_data["name"])")
        end
    end
    return legos
end

const LEGO_REGISTRY = load_legos()

# The "Spinal Cord" - Main Receiver Loop
function handle_system_event(raw_input)
    parts = split(raw_input, "|")
    if length(parts) < 3
        return
    end

    type, data = parts[2], parts[3]

    if type == "SYSTEM" && data == "READY"
        println("🧠 Brain: System Ready. Initializing logic...")
    elseif type == "LEGO_EVENT"
        analyze_lego_event(data)
    else
        println("🧠 Brain: Received event of type: $type")
    end
end

function analyze_lego_event(data)
    payload = JSON.parse(data)
    brick_id = get(payload, "brick_id", "unknown")
    category = get(payload, "category", "system")

    println("🧠 Thinking about $brick_id in category $category...")

    # Logic based on event data
    if category == "vision"
        # Vision-specific logic (e.g., motion detection analysis)
    end
end

# Main Loop: Read from STDIN (The "Nervous System" pipe)
function main_loop()
    println("🧠 ITHERIS Cortex (Brain) Online.")
    while true
        line = readline()
        if isempty(line)
            break
        end

        if startswith(line, "ITH_EVENT|")
            handle_system_event(line)
        end
    end
end

# To interact with the Warden:
function dispatch_to_hand(action_type, data)
    println("ITH_ACTION|$action_type|$data")
end

if abspath(PROGRAM_FILE) == @__FILE__
    main_loop()
end
