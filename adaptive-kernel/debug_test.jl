using Pkg;
Pkg.activate(".");
include("cognition/learning/OnlineLearning.jl");
import Main.OnlineLearning: _MEMORY_DB_REF, _MEMORY_DB_LOCK, get_memory_db, DBInterface, SQLite
println("=== TESTING ORIGINAL ERROR CASE ===");
println("Initial _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
# Call 1
println("\n--- CALL 1 ---");
db1 = get_memory_db();
println("After call 1, _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
println("db1 type: ", typeof(db1));
# Use db1 but DON'T close it
println("\n--- USING DB1 (WITHOUT CLOSING) ---");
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
println("After using db1, _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
# Call 2 - this should fail
println("\n--- CALL 2 ---");
try
    db2 = get_memory_db();
    println("After call 2, _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
    println("db2 type: ", typeof(db2));
    println("db1 === db2: ", db1 === db2);
catch e
    println("CALL 2 FAILED with: ", e);
    println("After failed call 2, _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);
end
