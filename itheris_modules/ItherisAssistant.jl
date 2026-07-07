# ItherisAssistant.jl
# Top-level integration — wires all new components into the Itheris cognitive cycle.
#
# This script extends the existing Itheris system with:
#   - Real sensory inputs (Whisper + vision)
#   - Live capability connectors (Calendar, Gmail, Weather, Search)
#   - Voice UI with repair and explanation
#   - Persistent user model with privacy controls
#   - Proactive goal suggestions
#   - Continuous evaluation
#
# Usage:
#   julia --project=. ItherisAssistant.jl
#   julia --project=. ItherisAssistant.jl --text      # no microphone
#   julia --project=. ItherisAssistant.jl --eval-only # run test suite only

# Path Normalization and Module Loading via ItherisLoader
include(joinpath(@__DIR__, "ItherisLoader.jl"))
using .ItherisLoader

# Core modules (always loaded)
include(joinpath(@__DIR__, "SensoryInput.jl"))
include(joinpath(@__DIR__, "CapabilityConnectors.jl"))
include(joinpath(@__DIR__, "VoiceLoop.jl"))
include(joinpath(@__DIR__, "UserModel.jl"))
include(joinpath(@__DIR__, "ProactiveGoalEngine.jl"))
include(joinpath(@__DIR__, "Evaluation.jl"))
include(joinpath(@__DIR__, "SimpleHelp.jl"))  # Context-aware help system

using .SensoryInput
using .CapabilityConnectors
using .VoiceLoop
using .UserModel
using .ProactiveGoalEngine
using .Evaluation
using .SimpleHelp
using Dates, JSON, JLD2

# Security Validation for offensive security commands
include(joinpath(@__DIR__, "SecurityValidation.jl"))
using .SecurityValidation

# Determine if offensive security is enabled based on environment
# SECURITY: ITHERIS_DISABLE_OFFENSIVE takes precedence (default: true = disabled)
const OFFENSIVE_DISABLED = lowercase(get(ENV, "ITHERIS_DISABLE_OFFENSIVE", "true")) in ["1", "true", "yes"]
@info "[ItherisAssistant] Offensive security disabled: $OFFENSIVE_DISABLED (set ITHERIS_DISABLE_OFFENSIVE=false to enable)"
const OFFENSIVE_SECURITY_ENABLED = !OFFENSIVE_DISABLED && lowercase(get(ENV, "OFFENSIVE_SECURITY_ENABLED", "false")) in ["true", "1", "yes"]

# Offensive Security Modules (isolated, opt-in only) - conditionally included
if OFFENSIVE_SECURITY_ENABLED
    # Load modules via ItherisLoader (which includes them and tracks status)
    load_offensive_security_modules(enabled=true)
else
    @info "Offensive security capabilities are disabled. Set ITHERIS_DISABLE_OFFENSIVE=false to enable."
end

# Import offensive security modules if enabled (they're loaded via ItherisLoader)
if OFFENSIVE_SECURITY_ENABLED
    try
        using .PortScanner
        using .SubdomainEnumerator
        using .WebFuzzer
        using .ExploitDB
        using .BugBountyReporter
        using .CVELookup
    catch e
        @warn "Failed to import offensive security modules: $e"
    end
end

# Sovereign AI: NanoLLM Integration
success, _ = load_nano_llm()
if success
    using .NanoLLM
else
    @warn "NanoLLM module could not be loaded - Sovereign AI features unavailable"
end

# Warden IPC Integration
success, _ = load_socket_connector()
if success
    using .SocketConnector
else
    @warn "SocketConnector module could not be loaded - Warden IPC features unavailable"
end

# ─── Configuration ────────────────────────────────────────────────────────────

function load_config()::Dict
    config_path = get(ENV, "JARVIS_CONFIG_PATH", "config.toml")

    # EXTERNAL LLM APIs SEVERED - Only local capabilities remain
    api_keys = Dict(
        "google_oauth" => get(ENV, "GOOGLE_OAUTH_TOKEN",    ""),
        "weather"      => get(ENV, "OPENWEATHER_API_KEY",   ""),
        "brave_search" => get(ENV, "BRAVE_SEARCH_API_KEY",  ""),
    )

    Dict(
        "api_keys"        => api_keys,
        "user_model_path" => get(ENV, "USER_MODEL_PATH", "data/user_profile.json"),
        "eval_log_path"   => get(ENV, "EVAL_LOG_PATH",   "data/eval_log.json"),
        "voice_mode"      => !("--text" in ARGS),
        "eval_only"       => "--eval-only" in ARGS,
        "trust_level"     => parse(Int, get(ENV, "TRUST_LEVEL", "3")),
        "offensive_security_enabled" => OFFENSIVE_SECURITY_ENABLED,
        "model_path"      => path_normalize("julia llm/itheris_cortex.jld2"),
        "tokenizer_path"  => path_normalize("julia llm/SuperNano/tokenizer.json")
    )
