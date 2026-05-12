#!/usr/bin/env julia
using Pkg
Pkg.activate(".")

# No need to instantiate here, assuming it's done once beforehand.
# Pkg.instantiate()

using ITHERIS

function main()
    enable_zmq = parse(Bool, get(ENV, "ITHERIS_ZMQ", "false"))
    cycles = parse(Int, get(ENV, "ITHERIS_CYCLES", "1000"))
    mode_str = get(ENV, "ITHERIS_MODE", "training")

    brain = load_brain()
    if brain === nothing
        brain = initialize_brain()
    end

    brain.mode = Symbol(mode_str)

    run_itheris_brain(brain, enable_zmq, cycles)
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
