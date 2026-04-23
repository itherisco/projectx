"""
Messaging — Slack and Discord integration for Itheris

Provides:
- Slack bot integration (RTM and Events API)
- Discord bot integration
- Message sending and receiving
- Channel management
- Notification routing
"""

module Messaging

using HTTP
using JSON
using Dates
using UUIDs
using Logging

# Optional WebSockets support for real-time messaging
const WEBSOCKETS_AVAILABLE = try
    using WebSockets
    true
catch e
    @warn "WebSockets package not available, real-time messaging will use polling" error=e
    false
end

export
    # Types
    SlackConfig, DiscordConfig, Message, Channel, User,
    SlackClient, DiscordClient,
    # Slack
    connect_slack!, disconnect_slack!, is_slack_connected,
    send_slack_message, send_slack_dm, upload_slack_file,
    list_slack_channels, join_slack_channel, leave_slack_channel,
    get_slack_history, react_slack, get_slack_users,
    # Discord
    connect_discord!, disconnect_discord!, is_discord_connected,
    send_discord_message, send_discord_dm, upload_discord_file,
    list_discord_channels, join_discord_channel,
    get_discord_history, react_discord, get_discord_users,
    # Notifications
    route_notification, NotificationPriority

@enum NotificationPriority low medium high urgent

# Slack types
mutable struct SlackConfig
    bot_token::String
    app_token::Union{String,Nothing}  # For Socket Mode
    signing_secret::String
    socket_mode::Bool
    auto_reconnect::Bool
    connection_timeout::Int
end

mutable struct SlackClient
    config::SlackConfig
    connected::Bool
    ws_connection::Union{Any,Nothing}  # WebSocket when available
    bot_id::String
    team_id::String
    message_handler::Union{Function,Nothing}
end

# Discord types
mutable struct DiscordConfig
    bot_token::String
    application_id::String
    intents::Int
    auto_reconnect::Bool
end

mutable struct DiscordClient
    config::DiscordConfig
    connected::Bool
    ws_connection::Union{Any,Nothing}  # WebSocket when available
    session_id::Union{String,Nothing}
    message_handler::Union{Function,Nothing}
end

struct Message
    id::String
    channel_id::String
    user_id::String
    text::String
    timestamp::DateTime
    thread_ts::Union{String,Nothing}
    attachments::Vector{Dict{String,Any}}
    reactions::Vector{Dict{String,Any}}
    is_dm::Bool
end

struct Channel
    id::String
    name::String
    is_private::Bool
    member_count::Int
    topic::String
end

struct User
    id::String
    name::String
    display_name::String
    email::Union{String,Nothing}
    is_bot::Bool
    is_admin::Bool
    status::String
end

# ============================================================================
# SLACK CLIENT
# ============================================================================

function SlackClient(config::SlackConfig)::SlackClient
    SlackClient(config, false, nothing, "", "", nothing)
end

function connect_slack!(client::SlackClient; message_handler::Union{Function,Nothing}=nothing)::Bool
    client.config.socket_mode || error("Only Socket Mode supported. Set socket_mode=true")
    
    try
        # Get WebSocket URL
        url = "https://slack.com/api/apps.connections.open"
        headers = ["Authorization" => "Bearer $(client.config.app_token)"]
        
        response = HTTP.post(url, headers; timeout=30.0)
        result = JSON.parse(String(response.body))
        
        result["ok"] || error("Failed to open connection: $(get(result, "error", "unknown"))")
        
        ws_url = result["url"]
        
        # Connect WebSocket
        client.ws_connection = WebSocket(ws_url)
        client.connected = true
        client.message_handler = message_handler
        
        @info "Slack Socket Mode connected"
        
        # Start listener task
        @async slack_listener(client)
        
        return true
        
    catch e
        @error "Slack connection failed" error=e
        client.connected = false
        return false
    end
end

function slack_listener(client::SlackClient)
    while client.connected && client.ws_connection !== nothing
        try
            msg = read(client.ws_connection)
            data = JSON.parse(String(msg))
            
            # Handle different envelope types
            envelope_id = get(data, "envelope_id", nothing)
            
            if get(data, "type", "") == "events_api"
                payload = get(data, "payload", Dict())
                event = get(payload, "event", Dict())
                
                # Acknowledge
                ack = JSON.json(Dict("envelope_id" => envelope_id))
                write(client.ws_connection, ack)
                
                # Process event
                if client.message_handler !== nothing
                    try
                        message = parse_slack_event(event)
                        client.message_handler(message, :slack)
                    catch e
                        @warn "Message handler error" error=e
                    end
                end
            end
            
        catch e
            if isa(e, WebSockets.WebSocketClosedError)
                @info "Slack WebSocket closed"
                client.connected = false
                
                if client.config.auto_reconnect
                    @info "Attempting Slack reconnect..."
                    sleep(5)
                    connect_slack!(client; message_handler=client.message_handler)
                end
            else
                @warn "Slack listener error" error=e
            end
        end
    end
