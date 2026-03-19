using JSON
using Dates
using SHA

# Import Kernel for sovereignty enforcement
include(joinpath("adaptive-kernel", "kernel", "Kernel.jl"))
using .Kernel

# Import ActionEmitter for secure unified dispatch
include(joinpath("adaptive-kernel", "cognition", "ActionEmitter.jl"))
using .ActionEmitter

# ItherisCore.jl - The "Brain" (Pure Thought)
# This module consolidates logic from the adaptive-kernel and handles Warden IPC.

# Standardized communication with the Nervous System (Rust)
# ---------------------------------------------------------

"""
    handle_system_event(raw_input)
Central dispatcher for events coming from the Rust Warden.
Format: ITH_EVENT|type|data
"""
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
    elseif type == "SHELL_RESULT"
        handle_shell_result(data)
    else
        println("🧠 Brain: Received event of type: $type")
    end
end

"""
    dispatch_to_hand(action_type, data)
Sends an action request to the Rust Warden.
Format: ITH_ACTION|type|data

SECURITY: Mandatory Kernel approval before dispatch.
"""
function dispatch_to_hand(action_type, data)
    # 1. Create action proposal
    proposal = ActionProposal(
        action_type,
        0.8f0, # Confidence
        0.1f0, # Cost
        0.7f0, # Reward
        0.3f0, # Risk
        "Brain automated dispatch: $data"
    )

    # 2. Request Kernel approval (Standalone approve call)
    try
        # Using the hardened checkpoint variant of approve
        # This will throw SovereigntyViolation if risk > threshold
        token = Kernel.approve(proposal)

        # 3. If approved, dispatch via the ActionEmitter (Unix socket)
        # This ensures we use the unified production path

        # Compute params_hash (SHA256 of data)
        params_hash = bytes2hex(sha256(data))

        # Map risk_score to risk_level string for Rust
        risk_level = if token.risk_score > 0.8f0
            "critical"
        elseif token.risk_score > 0.6f0
            "high"
        elseif token.risk_score > 0.3f0
            "medium"
        else
            "low"
        end

        token_data = Dict(
            "token_id" => bytes2hex(Vector{UInt8}(string(token.token_id))), # Should be hex for Rust deserialization if it expects String
            "capability_id" => token.capability_id,
            "params_hash" => params_hash,
            "cycle_number" => UInt64(token.cycle),
            "created_at" => UInt64(round(Int, datetime2unix(token.issued_at))),
            "expires_at" => UInt64(round(Int, datetime2unix(token.expires_at))),
            "hmac_hex" => bytes2hex(token.kernel_signature),
            "risk_level" => risk_level
        )

        ActionEmitter.emit(action_type, data; flow_token=token_data)

        # Also print to STDOUT for legacy logging (prefixed as LOG)
        println("ITH_EVENT|BRAIN_DISPATCH|Approved action $action_type sent via emitter")
    catch e
        if e isa SovereigntyViolation
            @error "🛑 [SOVEREIGNTY VETO] Action blocked by Kernel" action=action_type reason=e.message
        else
            @error "🧠 [BRAIN ERROR] Kernel approval failed" error=string(e)
        end
    end
end

# Lego Registry System
# --------------------

function load_legos(path="./legos/")
    legos = Dict{String, Any}()
    if !isdir(path)
        mkdir(path)
    end

    for file in readdir(path)
        if endswith(file, ".json")
            try
                lego_data = JSON.parsefile(joinpath(path, file))
                name = get(lego_data, "name", "unnamed_lego")
                legos[name] = lego_data
                println("🧩 Loaded Lego: $name")
            catch e
                @warn "Failed to load Lego from $file: $e"
            end
        end
    end
    return legos
end

const LEGO_REGISTRY = load_legos()

# Analysis Logic
# --------------

function analyze_lego_event(data)
    try
        payload = JSON.parse(data)
        brick_id = get(payload, "brick_id", "unknown")
        category = get(payload, "category", "system")

        println("🧠 Thinking about $brick_id in category $category...")

        # Consolidation point for logic from adaptive-kernel:
        # - Plant growth analysis (Agrotech)
        # - Vulnerability assessment (Cyber)
        # - Security alerts (Vision)

        if category == "vision"
            # Vision logic migrated here
        elseif category == "agrotech"
            # IoT/Sensor logic migrated here
        end
    catch e
        @warn "Brain failed to analyze event: $e"
    end
end

function handle_shell_result(data)
    try
        result = JSON.parse(data)
        cmd = get(result, "command", "unknown")
        status = get(result, "status", -1)
        println("🧠 Analyzed shell result for '$cmd' (Status: $status)")
        # Brain can now react to command results
    catch e
        @warn "Brain failed to parse shell result: $e"
    end
end

# Main Execution Loop
# -------------------

function main_loop()
    println("🧠 ITHERIS Cortex (Brain) Online.")
    while true
        line = readline()
        if isempty(line) && eof(stdin)
            break
        end

        if startswith(line, "ITH_EVENT|")
            handle_system_event(line)
        end
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main_loop()
end
