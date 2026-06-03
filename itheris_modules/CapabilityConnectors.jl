# capabilities/connectors/CapabilityConnectors.jl
# Real-world API connectors that plug into the Itheris capability registry.
# Each connector exposes:
#   - metadata()  → CapabilityMetadata (cost, risk, reversibility)
#   - execute(args, api_key) → CapabilityResult
#
# UPGRADE 2.1: OAuth tokens now route through Rust Warden via ZMQ IPC.
# Tokens are stored in AES-256-GCM encrypted vault and never leave Rust memory.
# This is the "Warden-Proxy Pattern" for secure capability execution.

module CapabilityConnectors

using HTTP, JSON, Dates, Base64

export GoogleCalendar, GmailConnector, WeatherConnector, WebSearchConnector
export CapabilityMetadata, CapabilityResult
export execute, metadata

# ═══════════════════════════════════════════════════════════════════════════
# SHARED TYPES
# ═══════════════════════════════════════════════════════════════════════════

struct CapabilityMetadata
    name::String
    description::String
    cost::Float32
    risk::Float32
    reversible::Bool
    required_trust::Int
    arg_schema::Dict{String,String}
end

struct CapabilityResult
    success::Bool
    data::Dict{String,Any}
    error::String
    executed_at::DateTime
end

ok(data)  = CapabilityResult(true,  data, "",  now())
err(msg)  = CapabilityResult(false, Dict(), msg, now())

# ═══════════════════════════════════════════════════════════════════════════
# WARDEN PROXY PATTERN - Secure Intent Dispatch
# ═══════════════════════════════════════════════════════════════════════════

"""
    dispatch_to_warden(intent::String, payload::Dict) → Dict

Send a JSON intent to the Rust Warden over ZMQ. The Warden holds OAuth tokens
in encrypted memory and executes the API call, returning sanitized data.

This ensures cognitive kernel cannot access raw credentials.
"""
function dispatch_to_warden(intent::String, payload::Dict)::Dict
    zmq_socket = get(ENV, "ITHERIS_ZMQ_INTENTS_SOCKET", "tcp://127.0.0.1:5555")
    
    intent_request = Dict("intent" => intent, "payload" => payload)
    
    try
        req_json = JSON.json(intent_request)
        
        # ZMQ is loaded in the main scope via run.jl
        if isdefined(Main, :ZMQ)
            ctx = Main.ZMQ.Context()
            sock = Main.ZMQ.Socket(ctx, Main.ZMQ.REQ)
            Main.ZMQ.connect(sock, zmq_socket)
            Main.ZMQ.set_timeout(sock, 5000)
            Main.ZMQ.send(sock, req_json)
            response = Main.ZMQ.recv(sock)
            Main.ZMQ.close(sock)
            
            parsed = JSON.parse(String(response))
            return is Dict ? parsed : Dict("error" => "Invalid response format")
        else
            @warn "ZMQ not available in Main scope"
            return Dict("error" => "ZMQ not initialized", "status" => "failed")
        end
    catch e
        @warn "Warden dispatch failed: $e (falling back to direct execution)"
        return Dict("error" => string(e), "fallback" => true)
    end
end

# ═══════════════════════════════════════════════════════════════════════════
# GOOGLE CALENDAR WARDEN CONNECTOR (Upgrade 2.1)
# ═══════════════════════════════════════════════════════════════════════════

module GoogleCalendar
using HTTP, JSON, Dates
import ..CapabilityMetadata, ..CapabilityResult, ..ok, ..err, ..dispatch_to_warden

function metadata()
    CapabilityMetadata(
        "google_calendar",
        "Read and write Google Calendar events via Warden-Proxy",
        0.1f0, 0.2f0, true, 2,
        Dict(
            "action"      => "String: list|create|delete|update",
            "calendar_id" => "String: calendar ID (default 'primary')",
            "event_id"    => "String: required for delete/update",
            "summary"     => "String: event title",
            "start"       => "String: ISO8601 datetime",
            "finish"      => "String: ISO8601 datetime",
            "duration"    => "Int: minutes (alternative to finish)",
            "description" => "String: optional event body",
            "max_results" => "Int: for list action (default 10)"
        )
    )