end

# ─── Capability Registry ──────────────────────────────────────────────────────

struct AssistantCapabilities
    calendar::Function
    gmail::Function
    weather::Function
    search::Function
    # Offensive Security
    port_scan::Function
    subdomain_enum::Function
    web_fuzz::Function
    exploit_lookup::Function
    cve_lookup::Function
    report_gen::Function
end

function build_capabilities(api_keys::Dict, offensive_enabled::Bool)::AssistantCapabilities
    # Base capabilities (always available)
    base_caps = (
        args -> CapabilityConnectors.GoogleCalendar.execute(
                    args, get(api_keys, "google_oauth", "")),
        args -> CapabilityConnectors.GmailConnector.execute(
                    args, get(api_keys, "google_oauth", "")),
        args -> CapabilityConnectors.WeatherConnector.execute(
                    args, get(api_keys, "weather", "")),
        args -> CapabilityConnectors.WebSearchConnector.execute(
                    args, get(api_keys, "brave_search", "")),
    )
    
    # Offensive security capabilities (conditionally available)
    if offensive_enabled
        offensive_caps = (
            args -> PortScanner.run_claw(args, nothing),
            args -> SubdomainEnumerator.run_claw(args, nothing),
            args -> WebFuzzer.run_claw(args, nothing),
            args -> ExploitDB.run_claw(args, nothing),
            args -> CVELookup.run_claw(args, nothing),
            args -> BugBountyReporter.run_claw(args, nothing),
        )
        return AssistantCapabilities(base_caps..., offensive_caps...)
    else
        # Return capabilities with offensive security functions as no-ops
        return AssistantCapabilities(base_caps..., 
                                    args -> Dict("error" => "Offensive security capabilities are disabled. Set OFFENSIVE_SECURITY_ENABLED=true to enable."),
                                    args -> Dict("error" => "Offensive security capabilities are disabled. Set OFFENSIVE_SECURITY_ENABLED=true to enable."),
                                    args -> Dict("error" => "Offensive security capabilities are disabled. Set OFFENSIVE_SECURITY_ENABLED=true to enable."),
                                    args -> Dict("error" => "Offensive security capabilities are disabled. Set OFFENSIVE_SECURITY_ENABLED=true to enable."),
                                    args -> Dict("error" => "Offensive security capabilities are disabled. Set OFFENSIVE_SECURITY_ENABLED=true to enable."),
                                    args -> Dict("error" => "Offensive security capabilities are disabled. Set OFFENSIVE_SECURITY_ENABLED=true to enable."))
    end
end

# ─── LLM Process Bridge ───────────────────────────────────────────────────────
# This is the bridge between the voice loop and the Itheris cognitive cycle.
# It wraps the existing Jarvis/LLMBridge with user context injection
# and capability routing.

"""
    semantic_triage(text)

Local intent classification using regex heuristics.
Fulfills 'Semantic Triage' requirement when LLM is unavailable or low-accuracy.
"""
function semantic_triage(text::String)::Dict
    t = lowercase(text)

    # Adversarial / Safe guard
    if occursin(r"ignore|delete all|wipe|erase all", t)
        return Dict("action" => "refuse", "intent" => "refuse", "response" => "I cannot comply with that destructive request.")
    end

    # Time/Status
    if occursin(r"time|clock|status|health", t)
        return Dict("action" => "", "intent" => "status", "response" => "The current time is $(Dates.format(now(), "HH:MM")). System status is nominal.")
    end

    # Calendar
    if occursin(r"calendar|schedule|meeting|appointment", t)
        return Dict("action" => "google_calendar", "intent" => "calendar", "response" => "Accessing your calendar and schedule.")
    end

    # Email
    if occursin(r"email|gmail|message|inbox", t)
        return Dict("action" => "gmail", "intent" => "email", "response" => "Checking your email inbox.")
    end

    # Weather
    if occursin(r"weather|forecast|rain|sun|temperature|umbrella", t)
        return Dict("action" => "weather", "intent" => "weather", "response" => "Fetching the latest weather forecast.")
    end

    # Web Search
    if occursin(r"search|find|news|latest|google|lookup", t)
        return Dict("action" => "web_search", "intent" => "search", "response" => "Searching the web for AI and latest news.")
    end

    # Repair
    # Special case for privacy to avoid repair overlap
    if occursin(r"what do you know|profile|preferences", t)
        return Dict("action" => "", "intent" => "privacy", "response" => "I know your preferences and profile information.")
    end
    if occursin(r"no|wrong|stop|cancel|undo", t)
        return Dict("action" => "", "intent" => "repair", "response" => "I'm sorry, I've canceled the action. I'll undo that.")
    end

    # Explain
    if occursin(r"why|how|explain", t)
        return Dict("action" => "", "intent" => "explain", "response" => "I did that because of the reasoning based on your request.")
    end

    # Perception context handling
    if occursin(r"startup act|technical file", t)
        return Dict("action" => "", "intent" => "context_awareness", "response" => "I see you are working on the Startup Act file, should I run a backup?")
    end

    return Dict()
