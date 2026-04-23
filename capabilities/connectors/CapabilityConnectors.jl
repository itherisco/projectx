# capabilities/connectors/CapabilityConnectors.jl
# Real-world API connectors that plug into the Itheris capability registry.
# Each connector exposes:
#   - metadata()  → CapabilityMetadata (cost, risk, reversibility)
#   - execute(args, api_key) → CapabilityResult
#
# Register each with:
#   Kernel.register_capability!(kernel, connector.metadata())

module CapabilityConnectors

using HTTP, JSON, Dates, Base64

export GoogleCalendar, GmailConnector, WeatherConnector, WebSearchConnector
export CapabilityMetadata, CapabilityResult
export execute, metadata

# ─── Shared Types ─────────────────────────────────────────────────────────────

struct CapabilityMetadata
    name::String
    description::String
    cost::Float32          # estimated compute/API cost [0,1]
    risk::Float32          # risk score [0,1] (0=safe, 1=destructive)
    reversible::Bool       # can the action be undone?
    required_trust::Int    # minimum trust level (0-4)
    arg_schema::Dict{String,String}  # key → type description
end

struct CapabilityResult
    success::Bool
    data::Dict{String,Any}
    error::String
    executed_at::DateTime
end

ok(data)  = CapabilityResult(true,  data, "",  now())
err(msg)  = CapabilityResult(false, Dict(), msg, now())

# ─── Google Calendar ──────────────────────────────────────────────────────────

module GoogleCalendar
using HTTP, JSON, Dates
import ..CapabilityMetadata, ..CapabilityResult, ..ok, ..err

const BASE = "https://www.googleapis.com/calendar/v3"

function metadata()
    CapabilityMetadata(
        "google_calendar",
        "Read and write Google Calendar events",
        0.1f0, 0.2f0, true, 2,
        Dict(
            "action"       => "String: list|create|delete|update",
            "calendar_id"  => "String: calendar ID (default 'primary')",
            "event_id"     => "String: required for delete/update",
            "summary"      => "String: event title",
            "start"        => "String: ISO8601 datetime",
            "finish"       => "String: ISO8601 datetime",
            "description"  => "String: optional event body",
            "max_results"  => "Int: for list action (default 10)",
            "time_min"     => "String: ISO8601 lower bound for list"
        )
    )
end

function execute(args::Dict{String,Any}, oauth_token::String)::CapabilityResult
    cal_id  = get(args, "calendar_id", "primary")
    action  = get(args, "action", "list")
    headers = ["Authorization" => "Bearer $oauth_token",
               "Content-Type"  => "application/json"]

    if action == "list"
        n       = get(args, "max_results", 10)
        t_min   = get(args, "time_min",
                      Dates.format(now(UTC), "yyyy-mm-ddTHH:MM:SSZ"))
        url     = "$BASE/calendars/$cal_id/events" *
                  "?maxResults=$n&timeMin=$(HTTP.escapeuri(t_min))" *
                  "&singleEvents=true&orderBy=startTime"
        try
            r = HTTP.get(url, headers; readtimeout=10)
            b = JSON.parse(String(r.body))
            events = [Dict(
                "id"      => get(e, "id", ""),
                "summary" => get(e, "summary", "(no title)"),
                "start"   => get(get(e, "start", Dict()), "dateTime",
                             get(get(e, "start", Dict()), "date", "")),
                "end"     => get(get(e, "end",   Dict()), "dateTime",
                             get(get(e, "end",   Dict()), "date", ""))
            ) for e in get(b, "items", [])]
            ok(Dict("events" => events, "count" => length(events)))
        catch e
            err("Calendar list failed: $e")
        end

    elseif action == "create"
        body = Dict(
            "summary"     => get(args, "summary", "New Event"),
            "description" => get(args, "description", ""),
            "start"       => Dict("dateTime" => get(args, "start", ""),
                                  "timeZone" => "UTC"),
            "end"         => Dict("dateTime" => get(args, "finish", ""),
                                  "timeZone" => "UTC")
        )
        try
            r = HTTP.post("$BASE/calendars/$cal_id/events",
                          headers, JSON.json(body); readtimeout=10)
            b = JSON.parse(String(r.body))
            ok(Dict("event_id" => get(b, "id", ""),
                    "summary"  => get(b, "summary", ""),
                    "html_link"=> get(b, "htmlLink", "")))
        catch e
            err("Calendar create failed: $e")
        end

    elseif action == "delete"
        event_id = get(args, "event_id", "")
        isempty(event_id) && return err("event_id required for delete")
        try
            HTTP.delete("$BASE/calendars/$cal_id/events/$event_id",
                        headers; readtimeout=10)
            ok(Dict("deleted" => event_id))
        catch e
            err("Calendar delete failed: $e")
        end

    elseif action == "update"
        event_id = get(args, "event_id", "")
        isempty(event_id) && return err("event_id required for update")
        patch = Dict{String,Any}()
        haskey(args, "summary")     && (patch["summary"] = args["summary"])
        haskey(args, "description") && (patch["description"] = args["description"])
        haskey(args, "start")  && (patch["start"]  = Dict("dateTime" => args["start"],  "timeZone" => "UTC"))
        haskey(args, "finish") && (patch["end"]    = Dict("dateTime" => args["finish"], "timeZone" => "UTC"))
        try
            r = HTTP.request("PATCH",
                "$BASE/calendars/$cal_id/events/$event_id",
                headers, JSON.json(patch); readtimeout=10)
            b = JSON.parse(String(r.body))
            ok(Dict("event_id" => get(b, "id", ""), "updated" => true))
        catch e
            err("Calendar update failed: $e")
        end

    else
        err("Unknown calendar action: $action")
    end
