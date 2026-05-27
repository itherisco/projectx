"""
CalendarClient — Google Calendar integration for Itheris

Provides:
- Google Calendar API (OAuth2, CRUD operations)
- Event scheduling and reminders
- Free/busy queries
- Recurring event support
- Calendar sharing
"""

module CalendarClient

using HTTP
using JSON
using Dates
using UUIDs
using Logging
using SQLite

export
    # Types
    CalendarConfig, Calendar, CalendarEvent, EventAttendee,
    CalendarClient, EventRecurrence, Reminder,
    # Configuration
    CalendarProvider,
    # Authentication
    authenticate_calendar!, refresh_calendar_token!, is_calendar_authenticated,
    # Calendars
    list_calendars, get_calendar, create_calendar, delete_calendar,
    # Events
    list_events, get_event, create_event!, update_event!, delete_event!,
    quick_add_event, import_event,
    # Scheduling
    check_freebusy, find_available_slots, schedule_meeting,
    # Reminders
    set_reminder, list_reminders, dismiss_reminder,
    # Recurrence
    build_recurrence_rule, parse_recurrence_rule,
    # Notifications
    watch_calendar, stop_watching,
    # Batch
    batch_create, batch_update, batch_delete

# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    CalendarProvider — Supported calendar providers
"""
@enum CalendarProvider google_calendar outlook_calendar apple_calendar caldav

"""
    CalendarConfig — Calendar configuration
"""
mutable struct CalendarConfig
    provider::CalendarProvider
    
    # Google Calendar settings
    google_client_id::String
    google_client_secret::String
    google_redirect_uri::String
    google_access_token::String
    google_refresh_token::String
    google_token_expiry::DateTime
    
    # General
    database_path::String
    default_timezone::String
    default_reminder_minutes::Vector{Int}
    working_hours::Tuple{Int,Int}  # Start, end hour (24h format)
    working_days::Vector{Int}  # 1=Monday, 7=Sunday
end

"""
    default_calendar_config() -> CalendarConfig

Create default calendar configuration from environment.
"""
function default_calendar_config()::CalendarConfig
    CalendarConfig(
        google_calendar,
        get(ENV, "GOOGLE_CLIENT_ID", ""),
        get(ENV, "GOOGLE_CLIENT_SECRET", ""),
        "http://127.0.0.1:8080/oauth/callback",
        "",
        get(ENV, "GOOGLE_REFRESH_TOKEN", ""),
        DateTime(1),
        
        joinpath(@__DIR__, "..", "..", "persistence", "calendar.db"),
        get(ENV, "TIMEZONE", "America/New_York"),
        [15, 60],  # 15 min and 1 hour before
        (9, 17),   # 9 AM to 5 PM
        [1, 2, 3, 4, 5]  # Monday-Friday
    )
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    EventAttendee — Calendar event attendee
"""
struct EventAttendee
    email::String
    display_name::String
    optional::Bool
    response_status::Symbol  # :needs_action, :declined, :tentative, :accepted
    comment::Union{String,Nothing}
end

"""
    EventRecurrence — Event recurrence rule (RRULE)
"""
struct EventRecurrence
    frequency::Symbol  # :daily, :weekly, :monthly, :yearly
    interval::Int
    count::Union{Int,Nothing}
    until::Union{DateTime,Nothing}
    by_day::Vector{String}  # ["MO", "WE", "FR"]
    by_month::Vector{Int}
    by_month_day::Vector{Int}
    by_set_pos::Vector{Int}  # For "first Monday", etc.
    week_start::String  # "MO"
end

"""
    Reminder — Event reminder
"""
struct Reminder
    method::Symbol  # :popup, :email, :sms
    minutes::Int
end

"""
    CalendarEvent — Calendar event
"""
struct CalendarEvent
    id::String
    calendar_id::String
    summary::String
    description::String
    location::Union{String,Nothing}
    
    start_time::DateTime
    end_time::DateTime
    timezone::String
    all_day::Bool
    
    attendees::Vector{EventAttendee}
    organizer::Union{EventAttendee,Nothing}
    
    recurrence::Union{EventRecurrence,Nothing}
    recurring_event_id::Union{String,Nothing}
    original_start_time::Union{DateTime,Nothing}
    
    reminders::Vector{Reminder}
    color_id::Union{String,Nothing}
    visibility::Symbol  # :default, :public, :private, :confidential
    status::Symbol  # :confirmed, :tentative, :cancelled
    
    created_at::DateTime
    updated_at::DateTime
    creator_email::String
    html_link::String
    hangout_link::Union{String,Nothing}
    attachments::Vector{Dict{String,Any}}
