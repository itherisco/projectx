# cognition/goals/ProactiveGoalEngine.jl
# Generates proactive goals by reasoning over the user model.
# Proactive goals are SUGGESTIONS only — they must pass Kernel.approve()
# before any action is taken, and the user must confirm when trust < FULL.
#
# Examples of proactive behavior:
#   - "You have a meeting in 30 min but no travel plan → suggest directions"
#   - "You usually check weather on Monday mornings → pre-fetch it"
#   - "Your recurring goal 'send weekly report' hasn't happened this Friday"

module ProactiveGoalEngine

using Dates, JSON

export ProactiveGoal, ProactiveEngine
export scan_for_goals!, approve_goal, dismiss_goal, get_pending_goals

# ─── Constants ────────────────────────────────────────────────────────────────

const MAX_PENDING_GOALS = 10
const GOAL_TTL_MINUTES  = 60    # goals expire after this if not acted on
const MIN_CONFIDENCE    = 0.6f0 # below this, don't surface to user

# ─── Data Structures ──────────────────────────────────────────────────────────

@enum GoalStatus PENDING APPROVED DISMISSED EXPIRED EXECUTED

mutable struct ProactiveGoal
    id::String
    title::String
    description::String
    suggested_action::String      # capability name to invoke
    suggested_args::Dict{String,Any}
    confidence::Float32           # how sure we are this is wanted
    urgency::Float32              # time sensitivity [0,1]
    reasoning::String             # why we think this is needed
    created_at::DateTime
    expires_at::DateTime
    status::GoalStatus
    required_trust::Int           # minimum trust level for auto-approval
end

function ProactiveGoal(;
        title::String,
        description::String,
        action::String,
        args::Dict{String,Any}    = Dict{String,Any}(),
        confidence::Float32       = 0.7f0,
        urgency::Float32          = 0.5f0,
        reasoning::String         = "",
        ttl_minutes::Int          = GOAL_TTL_MINUTES,
        required_trust::Int       = 3)
    ProactiveGoal(
        string(Base.UUID(rand(UInt128))),
        title, description, action, args,
        confidence, urgency, reasoning,
        now(), now() + Minute(ttl_minutes),
        PENDING, required_trust
    )
end

mutable struct ProactiveEngine
    pending_goals::Vector{ProactiveGoal}
    dismissed_titles::Set{String}   # don't re-suggest dismissed goals today
    dismissed_reset::Date
    check_interval_minutes::Int
    last_check::DateTime
end

function ProactiveEngine(; check_interval::Int = 5)
    ProactiveEngine(
        ProactiveGoal[], Set{String}(),
        today(), check_interval, now() - Minute(check_interval + 1)
    )
end

# ─── Goal Scanners ────────────────────────────────────────────────────────────
# Each scanner takes (engine, user_profile_summary, current_datetime)
# and returns Vector{ProactiveGoal}

"""
Check upcoming calendar events and suggest preparation actions.
"""
function scan_calendar_events(profile::Dict, upcoming_events::Vector)::Vector{ProactiveGoal}
    goals = ProactiveGoal[]
    now_dt = now()

    for event in upcoming_events
        start_str = get(event, "start", "")
        isempty(start_str) && continue

        event_time = try
            DateTime(start_str[1:19], "yyyy-mm-ddTHH:MM:SS")
        catch
            continue
        end

        minutes_away = Dates.value(event_time - now_dt) / 60_000

        # Suggest travel directions 60 min before events with location
        if 30 < minutes_away < 75
            title = get(event, "summary", "Upcoming event")
            home  = get(get(profile, "life_context", Dict()),
                        "location_home", "")
            work  = get(get(profile, "life_context", Dict()),
                        "location_work", "")
            if !isempty(home)
                push!(goals, ProactiveGoal(
                    title       = "Prepare for: $title",
                    description = "You have '$title' in $(round(Int, minutes_away)) minutes. " *
                                  "Would you like directions or a reminder?",
                    action      = "web_search",
                    args        = Dict("query" => "directions to $work from $home",
                                      "context" => "travel_prep"),
                    confidence  = 0.75f0,
                    urgency     = 0.8f0,
                    reasoning   = "Event starts in $(round(Int,minutes_away)) minutes, " *
                                  "home location known.",
                    ttl_minutes = 30,
                    required_trust = 2
                ))
            end
        end

        # Surface agenda for today early morning
        if Dates.hour(now_dt) in 7:9 && Dates.Date(event_time) == today()
            push!(goals, ProactiveGoal(
                title       = "Today's agenda",
                description = "You have '$(get(event,"summary","an event"))' " *
                              "at $(Dates.format(event_time, "HH:MM")) today.",
                action      = "google_calendar",
                args        = Dict("action" => "list",
                                   "time_min" => string(now_dt),
                                   "max_results" => 5),
                confidence  = 0.85f0,
                urgency     = 0.4f0,
                reasoning   = "Morning agenda check (7–9 AM) with events today.",
                ttl_minutes = 120,
                required_trust = 1
            ))
            break  # only one agenda goal per morning
        end
    end
    goals
