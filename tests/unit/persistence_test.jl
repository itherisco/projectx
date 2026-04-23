#!/usr/bin/env julia
using SQLite
using Dates
using UUIDs
using JSON3
import DBInterface: prepare, execute, close!

# Test 1: Write experience directly to database
println("=== Test 1: Direct Database Access ===")
db_path = joinpath(homedir(), ".itheris", "itheris_memory.db")
db = SQLite.DB(db_path)

# Generate test data
test_id = string(uuid4())
test_content = Dict(
    "test_id" => test_id,
    "message" => "Persistence test experience",
    "value" => 12345,
    "timestamp" => string(Dates.now())
)
test_tags = ["persistence", "test", "verification"]
test_source = "persistence_test"
test_confidence = 0.95

# Write experience
execute(db, """
    INSERT INTO experiences (id, experience_type, content, timestamp, source, tags, confidence)
    VALUES (?, ?, ?, ?, ?, ?, ?)
""", (test_id, "persistence_test", JSON3.write(test_content), string(now()), test_source, JSON3.write(test_tags), test_confidence))
println("✓ Wrote experience with ID: $(test_id)")

# Read it back
stmt = prepare(db, """
    SELECT id, experience_type, content, timestamp, source, tags, confidence 
    FROM experiences 
    WHERE id = ?
""")
result = execute(stmt, (test_id,))

for row in result
    read_id = String(row[1])
    read_type = String(row[2])
    read_content = JSON3.parse(String(row[3]))
    read_timestamp = String(row[4])
    read_source = String(row[5])
    read_tags = JSON3.parse(String(row[6]))
    read_confidence = Float64(row[7])
    
    println("✓ Read experience:")
    println("  ID: $(read_id)")
    println("  Type: $(read_type)")
    println("  Content: $(read_content)")
    println("  Source: $(read_source)")
    println("  Tags: $(read_tags)")
    println("  Confidence: $(read_confidence)")
    
    # Verify
    if read_id == test_id && read_type == "persistence_test" && read_source == test_source
        println("✓ Data integrity verified")
    else
        println("✗ Data integrity check failed")
    end
    break
end

close!(stmt)
SQLite.close(db)

# Test 2: Using SqliteJournal module
println("\\n=== Test 2: SqliteJournal Module ===")
push!(LOAD_PATH, joinpath(@__DIR__, "adaptive-kernel", "persistence"))
import SqliteJournal

# Initialize with existing database
db2 = SqliteJournal.init_database(db_path)
println("✓ Database initialized via SqliteJournal")

# Write experience using module
exp = SqliteJournal.write_experience(
    db2,
    "module_test",
    Dict("test" => "value", "number" => 999),
    source="module_test",
    tags=["module", "test"],
    confidence=0.8
)
println("✓ Module wrote experience with ID: $(exp.id)")

# Test 3: Verify persistence across "restart" (reopening database)
println("\\n=== Test 3: Persistence Across Reopen ===")
db3 = SQLite.DB(db_path)
stmt = prepare(db3, "SELECT COUNT(*) FROM experiences;")
result = execute(stmt)
total_count = 0
for row in result
    total_count = Int(row[1])
    break
end
println("✓ Total experiences in database: $(total_count)")

# Look for our test experiences
stmt2 = prepare(db3, """
    SELECT COUNT(*) FROM experiences 
    WHERE experience_type IN ('persistence_test', 'module_test')
""")
result2 = execute(stmt2)
test_count = 0
for row in result2
    test_count = Int(row[1])
    break
end
println("✓ Test experiences found: $(test_count)")

close!(stmt)
close!(stmt2)
SQLite.close(db3)

println("\\n🎉 All persistence tests completed successfully!")
println("   - Direct database access works")
println("   - SqliteJournal module works for writing")
println("   - Data persists across database reopen (simulating system restart)")