end

"""
    Calendar — Calendar metadata
"""
struct Calendar
    id::String
    summary::String
    description::Union{String,Nothing}
    location::Union{String,Nothing}
    timezone::String
    is_primary::Bool
    is_owned::Bool
    access_role::String
    background_color::Union{String,Nothing}
    foreground_color::Union{String,Nothing}
end

"""
    FreeBusySlot — Free/busy time slot
"""
struct FreeBusySlot
    start_time::DateTime
    end_time::DateTime
    busy_type::String  # "busy", "tentative", etc.
end

"""
    CalendarClient — Google Calendar API client
"""
mutable struct CalendarClient
    config::CalendarConfig
    authenticated::Bool
    cache_db::Union{SQLite.DB,Nothing}
    refresh_failed::Bool  # Circuit-breaker: prevent repeated refresh attempts
end

# ============================================================================
# AUTHENTICATION
# ============================================================================

"""
    CalendarClient(config::CalendarConfig) -> CalendarClient

Create calendar client with configuration.
"""
function CalendarClient(config::CalendarConfig)::CalendarClient
    # Initialize cache database
    db = SQLite.DB(config.database_path)
    
    # Create tables
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS calendar_cache (
            event_id TEXT PRIMARY KEY,
            calendar_id TEXT,
            summary TEXT,
            start_time TEXT,
            end_time TEXT,
            cached_at TEXT
        )
    """)
    
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS reminder_notifications (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            event_id TEXT,
            notify_at TEXT,
            notified INTEGER DEFAULT 0
        )
""")
     
    client = CalendarClient(config, false, db, false)
     
    client
end

"""
    get_calendar_auth_url(client::CalendarClient) -> String

Get Google OAuth2 authorization URL.
"""
function get_calendar_auth_url(client::CalendarClient)::String
    scopes = "https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/calendar.events"
    
    "https://accounts.google.com/o/oauth2/v2/auth?" *
    "client_id=$(client.config.google_client_id)&" *
    "redirect_uri=$(client.config.google_redirect_uri)&" *
    "response_type=code&" *
    "scope=$(HTTP.escapeuri(scopes))&" *
    "access_type=offline&" *
    "prompt=consent"
end

"""
    authenticate_calendar!(client::CalendarClient, auth_code::String) -> Bool
"""
function authenticate_calendar!(client::CalendarClient, auth_code::String)::Bool
    # SECURITY: Skip in offline mode
    offline = lowercase(get(ENV, "ITHERIS_OFFLINE_MODE", "0")) in ["1", "true", "yes"] ||
              lowercase(get(ENV, "JULIA_OFFLINE", "0")) in ["1", "true", "yes"]
    
    if offline
        @info "Calendar authentication skipped - offline mode enabled"
        return false
    end
    
    url = "https://oauth2.googleapis.com/token"
    
    body = JSON.json(Dict(
        "code" => auth_code,
        "client_id" => client.config.google_client_id,
        "client_secret" => client.config.google_client_secret,
        "redirect_uri" => client.config.google_redirect_uri,
        "grant_type" => "authorization_code"
    ))
    
    try
        response = HTTP.post(url, ["Content-Type" => "application/json"], body; timeout=30.0)
        result = JSON.parse(String(response.body))
        
        client.config.google_access_token = result["access_token"]
        client.config.google_refresh_token = get(result, "refresh_token", "")
        expires_in = get(result, "expires_in", 3600)
        client.config.google_token_expiry = now() + Second(expires_in)
        client.authenticated = true
        
        @info "Calendar authentication successful"
        return true
        
    catch e
        @error "Calendar authentication failed" error=e
        return false
    end
end