end

"""
Check recurring goals that haven't fired this period.
"""
function scan_recurring_goals(profile::Dict,
                               interaction_log::Vector)::Vector{ProactiveGoal}
    goals          = ProactiveGoal[]
    recurring      = get(profile, "top_goals", String[])
    now_dt         = now()
    today_str      = string(today())
    this_week_mon  = today() - Day(Dates.dayofweek(today()) - 1)

    # Actions that happened today (from log summaries)
    recent_actions = Set([get(r, "action_taken", "") for r in interaction_log])

    for goal_action in recurring
        goal_action in recent_actions && continue

        # Weekly goals: if it's Friday afternoon and goal not done this week
        is_weekly = occursin("weekly", lowercase(goal_action)) ||
                    occursin("report", lowercase(goal_action))
        if is_weekly && Dates.dayofweek(today()) == 5 &&
                        Dates.hour(now_dt) >= 14
            push!(goals, ProactiveGoal(
                title       = "Weekly task reminder",
                description = "You usually do '$goal_action' on Fridays. " *
                              "It hasn't happened yet today.",
                action      = goal_action,
                args        = Dict(),
                confidence  = 0.70f0,
                urgency     = 0.6f0,
                reasoning   = "'$goal_action' appears in top recurring goals, " *
                              "not yet done this Friday.",
                ttl_minutes = 120,
                required_trust = 2
            ))
        end
    end
    goals
end

"""
Morning weather briefing if user hasn't asked yet.
"""
function scan_weather_briefing(profile::Dict,
                                interaction_log::Vector)::Vector{ProactiveGoal}
    goals = ProactiveGoal[]
    h     = Dates.hour(now())
    (7 <= h <= 9) || return goals

    # Check if weather was already fetched today
    today_weather = any(
        occursin("weather", get(r, "action_taken", "")) for r in interaction_log
    )
    today_weather && return goals

    location = get(get(profile, "life_context", Dict()), "location_home", "")
    isempty(location) && return goals

    push!(goals, ProactiveGoal(
        title       = "Morning weather briefing",
        description = "Good morning! Would you like today's weather for $location?",
        action      = "weather",
        args        = Dict("location" => location, "units" => "metric"),
        confidence  = 0.8f0,
        urgency     = 0.3f0,
        reasoning   = "Morning window (7–9 AM), home location known, " *
                      "weather not yet fetched today.",
        ttl_minutes = 90,
        required_trust = 1
    ))
    goals
end

"""
Unread email summary if inbox has grown significantly.
"""
function scan_email_backlog(profile::Dict,
                             unread_count::Int)::Vector{ProactiveGoal}
    goals = ProactiveGoal[]
    unread_count < 5 && return goals  # not worth interrupting for a few emails

    push!(goals, ProactiveGoal(
        title       = "Email summary",
        description = "You have $unread_count unread emails. " *
                      "Want me to summarize the important ones?",
        action      = "gmail",
        args        = Dict("action" => "list", "max_results" => 10,
                           "query"  => "is:unread"),
        confidence  = Float32(min(0.9, 0.6 + unread_count * 0.03)),
        urgency     = Float32(clamp(unread_count / 50.0, 0.1, 0.9)),
        reasoning   = "$unread_count unread emails detected.",
        ttl_minutes = 180,
        required_trust = 2
    ))
    goals
