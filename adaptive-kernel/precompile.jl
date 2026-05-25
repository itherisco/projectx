#!/usr/bin/env julia
# Precompilation script for ITHERIS Adaptive Kernel
# Run this to generate a custom system image for faster startup

# Step 4: Cache clearing - helps kernel reclaim inactive pages
# (sysctl requires sudo, sync alone provides benefit)
println("[Precompile] Running cache sync...")
run(`sync`)

using PackageCompiler

println("Creating ITHERIS system image...")
println("This will take several minutes but significantly reduces startup time and memory usage.")

# Define packages to precompile (based on Project.toml dependencies)
packages = [
    :ArgParse, :Base64, :DBInterface, :DataFrames, :Dates,
    :Distributions, :Flux, :Functors, :HTTP, :JSON, :JSON3,
    :Logging, :MbedTLS_jll, :Nettle, :Parameters, :Pkg, :PortAudio,
    :Random, :SHA, :SQLite, :Serialization, :Sockets, :Statistics,
    :StatsBase, :URIs, :UUIDs, :WAV, :WebSockets, :ZMQ
]

# Create precompile execution file - imports the actual kernel modules
precompile_script = """
using Dates
using JSON
using UUIDs
using SHA
using SQLite
using Statistics

# Precompile JSON encoding/decoding
proposal = Dict(
    "id" => string(UUIDs.uuid4()),
    "capability" => "test",
    "action" => "warmup",
    "params" => Dict()
)
json_str = JSON.json(proposal)
decoded = JSON.parse(json_str)

# Precompile SQLite operations
println("[Precompile] Warming up SQLite memory ledger...")
db = SQLite.DB(":memory:")
SQLite.execute(db, "CREATE TABLE IF NOT EXISTS ledger (id TEXT, data TEXT)")
SQLite.execute(db, "INSERT INTO ledger VALUES ('test', 'data')")
stmt = SQLite.Stmt(db, "SELECT * FROM ledger")
SQLite.close(stmt)
SQLite.close(db)

println("[Precompile] Core precompilation complete!")
"""

# Generate system image (output to itheris_ultra.so for daemon compatibility)
try
    create_sysimage(
        packages;
        sysimage_path="itheris_ultra.so",
        precompile_execution_file=precompile_script,
        cpu_target="generic"
    )
    println("[Precompile] System image created: itheris_ultra.so")
    println("  Size: $(round(filesize("itheris_ultra.so") / 1024^2, digits=1)) MB")
    println("  Use with: julia --sysimage=itheris_ultra.so --project=. src/run.jl")
catch e
    println("[Precompile] Precompilation failed: ", e)
    println("  Continuing with standard startup (slower)")
    rethrow(e)
end
