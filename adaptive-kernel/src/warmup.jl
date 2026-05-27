#!/usr/bin/env julia
# warmup.jl - Precompile hot paths for ITHERIS system image
# This script runs representative workloads to catch common code paths

println("[Warmup] Starting ITHERIS hot path warmup...")

# Core dependencies - imported for precompilation
using Dates
using JSON
using JSON3
using UUIDs
using SHA
using SQLite
using Statistics
using Sockets
using ZMQ

println("[Warmup] Core dependencies loaded")

# JSON encoding/decoding loops (common in IPC)
for i in 1:10
    proposal = Dict(
        "id" => string(UUIDs.uuid4()),
        "capability" => "test_capability",
        "action" => "warmup_iteration_$i",
        "params" => Dict("timestamp" => time(), "cycle" => i),
        "trust_level" => "TRUST_LIMITED",
    )
    json_str = JSON.json(proposal)
    decoded = JSON.parse(json_str)
    nothing  # Suppress unused variable warning
end
println("[Warmup] JSON hot path precompiled")

# JSON3 operations
for i in 1:5
    data = Dict("timestamp" => time(), "value" => i, "active" => true)
    json3_str = JSON3.write(data)
    json3_parsed = JSON3.read(json3_str, Dict)
    nothing
end
println("[Warmup] JSON3 hot path precompiled")

# SQLite memory ledger operations (cognitive state persistence)
db = SQLite.DB(":memory:")
SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS cognition_ledger (
        id TEXT PRIMARY KEY,
        timestamp REAL,
        state TEXT,
        trust_level TEXT,
        last_updated REAL
    )
""")

for i in 1:50
    stmt = SQLite.Stmt(db, """
        INSERT OR REPLACE INTO cognition_ledger VALUES (?, ?, ?, ?, ?)
    """)
    SQLite.bind!(stmt, string(UUIDs.uuid4()), time(), "TEST_STATE_$i", "TRUST_LIMITED", time())
    SQLite.step(stmt)
    SQLite.reset(stmt)
end

# Query operations
stmt = SQLite.Stmt(db, "SELECT * FROM cognition_ledger WHERE trust_level = ?", "TRUST_LIMITED")
while SQLite.step(stmt) == SQLite.SQLITE_ROW
    row = SQLite.row(stmt)
end
SQLite.close(stmt)
SQLite.close(db)
println("[Warmup] SQLite hot paths precompiled")

# Socket and IPC patterns
Sockets.tcp_connect("127.0.0.1", 12345)  # Will fail but precompiles the call
println("[Warmup] Socket patterns precompiled")

# Statistical operations (used in metacognition)
data = randn(1000)
mean_val = mean(data)
std_val = std(data)
min_val = minimum(data)
max_val = maximum(data)
nothing
println("[Warmup] Statistics hot paths precompiled")

# Date/time operations (telemetry timestamps)
now()
unix2datetime(time())
datetime2unix(now())
println("[Warmup] DateTime hot paths precompiled")

# Hash operations (identity verification)
for i in 1:10
    h = sha256("warmup_test_$i")
    bytes2hex(h)
end
println("[Warmup] SHA hash hot paths precompiled")

println("[Warmup] ✅ All hot paths precompiled successfully")