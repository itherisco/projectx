# Itheris Proactive Self-Discovery - Connected

This document describes the connected proactive communication system that enables Itheris to autonomously discover reasons to communicate with you.

## What Was Connected

### 1. Proactive Goal Engine → Main Loop
- **Scans every 5 minutes** for opportunities to assist
- **Triggers**: Calendar events, recurring goal reminders, weather briefings, email backlog
- **Personalization**: Uses your profile for contextual suggestions

### 2. Notification Router → Output Channels
Routes proactive goals based on urgency:
- **🔴 High (≥0.8)**: Voice + GUI + Console
- **🟡 Medium (0.5-0.8)**: GUI + Console
- **🟢 Low (<0.5)**: Console only

### 3. User Model Integration
- Loads your preferences and patterns
- Personalizes proactive suggestions
- Tracks interaction history

### 4. Rate Limiting
- Maximum 20 notifications/day
- Minimum 60 seconds between notifications
- Prevents spam while staying helpful

## Configuration

### Environment Variables
```bash
# Enable/disable proactive scanning
export ITHERIS_PROACTIVE_ENABLED=true

# Voice announcements for high-urgency goals
export ITHERIS_VOICE_ANNOUNCEMENTS=true

# GUI notifications via ZMQ/IPC
export ITHERIS_GUI_NOTIFICATIONS=true

# TTS Provider (openai or elevenlabs)
export ITHERIS_TTS_PROVIDER="openai"
export OPENAI_API_KEY="your-key-here"
```

### Config File (`config.toml`)
```toml
[proactive]
enabled = true
scan_interval_minutes = 5
min_confidence = 0.6
voice_announcements = true
gui_notifications = true
console_notifications = true
max_daily_notifications = 20
min_interval_seconds = 60
high_urgency_threshold = 0.8
medium_urgency_threshold = 0.5
```

## What You'll See

### Morning (7-9 AM)
```
🔔 Morning weather briefing
   Good morning! Would you like today's weather for New York?
   💡 Why: Morning window (7–9 AM), home location known, weather not yet fetched today.
```

### Before Calendar Events
```
🔴 Prepare for: Team Meeting
   You have 'Team Meeting' in 45 minutes. Would you like directions or a reminder?
   💡 Why: Event starts in 45 minutes, home location known.
```

### Email Backlog
```
🟡 Email summary
   You have 12 unread emails. Want me to summarize the important ones?
   💡 Why: 12 unread emails detected.
```

### Recurring Goal Reminders
```
🟡 Weekly task reminder
   You usually do 'weekly report' on Fridays. It hasn't happened yet today.
   💡 Why: 'weekly report' appears in top recurring goals, not yet done this Friday.
```

## Testing

### Quick Test
```bash
# Start system with proactive enabled
export ITHERIS_PROACTIVE_ENABLED=true
./run_itheris.sh --no-tui

# Wait 5-10 minutes
# You should see proactive suggestions in console
```

### Verify Integration
```bash
# Check logs for proactive scan messages
tail -f /home/badra/.itheris/logs/daemon.log | grep -i proactive
```

### Trigger Manual Test
```julia
# In Julia REPL with Itheris running:
using ProactiveGoalEngine

# Create a test goal
goal = ProactiveGoalEngine.ProactiveGoal(
    title = "Test Notification",
    description = "This is a test proactive suggestion",
    action = "test",
    confidence = 0.85f0,
    urgency = 0.9f0,
    reasoning = "Testing proactive notification system"
)

# Notify user
using ProactiveNotifier
notifier = ProactiveNotifier.create_notifier()
ProactiveNotifier.notify_user(notifier, goal, Dict())
```

## Files Modified

1. `adaptive-kernel/src/run.jl`
   - Added proactive engine initialization
   - Integrated scanning loop (every 10 cycles = ~5 min)
   - Connected UserModel for personalization

2. `adaptive-kernel/proactive/ProactiveNotifier.jl` (NEW)
   - Routes notifications to voice/GUI/console
   - Implements rate limiting
   - Formats user-friendly messages

3. `config.toml`
   - Added `[proactive]` configuration section
   - Environment variable support

4. `itheris_modules/ProactiveGoalEngine.jl`
   - Already had scanning functions
   - Now called from main loop

## Next Steps

1. **Configure API keys** for voice (OpenAI/ElevenLabs)
2. **Set up calendar integration** for event-based suggestions
3. **Connect email** for backlog notifications
4. **Customize user profile** in `adaptive-kernel/cognition/user/UserModel.jl`

## Troubleshooting

### No Proactive Suggestions Appearing
- Check `ITHERIS_PROACTIVE_ENABLED=true`
- Verify calendar events exist (mock or real)
- Check logs: `grep -i "proactive" /home/badra/.itheris/logs/*.log`

### Voice Not Working
- Verify API keys: `echo $OPENAI_API_KEY`
- Check TTS provider config
- Try console-only mode: `export ITHERIS_VOICE_ANNOUNCEMENTS=false`

### Too Many/Few Notifications
- Adjust `max_daily_notifications` in config.toml
- Change `min_confidence` threshold
- Modify urgency thresholds

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                    MAIN LOOP (run.jl)                        │
│  Every 5 min: scan_for_goals!()                             │
└──────────────────────┬──────────────────────────────────────┘
                       │
                       ▼
┌─────────────────────────────────────────────────────────────┐
│              ProactiveGoalEngine.jl                          │
│  ┌─────────────┐ ┌──────────────┐ ┌─────────────┐            │
│  │Calendar Scan│ │Email Backlog │ │Weather      │            │
│  │(30-75 min)  │ │(>5 unread)   │ │(7-9 AM)     │            │
│  └─────────────┘ └──────────────┘ └─────────────┘            │
└──────────────────────┬──────────────────────────────────────┘
                       │ Returns Vector{ProactiveGoal}
                       ▼
┌─────────────────────────────────────────────────────────────┐
│            ProactiveNotifier.jl                              │
│  Routes by urgency:                                          │
│    High  (≥0.8) → Voice + GUI + Console                     │
│    Mid   (0.5)  → GUI + Console                             │
│    Low   (<0.5) → Console                                   │
│  Rate limiting: max 20/day, min 60s between                 │
└──────────────────────┬──────────────────────────────────────┘
                       │
           ┌───────────┼───────────┐
           ▼           ▼           ▼
       ┌──────┐    ┌──────┐   ┌──────┐
       │Voice │    │ GUI  │   │Console│
       │(TTS) │    │(ZMQ) │   │(Text) │
       └──────┘    └──────┘   └──────┘
```

## Summary

Itheris can now **autonomously discover** reasons to communicate:
- ✅ Proactive scanning every 5 minutes
- ✅ Personalized suggestions based on your profile
- ✅ Multi-channel notifications (voice/GUI/console)
- ✅ Rate limiting to prevent spam
- ✅ Configurable via environment variables and config.toml

**Status**: Ready to run with `./run_itheris.sh --no-tui`