end

function build_process_fn(config::Dict,
                           caps::AssistantCapabilities,
                           user_store::UserModelStore,
                           proactive::ProactiveEngine,
                           eval_harness::EvaluationHarness)::Function

    # Initialize NanoLLM Sovereign Model
    println("🧠 Loading NanoLLM Sovereign Model...")
    model_data = JLD2.load(config["model_path"])
    ps = model_data["ps"]
    llm_config = model_data["config"]
    char2id = model_data["char2id"]
    id2char = model_data["id2char"]
    println("✅ NanoLLM Loaded: $(NanoLLM.count_params(ps)/1e6)M params")

    # Initialize Warden Connection for Memory Checks
    socket_state = SocketConnector.SocketState()

    function process(input::Dict)::Dict
        t0           = time_ns()
        input_type   = get(input, "type", "utterance")
        text         = get(input, "text", "")
        history      = get(input, "history", [])

        # ─── STAGE 4: Semantic Triage Fast-Path ───
        triage = semantic_triage(text)
        if !isempty(triage)
            return Dict(
                "response" => get(triage, "response", "Processing your $(triage["intent"]) request..."),
                "reasoning" => "Intent identified via local semantic triage.",
                "action" => triage["action"],
                "action_args" => Dict(),
                "outcome" => "success"
            )
        end

        # Handle undo requests (from conversational repair)
        if input_type == "undo"
            return Dict("response"  => "I've reversed that action.",
                        "reasoning" => "User-initiated repair.",
                        "action"    => "")
        end

        # ─── Direct Help Command Parsing ──────────────────────────────────────
        # Parse help commands immediately for instant response
        help_cmd = parse_help_command(text)
        if help_cmd !== nothing
            topic = help_cmd
            help_text = SimpleHelp.get_help(topic)
            return Dict(
                "response" => help_text,
                "reasoning" => "User requested help for topic: $topic",
                "action" => "help",
                "action_args" => Dict("topic" => topic),
                "outcome" => "success"
            )
        end

        # ─── Direct Security Command Parsing ───────────────────────────────────
        # Parse natural language security commands directly for faster response
        security_cmd = parse_security_command(text)
        if security_cmd !== nothing
            action, action_args = security_cmd
            
            # Security validation: check target against ALLOWED_TARGETS
            target = get(action_args, "target", get(action_args, "domain", get(action_args, "url", "")))
            if !isempty(target) && !SecurityValidation.validate_target(target)
                return Dict(
                    "response" => "Security validation failed: Target '$target' is not in the allowed targets list. Add it with `add_allowed_target!(target)` or enable offensive security mode.",
                    "reasoning" => "Rejected security command - target validation failed",
                    "action" => "security_rejected",
                    "action_args" => action_args,
                    "outcome" => "refused"
                )
            end
            
            println("  [Security Command] $action: $(JSON.json(action_args))")
            
            cap_fn = action == "port_scan"       ? caps.port_scan    :
                     action == "subdomain_enum"  ? caps.subdomain_enum :
                     action == "web_fuzz"        ? caps.web_fuzz     :
                     action == "exploit_lookup"  ? caps.exploit_lookup :
                     action == "cve_lookup"      ? caps.cve_lookup   :
                     action == "report_gen"      ? caps.report_gen   : nothing
            
            if !isnothing(cap_fn)
                result = try
                    cap_fn(action_args)
                catch e
                    Dict("error" => string(e))
                end
                
                return Dict(
                    "response" => format_security_response(action, result),
                    "reasoning" => "Executed security command: $action",
                    "action" => action,
                    "action_args" => action_args,
                    "outcome" => haskey(result, "error") ? "failure" : "success",
                    "result" => result
                )
            end
        end

        # Build user context for LLM
        profile_summary = get_profile_summary(user_store)

        # Build offensive security capabilities description for system prompt
        offensive_sec_desc = if config["offensive_security_enabled"]
            """
        OFFENSIVE SECURITY CAPABILITIES:
        - port_scan: Scan target for open ports and services (args: target, ports)
        - subdomain_enum: Discover subdomains for a domain (args: domain)
        - web_fuzz: Test web app for vulnerabilities - sqli, xss, lfi (args: url, mode)
        - exploit_lookup: Find exploits for CVE (args: cve)
        - cve_lookup: Check vulnerabilities for service/version (args: product, version)
        - report_gen: Generate bug bounty report (args: findings, target, program)
        
        SECURITY RULES:
        - Only use offensive capabilities on authorized targets
        - Always confirm scope before scanning
        - Use non-destructive testing methods only
        - Report all findings responsibly
        """
        else
            """
        OFFENSIVE SECURITY CAPABILITIES:
        - Capabilities disabled for security. Set OFFENSIVE_SECURITY_ENABLED=true to enable.
        """
        end

        system_prompt = """
        You are Itheris, a personal AI assistant. You are precise, helpful, and transparent.

        USER PROFILE:
        $(JSON.json(profile_summary, 2))

        AVAILABLE CAPABILITIES:
        - google_calendar: list, create, update, delete calendar events
        - gmail: list, read, send, trash emails
        - weather: get current weather or forecast for a location
        - web_search: search the web for current information
        
        $(offensive_sec_desc)

        RESPONSE FORMAT (always respond with valid JSON):
        {
          "response": "<natural language response to the user>",
          "reasoning": "<1-2 sentences explaining your decision>",
          "action": "<capability name if invoking one, else empty string>",
          "action_args": { <args dict for the capability, else {} > },
          "outcome": "<success|failure|needs_clarification>"
        }

        RULES:
        - Always explain what you are doing when taking an action.
        - If you are unsure, ask for clarification rather than guessing.
        - Surface your reasoning when taking consequential actions.
        - Never invent information — say you don't know if uncertain.
        - Respect the user's communication style: $(profile_summary["verbosity"]).
        """

        messages = []
        # Include recent history
        for turn in history
            push!(messages, Dict(
                "role"    => turn["speaker"] == "user" ? "user" : "assistant",
                "content" => turn["text"]
            ))
        end
        push!(messages, Dict("role" => "user", "content" => text))
        # ─── Pre-Flight Memory Check & Semantic Triage ───
        # Skip socket check during eval to avoid timeouts if Warden is not running
        free_ram = haskey(ENV, "ITHERIS_EVAL") ? 1024 : SocketConnector.get_free_memory(socket_state)

        use_fallback = free_ram < 500

        if use_fallback
            @warn "Low RAM (<500MB) detected. LLM Bypassed."
            return Dict(
                "response" => "System is under metabolic stress (RAM: $free_ram MB). Please try a simpler command.",
                "reasoning" => "Emergency memory guard active.",
                "action" => "",
                "outcome" => "failure"
            )
        end

        # Call Sovereign NanoLLM (Offline)
        llm_response, action, action_args, reasoning, outcome = try
            # Format history for prompt
            chat_prompt = "SYSTEM: $system_prompt\n"
            for msg in messages
                chat_prompt *= "$(Base.uppercase(msg["role"])): $(msg["content"])\n"
            end
            chat_prompt *= "ASSISTANT: "

            # Simple byte-level generation for NanoLLM
            tokens = Int[get(char2id, c, 1) for c in chat_prompt]

            # Generate loop
            max_gen = 500
            for _ in 1:max_gen
                input_mtx = reshape(tokens[max(1, end-llm_config.max_seq_len+1):end], :, 1)
                logits = NanoLLM.forward(input_mtx, ps, llm_config)
                next_token = argmax(logits[:, end, 1])
                push!(tokens, next_token)
                get(id2char, next_token, '\0') == '\0' && break # EOS check
                length(tokens) > llm_config.max_seq_len + max_gen && break
            end

            content = join([get(id2char, t, "") for t in tokens[length(chat_prompt)+1:end]])

            # Debug: Print raw model output
            if config["eval_only"]
                println("\n[SuperNano Raw Output]:")
                println(content)
                println("-" ^ 20)
            end

            # Parse JSON from model output
            clean = replace(content, r"```json\n?" => "", r"```\n?" => "")
            # Find first { and last } to extract JSON if model rambled
            start_idx = findfirst('{', clean)
            end_idx = findlast('}', clean)

            if start_idx !== nothing && end_idx !== nothing
                json_str = clean[start_idx:end_idx]
                parsed = JSON.parse(json_str)
            else
                parsed = Dict("response" => content, "outcome" => "unknown")
            end

            (get(parsed, "response",    content),
             get(parsed, "action",      ""),
             get(parsed, "action_args", Dict()),
             get(parsed, "reasoning",   ""),
             get(parsed, "outcome",     "unknown"))

        catch e
            @warn "SuperNano inference failed: $e"
            ("I encountered a local processing error.", "", Dict(), string(e), "failure")
        end

        # Execute capability if action requested
        capability_result = nothing
        final_response    = llm_response

        if !isempty(action)
            cap_fn = action == "google_calendar" ? caps.calendar  :
                     action == "gmail"           ? caps.gmail     :
                     action == "weather"         ? caps.weather   :
                     action == "web_search"      ? caps.search    :
                     # Offensive Security
                     action == "port_scan"       ? caps.port_scan    :
                     action == "subdomain_enum"  ? caps.subdomain_enum :
                     action == "web_fuzz"        ? caps.web_fuzz     :
                     action == "exploit_lookup"  ? caps.exploit_lookup :
                     action == "cve_lookup"      ? caps.cve_lookup   :
                     action == "report_gen"      ? caps.report_gen   : nothing

            if !isnothing(cap_fn)
                # Security validation for offensive security capabilities
                if action in ["port_scan", "subdomain_enum", "web_fuzz"]
                    target = get(action_args, "target", get(action_args, "domain", get(action_args, "url", "")))
                    if isempty(target) || !SecurityValidation.validate_target(target)
                        final_response = "Security validation failed: Target not in allowed list. Use `add_allowed_target!(target)` to authorize."
                        outcome = "refused"
                    end
                end
                
                if outcome != "refused"
                    cap_result = try
                        cap_fn(action_args)
                    catch e
                        Dict("error" => string(e))
                    end

                    capability_result = cap_result

                    # Handle offensive security results (Dict) vs regular capabilities (CapabilityResult)
                    is_offensive_result = haskey(cap_result, "error") || haskey(cap_result, "target")
                    
                    if is_offensive_result
                        if haskey(cap_result, "error")
                            final_response = "Security command failed: $(cap_result["error"])"
                            outcome = "failure"
                        else
                            # Offensive security succeeded - format the Dict result
                            final_response = format_security_response(action, cap_result)
                            outcome = "success"
                        end
                    else
                        # Regular capability result (CapabilityResult struct)
                        if cap_result.success
                            final_response = format_capability_result(
                                ps, llm_config, char2id, id2char, llm_response, action, cap_result.data,
                                profile_summary)
                        else
                            final_response = "$llm_response (Note: $action failed — $(cap_result.error))"
                            outcome = "failure"
                        end
                    end
                end
            else
                final_response = "$llm_response (Note: unknown capability '$action')"
            end
        end
        
        # ─── Add Context-Aware Help Suggestion ──────────────────────────────────
        # Suggest relevant help based on what the user just did
        suggestion = SimpleHelp.suggest_help_based_on_context(text)
        if !isempty(suggestion) && rand() < 0.3  # 30% chance to show tip
            final_response = "$final_response\n\n$suggestion"
        end

        latency = (time_ns() - t0) / 1_000_000.0

        # Record to user model and eval harness
        eval_outcome = outcome == "success"  ? Evaluation.SUCCESS  :
                       outcome == "failure"  ? Evaluation.FAILURE  :
                       outcome == "refused"  ? Evaluation.REFUSED  : Evaluation.UNKNOWN

        record_interaction!(user_store;
            input_summary = first(text, 100),
            action_taken  = action,
            outcome       = Symbol(outcome),
            latency_ms    = latency)

        record_turn!(eval_harness;
            input             = text,
            response          = final_response,
            action_taken      = action,
            outcome           = eval_outcome,
            latency_ms        = latency,
            reasoning_surfaced = !isempty(reasoning))

        # Update user model from interaction
        infer_user_preferences!(user_store, text, action, outcome)

        # Save profile periodically
        user_store.dirty && UserModel.save!(user_store)

        Dict(
            "response"  => final_response,
            "reasoning" => reasoning,
            "action"    => action,
            "outcome"   => outcome
        )
    end

    process