"""
    refresh_calendar_token!(client::CalendarClient) -> Bool
"""
function refresh_calendar_token!(client::CalendarClient)::Bool
    # SECURITY: Skip in offline mode
    offline = lowercase(get(ENV, "ITHERIS_OFFLINE_MODE", "0")) in ["1", "true", "yes"] ||
              lowercase(get(ENV, "JULIA_OFFLINE", "0")) in ["1", "true", "yes"]
    
    if offline
        @info "Calendar token refresh skipped - offline mode enabled"
        return false
    end
    
    isempty(client.config.google_refresh_token) && return false
    
    url = "https://oauth2.googleapis.com/token"
    
    body = JSON.json(Dict(
        "refresh_token" => client.config.google_refresh_token,
        "client_id" => client.config.google_client_id,
        "client_secret" => client.config.google_client_secret,
        "grant_type" => "refresh_token"
    ))
    
    try
        response = HTTP.post(url, ["Content-Type" => "application/json"], body; timeout=30.0)
        result = JSON.parse(String(response.body))
        
        client.config.google_access_token = result["access_token"]
        expires_in = get(result, "expires_in", 3600)
        client.config.google_token_expiry = now() + Second(expires_in)
        client.authenticated = true
        
        return true
    catch e
        @error "Calendar token refresh failed" error=e
        client.authenticated = false
        return false
    end
end

"""
    is_calendar_authenticated(client::CalendarClient) -> Bool
"""
function is_calendar_authenticated(client::CalendarClient)::Bool
    if !client.authenticated
        isempty(client.config.google_refresh_token) && return false
        # Circuit-breaker: don't retry refresh if already failed
        client.refresh_failed && return false
        result = refresh_calendar_token!(client)
        !result && (client.refresh_failed = true)
        return result
    end
    
    if now() > client.config.google_token_expiry
        return refresh_calendar_token!(client)
    end
    
    return true
end

"""
    ensure_calendar_auth!(client::CalendarClient)
"""
function ensure_calendar_auth!(client::CalendarClient)
    !is_calendar_authenticated(client) && error("Calendar authentication required")
end

"""
    calendar_auth_headers(client::CalendarClient) -> Vector{Pair{String,String}}
"""
function calendar_auth_headers(client::CalendarClient)::Vector{Pair{String,String}}
    ensure_calendar_auth!(client)
    [
        "Authorization" => "Bearer $(client.config.google_access_token)",
        "Content-Type" => "application/json"
    ]
end

# ============================================================================
# CALENDAR OPERATIONS
# ============================================================================

