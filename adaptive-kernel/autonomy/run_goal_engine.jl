#!/usr/bin/env julia
"""
Standalone entry point for the ITHERIS Goal Engine.

Usage:
    julia run_goal_engine.jl

This script initializes and runs the Phase 6 autonomous goal engine,
which transforms ITHERIS from a passive assistant into a self-directed
autonomous system.

The engine will:
1. Monitor system state
2. Generate goals from observations
3. Prioritize and schedule goals
4. Create execution plans
5. Execute with kernel approval
6. Evaluate results
7. Learn from experience

Safety features:
- Max 3 active goals (focus, not chaos)
- Max 50 proposals/day (rate limiting)
- All actions approved by Warden/Kernel
- LEP Veto Equation enforced
"""

# Add the adaptive-kernel directory to the load path
push!(LOAD_PATH, dirname(@__DIR__))

# Load the Goal Engine
include("goal_engine.jl")
using .GoalEngine

# Signal handler for graceful shutdown
running = true

function shutdown_handler(sig::Int32)
    global running
    println("\n[Main] Shutdown signal received ($sig)")
    GoalEngine.stop()
    running = false
end

# Register signal handlers (Unix-like systems)
if Sys.isunix()
    ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), 2, @cfunction(shutdown_handler, Cvoid, (Int32,)))
    ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), 15, @cfunction(shutdown_handler, Cvoid, (Int32,)))
end

# Main entry point
function main()
    println("=" ^ 70)
    println(" ITHERIS Phase 6 - Autonomous Goal Engine")
    println("=" ^ 70)
    println()
    println("This system generates, prioritizes, and executes goals autonomously.")
    println("Safety constraints:")
    println("  - Max 3 active goals (enforced)")
    println("  - Max 50 proposals/day (rate limited)")
    println("  - All actions approved by Warden/Kernel")
    println("  - LEP Veto Equation: score = priority × (reward − risk)")
    println()
    println("Press Ctrl+C to stop gracefully")
    println("=" ^ 70)
    println()

    try
        # Start the goal engine
        GoalEngine.start()
    catch e
        println("[Main] Fatal error: $e")
        @error "Fatal error" exception=e
        return 1
    end

    println("[Main] Goal engine stopped")
    return 0
end

# Run main if executed directly
if abspath(PROGRAM_FILE) == @__FILE__
    exit(main())
end