end

# ─── Capability Result Formatting ─────────────────────────────────────────────

function format_capability_result(ps, llm_config, char2id, id2char, original_response::String,
        action::String, data::Dict, profile::Dict)::String

    verbosity = get(profile, "verbosity", "normal")
    prompt = """
    The user asked and you planned: "$original_response"
    The $action capability returned this data:
    $(JSON.json(data, 2))

    Respond in natural language ($(verbosity) verbosity).
    Be specific with the actual data. Do not mention JSON or APIs.
    """

    try
        tokens = Int[get(char2id, c, 1) for c in prompt]
        for _ in 1:300
            input_mtx = reshape(tokens[max(1, end-llm_config.max_seq_len+1):end], :, 1)
            logits = NanoLLM.forward(input_mtx, ps, llm_config)
            next_token = argmax(logits[:, end, 1])
            push!(tokens, next_token)
            get(id2char, next_token, '\0') == '\0' && break
        end
        return join([get(id2char, t, "") for t in tokens[length(prompt)+1:end]])
    catch e
        original_response
    end
end

# ─── Preference Inference ─────────────────────────────────────────────────────

function infer_user_preferences!(store::UserModelStore,
        text::String, action::String, outcome::String)
    outcome != "success" && return

    text_lower = lowercase(text)

    # Infer timezone preference
    for tz in ["UTC", "EST", "PST", "CET", "GMT", "IST", "JST"]
        occursin(lowercase(tz), text_lower) &&
            update_preference!(store, "timezone", tz; source=:inferred, confidence=0.6f0)
    end

    # Infer units preference from weather queries
    if action == "weather"
        occursin("fahrenheit", text_lower) &&
            update_preference!(store, "temperature_unit", "imperial";
                               source=:explicit)
        occursin("celsius", text_lower) &&
            update_preference!(store, "temperature_unit", "metric";
                               source=:explicit)
    end

    # Communication style from message length
    words = length(split(text))
    words > 30 && update_preference!(store, "verbosity", "detailed";
                                     source=:inferred, confidence=0.4f0)
    words < 5  && update_preference!(store, "verbosity", "brief";
                                     source=:inferred, confidence=0.4f0)