"""
    list_calendars(client::CalendarClient; min_access_role::String="owner") -> Vector{Calendar}

List user's calendars.
"""
function list_calendars(client::CalendarClient; min_access_role::String="owner")::Vector{Calendar}
    ensure_calendar_auth!(client)
    
    url = "https://www.googleapis.com/calendar/v3/users/me/calendarList?minAccessRole=$min_access_role"
    
    response = HTTP.get(url, calendar_auth_headers(client); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    calendars = Calendar[]
    for item in get(result, "items", [])
        push!(calendars, Calendar(
            get(item, "id", ""),
            get(item, "summary", ""),
            get(item, "description", nothing),
            get(item, "location", nothing),
            get(item, "timeZone", "UTC"),
            get(item, "primary", false),
            get(item, "accessRole", "") in ["owner", "writer"],
            get(item, "accessRole", ""),
            get(item, "backgroundColor", nothing),
            get(item, "foregroundColor", nothing)
        ))
    end
    
    calendars
end

"""
    get_calendar(client::CalendarClient, calendar_id::String) -> Calendar
"""
function get_calendar(client::CalendarClient, calendar_id::String)::Calendar
    ensure_calendar_auth!(client)
    
    # Handle primary calendar
    calendar_id = HTTP.escapeuri(calendar_id)
    
    url = "https://www.googleapis.com/calendar/v3/calendars/$calendar_id"
    
    response = HTTP.get(url, calendar_auth_headers(client); timeout=30.0)
    item = JSON.parse(String(response.body))
    
    Calendar(
        get(item, "id", ""),
        get(item, "summary", ""),
        get(item, "description", nothing),
        get(item, "location", nothing),
        get(item, "timeZone", "UTC"),
        get(item, "id", "") == "primary",
        true,
        "owner",
        nothing,
        nothing
    )
end

"""
    create_calendar(client::CalendarClient, summary::String;
                     description::String="", timezone::String="") -> Calendar
"""
function create_calendar(client::CalendarClient, summary::String;
                         description::String="", timezone::String="")::Calendar
    ensure_calendar_auth!(client)
    
    url = "https://www.googleapis.com/calendar/v3/calendars"
    
    body = Dict("summary" => summary)
    !isempty(description) && (body["description"] = description)
    !isempty(timezone) && (body["timeZone"] = timezone)
    
    response = HTTP.post(url, calendar_auth_headers(client), JSON.json(body); timeout=30.0)
    item = JSON.parse(String(response.body))
    
    Calendar(
        get(item, "id", ""),
        get(item, "summary", ""),
        get(item, "description", nothing),
        nothing,
        get(item, "timeZone", "UTC"),
        false,
        true,
        "owner",
        nothing,
        nothing
    )
end

"""
    delete_calendar(client::CalendarClient, calendar_id::String)
"""
function delete_calendar(client::CalendarClient, calendar_id::String)
    ensure_calendar_auth!(client)
    
    calendar_id = HTTP.escapeuri(calendar_id)
    url = "https://www.googleapis.com/calendar/v3/calendars/$calendar_id"
    
    HTTP.delete(url, calendar_auth_headers(client); timeout=30.0)
end

# ============================================================================
# EVENT OPERATIONS
# ============================================================================

"""
    list_events(client::CalendarClient, calendar_id::String;
                time_min::Union{DateTime,Nothing}=nothing,
                time_max::Union{DateTime,Nothing}=nothing,
                query::String="",
                max_results::Int=250) -> Vector{CalendarEvent}

List events from calendar.
"""
function list_events(client::CalendarClient, calendar_id::String;
                    time_min::Union{DateTime,Nothing}=nothing,
                    time_max::Union{DateTime,Nothing}=nothing,
                    query::String="",
                    max_results::Int=250)::Vector{CalendarEvent}
    ensure_calendar_auth!(client)
    
    calendar_id = HTTP.escapeuri(calendar_id)
    
    params = String[]
    push!(params, "maxResults=$max_results")
    push!(params, "orderBy=startTime")
    push!(params, "singleEvents=true")
    
    if time_min !== nothing
        push!(params, "timeMin=$(format_datetime(time_min))")
    end
    
    if time_max !== nothing
        push!(params, "timeMax=$(format_datetime(time_max))")
    end
    
    !isempty(query) && push!(params, "q=$(HTTP.escapeuri(query))")
    
    url = "https://www.googleapis.com/calendar/v3/calendars/$calendar_id/events?$(join(params, '&'))"
    
    response = HTTP.get(url, calendar_auth_headers(client); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    events = CalendarEvent[]
    for item in get(result, "items", [])
        try
            push!(events, parse_event(item, calendar_id))
        catch e
            @warn "Failed to parse event" error=e
        end
    end
    
    events
end

"""
    get_event(client::CalendarClient, calendar_id::String, event_id::String) -> CalendarEvent
"""
function get_event(client::CalendarClient, calendar_id::String, event_id::String)::CalendarEvent
    ensure_calendar_auth!(client)
    
    calendar_id = HTTP.escapeuri(calendar_id)
    event_id = HTTP.escapeuri(event_id)
    
    url = "https://www.googleapis.com/calendar/v3/calendars/$calendar_id/events/$event_id"
    
    response = HTTP.get(url, calendar_auth_headers(client); timeout=30.0)
    item = JSON.parse(String(response.body))
    
    parse_event(item, calendar_id)
end

"""
    create_event!(client::CalendarClient, calendar_id::String, event::CalendarEvent) -> CalendarEvent
"""
function create_event!(client::CalendarClient, calendar_id::String, event::CalendarEvent)::CalendarEvent
    ensure_calendar_auth!(client)
    
    calendar_id = HTTP.escapeuri(calendar_id)
    url = "https://www.googleapis.com/calendar/v3/calendars/$calendar_id/events"
    
    body = build_event_body(event)
    
    response = HTTP.post(url, calendar_auth_headers(client), JSON.json(body); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    # Store reminder in local DB
    if client.cache_db !== nothing && !isempty(event.reminders)
        for reminder in event.reminders
            notify_time = event.start_time - Minute(reminder.minutes)
            if notify_time > now()
                SQLite.execute(client.cache_db, """
                    INSERT INTO reminder_notifications (event_id, notify_at)
                    VALUES (?, ?)
                """, (result["id"], string(notify_time)))
            end
        end
    end
    
    parse_event(result, calendar_id)
end

"""
    quick_add_event(client::CalendarClient, calendar_id::String, text::String) -> CalendarEvent

Quick add event using natural language.
"""
function quick_add_event(client::CalendarClient, calendar_id::String, text::String)::CalendarEvent
    ensure_calendar_auth!(client)
    
    calendar_id = HTTP.escapeuri(calendar_id)
    url = "https://www.googleapis.com/calendar/v3/calendars/$calendar_id/events/quickAdd"
    
    body = JSON.json(Dict("text" => text))
    
    response = HTTP.post(url, calendar_auth_headers(client), body; timeout=30.0)
    result = JSON.parse(String(response.body))
    
    parse_event(result, calendar_id)
end

"""
    update_event!(client::CalendarClient, calendar_id::String, event::CalendarEvent) -> CalendarEvent
"""
function update_event!(client::CalendarClient, calendar_id::String, event::CalendarEvent)::CalendarEvent
    ensure_calendar_auth!(client)
    
    calendar_id = HTTP.escapeuri(calendar_id)
    event_id = HTTP.escapeuri(event.id)
    
    url = "https://www.googleapis.com/calendar/v3/calendars/$calendar_id/events/$event_id"
    
    body = build_event_body(event)
    
    response = HTTP.put(url, calendar_auth_headers(client), JSON.json(body); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    parse_event(result, calendar_id)
end

"""
    delete_event!(client::CalendarClient, calendar_id::String, event_id::String)
"""
function delete_event!(client::CalendarClient, calendar_id::String, event_id::String)
    ensure_calendar_auth!(client)
    
    calendar_id = HTTP.escapeuri(calendar_id)
    event_id = HTTP.escapeuri(event_id)
    
    url = "https://www.googleapis.com/calendar/v3/calendars/$calendar_id/events/$event_id"
    
    HTTP.delete(url, calendar_auth_headers(client); timeout=30.0)
end

# ============================================================================
# PARSING AND BUILDING
# ============================================================================

"""
    parse_event(item::Dict{String,Any}, calendar_id::String) -> CalendarEvent
"""
function parse_event(item::Dict{String,Any}, calendar_id::String)::CalendarEvent
    # Parse start/end times
    start_data = get(item, "start", Dict{String,Any}())
    end_data = get(item, "end", Dict{String,Any}())
    
    all_day = haskey(start_data, "date")
    
    if all_day
        start_time = DateTime(get(start_data, "date", "1970-01-01"))
        end_time = DateTime(get(end_data, "date", "1970-01-01"))
        timezone = ""
    else
        start_time = parse_datetime(get(start_data, "dateTime", "1970-01-01T00:00:00Z"))
        end_time = parse_datetime(get(end_data, "dateTime", "1970-01-01T00:00:00Z"))
        timezone = get(start_data, "timeZone", "UTC")
    end
    
    # Parse attendees
    attendees = EventAttendee[]
    for a in get(item, "attendees", [])
        push!(attendees, EventAttendee(
            get(a, "email", ""),
            get(a, "displayName", ""),
            get(a, "optional", false),
            Symbol(replace(get(a, "responseStatus", "needsAction"), "-" => "_")),
            get(a, "comment", nothing)
        ))
    end
    
    # Parse organizer
    org_data = get(item, "organizer", nothing)
    organizer = org_data !== nothing ? EventAttendee(
        get(org_data, "email", ""),
        get(org_data, "displayName", ""),
        false,
        :accepted,
        nothing
    ) : nothing
    
    # Parse reminders
    reminders_data = get(item, "reminders", Dict{String,Any}())
    use_default = get(reminders_data, "useDefault", false)
    
    reminders = Reminder[]
    if use_default
        # Would need to fetch default reminders from calendar settings
        reminders = [Reminder(:popup, 15)]
    else
        for r in get(reminders_data, "overrides", [])
            method = get(r, "method", "popup")
            method_sym = method == "email" ? :email : method == "sms" ? :sms : :popup
            push!(reminders, Reminder(method_sym, get(r, "minutes", 15)))
        end
    end
    
    # Parse recurrence
    recurrence = nothing
    if haskey(item, "recurrence")
        for rule in item["recurrence"]
            if startswith(rule, "RRULE:")
                recurrence = parse_recurrence_rule(replace(rule, "RRULE:" => ""))
                break
            end
        end
    end
    
    # Parse attachments
    attachments = Dict{String,Any}[]
    for a in get(item, "attachments", [])
        push!(attachments, Dict(
            "fileUrl" => get(a, "fileUrl", ""),
            "title" => get(a, "title", ""),
            "mimeType" => get(a, "mimeType", "")
        ))
    end
    
    CalendarEvent(
        get(item, "id", ""),
        calendar_id,
        get(item, "summary", ""),
        get(item, "description", ""),
        get(item, "location", nothing),
        
        start_time,
        end_time,
        timezone,
        all_day,
        
        attendees,
        organizer,
        
        recurrence,
        get(item, "recurringEventId", nothing),
        haskey(item, "originalStartTime") ? parse_datetime(get(item["originalStartTime"], "dateTime", "")) : nothing,
        
        reminders,
        get(item, "colorId", nothing),
        Symbol(get(item, "visibility", "default")),
        Symbol(get(item, "status", "confirmed")),
        
        parse_datetime(get(item, "created", "1970-01-01T00:00:00Z")),
        parse_datetime(get(item, "updated", "1970-01-01T00:00:00Z")),
        get(get(item, "creator", Dict()), "email", ""),
        get(item, "htmlLink", ""),
        get(item, "hangoutLink", nothing),
        attachments
    )
end

"""
    build_event_body(event::CalendarEvent) -> Dict{String,Any}
"""
function build_event_body(event::CalendarEvent)::Dict{String,Any}
    body = Dict{String,Any}()
    
    body["summary"] = event.summary
    !isempty(event.description) && (body["description"] = event.description)
    event.location !== nothing && (body["location"] = event.location)
    
    # Start/end
    if event.all_day
        date_fmt = dateformat"YYYY-mm-dd"
        body["start"] = Dict("date" => Dates.format(event.start_time, date_fmt))
        body["end"] = Dict("date" => Dates.format(event.end_time, date_fmt))
    else
        body["start"] = Dict(
            "dateTime" => format_datetime(event.start_time),
            "timeZone" => event.timezone
        )
        body["end"] = Dict(
            "dateTime" => format_datetime(event.end_time),
            "timeZone" => event.timezone
        )
    end
    
    # Attendees
    if !isempty(event.attendees)
        body["attendees"] = [
            Dict(
                "email" => a.email,
                "displayName" => a.display_name,
                "optional" => a.optional
            ) for a in event.attendees
        ]
    end
    
    # Recurrence
    if event.recurrence !== nothing
        body["recurrence"] = ["RRULE:$(build_recurrence_rule(event.recurrence))"]
    end
    
    # Reminders
    if !isempty(event.reminders)
        body["reminders"] = Dict(
            "useDefault" => false,
            "overrides" => [
                Dict("method" => string(r.method), "minutes" => r.minutes)
                for r in event.reminders
            ]
        )
    end
    
    # Visibility
    if event.visibility != :default
        body["visibility"] = string(event.visibility)
    end
    
    body
end

# ============================================================================
# RECURRENCE RULES
# ============================================================================

"""
    build_recurrence_rule(rrule::EventRecurrence) -> String

Build RRULE string from recurrence struct.
"""
function build_recurrence_rule(rrule::EventRecurrence)::String
    parts = String[]
    
    push!(parts, "FREQ=$(uppercase(string(rrule.frequency)))")
    
    rrule.interval > 1 && push!(parts, "INTERVAL=$(rrule.interval)")
    
    if rrule.count !== nothing
        push!(parts, "COUNT=$(rrule.count)")
    elseif rrule.until !== nothing
        push!(parts, "UNTIL=$(format_datetime(rrule.until))")
    end
    
    !isempty(rrule.by_day) && push!(parts, "BYDAY=$(join(rrule.by_day, ','))")
    !isempty(rrule.by_month) && push!(parts, "BYMONTH=$(join(rrule.by_month, ','))")
    !isempty(rrule.by_month_day) && push!(parts, "BYMONTHDAY=$(join(rrule.by_month_day, ','))")
    !isempty(rrule.by_set_pos) && push!(parts, "BYSETPOS=$(join(rrule.by_set_pos, ','))")
    
    !isempty(rrule.week_start) && rrule.week_start != "MO" && push!(parts, "WKST=$(rrule.week_start)")
    
    join(parts, ";")
end

"""
    parse_recurrence_rule(rule::String) -> EventRecurrence
"""
function parse_recurrence_rule(rule::String)::EventRecurrence
    parts = Dict{String,String}()
    
    for part in split(rule, ';')
        kv = split(part, '=')
        length(kv) == 2 && (parts[kv[1]] = kv[2])
    end
    
    freq_str = get(parts, "FREQ", "DAILY")
    frequency = Symbol(lowercase(freq_str))
    
    interval = parse(Int, get(parts, "INTERVAL", "1"))
    
    count = haskey(parts, "COUNT") ? parse(Int, parts["COUNT"]) : nothing
    until = haskey(parts, "UNTIL") ? parse_datetime(parts["UNTIL"]) : nothing
    
    by_day = haskey(parts, "BYDAY") ? split(parts["BYDAY"], ',') : String[]
    by_month = haskey(parts, "BYMONTH") ? parse.(Int, split(parts["BYMONTH"], ',')) : Int[]
    by_month_day = haskey(parts, "BYMONTHDAY") ? parse.(Int, split(parts["BYMONTHDAY"], ',')) : Int[]
    by_set_pos = haskey(parts, "BYSETPOS") ? parse.(Int, split(parts["BYSETPOS"], ',')) : Int[]
    week_start = get(parts, "WKST", "MO")
    
    EventRecurrence(frequency, interval, count, until, by_day, by_month, by_month_day, by_set_pos, week_start)
end

# ============================================================================
# FREE/BUSY AND SCHEDULING
# ============================================================================

"""
    check_freebusy(client::CalendarClient, calendar_id::String,
                  time_min::DateTime, time_max::DateTime) -> Vector{FreeBusySlot}

Check free/busy information for calendar.
"""
function check_freebusy(client::CalendarClient, calendar_id::String,
                       time_min::DateTime, time_max::DateTime)::Vector{FreeBusySlot}
    ensure_calendar_auth!(client)
    
    url = "https://www.googleapis.com/calendar/v3/freeBusy"
    
    body = JSON.json(Dict(
        "timeMin" => format_datetime(time_min),
        "timeMax" => format_datetime(time_max),
        "timeZone" => client.config.default_timezone,
        "items" => [Dict("id" => calendar_id)]
    ))
    
    response = HTTP.post(url, calendar_auth_headers(client), body; timeout=30.0)
    result = JSON.parse(String(response.body))
    
    slots = FreeBusySlot[]
    
    calendars = get(result, "calendars", Dict{String,Any}())
    cal_data = get(calendars, calendar_id, Dict{String,Any}())
    
    for busy in get(cal_data, "busy", [])
        push!(slots, FreeBusySlot(
            parse_datetime(get(busy, "start", "")),
            parse_datetime(get(busy, "end", "")),
            "busy"
        ))
    end
    
    slots
end

"""
    find_available_slots(client::CalendarClient, calendar_id::String,
                        duration_minutes::Int,
                        time_min::DateTime, time_max::DateTime;
                        max_results::Int=10) -> Vector{Tuple{DateTime,DateTime}}

Find available time slots in a range.
"""
function find_available_slots(client::CalendarClient, calendar_id::String,
                             duration_minutes::Int,
                             time_min::DateTime, time_max::DateTime;
                             max_results::Int=10)::Vector{Tuple{DateTime,DateTime}}
    
    # Get busy slots
    busy_slots = check_freebusy(client, calendar_id, time_min, time_max)
    
    # Find gaps
    available = Tuple{DateTime,DateTime}[]
    current = time_min
    duration = Minute(duration_minutes)
    
    for slot in busy_slots
        # Check if there's a gap before this busy slot
        if current + duration <= slot.start_time
            push!(available, (current, slot.start_time))
            length(available) >= max_results && break
        end
        
        current = max(current, slot.end_time)
    end
    
    # Check final gap
    if length(available) < max_results && current + duration <= time_max
        push!(available, (current, time_max))
    end
    
    # Filter slots that are too short
    filter(s -> (s[2] - s[1]) >= duration, available)
end

"""
    schedule_meeting(client::CalendarClient, calendar_id::String,
                    summary::String, attendees::Vector{EventAttendee},
                    duration_minutes::Int,
                    preferred_start::DateTime, preferred_end::DateTime;
                    find_alternatives::Bool=true) -> Union{CalendarEvent,Nothing}

Schedule a meeting finding available slot.
"""
function schedule_meeting(client::CalendarClient, calendar_id::String,
                         summary::String, attendees::Vector{EventAttendee},
                         duration_minutes::Int,
                         preferred_start::DateTime, preferred_end::DateTime;
                         find_alternatives::Bool=true)::Union{CalendarEvent,Nothing}
    
    # Try preferred time first
    available = find_available_slots(client, calendar_id, duration_minutes,
                                    preferred_start, preferred_end, max_results=1)
    
    if !isempty(available)
        slot = available[1]
        
        event = CalendarEvent(
            "", calendar_id, summary, "", nothing,
            slot[1], slot[1] + Minute(duration_minutes),
            client.config.default_timezone, false,
            attendees, nothing,
            nothing, nothing, nothing,
            [Reminder(:popup, 15)],
            nothing, :default, :confirmed,
            now(), now(), "", "", nothing, Dict{String,Any}[]
        )
        
        return create_event!(client, calendar_id, event)
    elseif find_alternatives
        # Look for alternatives within next 7 days
        extended_end = preferred_end + Day(7)
        alternatives = find_available_slots(client, calendar_id, duration_minutes,
                                          preferred_start, extended_end, max_results=5)
        
        if !isempty(alternatives)
            # Return the first alternative as a proposal
            # (caller would need to confirm with attendees)
            @info "Found alternative meeting time" time=alternatives[1]
            return nothing  # Would need confirmation flow
        end
    end
    
    nothing
end

# ============================================================================
# REMINDERS
# ============================================================================

"""
    check_pending_reminders(client::CalendarClient) -> Vector{Dict{String,Any}}

Check for reminders that need to be sent.
"""
function check_pending_reminders(client::CalendarClient)::Vector{Dict{String,Any}}
    client.cache_db === nothing && return Dict{String,Any}[]
    
    result = SQLite.DBInterface.execute(client.cache_db, """
        SELECT r.*, c.summary, c.start_time 
        FROM reminder_notifications r
        JOIN calendar_cache c ON r.event_id = c.event_id
        WHERE r.notified = 0 AND r.notify_at <= ?
    """, (string(now()),))
    
    reminders = Dict{String,Any}[]
    for row in result
        push!(reminders, Dict(
            "id" => row.id,
            "event_id" => row.event_id,
            "summary" => row.summary,
            "start_time" => row.start_time
        ))
    end
    
    reminders
end

"""
    dismiss_reminder(client::CalendarClient, reminder_id::Int)
"""
function dismiss_reminder(client::CalendarClient, reminder_id::Int)
    client.cache_db === nothing && return
    
    SQLite.execute(client.cache_db, """
        UPDATE reminder_notifications SET notified = 1 WHERE id = ?
    """, (reminder_id,))
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    format_datetime(dt::DateTime) -> String

Format datetime in RFC 3339 format.
"""
function format_datetime(dt::DateTime)::String
    Dates.format(dt, dateformat"YYYY-mm-ddTHH:MM:SS\Z")
end

"""
    parse_datetime(str::String) -> DateTime

Parse RFC 3339 datetime string.
"""
function parse_datetime(str::String)::DateTime
    try
        # Handle various formats
        if endswith(str, 'Z')
            DateTime(str[1:end-1], dateformat"YYYY-mm-ddTHH:MM:SS")
        elseif contains(str, '+')
            DateTime(split(str, '+')[1], dateformat"YYYY-mm-ddTHH:MM:SS")
        else
            DateTime(str, dateformat"YYYY-mm-ddTHH:MM:SS")
        end
    catch
        now()
    end
end

# ============================================================================
# BATCH OPERATIONS
# ============================================================================

"""
    batch_create(client::CalendarClient, calendar_id::String, events::Vector{CalendarEvent})
"""
function batch_create(client::CalendarClient, calendar_id::String, events::Vector{CalendarEvent})
    for event in events
        try
            create_event!(client, calendar_id, event)
            sleep(0.1)  # Rate limiting
        catch e
            @warn "Failed to create event" summary=event.summary error=e
        end
    end
end

"""
    batch_update(client::CalendarClient, calendar_id::String, events::Vector{CalendarEvent})
"""
function batch_update(client::CalendarClient, calendar_id::String, events::Vector{CalendarEvent})
    for event in events
        try
            update_event!(client, calendar_id, event)
            sleep(0.1)
        catch e
            @warn "Failed to update event" id=event.id error=e
        end
    end
end

"""
    batch_delete(client::CalendarClient, calendar_id::String, event_ids::Vector{String})
"""
function batch_delete(client::CalendarClient, calendar_id::String, event_ids::Vector{String})
    for id in event_ids
        try
            delete_event!(client, calendar_id, id)
            sleep(0.1)
        catch e
            @warn "Failed to delete event" id=id error=e
        end
    end
end

end # module CalendarClient
