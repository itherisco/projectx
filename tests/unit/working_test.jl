using SQLite
using Dates
using UUIDs
using JSON3
import DBInterface: prepare, execute, close!, close

println("Testing SQLite persistence...")

# Test direct database access
db_path = joinpath(homedir(), ".itheris", "itheris_memory.db")
println("Database path: ", db_path)

# Ensure directory exists
dir = dirname(db_path)
if !isdir(dir)
    mkpath(dir)
end

# Open database
db = SQLite.DB(db_path)
println("✓ Database opened")

# Create tables if they don't exist
SQLite.execute(db, """
    CREATE TABLE IF NOT EXISTS experiences (
        id TEXT PRIMARY KEY,
        experience_type TEXT NOT NULL,
        content TEXT NOT NULL,
        timestamp TEXT NOT NULL,
        source TEXT NOT NULL,
        tags TEXT,
        confidence REAL NOT NULL
    )
""")

# Write test experience
test_id = string(uuid4())
test_content = Dict("message" => "test", "value" => 42)
SQLite.execute(db, """
    INSERT INTO experiences (id, experience_type, content, timestamp, source, tags, confidence)
    VALUES (?, ?, ?, ?, ?, ?, ?)
""", (test_id, "direct_test", JSON3.write(test_content), string(now()), "test", JSON3.write(["test"]), 0.9))
println("✓ Experience written")

# Read it back
stmt = prepare(db, "SELECT id, experience_type, content, timestamp, source, tags, confidence FROM experiences WHERE id = ?")
result = execute(stmt, (test_id,))

found = false
read_id = ""
read_type = ""
read_content = nothing
read_timestamp = ""
read_source = ""
read_tags = nothing
read_confidence = 0.0

for row in result
    read_id = String(row[1])
    read_type = String(row[2])
    read_content = JSON3.parse(String(row[3]))
    read_timestamp = String(row[4])
    read_source = String(row[5])
    read_tags = JSON3.parse(String(row[6]))
    read_confidence = Float64(row[7])
    
    println("✓ Read experience:")
    println("  ID: ", read_id)
    println("  Type: ", read_type)
    println("  Content: ", read_content)
    println("  Source: ", read_source)
    println("  Tags: ", read_tags)
    println("  Confidence: ", read_confidence)
    
    found = true
    break
end

if !found
    println("✗ Experience not found")
else
    println("✓ Direct database test passed")
end

close!(stmt)
close(db)
println("✓ Test completed successfully")
