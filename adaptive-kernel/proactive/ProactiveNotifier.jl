"""
# ProactiveNotifier.jl - Bridge proactive goals to user notification channels
#
# Routes proactive goals to appropriate output channels based on urgency:
# - HIGH urgency (≥0.8): Voice + GUI + Console
# - MEDIUM urgency (0.5-0.8): GUI + Console  
# - LOW urgency (<0.5): Console only
#
# Includes rate limiting to prevent notification spam.
"""

module ProactiveNotifier

using Dates
using JSON

export notify_user, proactive_speak, notify_gui, notify_console
export NotifierConfig, create_notifier

# Notification tracking for rate limiting
mutable struct NotificationTracker
    last_notification_time::DateTime
    daily_count::Int
    last_reset_date::Date
    
    function NotificationTracker()
        new(DateTime(1), 0, today() - Day(1))
    end
end

mutable struct NotifierConfig
    enabled::Bool
    voice_enabled::Bool
    gui_enabled::Bool
    console_enabled::Bool
    max_daily_notifications::Int
    min_interval_seconds::Int
    
    function NotifierConfig()
        new(
            true,   # enabled
            true,   # voice_enabled
            true,   # gui_enabled
            true,   # console_enabled
            20,     # max_daily_notifications
            60      # min_interval_seconds (1 min between notifications)
        )
    end
end

mutable struct ProactiveNotifier
    config::NotifierConfig
    tracker::NotificationTracker
    tts_available::Bool
    zmq_available::Bool
end

function create_notifier()::ProactiveNotifier
    config = NotifierConfig()
    
    # Check environment overrides
    config.enabled = get(ENV, "ITHERIS_PROACTIVE_ENABLED", "true") == "true"
    config.voice_enabled = get(ENV, "ITHERIS_VOICE_ANNOUNCEMENTS", "true") == "true"
    config.gui_enabled = get(ENV, "ITHERIS_GUI_NOTIFICATIONS", "true") == "true"
    
    ProactiveNotifier(
        config,
        NotificationTracker(),
        false,  # tts_available - will check at runtime
        false   # zmq_available - will check at runtime
    )
end

"""
    can_notify(notifier::ProactiveNotifier)::Bool

Check if notification is allowed (rate limiting).
"""
function can_notify(notifier::ProactiveNotifier)::Bool
    !notifier.config.enabled && return false
    
    tracker = notifier.tracker
    now_dt = now()
    today_date = today()
    
    # Reset daily count if it's a new day
    if tracker.last_reset_date != today_date
        tracker.daily_count = 0
        tracker.last_reset_date = today_date
    end
    
    # Check daily limit
    tracker.daily_count >= notifier.config.max_daily_notifications && return false
    
    # Check minimum interval
    seconds_since_last = Dates.value(now_dt - tracker.last_notification_time) / 1000
    seconds_since_last < notifier.config.min_interval_seconds && return false
    
    return true
end

"""
    record_notification!(notifier::ProactiveNotifier)

Record that a notification was sent (for rate limiting).
"""
function record_notification!(notifier::ProactiveNotifier)
    notifier.tracker.last_notification_time = now()
    notifier.tracker.daily_count += 1
end

"""
    notify_user(notifier::ProactiveNotifier, goal, ctx::Dict)::Bool

Main entry point: route a proactive goal to appropriate channels.
Returns true if notification was sent.
"""
function notify_user(notifier::ProactiveNotifier, goal, ctx::Dict)::Bool
    !can_notify(notifier) && return false
    
    urgency = get(goal, :urgency, 0.5f0)
    title = get(goal, :title, "Proactive Suggestion")
    description = get(goal, :description, "")
    reasoning = get(goal, :reasoning, "")
    
    # Format message
    message = format_message(title, description, reasoning)
    
    # Route based on urgency
    notified = false
    
    if urgency >= 0.8f0 && notifier.config.voice_enabled
        # High urgency: Voice + GUI + Console
        proactive_speak(notifier, message)
        notify_gui(notifier, title, description, urgency, ctx)
        notify_console(notifier, message, urgency)
        notified = true
    elseif urgency >= 0.5f0 && notifier.config.gui_enabled
        # Medium urgency: GUI + Console
        notify_gui(notifier, title, description, urgency, ctx)
        notify_console(notifier, message, urgency)
        notified = true
    elseif notifier.config.console_enabled
        # Low urgency: Console only
        notify_console(notifier, message, urgency)
        notified = true
    end
    
    notified && record_notification!(notifier)
    return notified
end

"""
    format_message(title::String, description::String, reasoning::String)::String

Format a proactive goal into a user-friendly message.
"""
function format_message(title::String, description::String, reasoning::String)::String
    msg = "🔔 $title\n   $description"
    if !isempty(reasoning)
        msg *= "\n   💡 Why: $reasoning"
    end
    return msg
end

"""
    proactive_speak(notifier::ProactiveNotifier, message::String)

Use TTS to speak a proactive message to the user.
"""
function proactive_speak(notifier::ProactiveNotifier, message::String)
    try
        # Check if TTS is available (OpenAI/ElevenLabs API keys configured)
        tts_provider = get(ENV, "ITHERIS_TTS_PROVIDER", "")
        if isempty(tts_provider)
            @debug "TTS not configured, skipping voice announcement"
            return
        end
        
        println("[ProactiveNotifier] 🔊 Speaking: $(split(message, "\n")[1])")
        
        # Truncate for TTS (keep first sentence or first 100 chars)
        speak_text = message
        if length(message) > 150
            # Find first sentence break
            period_idx = findfirst(r"[.!?]", message)
            if period_idx !== nothing && period_idx[1] < 150
                speak_text = message[1:period_idx[1]]
            else
                speak_text = message[1:min(150, length(message))] * "..."
            end
        end
        
        # Call TTS (placeholder - would integrate with VoiceLoop or external TTS)
        # In full implementation: VoiceLoop.speak(session, speak_text)
        @info "TTS would speak: $speak_text"
        
    catch e
        @warn "Failed to speak proactive message" error=e
    end
end

"""
    notify_gui(notifier::ProactiveNotifier, title::String, description::String, 
               urgency::Float32, ctx::Dict)

Send notification to GUI via ZMQ/IPC.
"""
function notify_gui(notifier::ProactiveNotifier, title::String, description::String,
                    urgency::Float32, ctx::Dict)
    try
        # Format as structured notification
        notification = Dict(
            "type" => "proactive_notification",
            "title" => title,
            "description" => description,
            "urgency" => urgency,
            "timestamp" => string(now()),
            "requires_ack" => urgency >= 0.8f0  # High urgency requires acknowledgment
        )
        
        # Send via ZMQ if available
        if haskey(ctx, :zmq_socket)
            socket = ctx[:zmq_socket]
            # In full implementation: ZMQ.send(socket, JSON.json(notification))
            @info "GUI notification would send: $title"
        end
        
    catch e
        @warn "Failed to send GUI notification" error=e
    end
end

"""
    notify_console(notifier::ProactiveNotifier, message::String, urgency::Float32)

Print proactive message to console with appropriate formatting.
"""
function notify_console(notifier::ProactiveNotifier, message::String, urgency::Float32)
    urgency_icon = urgency >= 0.8f0 ? "🔴" : urgency >= 0.5f0 ? "🟡" : "🟢"
    println("\n$urgency_icon [Proactive] $message\n")
end

end # module ProactiveNotifier
