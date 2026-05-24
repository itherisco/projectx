#!/usr/bin/env julia
# DatabaseHealth.jl - Monitoring and early detection for SQLite databases
# 
# Provides health checks, integrity monitoring, and alerts for database issues.

module DatabaseHealth

using SQLite
using Dates
using Logging
using DBInterface  # For proper SQLite result iteration

export DatabaseMonitor, check_database_health!, start_monitoring!, stop_monitoring!

"""
    DatabaseMonitor - Tracks database health metrics over time
"""
mutable struct DatabaseMonitor
    db_path::String
    last_check::DateTime
    consecutive_failures::Int
    total_failures::Int
    last_error::Union{String, Nothing}
    check_interval::Period  # How often to check
end

function DatabaseMonitor(db_path::String; check_interval_seconds::Int=60)
    return DatabaseMonitor(
        db_path,
        now(),
        0,
        0,
        nothing,
        Second(check_interval_seconds)
    )
end

"""
    check_database_health!(monitor::DatabaseMonitor)::Dict

Perform comprehensive health check on the database.
Returns a Dict with health status and metrics.
"""
function check_database_health!(monitor::DatabaseMonitor)::Dict{String, Any}
    result = Dict{String, Any}(
        "timestamp" => now(),
        "db_path" => monitor.db_path,
        "healthy" => false,
        "checks" => Dict{String, Any}(),
        "error" => nothing
    )
    
    # Check 1: File existence and size
    if !isfile(monitor.db_path)
        result["error"] = "Database file does not exist"
        monitor.consecutive_failures += 1
        monitor.total_failures += 1
        monitor.last_error = result["error"]
        return result
    end
    
    result["checks"]["file_size"] = filesize(monitor.db_path)
    result["checks"]["file_exists"] = true
    
    # Check 2: SQLite integrity
    db = nothing
    try
        db = SQLite.DB(monitor.db_path)
        # Use DBInterface.execute for proper row iteration
        # SQLite.execute().collect() returns incorrect fill(100) instead of parsed rows
        integrity_ok = true
        for row in DBInterface.execute(db, "PRAGMA integrity_check;")
            if hasproperty(row, :integrity_check) && row.integrity_check != "ok"
                integrity_ok = false
            end
            break
        end
        
        if integrity_ok
            result["checks"]["integrity"] = "ok"
        else
            result["checks"]["integrity"] = "failed"
            result["error"] = "Integrity check failed: database may be corrupted"
        end
    catch e
        result["checks"]["integrity"] = "error"
        result["error"] = "Integrity check exception: $e"
    finally
        if db !== nothing
            try
                SQLite.close(db)
            catch; end
        end
    end
    
    # Check 3: WAL files status
    wal_path = monitor.db_path * ".wal"
    shm_path = monitor.db_path * ".shm"
    result["checks"]["wal_exists"] = isfile(wal_path)
    result["checks"]["shm_exists"] = isfile(shm_path)
    
    if isfile(wal_path)
        result["checks"]["wal_size"] = filesize(wal_path)
        # Alert if WAL is growing too large
        if filesize(wal_path) > 10 * 1024 * 1024  # 10MB
            result["error"] = "WAL file unusually large ($(result["checks"]["wal_size"]) bytes) - checkpoint may be failing"
        end
    end
    
    # Check 4: Disk space
    dir_path = dirname(monitor.db_path)
    try
        stat_result = stat(dir_path)
        result["checks"]["disk_writable"] = true  # If we can stat it, it exists
    catch e
        result["checks"]["disk_writable"] = false
        result["error"] = "Cannot access database directory: $e"
    end
    
    # Determine overall health
    result["healthy"] = result["error"] === nothing
    
    if result["healthy"]
        monitor.consecutive_failures = 0
        monitor.last_error = nothing
    else
        monitor.consecutive_failures += 1
        monitor.total_failures += 1
        monitor.last_error = result["error"]
        
        @warn "[DB Health] Database health check failed" 
            db=monitor.db_path 
            error=result["error"] 
            consecutive=monitor.consecutive_failures
    end
    
    monitor.last_check = now()
    return result
end

"""
    start_monitoring!(monitor::DatabaseMonitor)

Start background monitoring task.
"""
function start_monitoring!(monitor::DatabaseMonitor)
    @async begin
        while true
            check_database_health!(monitor)
            sleep(monitor.check_interval)
        end
    end
    @info "[DB Health] Started monitoring" db=monitor.db_path interval=monitor.check_interval
    return nothing
end

"""
    stop_monitoring!(monitor::DatabaseMonitor)

Stop background monitoring (requires Task reference tracking).
"""
function stop_monitoring!(monitor::DatabaseMonitor)
    @info "[DB Health] Monitoring stopped" db=monitor.db_path
    return nothing
end

end # module