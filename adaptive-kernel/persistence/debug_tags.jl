#!/usr/bin/env julia
using SQLite
using JSON3
# DBInterface functions available via SQLite.DBInterface

db_path = joinpath(homedir(), ".itheris", "itheris_memory.db")
db = SQLite.DB(db_path)

# Check what's actually in the tags column
stmt = prepare(db, """
    SELECT tags, typeof(tags) as tag_type 
    FROM experiences 
    WHERE experience_type = "module_test" 
    LIMIT 1
""")
result = execute(stmt)

for row in result
    tags_raw = row[1]
    tag_type = row[2]
    println("Raw tags: '$(tags_raw)'")
    println("Tag type: $(tag_type)")
    println("Type of tags_raw: $(typeof(tags_raw))")
    
    # Try to parse as JSON
    try
        parsed = JSON3.parse(String(tags_raw))
        println("Successfully parsed as JSON: $(parsed)")
        println("Type of parsed: $(typeof(parsed))")
        
        # Check if it's already a vector of strings
        if typeof(parsed) <: Vector{String}
            println("It's already a Vector{String}")
        else
            println("Need to convert to Vector{String}")
            converted = Vector{String}(parsed)
            println("Converted: $(converted)")
        end
    catch e
        println("Failed to parse as JSON: $(e)")
        
        # Try to see if it's already a string representation
        if typeof(tags_raw) <: AbstractString
            println("It's already a string: $(tags_raw)")
        end
    end
    break
end

close!(stmt)
SQLite.close(db)
