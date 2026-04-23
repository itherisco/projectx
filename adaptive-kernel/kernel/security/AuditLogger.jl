"""
AuditLogger — Comprehensive security audit trail for ITHERIS

Provides:
- Complete audit logging with tamper resistance
- Event categorization and severity levels
- Audit log querying and filtering
- Compliance reporting
- Real-time alerting on suspicious activity
"""

module AuditLogger

using Dates
using UUIDs
using SQLite
using JSON
using Logging
using SHA

export
    # Types
    AuditConfig, AuditEvent, AuditLog, AuditQuery,
    EventCategory, EventSeverity,
    # Configuration
    AuditLogger, default_audit_config,
    # Logging
    log_event!, log_security_event, log_access, log_data_change, log_system_event,
    # Querying
    query_audit_log, get_recent_events, get_events_by_user, get_events_by_resource,
    # Analysis
    detect_anomalies, generate_compliance_report, export_audit_log,
    # Integrity
    verify_integrity, get_log_checksum, rotate_logs,
    # Real-time
    set_alert_handler, check_alerts, get_alert_rules

@enum EventCategory begin
    AUTHENTICATION      # Login, logout, failed auth
    AUTHORIZATION       # Permission checks, access control
    DATA_ACCESS         # Read operations on data
    DATA_MODIFICATION   # Create, update, delete operations
    SYSTEM_CHANGE       # Configuration changes, updates
    SECURITY_EVENT      # Security-related incidents
    ADMINISTRATIVE      # Administrative actions
    USER_ACTION         # General user actions
    API_CALL            # External API invocations
    KERNEL_OPERATION    # Core kernel operations
end

@enum EventSeverity begin
    DEBUG = 0
    INFO = 1
    NOTICE = 2
    WARNING = 3
    ERROR = 4
    CRITICAL = 5
    ALERT = 6
    EMERGENCY = 7
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

struct AuditEvent
    id::UUID
    timestamp::DateTime
    category::EventCategory
    severity::EventSeverity
    
    # Actor information
    user_id::Union{UUID,Nothing}
    user_name::Union{String,Nothing}
    session_id::Union{String,Nothing}
    ip_address::Union{String,Nothing}
    user_agent::Union{String,Nothing}
    
    # Action information
    action::String
    resource_type::String
    resource_id::Union{String,Nothing}
    
    # Details
    details::Dict{String,Any}
    before_state::Union{Dict{String,Any},Nothing}
    after_state::Union{Dict{String,Any},Nothing}
    
    # Result
    success::Bool
    error_message::Union{String,Nothing}
    
    # Integrity
    previous_hash::String
    event_hash::String
end

struct AuditConfig
    database_path::String
    log_level::EventSeverity
    retention_days::Int
    hash_algorithm::String
    enable_realtime_alerts::Bool
    alert_severity_threshold::EventSeverity
    enable_tamper_detection::Bool
    batch_size::Int
    async_logging::Bool
end

mutable struct AuditLogger
    config::AuditConfig
    db::SQLite.DB
    last_hash::String
    alert_handlers::Vector{Function}
    alert_rules::Vector{Dict{String,Any}}
    metrics::Dict{String,Int}
end

struct AuditQuery
    start_time::Union{DateTime,Nothing}
    end_time::Union{DateTime,Nothing}
    categories::Vector{EventCategory}
    severities::Vector{EventSeverity}
    user_ids::Vector{UUID}
    resource_types::Vector{String}
    actions::Vector{String}
    success_only::Union{Bool,Nothing}
    min_severity::Union{EventSeverity,Nothing}
    limit::Int
    offset::Int
end

# ============================================================================
# INITIALIZATION
# ============================================================================

function default_audit_config()::AuditConfig
    AuditConfig(
        joinpath(@__DIR__, "..", "..", "persistence", "audit.db"),
        INFO,
        365,  # 1 year retention
        "SHA256",
        true,
        WARNING,
        true,
        100,
        true
    )
end