end

# ─── Main Scanner ─────────────────────────────────────────────────────────────

"""
Main scan — runs all sub-scanners and adds non-duplicate goals to pending queue.
Call from the cognitive cycle's GENERATE_GOALS stage.

Arguments:
  engine          - ProactiveEngine state
  profile         - Dict from UserModel.get_profile_summary()
  interaction_log - recent interactions (list of Dict with action_taken)
  upcoming_events - list of calendar event Dicts (from GoogleCalendar.execute)
  unread_emails   - Int count of unread messages (from Gmail)
"""
function scan_for_goals!(engine::ProactiveEngine,
                          profile::Dict,
                          interaction_log::Vector = [];
                          upcoming_events::Vector = [],
                          unread_emails::Int      = 0)::Vector{ProactiveGoal}

    # Rate limit
    Dates.value(now() - engine.last_check) / 60_000 <
        engine.check_interval_minutes && return ProactiveGoal[]

    engine.last_check = now()

    # Reset daily dismissed list
    if engine.dismissed_reset != today()
        empty!(engine.dismissed_titles)
        engine.dismissed_reset = today()
    end

    # Expire old goals
    filter!(g -> g.expires_at > now() && g.status == PENDING,
            engine.pending_goals)

    # Run all scanners
    candidates = vcat(
        scan_calendar_events(profile, upcoming_events),
        scan_recurring_goals(profile, interaction_log),
        scan_weather_briefing(profile, interaction_log),
        scan_email_backlog(profile, unread_emails)
    )

    # Filter and add
    added = ProactiveGoal[]
    for goal in candidates
        goal.confidence < MIN_CONFIDENCE && continue
        goal.title in engine.dismissed_titles && continue
        # Deduplicate by action
        any(g -> g.suggested_action == goal.suggested_action &&
                 g.status == PENDING, engine.pending_goals) && continue
        length(engine.pending_goals) >= MAX_PENDING_GOALS && break

        push!(engine.pending_goals, goal)
        push!(added, goal)
    end

    # Sort by urgency × confidence
    sort!(engine.pending_goals,
          by = g -> -(g.urgency * g.confidence))

    added
end

# ─── Goal Management ──────────────────────────────────────────────────────────

function get_pending_goals(engine::ProactiveEngine)::Vector{ProactiveGoal}
    filter(g -> g.status == PENDING && g.expires_at > now(),
           engine.pending_goals)
end

"""
Mark a goal as kernel-approved and ready for execution.
Should only be called after Kernel.approve() returns true.
"""
function approve_goal(engine::ProactiveEngine, goal_id::String)::Bool
    idx = findfirst(g -> g.id == goal_id, engine.pending_goals)
    isnothing(idx) && return false
    engine.pending_goals[idx].status = APPROVED
    true
end

"""
User or kernel dismissed this goal. Don't re-suggest today.
"""
function dismiss_goal(engine::ProactiveEngine, goal_id::String)::Bool
    idx = findfirst(g -> g.id == goal_id, engine.pending_goals)
    isnothing(idx) && return false
    g        = engine.pending_goals[idx]
    g.status = DISMISSED
    push!(engine.dismissed_titles, g.title)
    true
end

function mark_executed!(engine::ProactiveEngine, goal_id::String)
    idx = findfirst(g -> g.id == goal_id, engine.pending_goals)
    isnothing(idx) || (engine.pending_goals[idx].status = EXECUTED)
end

"""
Format the highest-priority pending goal as a user-facing suggestion string.
Returns empty string if no pending goals.
"""
function format_top_suggestion(engine::ProactiveEngine)::String
    pending = get_pending_goals(engine)
    isempty(pending) && return ""
    g = first(pending)
    "$(g.title): $(g.description)"
end

end # module ProactiveGoalEngine
