# ==============================================================================
# Utility: Model Weight Baker
# Purpose: Offload heap memory to SSD (Issue 3 Mitigation)
# ==============================================================================
function bake_initial_model(filename, rows, cols)
    @info "[BAKER] Creating persistent model weights..." filename
    mkpath(dirname(filename))

    # Generate simulated data and write directly to binary
    open(filename, "w") do io
        write(io, rand(Float32, rows, cols))
    end

    @info "[BAKER] Model baked successfully." size_mb=(filesize(filename)/1024^2)end

# Usage: bake_initial_model("models/synaptic_weights.bin", 5000, 5000)