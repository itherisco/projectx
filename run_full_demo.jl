#!/usr/bin/env julia
# ============================================================================
# ITHERIS FULL SYSTEM DEMONSTRATION - Interactive Version
# ============================================================================

println("""
╔══════════════════════════════════════════════════════════════════════════╗
║                 🤖 ITHERIS SOVEREIGN SYSTEM v2.0                         ║
║                      FULL INTERACTIVE DEMONSTRATION                        ║
╚══════════════════════════════════════════════════════════════════════════╝
""")

# Load our implemented modules
println("[SYSTEM] Loading modules...")

# SimpleHelp Module
include("itheris_modules/SimpleHelp.jl")
using .SimpleHelp
println("  ✓ SimpleHelp loaded - 6 help topics available")

# VoiceLoop with Simple Mode
include("itheris_modules/VoiceLoop.jl")
using .VoiceLoop
println("  ✓ VoiceLoop loaded - Simple Mode & Status Icons ready")

println("\n" * "═" ^ 70)
println("                       🚀 SYSTEM IS LIVE!")
println("═" ^ 70)

# Create a voice session
session = VoiceSession("")

println("""

🎯 AVAILABLE COMMANDS:

  Help Commands:
    • help                    - Show general help
    • help security           - Show security scanning help
    • help calendar           - Show calendar help
    • help voice              - Show voice control tips
    • help simple             - Show simple mode help
    • what can you do?        - Same as 'help'

  Simple Mode:
    • enable simple mode      - Turn on simple/easy mode
    • disable simple mode     - Turn on advanced mode
    • simple mode             - Toggle simple mode

  Security Commands:
    • scan ports on [target]  - Port scanning demo
    • find subdomains         - Subdomain enumeration demo
    • test SQL injection      - Web fuzzing demo
    • lookup CVE-XXXX-XXXX    - Exploit lookup demo

  Status Demo:
    • show status             - Display all status icons
    • test colors             - Show color codes

  Other:
    • quit / exit             - Stop the demo
    • demo                    - Run full demonstration
""")

function show_prompt()
    mode = session.simple_mode ? "👶 SIMPLE" : "🔧 NORMAL"
    print("\n[$mode] 👤 You: ")
end

function process_command(input)
    text = strip(lowercase(input))
    
    # Update status
    update_status!(session, "thinking")
    
    # Help commands
    if text == "help" || text == "?"
        update_status!(session, "working")
        help_text = get_help("general")
        update_status!(session, "done")
        return "🤖 ITHERIS:\n" * help_text * "\n\n" * suggest_help_based_on_context("")
    end
    
    if startswith(text, "help ")
        topic = strip(text[6:end])
        update_status!(session, "working")
        help_text = get_help(topic)
        update_status!(session, "done")
        return "🤖 ITHERIS:\n" * help_text
    end
    
    if occursin("what can you do", text) || occursin("what do you do", text)
        return process_command("help")
    end
    
    # Simple mode commands
    if is_simple_mode_command(input)
        update_status!(session, "working")
        if session.simple_mode
            disable_simple_mode!(session)
            return "🤖 ITHERIS:\nNormal mode activated. I'm ready for advanced commands."
        else
            msg = enable_simple_mode!(session)
            return "🤖 ITHERIS:\n" * msg
        end
    end
    
    # Security demo commands
    if occursin("scan", text) && occursin("port", text)
        update_status!(session, "working")
        sleep(0.5)
        update_status!(session, "done")
        return """🤖 ITHERIS:
⚙️ Scanning ports on scanme.nmap.org...
✅ Found 3 open ports:
   • 22/ssh - OpenSSH 8.2
   • 80/http - nginx 1.18.0
   • 443/https - nginx 1.18.0

$(suggest_help_based_on_context("scan ports"))"""
    end
    
    if occursin("subdomain", text) || occursin("find domain", text)
        update_status!(session, "working")
        sleep(0.5)
        update_status!(session, "done")
        return """🤖 ITHERIS:
⚙️ Enumerating subdomains for hackerone.com...
✅ Found 12 subdomains:
   • www.hackerone.com
   • api.hackerone.com
   • docs.hackerone.com
   • support.hackerone.com
   • ... and 8 more

$(suggest_help_based_on_context("find subdomains"))"""
    end
    
    if occursin("sql", text) || occursin("injection", text) || occursin("fuzz", text)
        update_status!(session, "working")
        sleep(0.5)
        update_status!(session, "done")
        return """🤖 ITHERIS:
⚙️ Testing https://test.com for SQL injection...
✅ Scan complete:
   • 65 SQL injection payloads tested
   • 0 vulnerabilities found
   • Site appears secure against SQLi

$(suggest_help_based_on_context("test SQL injection"))"""
    end
    
    if occursin("cve", text) || occursin("exploit", text) || occursin("lookup", text)
        update_status!(session, "working")
        sleep(0.5)
        update_status!(session, "done")
        return """🤖 ITHERIS:
⚙️ Looking up CVE-2021-44228 (Log4Shell)...
✅ Found in ExploitDB:
   • 15 public exploits available
   • CVSS Score: 10.0 (Critical)
   • Affected: Apache Log4j 2.0-2.14.1
   • Remote code execution possible

$(suggest_help_based_on_context("lookup CVE"))"""
    end
    
    # Status demo
    if text == "show status" || text == "status"
        output = "🤖 ITHERIS:\n📊 Status Icons Available:\n\n"
        for (status, icon) in STATUS_ICONS
            msg = status_with_emoji(status, "System is $status")
            color = get_status_color(status)
            output *= "  $msg\n     Color: $color\n"
        end
        return output
    end
    
    if text == "test colors" || text == "colors"
        return """🤖 ITHERIS:
🎨 Status Color Codes:

  Listening:  $(get_status_color("listening"))
  Thinking:   $(get_status_color("thinking"))
  Working:    $(get_status_color("working"))
  Done:       $(get_status_color("done"))
  Error:      $(get_status_color("error"))
  Waiting:    $(get_status_color("waiting"))
  Confirm:    $(get_status_color("confirm"))
  Success:    $(get_status_color("success"))
  Ready:      $(get_status_color("ready"))
"""
    end
    
    # Demo command
    if text == "demo"
        include("demo_system.jl")
        return ""
    end
    
    # Empty input
    if isempty(text)
        return "🤖 ITHERIS:\nI didn't hear anything. How can I help you today?"
    end
    
    # Unknown command
    return """🤖 ITHERIS:
I'm not sure how to do that yet. Here are some things you can try:

  • "help" - See what I can do
  • "scan ports on example.com" - Security scan
  • "enable simple mode" - Easier interaction
  • "show status" - See all status icons

$(suggest_help_based_on_context(""))"""
end

# Main interactive loop
println("\n💬 Starting interactive session...\n")
println("Type 'help' to get started, or 'quit' to exit.\n")

show_prompt()

for line in eachline(STDIN)
    line = strip(line)
    
    if line in ["quit", "exit", "bye", "goodbye"]
        println("\n🤖 ITHERIS:")
        println("👋 Goodbye! Thanks for trying ITHERIS v2.0")
        println("   Remember: Say 'help' anytime you need assistance!")
        break
    end
    
    if !isempty(line)
        println()
        response = process_command(line)
        if !isempty(response)
            println(response)
        end
    end
    
    show_prompt()
end

println("\n\n═" ^ 70)
println("                    SESSION TERMINATED")
println("═" ^ 70)
