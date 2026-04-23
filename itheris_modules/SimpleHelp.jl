#!/usr/bin/env julia
# ============================================================================
# SimpleHelp.jl - Context-Aware Help System for ITHERIS
# ============================================================================
#
# Provides intuitive, context-aware help for users.
# Suggests relevant help based on what the user is doing.
#
# Usage:
#   include("itheris_modules/SimpleHelp.jl")
#   using .SimpleHelp
#
#   # Get general help
#   help_text = get_help("general")
#
#   # Get security-specific help
#   security_help = get_help("security")
#
#   # Get context-aware suggestion
#   tip = suggest_help_based_on_context("scan ports on target.com")
#
# ============================================================================

module SimpleHelp

export get_help, suggest_help_based_on_context, get_all_topics

# ============================================================================
# Help Content
# ============================================================================

const HELP_TOPICS = Dict{String, String}(
    "general" => """
    🤖 Hi! I'm ITHERIS, your friendly helper!
    
    You can ask me to:
    • 🔍 Search for things on the internet
    • 📅 Check your calendar or make plans  
    • 🌤 Tell you the weather
    • ✉️ Read or send messages
    • 🛡️ Check if websites are safe
    • 📝 Help you write things
    
    Just talk to me like you would to a friend!
    
    💡 Tips:
    • Say "help security" to learn about safety checks
    • Say "help calendar" to learn about scheduling
    • Say "help voice" for voice control tips
    • Say "simple mode" for easier interaction
    """,
    
    "security" => """
    🛡️ I can help keep things safe!
    
    Say things like:
    • "Check if example.com is safe"
    • "Scan ports on scanme.nmap.org"
    • "Find subdomains for hackerone.com"
    • "Test SQL injection on https://site.com/page?id=1"
    • "Check CVE-2021-44228 for exploits"
    • "Look for bad guys on my website"
    
    ⚠️ Important:
    • Only check websites you own or have permission to test
    • I'll always ask before doing something important
    • Safety first!
    
    💡 What I can find:
    • Open ports (doors to your computer)
    • Old software with known problems
    • Ways bad guys might break in
    • Missing security settings
    """,
    
    "calendar" => """
    📅 I can help with your schedule!
    
    Say things like:
    • "What meetings do I have today?"
    • "Schedule lunch tomorrow at 12"
    • "Cancel my 3pm meeting"
    • "When am I free next week?"
    • "Set a reminder for 5pm"
    • "Move my morning meeting to afternoon"
    
    💡 Tips:
    • Be specific about times ("3pm" not "afternoon")
    • I understand "tomorrow", "next week", "in 2 hours"
    • You can say "undo that" if I make a mistake
    """,
    
    "voice" => """
    🎤 Voice Control Tips
    
    How to talk to me:
    • Speak clearly and at normal speed
    • Wait for the beep before speaking
    • One command at a time works best
    
    Special words I understand:
    • "Stop" or "Cancel" - Stop what I'm doing
    • "Undo that" - Reverse the last action
    • "Explain" - Tell me why I did something
    • "Help" - Show this help message
    • "Simple mode" - Make everything easier
    • "Normal mode" - Go back to advanced mode
    
    🔊 If I don't understand:
    • Try saying it differently
    • Speak a bit slower
    • Check that your microphone is on
    """,
    
    "simple" => """
    👶 Simple Mode
    
    Simple mode makes me easier to use!
    
    What changes:
    • 🐢 I speak slower so you can understand
    • 🎯 I explain each step before doing it
    • ✅ I always ask before doing something important
    • 🎨 I use pictures (emojis) to show what's happening
    • 🆘 I give extra help when you need it
    
    How to use:
    • Say "simple mode" to turn it on
    • Say "normal mode" to turn it off
    • I'll remember your choice!
    
    👍 Perfect for:
    • First-time users
    • Kids learning to use computers
    • Anyone who wants things explained simply
    """,
    
    "scanning" => """
    🔍 Scanning & Testing
    
    I can check websites for problems!
    
    Types of scans:
    • Port Scan - Check which doors are open
    • Subdomain Search - Find all website addresses
    • SQL Injection Test - Check database safety
    • XSS Test - Check for script problems
    • Directory Fuzzing - Find hidden pages
    
    How to start:
    Just say what you want:
    • "Scan ports on example.com"
    • "Find subdomains for target.com"
    • "Check if my site has SQL injection"
    
    ⏱️ Scans take time:
    • Port scans: 30 seconds to 2 minutes
    • Subdomain search: 1-3 minutes
    • Web tests: 30 seconds to 5 minutes
    
    Please wait while I work!
    """
)

# ============================================================================
# Context-Aware Suggestions
# ============================================================================