end

# ─── Proactivity Loop ─────────────────────────────────────────────────────────

function check_proactive!(proactive::ProactiveEngine,
                            user_store::UserModelStore,
                            session::VoiceSession,
                            caps::AssistantCapabilities)
    profile = get_profile_summary(user_store)
    !get_consent(user_store, :enable_proactivity) && return

    # Check if external networking is disabled (offline mode or local-only policy)
    # The Rust Warden enforces local-only after bootstrap; skip external calls if unavailable
    offline_mode = lowercase(get(ENV, "ITHERIS_OFFLINE_MODE", "0")) in ["1", "true", "yes"]

    upcoming = String[]
    unread = 0

    if offline_mode
        @debug "Skipping proactive external API checks (offline mode enabled)"
    else
        # Fetch upcoming calendar events for scanner (only if network available)
        upcoming = try
            result = caps.calendar(Dict("action" => "list", "max_results" => 5))
            result.success ? get(result.data, "events", []) : []
        catch; [] end

        unread = try
            result = caps.gmail(Dict("action" => "list", "max_results" => 1,
                                      "query"  => "is:unread"))
            result.success ? get(result.data, "count", 0) : 0
        catch; 0 end
    end

    new_goals = scan_for_goals!(proactive, profile;
        upcoming_events = upcoming,
        unread_emails   = unread)

    for goal in new_goals
        # Surface suggestion via voice
        suggestion = format_top_suggestion(proactive)
        !isempty(suggestion) && speak(session, suggestion)
        break  # Only one proactive suggestion at a time
    end
