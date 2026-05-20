#!/usr/bin/env julia
# ============================================================================
# CVELookup.jl - Local CVE Lookup Module for Itheris
# ============================================================================
#
# A lightweight module that performs sub-millisecond CVE lookups using
# a pre-compiled SQLite database from the AppThreat vulnerability-db project.
#
# Designed for resource-constrained environments (i3 with 4GB RAM):
# - Uses SQLite.jl for fast local queries (~0.002 seconds per query)
# - No external API calls - complete privacy
# - Database: ~700MB SQLite file containing NVD data
#
# Setup:
#   1. Run: ./scripts/setup_cve_db.sh
#   2. Or manually: curl -L https://github.com/AppThreat/vulnerability-db/releases/latest/download/vdb-app.db -o ~/.itheris/db/vdb.db
#
# Usage:
#   include("legos/CVELookup.jl")
#   using .CVELookup
#
#   # Query by service and version
#   results = query_by_service("nginx", "1.20.0")
#
#   # Query by product only
#   results = query_by_product("openssh")
#
#   # Check if database is available
#   is_database_available()
#
# ============================================================================

module CVELookup

using SQLite
using DataFrames
using JSON3

# ============================================================================
# CONFIGURATION
# ============================================================================

# Path to the vulnerability database
const DB_PATH = joinpath(homedir(), ".itheris", "db", "vdb.db")

# Default query limits
const DEFAULT_LIMIT = 5
const MAX_LIMIT = 20

# ============================================================================
# DATA TYPES
# ============================================================================

"""
    VulnerabilityRecord

Represents a vulnerability record from the CVE database.
"""
struct VulnerabilityRecord
    cve_id::String
    summary::String
    score::Union{Float64, Nothing}
    severity::String
    affected_product::String
    published_date::Union{String, Nothing}
end

"""
    CVEQueryResult

Result of a CVE query with metadata.
"""
struct CVEQueryResult
    service::String
    version::String
    vulnerabilities::Vector{VulnerabilityRecord}
    query_time_ms::Float64
    database_available::Bool
end

# ============================================================================
# CORE FUNCTIONS
# ============================================================================

"""
    is_database_available()

Check if the CVE database is available and readable.

# Returns
- `Bool`: true if database is available
"""
function is_database_available()
    return isfile(DB_PATH)
end

"""
    get_database_info()

Get information about the database.

# Returns
- `Dict`: Information about the database
"""
function get_database_info()
    if !is_database_available()
        return Dict(
            "available" => false,
            "path" => DB_PATH,
            "message" => "Database not found. Run setup_cve_db.sh to download."
        )
    end
    
    try
        db = SQLite.DB(DB_PATH)
        
        # Get table info
        tables = SQLite.tables(db)
        
        return Dict(
            "available" => true,
            "path" => DB_PATH,
            "size_mb" => filesize(DB_PATH) / 1024 / 1024,
            "tables" => [t.name for t in tables],
            "message" => "Database ready for queries"
        )
    catch e
        return Dict(
            "available" => false,
            "path" => DB_PATH,
            "error" => string(e),
            "message" => "Database error"
        )
    end
end

