using Pkg;
Pkg.activate(".");
include("cognition/learning/OnlineLearning.jl");
import Main.OnlineLearning: _MEMORY_DB_REF, _MEMORY_DB_LOCK, get_memory_db, DBInterface, SQLite

println("=== STARTING DETAILED DEBUG ===");
println("Initial _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);

db1 = nothing;
db2 = nothing;

println("\n--- CALL 1: get_memory_db() ---");
try
    db1 = get_memory_db();
    println("SUCCESS: Got db1 of type ", typeof(db1));
    println("After call 1, _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
    println("db1 === _MEMORY_DB_REF[]: ", db1 === _MEMORY_DB_REF[]);
catch e
    println("FAILED: get_memory_db() threw: ", e);
    println("After failed call 1, _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
end

println("\n--- USING db1: simple query ---");
if db1 !== nothing
    try
        result_rows = DBInterface.execute(db1, "SELECT 1 as test;");
        println("Query on db1 succeeded");
        for row in result_rows
            for (col_name, col_value) in pairs(row)
                println("  $col_name: ", col_value);
            end
        end
    catch e
        println("Query on db1 failed: ", e);
    end
else
    println("db1 is nothing, skipping query");
end

println("\n--- CALL 2: get_memory_db() ---");
try
    db2 = get_memory_db();
    println("SUCCESS: Got db2 of type ", typeof(db2));
    println("After call 2, _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
    println("db2 === _MEMORY_DB_REF[]: ", db2 === _MEMORY_DB_REF[]);
    println("db1 === db2: ", db1 === db2);
catch e
    println("FAILED: get_memory_db() threw: ", e);
    println("After failed call 2, _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
    println("typeof(_MEMORY_DB_REF[]): ", typeof(_MEMORY_DB_REF[]));
    if _MEMORY_DB_REF[] !== nothing
        println("_MEMORY_DB_REF[] type: ", typeof(_MEMORY_DB_REF[]));
    end
end

println("\n=== END OF DEBUG ===");