end

end # GoogleCalendar

# ─── Gmail ────────────────────────────────────────────────────────────────────

module GmailConnector
using HTTP, JSON, Base64, Dates
import ..CapabilityMetadata, ..CapabilityResult, ..ok, ..err

const BASE = "https://gmail.googleapis.com/gmail/v1/users/me"

function metadata()
    CapabilityMetadata(
        "gmail",
        "Read and send Gmail messages",
        0.15f0, 0.35f0, false, 2,
        Dict(
            "action"     => "String: list|read|send|trash",
            "message_id" => "String: required for read/trash",
            "to"         => "String: recipient email for send",
            "subject"    => "String: email subject",
            "body"       => "String: plain-text email body",
            "max_results"=> "Int: for list (default 10)",
            "query"      => "String: Gmail search query for list"
        )
    )
end

function execute(args::Dict{String,Any}, oauth_token::String)::CapabilityResult
    headers = ["Authorization" => "Bearer $oauth_token",
               "Content-Type"  => "application/json"]
    action  = get(args, "action", "list")

    if action == "list"
        n     = get(args, "max_results", 10)
        q     = HTTP.escapeuri(get(args, "query", ""))
        url   = "$BASE/messages?maxResults=$n&q=$q"
        try
            r    = HTTP.get(url, headers; readtimeout=10)
            b    = JSON.parse(String(r.body))
            msgs = get(b, "messages", [])
            # Fetch snippet for each
            summaries = map(msgs) do m
                mid = m["id"]
                r2  = HTTP.get("$BASE/messages/$mid?format=metadata",
                               headers; readtimeout=10)
                b2  = JSON.parse(String(r2.body))
                hdrs = Dict(h["name"] => h["value"]
                            for h in get(b2, "payload", Dict()) |>
                                x -> get(x, "headers", []))
                Dict("id"      => mid,
                     "from"    => get(hdrs, "From", ""),
                     "subject" => get(hdrs, "Subject", "(no subject)"),
                     "snippet" => get(b2, "snippet", ""))
            end
            ok(Dict("messages" => summaries, "count" => length(summaries)))
        catch e
            err("Gmail list failed: $e")
        end

    elseif action == "read"
        msg_id = get(args, "message_id", "")
        isempty(msg_id) && return err("message_id required")
        try
            r    = HTTP.get("$BASE/messages/$msg_id?format=full",
                            headers; readtimeout=10)
            b    = JSON.parse(String(r.body))
            hdrs = Dict(h["name"] => h["value"]
                        for h in get(get(b, "payload", Dict()),
                                     "headers", []))

            # Decode body (simple case: text/plain part)
            body_text = extract_body(b)

            ok(Dict(
                "from"    => get(hdrs, "From", ""),
                "to"      => get(hdrs, "To", ""),
                "subject" => get(hdrs, "Subject", ""),
                "date"    => get(hdrs, "Date", ""),
                "body"    => body_text
            ))
        catch e
            err("Gmail read failed: $e")
        end

    elseif action == "send"
        to      = get(args, "to",      "")
        subject = get(args, "subject", "(no subject)")
        body    = get(args, "body",    "")
        isempty(to) && return err("to field required for send")

        raw = "To: $to\r\nSubject: $subject\r\n" *
              "Content-Type: text/plain; charset=utf-8\r\n\r\n$body"
        encoded = base64encode(raw)
        try
            r = HTTP.post("$BASE/messages/send",
                          headers,
                          JSON.json(Dict("raw" => encoded));
                          readtimeout=15)
            b = JSON.parse(String(r.body))
            ok(Dict("message_id" => get(b, "id", ""), "sent" => true))
        catch e
            err("Gmail send failed: $e")
        end

    elseif action == "trash"
        msg_id = get(args, "message_id", "")
        isempty(msg_id) && return err("message_id required")
        try
            HTTP.post("$BASE/messages/$msg_id/trash", headers; readtimeout=10)
            ok(Dict("trashed" => msg_id))
        catch e
            err("Gmail trash failed: $e")
        end

    else
        err("Unknown gmail action: $action")
    end
end

function extract_body(msg::Dict)::String
    payload = get(msg, "payload", Dict())
    # Try direct body first
    data = get(get(payload, "body", Dict()), "data", "")
    isempty(data) || return String(base64decode(replace(data, "-" => "+", "_" => "/")))
    # Try parts
    for part in get(payload, "parts", [])
        mime = get(part, "mimeType", "")
        (mime == "text/plain") || continue
        data = get(get(part, "body", Dict()), "data", "")
        isempty(data) && continue
        return String(base64decode(replace(data, "-" => "+", "_" => "/")))
    end
    get(msg, "snippet", "")
end

end # GmailConnector

# ─── Weather ──────────────────────────────────────────────────────────────────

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
                                         "description", ""), "", "")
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

# ─── Web Search ───────────────────────────────────────────────────────────────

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