"""
    AuditLogger(config::AuditConfig=default_audit_config()) -> AuditLogger

Initialize audit logger with configuration.
"""
function AuditLogger(config::AuditConfig=default_audit_config())::AuditLogger
    db = SQLite.DB(config.database_path)
    
    # Create audit events table with integrity support
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS audit_events (
            id TEXT PRIMARY KEY,
            timestamp TEXT NOT NULL,
            category TEXT NOT NULL,
            severity TEXT NOT NULL,
            user_id TEXT,
            user_name TEXT,
            session_id TEXT,
            ip_address TEXT,
            user_agent TEXT,
            action TEXT NOT NULL,
            resource_type TEXT,
            resource_id TEXT,
            details TEXT,  -- JSON
            before_state TEXT,  -- JSON
            after_state TEXT,  -- JSON
            success INTEGER NOT NULL,
            error_message TEXT,
            previous_hash TEXT,
            event_hash TEXT NOT NULL
        )
    """)
    
    # Create indexes for efficient querying
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_audit_time ON audit_events(timestamp)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_audit_user ON audit_events(user_id)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_audit_category ON audit_events(category)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_audit_severity ON audit_events(severity)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_audit_resource ON audit_events(resource_type, resource_id)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_audit_action ON audit_events(action)")
    
    # Alert rules table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS audit_alert_rules (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            category TEXT,
            severity TEXT,
            action_pattern TEXT,
            threshold_count INTEGER,
            time_window_minutes INTEGER,
            enabled INTEGER DEFAULT 1,
            created_at TEXT
        )
    """)
    
    # Get last hash for chain integrity
    result = SQLite.DBInterface.execute(db, 
        "SELECT event_hash FROM audit_events ORDER BY timestamp DESC LIMIT 1")
    
    last_hash = ""
    for row in result
        last_hash = row.event_hash
        break
    end
    
    # Default alert rules
    default_rules = [
        Dict("name" => "Multiple Failed Logins", "category" => "AUTHENTICATION", 
             "severity" => nothing, "action_pattern" => "login", 
             "threshold_count" => 5, "time_window_minutes" => 10),
        Dict("name" => "Privilege Escalation", "category" => "AUTHORIZATION",
             "severity" => "WARNING", "action_pattern" => "trust_escalate",
             "threshold_count" => 1, "time_window_minutes" => 1),
        Dict("name" => "Sensitive Data Access", "category" => "DATA_ACCESS",
             "severity" => nothing, "action_pattern" => "%password%",
             "threshold_count" => 10, "time_window_minutes" => 60)
    ]
    
    logger = AuditLogger(config, db, last_hash, Function[], default_rules, 
                        Dict{String,Int}())
    
    # Load rules from DB
    load_alert_rules!(logger)
    
    @info "Audit logger initialized" path=config.database_path tamper_detection=config.enable_tamper_detection
    
    logger
end

# ============================================================================
# EVENT LOGGING
# ============================================================================