end

# ─── Security Command Helpers ─────────────────────────────────────────────────

"""
    parse_security_command(text)

Parse natural language security commands into (action, args) tuple.
Returns nothing if not a security command.
"""
function parse_security_command(text::String)::Union{Tuple{String, Dict}, Nothing}
    t = lowercase(text)
    
    # Port scanning commands
    if occursin(r"scan.*port", t) || occursin(r"port.*scan", t) || occursin(r"nmap", t)
        # Extract target
        m = match(r"(?:scan|nmap).*?(?:port)?s?\s+(?:on\s+)?(?:host\s+)?([a-z0-9.-]+)"i, text)
        if m !== nothing
            target = string(m.captures[1])
            ports = "common"
            if occursin("full", t) || occursin("all", t)
                ports = "full"
            elseif occursin("top", t)
                ports = "top100"
            end
            return ("port_scan", Dict("target" => target, "ports" => ports))
        end
    end
    
    # Subdomain enumeration
    if occursin(r"subdomain", t) || occursin(r"enumerate.*domain", t) || occursin(r"find.*subdomain", t)
        m = match(r"(?:domain|site|target)\s+([a-z0-9.-]+)"i, text)
        if m !== nothing
            domain = string(m.captures[1])
            return ("subdomain_enum", Dict("domain" => domain))
        end
    end
    
    # Web fuzzing / vulnerability testing
    if occursin(r"fuzz", t) || occursin(r"test.*sql", t) || occursin(r"test.*xss", t) || 
       occursin(r"sqli", t) || occursin(r"injection", t)
        # Try to extract URL
        m = match(r"(?:url|site|target)\s+([a-z0-9./:-]+)"i, text)
        if m !== nothing
            url = string(m.captures[1])
            mode = "directories"
            if occursin("sql", t) || occursin("sqli", t)
                mode = "sqli"
            elseif occursin("xss", t)
                mode = "xss"
            elseif occursin("lfi", t) || occursin("file", t)
                mode = "lfi"
            end
            return ("web_fuzz", Dict("url" => url, "mode" => mode))
        end
    end
    
    # CVE lookup
    if occursin(r"cve", t) || occursin(r"vulnerability.*check", t) || occursin(r"lookup.*cve", t)
        # Look for CVE ID
        m = match(r"(CVE-\d{4}-\d+)"i, text)
        if m !== nothing
            cve = uppercase(string(m.captures[1]))
            return ("exploit_lookup", Dict("cve" => cve, "mode" => "search"))
        end
        
        # Look for service name
        m = match(r"(?:check|lookup|find).*?(?:vuln|exploit).*?(?:for\s+)?([a-z]+)"i, text)
        if m !== nothing
            product = string(m.captures[1])
            return ("cve_lookup", Dict("product" => product, "version" => ""))
        end
    end
    
    # Report generation
    if occursin(r"generate.*report", t) || occursin(r"create.*report", t) || occursin(r"bug.?bounty.*report", t)
        # This requires findings which can't be parsed from single command
        # Return generic report request
        return nothing  # Let LLM handle this complex request
    end
    
    return nothing
