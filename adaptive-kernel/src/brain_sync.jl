#!/usr/bin/env julia
# brain_sync.jl - Julia Brain to Rust Warden Communication via Unix Domain Socket
#
# This script demonstrates the "Sovereign" IPC mechanism between the Julia Brain
# (cognitive orchestrator) and the Rust Warden (kernel isolate) using Unix Domain Sockets.
# 
# Key Benefits:
#   - No network stack overhead - direct kernel memory transfer
#   - Security via Linux file permissions (chmod)
#   - Zero serialization overhead - raw bytes between memory buffers
#
# STAGE 4: Dream System - Persistence & Memory
#   - Goal Journal: Append-only JSONL log for goal persistence
#   - Pulse: State synchronization in format "STATE:GOAL_NAME:PROGRESS_PERCENT"

using Dates
include("../kernel/ipc/SocketConnector.jl")

# Include the Goal Journal module
push!(LOAD_PATH, joinpath(@__DIR__, "persistence"))
using GoalJournal

# ============================================================================
# CONFIGURATION
# ============================================================================

const SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", "/run/itheris/itheris.sock")
const JOURNAL_PATH = joinpath(homedir(), ".itheris", "goal_journal.jsonl")

# ============================================================================
# CORE FUNCTIONS
# ============================================================================

"""
    send_to_warden(message::String)

    Send a message to the Rust Warden via SocketConnector (sovereignty compliant).

    # Arguments
    - `message::String`: The message to send to the Warden

    # Example
    ```julia
    send_to_warden("Cognitive Sync: 100%")
    ```
"""
function send_to_warden(message::String)
    try
        # Format message for Warden SocketConnector: {"intent": "string", "target": "string", "params": object}
        wardenaction = Dict(
            "intent" => "brain_sync_message",
            "target" => "warden",
            "params" => Dict(
                "message" => message,
                "source" => "julia_brain"
            )
        )
        
        # Create a temporary SocketState for this operation
        socket_state = SocketConnector.SocketState()
        
        # Send via SocketConnector
        response = SocketConnector.send_action(wardenaction, socket_state)
        
        # Check if successful
        if get(response, "status", "error") == "sanctioned"
            println("✓ Sent to Warden: ", message)
        else
            println("✗ Warden not reachable: $(get(response, "error", "Unknown error"))")
            println("  Make sure the Rust TUI is running: cargo run --package itherys-tui")
        end
    catch e
        println("✗ Warden not reachable: ", e)
        println("  Make sure the Rust TUI is running: cargo run --package itherys-tui")
    end
end

"""
    send_state_pulse(goal_name::String, progress_percent::Float64)

Send a state synchronization pulse to the Warden.
Format: "STATE:GOAL_NAME:PROGRESS_PERCENT"

# Example
```julia
send_state_pulse("Reconnaissance", 45)
# Sends: "STATE:Reconnaissance:45"
```
"""
function send_state_pulse(goal_name::String, progress_percent::Float64)
    # Format the state message
    state_msg = format_state_message(goal_name, progress_percent)
    
    # Also write to the journal for persistence
    write_goal_state(goal_name, progress_percent)
    
    # Send to Warden
    send_to_warden(state_msg)
end

"""
    resume_cognitive_state()

Resume the cognitive state from the journal on startup.
This is the "Dream System" resumption - loading the last thought.
"""
function resume_cognitive_state()
    println("\n" * "=" ^ 60)
    println("  DREAM SYSTEM - Resuming Cognitive State")
    println("=" ^ 60)
    
    last_state = read_last_goal_state()
    
    if last_state !== nothing
        println("✓ Found previous goal in journal:")
        println("  Goal: ", last_state.state.goal_name)
        println("  Progress: ", round(Int, last_state.state.progress_percent), "%")
        println("  Status: ", last_state.state.status)
        println("  Last Updated: ", last_state.state.timestamp)
        
        # Send resumption message to Warden
        send_to_warden("RESUME:$(last_state.state.goal_name):$(round(Int, last_state.state.progress_percent))")
        
        return last_state.state
    else
        println("  No previous state found - starting fresh")
        return nothing
    end
end

"""
    get_journal_status()

Get the current journal status for reporting.
"""
function get_journal_status()
    size_bytes = get_journal_size()
    size_mb = size_bytes / (1024 * 1024)
    
    history = get_journal_history(5)
    
    return (
        size_bytes = size_bytes,
        size_mb = round(size_mb, digits=2),
        entry_count = length(history),
        last_entry = isempty(history) ? nothing : history[end]
    )
end

# ============================================================================
# MAIN - Simulation Loop Demonstrates the Brain-to-Warden Communication
# ============================================================================

function main()
    println("=" ^ 60)
    println("  ITHERIS BRAIN SUBSTRATE - Julia to Rust UDS Bridge")
    println("  Stage 4: Dream System - Persistence & Memory")
    println("=" ^ 60)
    println()
    println("Brain Substrate: ACTIVE")
    println("Socket Path: ", SOCKET_PATH)
    println("Journal Path: ", JOURNAL_PATH)
    println()

    # Resume cognitive state from previous session
    previous_state = resume_cognitive_state()

    println()
    println("Waiting for Rust Warden connection...")
    println("(Start the TUI in another terminal: cargo run --package itherys-tui)")
    println()

    # Send PID as the first handshake - critical for the Warden's Kill Switch
    send_to_warden("PID:$(getpid())")
    println(">>> PID handshake sent: $(getpid())")

    # Show journal status
    status = get_journal_status()
    println(">>> Journal Status: $(status.size_mb) MB, $(status.entry_count) entries")

    # Simulated cognitive messages with state pulses
    # These demonstrate the "Pulse" mechanism for state synchronization
    cognitive_goals = [
        ("System Initialization", 10),
        ("Security Validation", 30),
        ("Neural Path Optimization", 50),
        ("Goal Engine Activation", 70),
        ("Autonomy Verification", 90),
        ("Sovereignty Established", 100)
    ]

    # Main simulation loop with state pulses
    for (goal, progress) in cognitive_goals
        # Send state pulse (this writes to journal AND sends to Warden)
        send_state_pulse(goal, progress)
        
        # Wait between pulses (simulating cognitive cycle)
        sleep(2)
    end

    # Final status update
    send_to_warden("STATUS:Goal Journal Synced")
    send_to_warden("STATUS:$(status.size_mb) MB journal size")

    println()
    println("=" ^ 60)
    println("  Brain Substrate: TRANSMISSION COMPLETE")
    println("  Dream System: Persistence Active")
    println("=" ^ 60)

    # Print final journal status
    final_status = get_journal_size()
    println("\nFinal Journal Status: ", final_status / 1024, " KB")
end

# Run main if executed as script
if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