end

function execute(args::Dict{String,Any}, _oauth_token::String)::CapabilityResult
    action = get(args, "action", "list")
    
    intent = "create_calendar_block"
    
    payload = Dict(
        "title"    => get(args, "summary", "New Event"),
        "start"    => get(args, "start", ""),
        "duration" => get(args, "duration", 60),
        "finish"   => get(args, "finish", "")
    )
    
    try
        response = dispatch_to_warden(intent, payload)
        
        if haskey(response, "error")
            return err("Warden error: $(get(response, "error", "unknown error"))")
        end
        
        return ok(Dict(
            "event_id"  => get(response, "event_id", ""),
            "created"   => true,
            "executed_by" => "warden_proxy"
        ))
    catch e
        err("Calendar Warden call failed: $e")
    end
end

end # GoogleCalendar

# ═══════════════════════════════════════════════════════════════════════════
# GMAIL WARDEN CONNECTOR (Upgrade 2.1)
# ═══════════════════════════════════════════════════════════════════════════

module GmailConnector
using HTTP, JSON, Dates
import ..CapabilityMetadata, ..CapabilityResult, ..ok, ..err, ..dispatch_to_warden

function metadata()
    CapabilityMetadata(
        "gmail",
        "Read and manage Gmail messages via Warden-Proxy",
        0.15f0, 0.35f0, false, 2,
        Dict(
            "action"      => "String: list|read|send|draft|trash",
            "message_id"  => "String: required for read/trash",
            "thread_id"   => "String: for draft action",
            "to"          => "String: recipient email",
            "subject"     => "String: email subject",
            "body"        => "String: plain-text email body",
            "draft_body"  => "String: draft content (not sent)",
            "max_results" => "Int: for list (default 10)",
            "query"       => "String: Gmail search query"
        )
    )
end

function execute(args::Dict{String,Any}, _oauth_token::String)::CapabilityResult
    action = get(args, "action", "list")
    
    intent = if action == "list"
        "fetch_recent_emails"
    elseif action == "draft" || action == "send"
        "stage_email_draft"
    else
        "fetch_email_full"
    end
    
    payload = Dict(
        "max_results" => get(args, "max_results", 10),
        "query"       => get(args, "query", ""),
        "message_id"  => get(args, "message_id", ""),
        "thread_id"   => get(args, "thread_id", ""),
        "to"          => get(args, "to", ""),
        "subject"     => get(args, "subject", "(no subject)"),
        "draft_body"  => get(args, "body", "")
    )
    
    try
        response = dispatch_to_warden(intent, payload)
        
        if haskey(response, "error")
            return err("Warden error: $(get(response, "error", "unknown error"))")
        end
        
        if action == "list"
            return ok(Dict(
                "messages"    => get(response, "messages", []),
                "count"       => get(response, "count", 0),
                "executed_by" => "warden_proxy"
            ))
        elseif action == "draft" || action == "send"
            return ok(Dict(
                "draft_id"   => get(response, "draft_id", ""),
                "executed_by" => "warden_proxy"
            ))
        else
            return ok(response)
        end
    catch e
        err("Gmail Warden call failed: $e")
    end
end

end # GmailConnector

# ═══════════════════════════════════════════════════════════════════════════
# WEATHER CONNECTOR (unchanged - no auth required)
# ═══════════════════════════════════════════════════════════════════════════

module WeatherConnector
using HTTP, JSON
import ..CapabilityMetadata, ..CapabilityResult, ..ok, ..err