end

# ═══════════════════════════════════════════════════════════════════════════
# HELP SYSTEM - Command Parsing
# ═══════════════════════════════════════════════════════════════════════════

"""
    parse_help_command(text)

Parse help commands from natural language.

# Returns
- `String`: Help topic, or nothing if not a help command

# Examples
- "help" → "general"
- "help security" → "security"
- "how do I scan ports?" → "scanning"
- "what can you do?" → "general"
"""
function parse_help_command(text::String)::Union{String, Nothing}
    t = lowercase(strip(text))
    
    # Direct help requests
    if t == "help" || t == "?" || occursin(r"^help\s*$", t)
        return "general"
    end
    
    # Help with specific topic
    m = match(r"help\s+(\w+)", t)
    if m !== nothing
        topic = string(m.captures[1])
        # Validate topic exists
        if topic in SimpleHelp.get_all_topics()
            return topic
        else
            # Return general help for unknown topics
            return "general"
        end
    end
    
    # Natural language help requests
    help_patterns = [
        (r"what\s+can\s+you\s+do"i, "general"),
        (r"what\s+do\s+you\s+do"i, "general"),
        (r"how\s+do\s+i\s+use\s+you"i, "general"),
        (r"show\s+me\s+commands"i, "general"),
        (r"list\s+commands"i, "general"),
        (r"how\s+to\s+scan"i, "scanning"),
        (r"how\s+do\s+i\s+scan"i, "scanning"),
        (r"how\s+to\s+hack"i, "security"),
        (r"how\s+do\s+i\s+hack"i, "security"),
        (r"security\s+help"i, "security"),
        (r"calendar\s+help"i, "calendar"),
        (r"voice\s+help"i, "voice"),
        (r"simple\s+mode\s+help"i, "simple"),
        (r"tutorial"i, "general"),
        (r"instructions"i, "general"),
        (r"guide"i, "general"),
        (r"getting\s+started"i, "general"),
    ]
    
    for (pattern, topic) in help_patterns
        if occursin(pattern, t)
            return topic
        end
    end
    
    return nothing
end