"""
    log_event!(logger::AuditLogger, category::EventCategory, severity::EventSeverity,
              action::String; kwargs...) -> UUID

Log a generic audit event.
"""
function log_event!(logger::AuditLogger, category::EventCategory, severity::EventSeverity,
                   action::String;
                   user_id::Union{UUID,Nothing}=nothing,
                   user_name::Union{String,Nothing}=nothing,
                   session_id::Union{String,Nothing}=nothing,
                   ip_address::Union{String,Nothing}=nothing,
                   user_agent::Union{String,Nothing}=nothing,
                   resource_type::String="",
                   resource_id::Union{String,Nothing}=nothing,
                   details::Dict{String,Any}=Dict{String,Any}(),
                   before_state::Union{Dict,Nothing}=nothing,
                   after_state::Union{Dict,Nothing}=nothing,
                   success::Bool=true,
                   error_message::Union{String,Nothing}=nothing)::UUID
    
    # Filter by log level
    severity < logger.config.log_level && return UUID(0)
    
    event_id = uuid4()
    timestamp = now()
    
    # Calculate hash for integrity chain
    event_data = string(timestamp) * string(category) * action * string(success)
    event_hash = compute_hash(logger, event_data * logger.last_hash)
    
    SQLite.execute(logger.db, """
        INSERT INTO audit_events 
        (id, timestamp, category, severity, user_id, user_name, session_id,
         ip_address, user_agent, action, resource_type, resource_id, details,
         before_state, after_state, success, error_message, previous_hash, event_hash)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (string(event_id), string(timestamp), string(category), string(severity),
          user_id === nothing ? nothing : string(user_id), user_name, session_id,
          ip_address, user_agent, action, resource_type, resource_id,
          JSON.json(details),
          before_state === nothing ? nothing : JSON.json(before_state),
          after_state === nothing ? nothing : JSON.json(after_state),
          success ? 1 : 0, error_message, logger.last_hash, event_hash))
    
    # Update chain
    logger.last_hash = event_hash
    
    # Update metrics
    logger.metrics[string(category)] = get(logger.metrics, string(category), 0) + 1
    
    # Check for alerts
    if logger.config.enable_realtime_alerts && severity >= logger.config.alert_severity_threshold
        check_alerts(logger, event_id, category, severity, action, user_id)
    end
    
    event_id
end

"""
    log_security_event(logger::AuditLogger, severity::EventSeverity, action::String; kwargs...)
"""
function log_security_event(logger::AuditLogger, severity::EventSeverity, action::String; kwargs...)
    log_event!(logger, SECURITY_EVENT, severity, action; kwargs...)
end

"""
    log_access(logger::AuditLogger, user_id::UUID, action::String, 
              resource_type::String, resource_id::String;
              success::Bool=true, details::Dict=Dict())
"""
function log_access(logger::AuditLogger, user_id::UUID, action::String,
                   resource_type::String, resource_id::String;
                   success::Bool=true, details::Dict=Dict())
    
    category = action in ["read", "view", "get"] ? DATA_ACCESS : DATA_MODIFICATION
    severity = success ? INFO : WARNING
    
    log_event!(logger, category, severity, action;
              user_id=user_id, resource_type=resource_type, 
              resource_id=resource_id, success=success, details=details)
end

"""
    log_data_change(logger::AuditLogger, user_id::UUID, action::String,
                   resource_type::String, resource_id::String,
                   before::Dict, after::Dict; kwargs...)
"""
function log_data_change(logger::AuditLogger, user_id::UUID, action::String,
                        resource_type::String, resource_id::String,
                        before::Dict, after::Dict; kwargs...)
    
    log_event!(logger, DATA_MODIFICATION, NOTICE, action;
              user_id=user_id, resource_type=resource_type, resource_id=resource_id,
              before_state=before, after_state=after, kwargs...)
end

"""
    log_system_event(logger::AuditLogger, action::String, details::Dict;
                    severity::EventSeverity=INFO, kwargs...)
"""
function log_system_event(logger::AuditLogger, action::String, details::Dict;
                         severity::EventSeverity=INFO, kwargs...)
    log_event!(logger, SYSTEM_CHANGE, severity, action; details=details, kwargs...)
end

"""
    log_authentication(logger::AuditLogger, user_id::Union{UUID,Nothing}, action::String,
                     success::Bool; kwargs...)
"""
function log_authentication(logger::AuditLogger, user_id::Union{UUID,Nothing}, action::String,
                           success::Bool; kwargs...)
    
    severity = success ? INFO : (action == "login" ? WARNING : NOTICE)
    
    log_event!(logger, AUTHENTICATION, severity, action;
              user_id=user_id, success=success, kwargs...)
end

# ============================================================================
# HASHING AND INTEGRITY
# ============================================================================

function compute_hash(logger::AuditLogger, data::String)::String
    if logger.config.hash_algorithm == "SHA256"
        bytes2hex(SHA.sha256(data))
    else
        bytes2hex(SHA.sha1(data))
    end
end

"""
    verify_integrity(logger::AuditLogger; since::Union{DateTime,Nothing}=nothing)::Bool

Verify integrity of audit log chain.
"""
function verify_integrity(logger::AuditLogger; 
                         since::Union{DateTime,Nothing}=nothing)::Bool
    
    sql = "SELECT * FROM audit_events ORDER BY timestamp"
    params = []
    
    if since !== nothing
        sql *= " WHERE timestamp >= ?"
        push!(params, string(since))
    end
    
    result = SQLite.DBInterface.execute(logger.db, sql, params)
    
    previous_hash = ""
    for row in result
        # Recompute hash
        event_data = string(row.timestamp) * row.category * row.action * string(row.success)
        computed_hash = compute_hash(logger, event_data * previous_hash)
        
        if computed_hash != row.event_hash
            @error "Integrity check failed" event_id=row.id expected=computed_hash actual=row.event_hash
            return false
        end
        
        if row.previous_hash != previous_hash
            @error "Chain broken" event_id=row.id expected_previous=previous_hash actual_previous=row.previous_hash
            return false
        end
        
        previous_hash = row.event_hash
    end
    
    @info "Integrity check passed" events_checked=length(collect(result))
    true
end

"""
    get_log_checksum(logger::AuditLogger)::String

Get cumulative checksum of entire log.
"""
function get_log_checksum(logger::AuditLogger)::String
    result = SQLite.DBInterface.execute(logger.db,
        "SELECT event_hash FROM audit_events ORDER BY timestamp")
    
    combined = ""
    for row in result
        combined *= row.event_hash
    end
    
    compute_hash(logger, combined)
end

# ============================================================================
# QUERYING
# ============================================================================

function AuditQuery()::AuditQuery
    AuditQuery(nothing, nothing, EventCategory[], EventSeverity[], UUID[], 
               String[], String[], nothing, nothing, 100, 0)
end

"""
    query_audit_log(logger::AuditLogger, query::AuditQuery)::Vector{AuditEvent}
"""
function query_audit_log(logger::AuditLogger, query::AuditQuery)::Vector{AuditEvent}
    sql_parts = String["SELECT * FROM audit_events WHERE 1=1"]
    params = Any[]
    
    if query.start_time !== nothing
        push!(sql_parts, "AND timestamp >= ?")
        push!(params, string(query.start_time))
    end
    
    if query.end_time !== nothing
        push!(sql_parts, "AND timestamp <= ?")
        push!(params, string(query.end_time))
    end
    
    if !isempty(query.categories)
        placeholders = join(["?" for _ in query.categories], ",")
        push!(sql_parts, "AND category IN ($placeholders)")
        append!(params, string.(query.categories))
    end
    
    if !isempty(query.severities)
        placeholders = join(["?" for _ in query.severities], ",")
        push!(sql_parts, "AND severity IN ($placeholders)")
        append!(params, string.(query.severities))
    end
    
    if !isempty(query.user_ids)
        placeholders = join(["?" for _ in query.user_ids], ",")
        push!(sql_parts, "AND user_id IN ($placeholders)")
        append!(params, string.(query.user_ids))
    end
    
    if query.min_severity !== nothing
        push!(sql_parts, "AND severity >= ?")
        push!(params, string(query.min_severity))
    end
    
    if query.success_only !== nothing
        push!(sql_parts, "AND success = ?")
        push!(params, query.success_only ? 1 : 0)
    end
    
    push!(sql_parts, "ORDER BY timestamp DESC")
    push!(sql_parts, "LIMIT ? OFFSET ?")
    push!(params, query.limit, query.offset)
    
    sql = join(sql_parts, " ")
    result = SQLite.DBInterface.execute(logger.db, sql, params)
    
    events = AuditEvent[]
    for row in result
        push!(events, row_to_event(row))
    end
    
    events
end

"""
    get_recent_events(logger::AuditLogger, n::Int=100; 
                     min_severity::EventSeverity=DEBUG)::Vector{AuditEvent}
"""
function get_recent_events(logger::AuditLogger, n::Int=100;
                          min_severity::EventSeverity=DEBUG)::Vector{AuditEvent}
    query = AuditQuery()
    query.limit = n
    query.min_severity = min_severity
    
    query_audit_log(logger, query)
end

"""
    get_events_by_user(logger::AuditLogger, user_id::UUID;
                      since::Union{DateTime,Nothing}=nothing,
                      limit::Int=100)::Vector{AuditEvent}
"""
function get_events_by_user(logger::AuditLogger, user_id::UUID;
                           since::Union{DateTime,Nothing}=nothing,
                           limit::Int=100)::Vector{AuditEvent}
    query = AuditQuery()
    query.user_ids = [user_id]
    query.start_time = since
    query.limit = limit
    
    query_audit_log(logger, query)
end

function row_to_event(row)::AuditEvent
    AuditEvent(
        UUID(row.id),
        DateTime(row.timestamp),
        EventCategory(Symbol(row.category)),
        EventSeverity(parse(Int, string(row.severity))),
        row.user_id === nothing ? nothing : UUID(row.user_id),
        row.user_name,
        row.session_id,
        row.ip_address,
        row.user_agent,
        row.action,
        row.resource_type,
        row.resource_id,
        JSON.parse(row.details),
        row.before_state === nothing ? nothing : JSON.parse(row.before_state),
        row.after_state === nothing ? nothing : JSON.parse(row.after_state),
        row.success == 1,
        row.error_message,
        row.previous_hash,
        row.event_hash
    )
end

# ============================================================================
# ANALYSIS AND REPORTING
# ============================================================================

"""
    detect_anomalies(logger::AuditLogger; hours::Int=24)::Vector{Dict{String,Any}}

Detect suspicious patterns in recent logs.
"""
function detect_anomalies(logger::AuditLogger; hours::Int=24)::Vector{Dict{String,Any}}
    since = now() - Hour(hours)
    anomalies = Dict{String,Any}[]
    
    # Check for multiple failed logins from same IP
    result = SQLite.DBInterface.execute(logger.db, """
        SELECT ip_address, COUNT(*) as count
        FROM audit_events
        WHERE category = 'AUTHENTICATION' AND success = 0 AND timestamp >= ?
        GROUP BY ip_address
        HAVING count >= 5
    """, (string(since),))
    
    for row in result
        push!(anomalies, Dict(
            "type" => "multiple_failed_logins",
            "ip_address" => row.ip_address,
            "count" => row.count,
            "severity" => "WARNING"
        ))
    end
    
    # Check for privilege escalation
    result = SQLite.DBInterface.execute(logger.db, """
        SELECT user_id, COUNT(*) as count
        FROM audit_events
        WHERE action LIKE '%escalate%' AND timestamp >= ?
        GROUP BY user_id
        HAVING count >= 3
    """, (string(since),))
    
    for row in result
        push!(anomalies, Dict(
            "type" => "frequent_escalation",
            "user_id" => row.user_id,
            "count" => row.count,
            "severity" => "NOTICE"
        ))
    end
    
    anomalies
end

"""
    generate_compliance_report(logger::AuditLogger, 
                              start_date::Date, end_date::Date)::Dict{String,Any}

Generate compliance report for date range.
"""
function generate_compliance_report(logger::AuditLogger,
                                 start_date::Date, end_date::Date)::Dict{String,Any}
    
    # Event counts by category
    result = SQLite.DBInterface.execute(logger.db, """
        SELECT category, COUNT(*) as count
        FROM audit_events
        WHERE DATE(timestamp) >= ? AND DATE(timestamp) <= ?
        GROUP BY category
    """, (string(start_date), string(end_date)))
    
    by_category = Dict{String,Int}()
    for row in result
        by_category[row.category] = row.count
    end
    
    # Failed actions
    result = SQLite.DBInterface.execute(logger.db, """
        SELECT COUNT(*) as count
        FROM audit_events
        WHERE success = 0 AND DATE(timestamp) >= ? AND DATE(timestamp) <= ?
    """, (string(start_date), string(end_date)))
    
    failed_count = 0
    for row in result
        failed_count = row.count
    end
    
    # Security events
    result = SQLite.DBInterface.execute(logger.db, """
        SELECT COUNT(*) as count
        FROM audit_events
        WHERE category = 'SECURITY_EVENT' 
        AND DATE(timestamp) >= ? AND DATE(timestamp) <= ?
    """, (string(start_date), string(end_date)))
    
    security_count = 0
    for row in result
        security_count = row.count
    end
    
    Dict(
        "period" => "$(start_date) to $(end_date)",
        "events_by_category" => by_category,
        "total_events" => sum(values(by_category)),
        "failed_actions" => failed_count,
        "security_events" => security_count,
        "integrity_verified" => verify_integrity(logger),
        "generated_at" => string(now())
    )
end

"""
    export_audit_log(logger::AuditLogger, filepath::String;
                    since::Union{DateTime,Nothing}=nothing,
                    format::String="json")::Bool
"""
function export_audit_log(logger::AuditLogger, filepath::String;
                         since::Union{DateTime,Nothing}=nothing,
                         format::String="json")::Bool
    try
        query = AuditQuery()
        query.limit = 100000  # Large limit
        
        if since !== nothing
            query.start_time = since
        end
        
        events = query_audit_log(logger, query)
        
        if format == "json"
            data = [event_to_dict(e) for e in events]
            open(filepath, "w") do f
                JSON.print(f, data)
            end
        else
            # CSV format
            open(filepath, "w") do f
                println(f, "id,timestamp,category,severity,user_id,action,resource_type,success")
                for e in events
                    println(f, "$(e.id),$(e.timestamp),$(e.category),$(e.severity),$(e.user_id),$(e.action),$(e.resource_type),$(e.success)")
                end
            end
        end
        
        @info "Audit log exported" filepath=filepath events=length(events)
        true
        
    catch e
        @error "Export failed" error=e
        false
    end
end

function event_to_dict(e::AuditEvent)::Dict{String,Any}
    Dict(
        "id" => string(e.id),
        "timestamp" => string(e.timestamp),
        "category" => string(e.category),
        "severity" => string(e.severity),
        "user_id" => e.user_id === nothing ? nothing : string(e.user_id),
        "action" => e.action,
        "resource_type" => e.resource_type,
        "success" => e.success,
        "details" => e.details
    )
end

# ============================================================================
# ALERTS
# ============================================================================

function load_alert_rules!(logger::AuditLogger)
    # Load from DB or use defaults
    result = SQLite.DBInterface.execute(logger.db, "SELECT * FROM audit_alert_rules WHERE enabled = 1")
    
    rules = Dict{String,Any}[]
    for row in result
        push!(rules, Dict(
            "name" => row.name,
            "category" => row.category,
            "severity" => row.severity,
            "action_pattern" => row.action_pattern,
            "threshold" => row.threshold_count,
            "window_minutes" => row.time_window_minutes
        ))
    end
    
    if !isempty(rules)
        logger.alert_rules = rules
    end
end

function set_alert_handler(logger::AuditLogger, handler::Function)
    push!(logger.alert_handlers, handler)
end

function check_alerts(logger::AuditLogger, event_id::UUID, category::EventCategory,
                     severity::EventSeverity, action::String, user_id::Union{UUID,Nothing})
    for rule in logger.alert_rules
        # Check if rule matches
        matches = true
        
        if get(rule, "category", nothing) !== nothing
            matches = matches && (string(category) == rule["category"])
        end
        
        if get(rule, "severity", nothing) !== nothing
            matches = matches && (string(severity) == rule["severity"])
        end
        
        if get(rule, "action_pattern", nothing) !== nothing
            pattern = rule["action_pattern"]
            if startswith(pattern, "%") && endswith(pattern, "%")
                matches = matches && occursin(pattern[2:end-1], action)
            else
                matches = matches && (action == pattern)
            end
        end
        
        if matches
            # Check threshold
            since = now() - Minute(get(rule, "window_minutes", 10))
            
            result = SQLite.DBInterface.execute(logger.db, """
                SELECT COUNT(*) as count FROM audit_events
                WHERE timestamp >= ? AND action = ?
            """, (string(since), action))
            
            count = 0
            for row in result
                count = row.count
            end
            
            if count >= get(rule, "threshold", 1)
                # Trigger alert
                alert = Dict(
                    "rule_name" => rule["name"],
                    "event_id" => string(event_id),
                    "user_id" => user_id === nothing ? nothing : string(user_id),
                    "action" => action,
                    "count" => count,
                    "threshold" => rule["threshold"],
                    "timestamp" => string(now())
                )
                
                for handler in logger.alert_handlers
                    try
                        handler(alert)
                    catch e
                        @warn "Alert handler failed" error=e
                    end
                end
                
                @warn "Audit alert triggered" rule=rule["name"] action=action count=count
            end
        end
    end
end

function get_alert_rules(logger::AuditLogger)::Vector{Dict{String,Any}}
    logger.alert_rules
end

# ============================================================================
# MAINTENANCE
# ============================================================================

"""
    rotate_logs(logger::AuditLogger; keep_days::Int=365)::Bool

Archive old log entries and remove from active database.
"""
function rotate_logs(logger::AuditLogger; keep_days::Int=365)::Bool
    cutoff = now() - Day(keep_days)
    
    # Export old logs first
    archive_path = joinpath(@__DIR__, "..", "..", "logs", "audit_archive_$(Dates.format(today(), "yyyy-mm-dd")).json")
    
    if export_audit_log(logger, archive_path; since=nothing, format="json")
        # Delete old entries
        SQLite.execute(logger.db, 
            "DELETE FROM audit_events WHERE timestamp < ?", (string(cutoff),))
        
        deleted = SQLite.changes(logger.db)
        @info "Log rotation complete" deleted=deleted archive=archive_path
        
        return true
    end
    
    false
end

end # module AuditLogger