function metadata()
    CapabilityMetadata(
        "weather",
        "Get current weather and forecast for a location",
        0.05f0, 0.0f0, true, 1,
        Dict(
            "location" => "String: city name or 'lat,lon'",
            "units"    => "String: metric|imperial (default metric)",
            "forecast" => "Bool: true for 5-day forecast"
        )
    )
end

function execute(args::Dict{String,Any}, api_key::String)::CapabilityResult
    location = get(args, "location", "")
    isempty(location) && return err("location required")
    units    = get(args, "units", "metric")
    forecast = get(args, "forecast", false)

    loc_param = if occursin(",", location)
        parts = split(location, ",")
        "lat=$(strip(parts[1]))&lon=$(strip(parts[2]))"
    else
        "q=$(HTTP.escapeuri(location))"
    end

    endpoint = forecast ? "forecast" : "weather"
    url = "https://api.openweathermap.org/data/2.5/$endpoint" *
          "?$loc_param&units=$units&appid=$api_key"

    try
        r = HTTP.get(url; readtimeout=10)
        b = JSON.parse(String(r.body))

        if forecast
            days = [Dict(
                "datetime"    => get(item, "dt_txt", ""),
                "temp"        => get(get(item, "main", Dict()), "temp", 0),
                "feels_like"  => get(get(item, "main", Dict()), "feels_like", 0),
                "humidity"    => get(get(item, "main", Dict()), "humidity", 0),
                "description" => get(get(get(item, "weather", [Dict()])[1],
                                         "description", "")
            ) for item in get(b, "list", [])[1:min(8, end)]]
            ok(Dict("location" => get(get(b, "city", Dict()), "name", location),
                     "forecast" => days,
                     "units"    => units))
        else
            main    = get(b, "main", Dict())
            weather = get(b, "weather", [Dict()])[1]
            ok(Dict(
                "location"    => get(b, "name", location),
                "temp"        => get(main, "temp", 0),
                "feels_like"  => get(main, "feels_like", 0),
                "humidity"    => get(main, "humidity", 0),
                "description" => get(weather, "description", ""),
                "wind_speed"  => get(get(b, "wind", Dict()), "speed", 0),
                "units"       => units
            ))
        end
    catch e
        err("Weather API failed: $e")
    end
end

end # WeatherConnector

# ═══════════════════════════════════════════════════════════════════════════
# WEB SEARCH CONNECTOR (unchanged)
# ═══════════════════════════════════════════════════════════════════════════

module WebSearchConnector
using HTTP, JSON
import ..CapabilityMetadata, ..CapabilityResult, ..ok, ..err

function metadata()
    CapabilityMetadata(
        "web_search",
        "Search the web using Brave Search API",
        0.1f0, 0.0f0, true, 1,
        Dict(
            "query"       => "String: search query",
            "max_results" => "Int: number of results (default 5)",
            "freshness"   => "String: pd|pw|pm|py (past day/week/month/year)"
        )
    )
end

function execute(args::Dict{String,Any}, api_key::String)::CapabilityResult
    query = get(args, "query", "")
    isempty(query) && return err("query required")
    n         = get(args, "max_results", 5)
    freshness = get(args, "freshness", "")

    url = "https://api.search.brave.com/res/v1/web/search" *
          "?q=$(HTTP.escapeuri(query))&count=$n" *
          (isempty(freshness) ? "" : "&freshness=$freshness")

    try
        r = HTTP.get(url,
            ["Accept"               => "application/json",
             "Accept-Encoding"      => "gzip",
             "X-Subscription-Token" => api_key];
            readtimeout=10)
        b = JSON.parse(String(r.body))

        results = [Dict(
            "title"       => get(item, "title", ""),
            "url"         => get(item, "url", ""),
            "description" => get(item, "description", "")
        ) for item in get(get(b, "web", Dict()), "results", [])]

        ok(Dict("query" => query, "results" => results,
                "count" => length(results)))
    catch e
        err("Web search failed: $e")
    end
end

end # WebSearchConnector

end # module CapabilityConnectors