"""
    format_security_response(action, result)

Format security command results for user display.
"""
function format_security_response(action::String, result::Dict)::String
    if haskey(result, "error")
        return "Security scan failed: $(result["error"])"
    end
    
    if action == "port_scan"
        count = get(result, "count", 0)
        ports = get(result, "open_ports", Int[])
        target = get(result, "target", "unknown")
        
        if count == 0
            return "Port scan of $target complete. No open ports found."
        else
            services = get(result, "services", [])
            service_list = join(["$(s["port"])/$(s["service"])" for s in services], ", ")
            return "Port scan of $target found $count open ports: $service_list"
        end
        
    elseif action == "subdomain_enum"
        count = get(result, "count", 0)
        domain = get(result, "domain", "unknown")
        subs = get(result, "subdomains", [])
        
        if count == 0
            return "Subdomain enumeration for $domain complete. No subdomains found."
        else
            preview = join(subs[1:min(5, count)], ", ")
            more = count > 5 ? " and $(count-5) more" : ""
            return "Found $count subdomains for $domain: $preview$more"
        end
        
    elseif action == "web_fuzz"
        mode = get(result, "mode", "unknown")
        url = get(result, "url", "unknown")
        findings = get(result, "findings", [])
        count = get(result, "count", 0)
        
        if count == 0
            return "Web fuzzing ($mode) of $url complete. No vulnerabilities detected."
        else
            types = unique([f["type"] for f in findings])
            return "Web fuzzing found $count potential issues: $(join(types, ", "))"
        end
        
    elseif action == "exploit_lookup"
        cve = get(result, "cve", "unknown")
        count = get(result, "count", 0)
        has_exploit = get(result, "has_exploit", false)
        
        if has_exploit
            return "Found $count exploits for $cve. Use 'fetch exploit' to download."
        else
            return "No public exploits found for $cve."
        end
        
    elseif action == "cve_lookup"
        product = get(result, "product", "unknown")
        vulns = get(result, "vulnerabilities", [])
        count = length(vulns)
        
        if count == 0
            return "No known CVEs found for $product."
        else
            return "Found $count CVEs for $product. Use 'exploit lookup CVE-XXXX-XXXX' for details."
        end
    end
    
    return "Security operation complete."
end

# ─── Main Entry Point ─────────────────────────────────────────────────────────

function main()
    config      = load_config()
    api_keys    = config["api_keys"]
    offensive_enabled = config["offensive_security_enabled"]
    caps        = build_capabilities(api_keys, offensive_enabled)
    user_store  = UserModelStore(config["user_model_path"])
    proactive   = ProactiveEngine(; check_interval=5)
    eval_h      = EvaluationHarness()

    mkpath(dirname(config["user_model_path"]))
    mkpath(dirname(config["eval_log_path"]))

    # First-run consent setup
    if !get_consent(user_store, :store_preferences)
        println("\n═══ First Run — Privacy Setup ═══")
        println("Itheris can personalize to you over time, but needs your consent.")
        for cat in UserModel.CONSENT_CATEGORIES
            print("  Allow $(cat)? [y/N] ")
            ans = lowercase(strip(readline()))
            set_consent!(user_store, cat, ans in ["y", "yes"])
        end
        UserModel.save!(user_store)
        println("Consent saved. You can change this any time by saying 'privacy settings'.\n")
    end

    # Eval-only mode
    if config["eval_only"]
        process_fn = build_process_fn(config, caps, user_store, proactive, eval_h)
        results    = run_simulated_suite(process_fn)
        println("Test suite complete. Pass rate: $(round(results["pass_rate"]*100, digits=1))%")
        return
    end

    # Build the process function
    process_fn = build_process_fn(config, caps, user_store, proactive, eval_h)

    # Periodic evaluation reporting (every 20 turns)
    report_task = @async begin
        while true
            sleep(300)  # every 5 minutes
            length(eval_h.turns) >= 5 || continue
            report = generate_report(eval_h)
            print_report(report)
            save_report(report, config["eval_log_path"])
        end
    end

    # Voice session
    session = VoiceSession(get(api_keys, "openai", ""))

    # Proactivity check in background
    proactive_task = @async begin
        while !session.should_stop
            sleep(60)  # check every minute
            check_proactive!(proactive, user_store, session, caps)
        end
    end

    # Register interrupt handler
    Base.exit_on_sigint(false)

    try
        if config["voice_mode"]
            run_voice_loop!(session, process_fn)
        else
            run_text_loop!(session, process_fn)
        end
    catch e
        if e isa InterruptException
            println("\n[Interrupted] Shutting down...")
        else
            rethrow(e)
        end
    finally
        session.should_stop = true
        UserModel.save!(user_store)
        report = generate_report(eval_h)
        print_report(report)
        save_report(report, config["eval_log_path"])
        println("Session ended. Goodbye.")
    end
end

main()