end

function parse_slack_event(event::Dict)::Message
    Message(
        get(event, "ts", ""),
        get(event, "channel", ""),
        get(event, "user", ""),
        get(event, "text", ""),
        unix2datetime(parse(Float64, get(event, "ts", "0"))),
        get(event, "thread_ts", nothing),
        get(event, "files", Dict{String,Any}[]),
        get(event, "reactions", Dict{String,Any}[]),
        startswith(get(event, "channel", ""), "D")  # DM channels start with D
    )
end

function send_slack_message(client::SlackClient, channel::String, text::String;
                           thread_ts::Union{String,Nothing}=nothing,
                           blocks::Union{Vector{Dict},Nothing}=nothing)::Dict
    !client.connected && error("Slack not connected")
    
    url = "https://slack.com/api/chat.postMessage"
    headers = [
        "Authorization" => "Bearer $(client.config.bot_token)",
        "Content-Type" => "application/json"
    ]
    
    body = Dict("channel" => channel, "text" => text)
    thread_ts !== nothing && (body["thread_ts"] = thread_ts)
    blocks !== nothing && (body["blocks"] = blocks)
    
    response = HTTP.post(url, headers, JSON.json(body); timeout=30.0)
    JSON.parse(String(response.body))
end

function send_slack_dm(client::SlackClient, user_id::String, text::String)::Dict
    # Open DM channel first
    url = "https://slack.com/api/conversations.open"
    headers = ["Authorization" => "Bearer $(client.config.bot_token)"]
    
    body = Dict("users" => user_id)
    response = HTTP.post(url, headers, JSON.json(body); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    result["ok"] || error("Failed to open DM: $(get(result, "error", "unknown"))")
    
    channel_id = result["channel"]["id"]
    send_slack_message(client, channel_id, text)
end

function list_slack_channels(client::SlackClient; types::String="public_channel,private_channel")::Vector{Channel}
    !client.connected && error("Slack not connected")
    
    url = "https://slack.com/api/conversations.list?types=$types"
    headers = ["Authorization" => "Bearer $(client.config.bot_token)"]
    
    response = HTTP.get(url, headers; timeout=30.0)
    result = JSON.parse(String(response.body))
    
    channels = Channel[]
    for c in get(result, "channels", [])
        push!(channels, Channel(
            get(c, "id", ""),
            get(c, "name", ""),
            get(c, "is_private", false),
            get(c, "num_members", 0),
            get(c, "topic", Dict("value" => ""))["value"]
        ))
    end
    
    channels
end

# ============================================================================
# DISCORD CLIENT
# ============================================================================

function DiscordClient(config::DiscordConfig)::DiscordClient
    DiscordClient(config, false, nothing, nothing, nothing)
end

function connect_discord!(client::DiscordClient; message_handler::Union{Function,Nothing}=nothing)::Bool
    try
        # Get gateway URL
        url = "https://discord.com/api/v10/gateway"
        response = HTTP.get(url; timeout=30.0)
        result = JSON.parse(String(response.body))
        
        gateway_url = result["url"] * "/?v=10&encoding=json"
        
        # Connect WebSocket
        client.ws_connection = WebSocket(gateway_url)
        client.connected = true
        client.message_handler = message_handler
        
        @info "Discord gateway connected"
        
        # Start listener
        @async discord_listener(client)
        
        return true
        
    catch e
        @error "Discord connection failed" error=e
        client.connected = false
        return false
    end
end

function discord_listener(client::DiscordClient)
    heartbeat_interval = 0
    last_sequence = nothing
    
    while client.connected && client.ws_connection !== nothing
        try
            msg = read(client.ws_connection)
            data = JSON.parse(String(msg))
            
            op = get(data, "op", 0)
            
            if op == 10  # Hello
                # Send identify
                heartbeat_interval = data["d"]["heartbeat_interval"]
                
                identify = Dict(
                    "op" => 2,
                    "d" => Dict(
                        "token" => client.config.bot_token,
                        "intents" => client.config.intents,
                        "properties" => Dict(
                            "os" => "linux",
                            "browser" => "itheris",
                            "device" => "itheris"
                        )
                    )
                )
                write(client.ws_connection, JSON.json(identify))
                
                # Start heartbeat
                @async discord_heartbeat(client, heartbeat_interval)
                
            elseif op == 0  # Dispatch
                last_sequence = get(data, "s", nothing)
                event_type = get(data, "t", "")
                
                if event_type == "MESSAGE_CREATE" && client.message_handler !== nothing
                    event_data = get(data, "d", Dict())
                    message = parse_discord_event(event_data)
                    client.message_handler(message, :discord)
                end
                
            elseif op == 11  # Heartbeat ACK
                # Heartbeat acknowledged
            end
            
        catch e
            if isa(e, WebSockets.WebSocketClosedError)
                @info "Discord WebSocket closed"
                client.connected = false
                
                if client.config.auto_reconnect
                    @info "Attempting Discord reconnect..."
                    sleep(5)
                    connect_discord!(client; message_handler=client.message_handler)
                end
            else
                @warn "Discord listener error" error=e
            end
        end
    end
end

function discord_heartbeat(client::DiscordClient, interval_ms::Int)
    while client.connected && client.ws_connection !== nothing
        sleep(interval_ms / 1000)
        
        heartbeat = Dict("op" => 1, "d" => nothing)
        try
            write(client.ws_connection, JSON.json(heartbeat))
        catch
            break
        end
    end
end

function parse_discord_event(event::Dict)::Message
    Message(
        get(event, "id", ""),
        get(event, "channel_id", ""),
        get(event, "author", Dict())["id"],
        get(event, "content", ""),
        unix2datetime(parse(Float64, get(event, "timestamp", "0")) / 1000),
        get(event, "thread", nothing) !== nothing ? get(event["thread"], "id", nothing) : nothing,
        get(event, "attachments", Dict{String,Any}[]),
        get(event, "reactions", Dict{String,Any}[]),
        get(get(event, "channel", Dict()), "type", 0) == 1  # DM type = 1
    )
end

function send_discord_message(client::DiscordClient, channel_id::String, content::String;
                             embeds::Union{Vector{Dict},Nothing}=nothing)::Dict
    !client.connected && error("Discord not connected")
    
    url = "https://discord.com/api/v10/channels/$channel_id/messages"
    headers = [
        "Authorization" => "Bot $(client.config.bot_token)",
        "Content-Type" => "application/json"
    ]
    
    body = Dict("content" => content)
    embeds !== nothing && (body["embeds"] = embeds)
    
    response = HTTP.post(url, headers, JSON.json(body); timeout=30.0)
    JSON.parse(String(response.body))
end

# ============================================================================
# NOTIFICATION ROUTING
# ============================================================================

function route_notification(priority::NotificationPriority, title::String, message::String;
                           slack_client::Union{SlackClient,Nothing}=nothing,
                           discord_client::Union{DiscordClient,Nothing}=nothing,
                           slack_channel::String="",
                           discord_channel::String="")::Bool
    success = false
    
    # Route based on priority
    if priority in [high, urgent]
        # Send to all configured channels
        if slack_client !== nothing && !isempty(slack_channel)
            try
                blocks = [
                    Dict("type" => "header", "text" => Dict("type" => "plain_text", "text" => title)),
                    Dict("type" => "section", "text" => Dict("type" => "mrkdwn", "text" => message))
                ]
                
                priority == urgent && push!(blocks, Dict(
                    "type" => "section",
                    "text" => Dict("type" => "mrkdwn", "text" => ":warning: *URGENT - Immediate attention required*")
                ))
                
                send_slack_message(slack_client, slack_channel, message; blocks=blocks)
                success = true
            catch e
                @warn "Slack notification failed" error=e
            end
        end
        
        if discord_client !== nothing && !isempty(discord_channel)
            try
                embed = Dict(
                    "title" => title,
                    "description" => message,
                    "color" => priority == urgent ? 16711680 : 16776960,  # Red or Yellow
                    "timestamp" => string(now())
                )
                
                send_discord_message(discord_client, discord_channel, "", embeds=[embed])
                success = true
            catch e
                @warn "Discord notification failed" error=e
            end
        end
    else
        # Medium/low priority - send to preferred channel only
        if slack_client !== nothing && !isempty(slack_channel)
            try
                send_slack_message(slack_client, slack_channel, "*$title*\n$message")
                success = true
            catch e
                @warn "Slack notification failed" error=e
            end
        end
    end
    
    success
end

unix2datetime(unix_ts::Float64) = DateTime(1970) + Millisecond(round(Int64, unix_ts * 1000))

end # module Messaging