const CONTEXT_KEYWORDS = Dict{String, String}(
    # Security-related commands
    "scan" => "security",
    "port" => "security",
    "subdomain" => "security",
    "nmap" => "security",
    "fuzz" => "security",
    "sql" => "security",
    "xss" => "security",
    "injection" => "security",
    "vulnerability" => "security",
    "exploit" => "security",
    "cve" => "security",
    "penetration" => "security",
    "pentest" => "security",
    "security" => "security",
    "hack" => "security",
    "protect" => "security",
    "safe" => "security",
    
    # Calendar-related commands
    "calendar" => "calendar",
    "schedule" => "calendar",
    "meeting" => "calendar",
    "appointment" => "calendar",
    "event" => "calendar",
    "remind" => "calendar",
    "plan" => "calendar",
    "agenda" => "calendar",
    "book" => "calendar",
    "reserve" => "calendar",
    "today" => "calendar",
    "tomorrow" => "calendar",
    "week" => "calendar",
    "month" => "calendar",
    
    # Email-related commands
    "email" => "general",
    "mail" => "general",
    "message" => "general",
    "send" => "general",
    "inbox" => "general",
    "gmail" => "general",
    "letter" => "general",
    
    # Weather-related commands
    "weather" => "general",
    "temperature" => "general",
    "rain" => "general",
    "snow" => "general",
    "forecast" => "general",
    "sunny" => "general",
    "cloudy" => "general",
    
    # Search-related commands
    "search" => "general",
    "find" => "general",
    "lookup" => "general",
    "google" => "general",
    "look for" => "general",
    "information" => "general",
    
    # Voice-related commands
    "voice" => "voice",
    "microphone" => "voice",
    "speak" => "voice",
    "listen" => "voice",
    "hear" => "voice",
    "sound" => "voice",
    
    # Mode-related commands
    "simple" => "simple",
    "easy" => "simple",
    "mode" => "simple",
    "beginner" => "simple",
    "advanced" => "simple",
)

# Suggestion templates
const SUGGESTION_TEMPLATES = Dict{String, String}(
    "security" => "💡 Tip: Say 'help security' to learn about keeping websites safe!",
    "calendar" => "💡 Tip: Say 'help calendar' to learn about making schedules!",
    "voice" => "💡 Tip: Say 'help voice' for tips on talking to me!",
    "simple" => "💡 Tip: Say 'help simple' to learn about easy mode!",
    "general" => "💡 Tip: Say 'help' to see everything I can do!",
)

# ============================================================================
# Public API
# ============================================================================

"""
    get_help(topic)

Get help text for a specific topic.

# Arguments
- `topic::String`: Topic name ("general", "security", "calendar", "voice", "simple", "scanning")

# Returns
- `String`: Help text with formatting

# Example
```julia
help_text = get_help("security")
```
"""
function get_help(topic::String)::String
    normalized = lowercase(strip(topic))
    
    if haskey(HELP_TOPICS, normalized)
        return HELP_TOPICS[normalized]
    else
        # Suggest available topics
        available = join(keys(HELP_TOPICS), ", ")
        return """
        🤔 I don't have help for "$topic"
        
        Available help topics:
        • general - What I can do
        • security - Website safety
        • calendar - Scheduling
        • voice - Voice control tips
        • simple - Easy mode
        • scanning - Testing websites
        
        Try: help [topic]
        """
    end
end

"""
    suggest_help_based_on_context(last_command)

Suggest relevant help based on what the user just did.

# Arguments
- `last_command::String`: The user's last command or query

# Returns
- `String`: Context-aware tip or empty string

# Example
```julia
tip = suggest_help_based_on_context("scan ports on example.com")
# Returns: "💡 Tip: Say 'help security' to learn about keeping websites safe!"
```
"""
function suggest_help_based_on_context(last_command::String)::String
    isempty(last_command) && return SUGGESTION_TEMPLATES["general"]
    
    cmd_lower = lowercase(last_command)
    
    # Check for error indicators
    error_keywords = ["error", "fail", "didn't work", "not working", "broken", "problem"]
    if any(kw -> occursin(kw, cmd_lower), error_keywords)
        return "💡 Having trouble? Say 'help' for guidance or 'simple mode' for easier interaction!"
    end
    
    # Check for keywords
    for (keyword, topic) in CONTEXT_KEYWORDS
        if occursin(keyword, cmd_lower)
            return get(SUGGESTION_TEMPLATES, topic, SUGGESTION_TEMPLATES["general"])
        end
    end
    
    # Default suggestion
    return SUGGESTION_TEMPLATES["general"]
end

"""
    get_all_topics()

Get list of all available help topics.

# Returns
- `Vector{String}`: List of topic names
"""
function get_all_topics()::Vector{String}
    return collect(keys(HELP_TOPICS))
end

# ============================================================================
# OpenClaw Interface
# ============================================================================

"""
    run_claw(task, token)

Standard Claw entry point for help system.

# Task Parameters
- `topic`: Help topic to retrieve (default: "general")
- `suggest`: If true, return context-aware suggestion instead
- `last_command`: Previous command for context-aware suggestions
"""
function run_claw(task, token)
    if get(task, :suggest, get(task, "suggest", false))
        last_cmd = get(task, :last_command, get(task, "last_command", ""))
        suggestion = suggest_help_based_on_context(last_cmd)
        return Dict{String,Any}(
            "type" => "suggestion",
            "text" => suggestion,
            "last_command" => last_cmd
        )
    else
        topic = get(task, :topic, get(task, "topic", "general"))
        help_text = get_help(topic)
        return Dict{String,Any}(
            "type" => "help",
            "topic" => topic,
            "text" => help_text,
            "available_topics" => get_all_topics()
        )
    end
end

end # module SimpleHelp