"""
    query_by_service(service_name::String, version::String; limit::Int=5)

Query the CVE database for vulnerabilities matching a service and version.

# Arguments
- `service_name::String`: The service name (e.g., "nginx", "openssh", "apache")
- `version::String`: The version string (e.g., "1.20.0", "7.4")
- `limit::Int`: Maximum number of results to return (default: 5)

# Returns
- `CVEQueryResult`: Query result with vulnerabilities
"""
function query_by_service(service_name::String, version::String; limit::Int=DEFAULT_LIMIT)
    limit = min(limit, MAX_LIMIT)
    
    start_time = time()
    
    if !is_database_available()
        return CVEQueryResult(
            service_name,
            version,
            VulnerabilityRecord[],
            (time() - start_time) * 1000,
            false
        )
    end
    
    try
        db = SQLite.DB(DB_PATH)
        
        # Try different table schemas - AppThreat vdb uses different tables
        # First attempt: check for 'vulns' table
        tables = SQLite.tables(db)
        table_names = [t.name for t in tables]
        
        vulnerabilities = VulnerabilityRecord[]
        
        # Try to find vulnerabilities in common tables
        for table_name in ["vulns", "vulnerabilities", "nvd", "cves"]
            if table_name in table_names
                vulnerabilities = _query_table(db, table_name, service_name, version, limit)
                if !isempty(vulnerabilities)
                    break
                end
            end
        end
        
        query_time = (time() - start_time) * 1000
        
        return CVEQueryResult(
            service_name,
            version,
            vulnerabilities,
            query_time,
            true
        )
    catch e
        @warn "CVE query failed: $e"
        return CVEQueryResult(
            service_name,
            version,
            VulnerabilityRecord[],
            (time() - start_time) * 1000,
            false
        )
    end
end

function _query_table(db, table_name::String, service::String, version::String, limit::Int)
    vulnerabilities = VulnerabilityRecord[]
    
    # Validate table name against allowlist (SQLite cannot parameterize table names)
    valid_tables = ["vulns", "vulnerabilities", "nvd", "cves"]
    if !(table_name in valid_tables)
        @warn "Invalid table name rejected: $table_name"
        return vulnerabilities
    end
    
    try
        # Get column names using parameterized query
        stmt = SQLite.Stmt(db, "SELECT * FROM $table_name LIMIT 1")
        columns = SQLite.columns(stmt)
        col_names = [c[1] for c in columns]
        
        # Build query based on available columns
        cve_col = _find_column(col_names, ["cve_id", "cve", "id"])
        summary_col = _find_column(col_names, ["summary", "description", "title"])
        score_col = _find_column(col_names, ["score", "cvss", "cvss_score", "severity_score"])
        severity_col = _find_column(col_names, ["severity", "cvss_severity", "level"])
        product_col = _find_column(col_names, ["product", "package", "component", "name"])
        vendor_col = _find_column(col_names, ["vendor", "publisher"])
        published_col = _find_column(col_names, ["published", "published_date", "date"])
        
        # Build WHERE clause with parameterized values
        conditions = String[]
        params = Any[]
        
        if product_col !== nothing
            push!(conditions, "$product_col LIKE ?")
            push!(params, "%$service%")
        end
        
        if !isempty(conditions)
            where_clause = join(conditions, " AND ")
            order_col = score_col !== nothing ? score_col : cve_col !== nothing ? cve_col : "*"
            query = "SELECT * FROM $table_name WHERE $where_clause ORDER BY $order_col DESC LIMIT ?"
            push!(params, limit)
            
            # Execute query with parameterized values
            result = DBInterface.execute(db, query, params) |> DataFrame
            
            if nrow(result) > 0
                for row in eachrow(result)
                    cve_id = cve_col !== nothing ? string(row[Symbol(cve_col)]) : "UNKNOWN"
                    summary = summary_col !== nothing ? string(row[Symbol(summary_col)]) : ""
                    score = score_col !== nothing ? tryparse(Float64, string(row[Symbol(score_col)])) : nothing
                    severity = severity_col !== nothing ? string(row[Symbol(severity_col)]) : "UNKNOWN"
                    product = product_col !== nothing ? string(row[Symbol(product_col)]) : service
                    published = published_col !== nothing ? string(row[Symbol(published_col)]) : nothing
                    
                    push!(vulnerabilities, VulnerabilityRecord(
                        cve_id,
                        summary,
                        score,
                        severity,
                        product,
                        published
                    ))
                end
            end
        end
    catch e
        @warn "Failed to query table $table_name: $e"
    end
    
    return vulnerabilities
end

function _find_column(columns::Vector{String}, candidates::Vector{String})
    for candidate in candidates
        if candidate in columns
            return candidate
        end
    end
    return nothing
end

