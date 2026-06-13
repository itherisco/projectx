using Pkg;
Pkg.activate(".");
include("cognition/learning/OnlineLearning.jl");
import Main.OnlineLearning: get_memory_db, _MEMORY_DB_REF, DBInterface, SQLite

# Store the original function
const original_dbinterface_execute = DBInterface.execute

# Create a mock function that makes integrity check fail
function mock_dbinterface_execute(db::SQLite.DB, query::String)
    if occursin("integrity_check", query)
        # Return a result set that simulates integrity check FAILURE
        # We need to return something that when iterated, gives us rows
        # where NO value contains the string "ok"
        # Let's return a single row with a single column containing an error message
        return SQLite.ResultSet(SQLite.SQLite.DB, 1, 1, Cint[1], Ptr{Nothing}[pointer("corruption detected")], nothing, nothing, nothing)
    else
        return original_dbinterface_execute(db, query)
    end
end

# Temporarily replace DBInterface.execute
eval(QuoteNode(SQLite.DBInterface), :(execute(db::SQLite.DB, query::String) = mock_dbinterface_execute(db, query)))

println("=== TEST: Failing integrity check on NEW connection ===");
println("Initial _MEMORY_DB_REF[]: ", _MEMORY_DB_REF[]);

try
    db = get_memory_db();
    println("UNEXPECTED: Call succeeded: got db of type ", typeof(db));
    println("_MEMORY_DB_REF[] after call: ", _MEMORY_DB_REF[]);
    close(db);
catch e
    println("EXPECTED: Call failed with: ", e);
    println("_MEMORY_DB_REF[] after failed call: ", _MEMORY_DB_REF[]);
    println("Type of _MEMORY_DB_REF[]: ", typeof(_MEMORY_DB_REF[]));
    if _MEMORY_DB_REF[] === nothing
        println("SUCCESS: Cache was properly cleared (set to nothing)");
    else
        println("FAILURE: Cache was not cleared!");
    end
end

# Restore original function
eval(QuoteNode(SQLite.DBInterface), :(execute(db::SQLite.DB, query::String) = $original_dbinterface_execute))