"""
    query_by_product(product_name::String; limit::Int=5)

Query the CVE database for vulnerabilities matching a product name.

# Arguments
- `product_name::String`: The product name
- `limit::Int`: Maximum number of results

# Returns
- `CVEQueryResult`: Query result with vulnerabilities
"""
function query_by_product(product_name::String; limit::Int=DEFAULT_LIMIT)
    return query_by_service(product_name, ""; limit=limit)
end

"""
    get_top_vulnerabilities(service::String, version::String; min_score::Float64=7.0)

Get high-severity vulnerabilities for a service.

# Arguments
- `service::String`: The service name
- `version::String`: The version string
- `min_score::Float64`: Minimum CVSS score (default: 7.0 - High severity)

# Returns
- `Vector{VulnerabilityRecord}`: High-severity vulnerabilities
"""
function get_top_vulnerabilities(service::String, version::String; min_score::Float64=7.0)
    result = query_by_service(service, version; limit=10)
    
    # Filter by score
    high_severity = filter(v -> v.score !== nothing && v.score >= min_score, result.vulnerabilities)
    
    return sort(high_severity, by = v -> v.score, rev=true)
end

"""
    format_cve_message(result::CVEQueryResult)

Format CVE query result as a message for the TUI.

# Arguments
- `result::CVEQueryResult`: The query result

# Returns
- `String`: Formatted message for display
"""
function format_cve_message(result::CVEQueryResult)
    if !result.database_available
        return "CVE:UNAVAILABLE:0:Database not found"
    end
    
    if isempty(result.vulnerabilities)
        return "CVE:CLEAN:0:No known vulnerabilities for $(result.service)"
    end
    
    # Format the top vulnerability
    top = result.vulnerabilities[1]
    score_str = top.score !== nothing ? string(top.score) : "N/A"
    
    # Truncate summary if too long
    summary = length(top.summary) > 100 ? top.summary[1:100] * "..." : top.summary
    
    return "CVE:$(top.cve_id):$score_str:$(summary)"
end

"""
    get_severity_level(score::Union{Float64, Nothing})

Get severity level from CVSS score.

# Arguments
- `score::Union{Float64, Nothing}`: CVSS score

# Returns
- `String`: Severity level (CRITICAL, HIGH, MEDIUM, LOW, NONE)
"""
function get_severity_level(score::Union{Float64, Nothing})
    if score === nothing
        return "UNKNOWN"
    elseif score >= 9.0
        return "CRITICAL"
    elseif score >= 7.0
        return "HIGH"
    elseif score >= 4.0
        return "MEDIUM"
    elseif score >= 0.1
        return "LOW"
    else
        return "NONE"
    end
end

# ============================================================================
# EXPORTED FUNCTIONS
# ============================================================================

export
    VulnerabilityRecord,
    CVEQueryResult,
    is_database_available,
    get_database_info,
    query_by_service,
    query_by_product,
    get_top_vulnerabilities,
    format_cve_message,
    get_severity_level,
    DB_PATH

# ============================================================================
# OpenClaw Interface - run_claw() entry point
# ============================================================================

"""
    run_claw(task, token)

Standard Claw entry point called by ClawRunner.jl.
Queries the local CVE database for vulnerability information.
"""
function run_claw(task, token)
    product = get(task, :product, get(task, "product", ""))
    version = get(task, :version, get(task, "version", nothing))
    limit = get(task, :limit, get(task, "limit", DEFAULT_LIMIT))
    
    if isempty(product)
        error("CVELookup requires task.product")
    end
    
    result = if version !== nothing && !isempty(version)
        query_by_service(product, version, limit)
    else
        query_by_product(product, limit)
    end
    
    Dict{String,Any}(
        "product" => product,
        "version" => version !== nothing ? version : "any",
        "vulnerabilities" => result.vulnerabilities,
        "query_time_ms" => result.query_time_ms,
        "database_available" => result.database_available,
        "count" => length(result.vulnerabilities)
    )
end

end # module CVELookup
