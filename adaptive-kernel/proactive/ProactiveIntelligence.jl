# ProactiveIntelligence.jl - Behavior pattern analysis and predictive assistance for Itheris
# Part of Proactive module (nested submodule using Gatekeeper pattern)

module ProactiveIntelligence

using Dates
using UUIDs
using Statistics
using LinearAlgebra
using SQLite
using JSON
using Logging
using Base.Threads

# Import PatternDetector symbols from sibling module (PatternDetector)
import ..PatternDetector: HIGH_CONFIDENCE, VERIFIED_CONFIDENCE, PatternConfidence, get_identified_patterns

# Alias DBInterface for database operations
const DBI = SQLite.DBInterface

export
    ProactiveConfig, BehaviorPattern, UserHabit, Suggestion,
    PatternAnalyzer, PreferenceModel, EventSubscriber,
    analyze_behavior, detect_anomalies, explain_anomaly,
    learn_preferences, predict_preference,
    generate_suggestions, score_suggestion, apply_suggestion_feedback,
    track_habit, get_habits, habit_strength,
    check_triggers, register_trigger, unregister_trigger,
    assess_metabolic_budget, scan_recent_telemetry, run_subscriber_daemon!

# ============================================================================
# CONFIGURATION
# ============================================================================

mutable struct ProactiveConfig
    database_path::String
    pattern_window_days::Int
    min_observations::Int
    suggestion_threshold::Float64
    anomaly_sensitivity::Float64
    learning_rate::Float64
    habit_formation_days::Int
    enable_anomaly_detection::Bool
    enable_preference_learning::Bool
end

function default_proactive_config()::ProactiveConfig
    ProactiveConfig(
        joinpath(@__DIR__, "..", "persistence", "proactive.db"),
        30,
        5,
        0.6,
        2.0,
        0.1,
        21,
        true,
        true
    )
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

struct BehaviorPattern
    id::UUID
    name::String
    pattern_type::Symbol  # :time_based, :sequence, :contextual
    conditions::Vector{Dict{String,Any}}
    action::Dict{String,Any}
    confidence::Float64
    frequency_per_week::Float64
    typical_times::Vector{Tuple{Int,Int}}  # (hour, minute) pairs
    created_at::DateTime
    last_triggered::Union{DateTime,Nothing}
    trigger_count::Int
end

struct UserHabit
    id::UUID
    name::String
    habit_type::Symbol  # :task, :query, :action
    context_template::Dict{String,Any}
    frequency::Symbol  # :daily, :weekly, :weekday, :weekend
    preferred_times::Vector{Tuple{Int,Int}}
    days_active::Vector{Int}  # Days of week (1=Monday)
    streak_days::Int
    total_completions::Int
    last_completed::Union{DateTime,Nothing}
    consistency_score::Float64  # 0-1
    strength_score::Float64  # 0-1
end

struct Suggestion
    id::UUID
    category::Symbol  # :habit_reminder, :optimization, :information, :action
    title::String
    description::String
    confidence::Float64
    priority::Int  # 1-5
    context::Dict{String,Any}
    action::Union{Dict{String,Any},Nothing}
    expires_at::Union{DateTime,Nothing}
    feedback::Union{Symbol,Nothing}  # :accepted, :rejected, :ignored
    generated_at::DateTime
    presented_at::Union{DateTime,Nothing}
end

mutable struct PreferenceModel
    user_id::UUID
    weights::Dict{String,Float64}
    categories::Dict{String,Dict{String,Float64}}
    temporal_patterns::Dict{Int,Dict{String,Float64}}  # hour -> preferences
    confidence::Float64
    last_updated::DateTime
end

mutable struct PatternAnalyzer
    config::ProactiveConfig
    db::SQLite.DB
    patterns::Dict{UUID,BehaviorPattern}
    habits::Dict{UUID,UserHabit}
    active_suggestions::Vector{Suggestion}
    triggers::Dict{String,Function}
    preference_models::Dict{UUID,PreferenceModel}
end

# ============================================================================
# INITIALIZATION
# ============================================================================

function PatternAnalyzer(config::ProactiveConfig=default_proactive_config())::PatternAnalyzer
    db = SQLite.DB(config.database_path)
    
    # Create tables
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS behavior_observations (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            user_id TEXT,
            observation_type TEXT,
            context TEXT,  -- JSON
            action TEXT,  -- JSON
            timestamp TEXT,
            outcome_score REAL  -- Success/measure of action
        )
    """)
    
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS behavior_patterns (
            id TEXT PRIMARY KEY,
            user_id TEXT,
            name TEXT,
            pattern_type TEXT,
            conditions TEXT,  -- JSON
            action TEXT,  -- JSON
            confidence REAL,
            frequency_per_week REAL,
            typical_times TEXT,  -- JSON
            created_at TEXT,
            last_triggered TEXT,
            trigger_count INTEGER DEFAULT 0
        )
    """)
    
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS user_habits (
            id TEXT PRIMARY KEY,
            user_id TEXT,
            name TEXT,
            habit_type TEXT,
            context_template TEXT,  -- JSON
            frequency TEXT,
            preferred_times TEXT,  -- JSON
            days_active TEXT,  -- JSON
            streak_days INTEGER DEFAULT 0,
            total_completions INTEGER DEFAULT 0,
            last_completed TEXT,
            consistency_score REAL DEFAULT 0.0,
            strength_score REAL DEFAULT 0.0
        )
    """)
    
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS suggestion_history (
            id TEXT PRIMARY KEY,
            user_id TEXT,
            category TEXT,
            title TEXT,
            description TEXT,
            confidence REAL,
            priority INTEGER,
            context TEXT,  -- JSON
            generated_at TEXT,
            presented_at TEXT,
            feedback TEXT
        )
    """)
    
    PatternAnalyzer(
        config,
        db,
        Dict{UUID,BehaviorPattern}(),
        Dict{UUID,UserHabit}(),
        Suggestion[],
        Dict{String,Function}(),
        Dict{UUID,PreferenceModel}()
    )
end

# ============================================================================
# OBSERVATION COLLECTION
# ============================================================================

function record_observation!(analyzer::PatternAnalyzer, user_id::UUID,
                            observation_type::String,
                            context::Dict{String,Any},
                            action::Dict{String,Any};
                            outcome_score::Float64=0.5)
    
    SQLite.execute(analyzer.db, """
        INSERT INTO behavior_observations 
        (user_id, observation_type, context, action, timestamp, outcome_score)
        VALUES (?, ?, ?, ?, ?, ?)
    """, (string(user_id), observation_type, JSON.json(context), JSON.json(action),
          string(now()), outcome_score))
end

# ============================================================================
# PATTERN ANALYSIS
# ============================================================================

function analyze_behavior(analyzer::PatternAnalyzer, user_id::UUID;
                         days::Int=30)
    
    since = now() - Day(days)
    
    # Get observations
    result = SQLite.DBInterface.execute(analyzer.db, """
        SELECT * FROM behavior_observations 
        WHERE user_id = ? AND timestamp > ?
        ORDER BY timestamp
    """, (string(user_id), string(since)))
    
    observations = Dict[]
    for row in result
        push!(observations, Dict(
            "type" => row.observation_type,
            "context" => JSON.parse(row.context),
            "action" => JSON.parse(row.action),
            "timestamp" => DateTime(row.timestamp),
            "hour" => hour(DateTime(row.timestamp)),
            "day_of_week" => dayofweek(DateTime(row.timestamp)),
            "outcome" => row.outcome_score
        ))
    end
    
    length(observations) < analyzer.config.min_observations && return BehaviorPattern[]
    
    patterns = BehaviorPattern[]
    
    # Analyze time-based patterns
    time_patterns = find_time_patterns(observations)
    for tp in time_patterns
        pattern = BehaviorPattern(
            uuid4(),
            tp["name"],
            :time_based,
            [Dict("time_range" => tp["time_range"], "days" => tp["days"])],
            tp["typical_action"],
            tp["confidence"],
            tp["frequency"],
            tp["typical_times"],
            now(),
            nothing,
            0
        )
        
        save_pattern!(analyzer, user_id, pattern)
        push!(patterns, pattern)
    end
    
    # Analyze sequence patterns
    sequence_patterns = find_sequence_patterns(observations)
    for sp in sequence_patterns
        pattern = BehaviorPattern(
            uuid4(),
            sp["name"],
            :sequence,
            sp["conditions"],
            sp["typical_action"],
            sp["confidence"],
            sp["frequency"],
            Tuple{Int,Int}[],
            now(),
            nothing,
            0
        )
        
        save_pattern!(analyzer, user_id, pattern)
        push!(patterns, pattern)
    end
    
    patterns
end

function find_time_patterns(observations::Vector{Dict})::Vector{Dict}
    patterns = Dict[]
    
    # Group by observation type and hour
    by_type_and_hour = Dict()
    
    for obs in observations
        key = (obs["type"], obs["hour"])
        if !haskey(by_type_and_hour, key)
            by_type_and_hour[key] = Dict[]
        end
        push!(by_type_and_hour[key], obs)
    end
    
    # Find clusters with high frequency
    for ((obs_type, hour), obs_list) in by_type_and_hour
        if length(obs_list) >= 3
            # Calculate consistency
            days = Set([dayofweek(o["timestamp"]) for o in obs_list])
            
            if length(days) >= 2
                push!(patterns, Dict(
                    "name" => "$(obs_type) at ~$(hour):00",
                    "time_range" => (hour - 1, hour + 1),
                    "days" => collect(days),
                    "typical_action" => obs_list[end]["action"],
                    "confidence" => min(length(obs_list) / 10, 0.9),
                    "frequency" => length(obs_list) / 7,  # per week estimate
                    "typical_times" => [(hour, 0)]
                ))
            end
        end
    end
    
    patterns
end

function find_sequence_patterns(observations::Vector{Dict})::Vector{Dict}
    patterns = Dict[]
    
    # Look for common sequences
    if length(observations) < 3
        return patterns
    end
    
    # Find pairs that occur together
    pairs = Dict()
    for i in 1:length(observations)-1
        a1 = observations[i]["action"]
        a2 = observations[i+1]["action"]
        
        time_diff = observations[i+1]["timestamp"] - observations[i]["timestamp"]
        
        if time_diff < Minute(10)  # Within 10 minutes
            key = (a1["type"], a2["type"])
            if !haskey(pairs, key)
                pairs[key] = 0
            end
            pairs[key] += 1
        end
    end
    
    for ((type1, type2), count) in pairs
        if count >= 3
            push!(patterns, Dict(
                "name" => "$(type1) followed by $(type2)",
                "conditions" => [Dict("preceding_action" => type1)],
                "typical_action" => Dict("type" => type2),
                "confidence" => min(count / 10, 0.9),
                "frequency" => count / 7
            ))
        end
    end
    
    patterns
end

function save_pattern!(analyzer::PatternAnalyzer, user_id::UUID, pattern::BehaviorPattern)
    SQLite.execute(analyzer.db, """
        INSERT OR REPLACE INTO behavior_patterns
        (id, user_id, name, pattern_type, conditions, action, confidence,
         frequency_per_week, typical_times, created_at, last_triggered, trigger_count)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (string(pattern.id), string(user_id), pattern.name, string(pattern.pattern_type),
          JSON.json(pattern.conditions), JSON.json(pattern.action), pattern.confidence,
          pattern.frequency_per_week, JSON.json(pattern.typical_times), string(pattern.created_at),
          pattern.last_triggered === nothing ? nothing : string(pattern.last_triggered),
          pattern.trigger_count))
    
    analyzer.patterns[pattern.id] = pattern
end

# ============================================================================
# HABIT TRACKING
# ============================================================================

function track_habit(analyzer::PatternAnalyzer, user_id::UUID, habit_name::String,
                    context::Dict{String,Any};
                    habit_type::Symbol=:task,
                    frequency::Symbol=:daily)
    
    # Check if habit exists
    result = SQLite.DBInterface.execute(analyzer.db, """
        SELECT * FROM user_habits WHERE user_id = ? AND name = ?
    """, (string(user_id), habit_name))
    
    row = nothing
    for r in result
        row = r
        break
    end
    
    now_time = now()
    
    if row === nothing
        # Create new habit
        habit_id = uuid4()
        days_active = [dayofweek(now_time)]
        
        SQLite.execute(analyzer.db, """
            INSERT INTO user_habits 
            (id, user_id, name, habit_type, context_template, frequency,
             preferred_times, days_active, streak_days, total_completions, 
             last_completed, consistency_score, strength_score)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, (string(habit_id), string(user_id), habit_name, string(habit_type),
              JSON.json(context), string(frequency), JSON.json([(hour(now_time), minute(now_time))]),
              JSON.json(days_active), 1, 1, string(now_time), 0.1, 0.1))
    else
        # Update existing habit
        last_completed = DateTime(row.last_completed)
        days_since = Dates.value(now_time - last_completed) / (1000 * 60 * 60 * 24)
        
        new_streak = days_since <= 2 ? row.streak_days + 1 : 1
        total = row.total_completions + 1
        
        # Calculate consistency
        consistency = min(total / 30, 1.0)  # Max after 30 completions
        
        # Calculate strength (combines streak and consistency)
        strength = (min(new_streak / analyzer.config.habit_formation_days, 1.0) * 0.5) +
                   (consistency * 0.5)
        
        days_active = JSON.parse(row.days_active)
        today_dow = dayofweek(now_time)
        if !(today_dow in days_active)
            push!(days_active, today_dow)
        end
        
        SQLite.execute(analyzer.db, """
            UPDATE user_habits SET
                streak_days = ?,
                total_completions = ?,
                last_completed = ?,
                consistency_score = ?,
                strength_score = ?,
                days_active = ?
            WHERE id = ?
        """, (new_streak, total, string(now_time), consistency, strength,
              JSON.json(days_active), row.id))
    end
end

function get_habits(analyzer::PatternAnalyzer, user_id::UUID;
                   min_strength::Float64=0.0)::Vector{UserHabit}
    
    result = SQLite.DBInterface.execute(analyzer.db, """
        SELECT * FROM user_habits 
        WHERE user_id = ? AND strength_score >= ?
        ORDER BY strength_score DESC
    """, (string(user_id), min_strength))
    
    habits = UserHabit[]
    for row in result
        push!(habits, UserHabit(
            UUID(row.id),
            row.name,
            Symbol(row.habit_type),
            JSON.parse(row.context_template),
            Symbol(row.frequency),
            JSON.parse(row.preferred_times),
            JSON.parse(row.days_active),
            row.streak_days,
            row.total_completions,
            row.last_completed === nothing ? nothing : DateTime(row.last_completed),
            row.consistency_score,
            row.strength_score
        ))
    end
    
    habits
end

function habit_strength(analyzer::PatternAnalyzer, user_id::UUID, habit_name::String)::Float64
    result = SQLite.DBInterface.execute(analyzer.db, """
        SELECT strength_score FROM user_habits 
        WHERE user_id = ? AND name = ?
    """, (string(user_id), habit_name))
    
    for row in result
        return row.strength_score
    end
    
    0.0
end

# ============================================================================
# SUGGESTION GENERATION
# ============================================================================

function generate_suggestions(analyzer::PatternAnalyzer, user_id::UUID,
                             current_context::Dict{String,Any})::Vector{Suggestion}
    
    suggestions = Suggestion[]
    now_time = now()
    current_hour = hour(now_time)
    current_dow = dayofweek(now_time)
    
    # Check habits
    habits = get_habits(analyzer, user_id; min_strength=0.3)
    
    for habit in habits
        # Check if it's time for this habit
        if current_dow in habit.days_active
            for (h, m) in habit.preferred_times
                if abs(current_hour - h) <= 1
                    # Check if not recently completed
                    if habit.last_completed === nothing ||
                       (now_time - habit.last_completed) > Hour(12)
                        
                        confidence = habit.strength_score * 0.8
                        
                        if confidence >= analyzer.config.suggestion_threshold
                            push!(suggestions, Suggestion(
                                uuid4(),
                                :habit_reminder,
                                "Time for: $(habit.name)",
                                "Based on your routine, this is when you typically $(habit.name).",
                                confidence,
                                3,
                                Dict("habit_id" => habit.id, "context" => current_context),
                                Dict("action" => "complete_habit", "habit_name" => habit.name),
                                now_time + Hour(2),
                                nothing,
                                now_time,
                                nothing
                            ))
                        end
                    end
                end
            end
        end
    end
    
    # Check patterns
    for pattern in values(analyzer.patterns)
        for time_range in pattern.typical_times
            if abs(current_hour - time_range[1]) <= 1
                if pattern.confidence >= analyzer.config.suggestion_threshold
                    push!(suggestions, Suggestion(
                        uuid4(),
                        :action,
                        "Suggested: $(pattern.name)",
                        "You often do this around this time.",
                        pattern.confidence,
                        2,
                        current_context,
                        pattern.action,
                        now_time + Hour(1),
                        nothing,
                        now_time,
                        nothing
                    ))
                end
                break
            end
        end
    end
    
    # Sort by confidence and priority
    sort(suggestions, by=s -> (s.priority, s.confidence), rev=true)
end

function score_suggestion(suggestion::Suggestion, context::Dict{String,Any})::Float64
    base_score = suggestion.confidence
    
    # Boost if context matches
    if haskey(context, "location") && haskey(suggestion.context, "location")
        if context["location"] == suggestion.context["location"]
            base_score *= 1.2
        end
    end
    
    # Penalize if too similar to rejected suggestions
    # (would need rejection history)
    
    min(base_score, 1.0)
end

function apply_suggestion_feedback(analyzer::PatternAnalyzer, suggestion_id::UUID,
                                  feedback::Symbol)
    
    SQLite.execute(analyzer.db, """
        UPDATE suggestion_history SET feedback = ? WHERE id = ?
    """, (string(feedback), string(suggestion_id)))
    
    # Could update preference model based on feedback
end

# ============================================================================
# ANOMALY DETECTION
# ============================================================================

function detect_anomalies(analyzer::PatternAnalyzer, user_id::UUID,
                          recent_actions::Vector{Dict{String,Any}})::Vector{Dict{String,Any}}
    
    !analyzer.config.enable_anomaly_detection && return Dict{String,Any}[]
    
    anomalies = Dict{String,Any}[]
    
    # Get baseline patterns for user
    result = SQLite.DBInterface.execute(analyzer.db, """
        SELECT * FROM behavior_patterns WHERE user_id = ?
    """, (string(user_id),))
    
    patterns = Dict{String,Float64}()
    for row in result
        patterns[row.name] = row.confidence
    end
    
    # Check recent actions against patterns
    for action in recent_actions
        action_type = get(action, "type", "")
        action_time = get(action, "timestamp", now())
        
        # Check time-based anomaly
        hour_of_day = hour(action_time)
        expected_pattern = "$(action_type) at ~$(hour_of_day):00"
        
        if !haskey(patterns, expected_pattern) || patterns[expected_pattern] < 0.3
            # This action at this time is unusual
            push!(anomalies, Dict(
                "type" => "unusual_timing",
                "action" => action,
                "expected_times" => [k for k in keys(patterns) if contains(k, action_type)],
                "severity" => "info"
            ))
        end
    end
    
    anomalies
end

function explain_anomaly(analyzer::PatternAnalyzer, anomaly::Dict{String,Any})::String
    anomaly_type = get(anomaly, "type", "unknown")
    if anomaly_type == "unusual_timing"
        return "Action performed at unusual time based on historical patterns."
    elseif anomaly_type == "error_pattern"
        return "Error detected in telemetry stream."
    else
        return "Anomaly detected: $anomaly_type"
    end
end

# ============================================================================
# TRIGGERS
# ============================================================================

function register_trigger(analyzer::PatternAnalyzer, name::String, 
                         condition::Function, action::Function)
    analyzer.triggers[name] = () -> begin
        if condition()
            action()
        end
    end
end

function unregister_trigger(analyzer::PatternAnalyzer, name::String)
    delete!(analyzer.triggers, name)
end

function check_triggers(analyzer::PatternAnalyzer)
    for (name, trigger_fn) in analyzer.triggers
        try
            trigger_fn()
        catch e
            @warn "Trigger failed" name=name error=e
        end
    end
end

# ============================================================================
# PREFERENCE LEARNING
# ============================================================================

function learn_preferences(analyzer::PatternAnalyzer, user_id::UUID,
                          observations::Vector{Dict{String,Any}})::PreferenceModel
    
    !analyzer.config.enable_preference_learning && 
        return PreferenceModel(user_id, Dict(), Dict(), Dict(), 0.0, now())
    
    # Aggregate preferences from observations
    category_prefs = Dict{String,Dict{String,Float64}}()
    temporal_prefs = Dict{Int,Dict{String,Float64}}()
    
    for obs in observations
        category = get(obs, "category", "general")
        hour = hour(get(obs, "timestamp", now()))
        choice = get(obs, "choice", "")
        outcome = get(get(obs, "outcome", Dict()), "satisfaction", 0.5)
        
        # Update category preferences
        if !haskey(category_prefs, category)
            category_prefs[category] = Dict{String,Float64}()
        end
        
        current = get(category_prefs[category], choice, 0.0)
        category_prefs[category][choice] = current + analyzer.config.learning_rate * (outcome - 0.5)
        
        # Update temporal preferences
        if !haskey(temporal_prefs, hour)
            temporal_prefs[hour] = Dict{String,Float64}()
        end
        
        current_t = get(temporal_prefs[hour], choice, 0.0)
        temporal_prefs[hour][choice] = current_t + analyzer.config.learning_rate * (outcome - 0.5)
    end
    
    model = PreferenceModel(user_id, Dict(), category_prefs, temporal_prefs, 0.5, now())
    analyzer.preference_models[user_id] = model
    
    model
end

function predict_preference(analyzer::PatternAnalyzer, user_id::UUID,
                            category::String, choices::Vector{String},
                            context::Dict{String,Any}=Dict{String,Any}())::String
    
    model = get(analyzer.preference_models, user_id, nothing)
    model === nothing && return choices[rand(1:length(choices))]
    
    current_hour = hour(now())
    
    scores = Dict{String,Float64}()
    
    for choice in choices
        score = 0.0
        
        # Category-based score
        if haskey(model.categories, category) && haskey(model.categories[category], choice)
            score += model.categories[category][choice] * 0.5
        end
        
        # Temporal score
        if haskey(model.temporal_patterns, current_hour) && 
           haskey(model.temporal_patterns[current_hour], choice)
            score += model.temporal_patterns[current_hour][choice] * 0.3
        end
        
        # Base preference
        score += 0.2
        
        scores[choice] = score
    end
    
    # Return highest scoring choice
    best = choices[1]
    best_score = scores[best]
    
    for choice in choices[2:end]
        if scores[choice] > best_score
            best = choice
            best_score = scores[choice]
        end
    end
    
    best
end

# ============================================================================
# EVENT SUBSCRIBER DAEMON
# ============================================================================

"""
    EventSubscriber - Daemon for autonomous goal injection based on telemetry
"""
mutable struct EventSubscriber
    interval_seconds::Float64
    is_running::Bool
    anomaly_threshold::Float64
    last_scan::Union{DateTime,Nothing}
end

function EventSubscriber(interval_seconds::Float64=5.0)
    EventSubscriber(interval_seconds, false, 0.7, nothing)
end

"""
    assess_metabolic_budget() -> Float64

Calculate available metabolic budget based on system memory pressure.
Returns a value between 0.0 (critical) and 1.0 (healthy).
"""
function assess_metabolic_budget()::Float64
    free_mem = Sys.free_memory()
    total_mem = Sys.total_memory()
    memory_ratio = free_mem / total_mem
    
    if memory_ratio < 0.1
        return 0.1
    elseif memory_ratio < 0.2
        return 0.3
    elseif memory_ratio < 0.3
        return 0.6
    else
        return 0.9
    end
end

"""
    scan_recent_telemetry(db::SQLite.DB, pattern_detector::Any) -> Vector{Dict{String,Any}}

Scan both ephemeral and stratified memory for anomalies and patterns.
Queries memory_ephemeral (experiences) for real-time anomalies and
memory_stratified for long-term trends.
"""
function scan_recent_telemetry(db::SQLite.DB, pattern_detector::Any)::Vector{Dict{String,Any}}
    anomalies = Dict{String,Any}[]
    
    # Query experiences table for recent entries (ephemeral memory scan)
    try
        recent_threshold = Int(round(time())) - 3600  # Last hour
        results = DBI.execute(db, """
            SELECT id, timestamp, intent, raw_context 
            FROM experiences 
            WHERE timestamp > ? 
            ORDER BY timestamp DESC 
            LIMIT 100
        """, (recent_threshold,))
        
        for row in results
            # Detect anomalies in telemetry stream
            intent = row.intent
            context = row.raw_context
            
            # Simple anomaly detection: repeated failures or unusual patterns
            if occursin("error", lowercase(intent)) || occursin("fail", lowercase(context))
                push!(anomalies, Dict(
                    "type" => "error_pattern",
                    "id" => row.id,
                    "timestamp" => row.timestamp,
                    "intent" => intent,
                    "context" => context,
                    "severity" => "warning"
                ))
            end
        end
    catch e
        @warn "[SCAN] Failed to scan experiences table" error=e
    end
    
    # Query memory_stratified for long-term trends
    try
        trend_results = DBI.execute(db, """
            SELECT id, time_start, compressed_summary, retention_score
            FROM memory_stratified 
            ORDER BY time_start DESC 
            LIMIT 10
        """)
        
        for row in trend_results
            if row.retention_score < 0.3
                push!(anomalies, Dict(
                    "type" => "memory_degradation",
                    "id" => row.id,
                    "time_start" => row.time_start,
                    "summary" => row.compressed_summary,
                    "retention_score" => row.retention_score,
                    "severity" => "info"
                ))
            end
        end
    catch e
        @warn "[SCAN] Failed to scan stratified memory" error=e
    end
    
    anomalies
end

const MAX_GOAL_QUEUE_SIZE = 100

"""
    run_subscriber_daemon!(subscriber::EventSubscriber, db::SQLite.DB, 
                         goal_queue::Vector{Dict{String,Any}}, 
                         pattern_detector::Any)

Asynchronous daemon that runs autonomous goal injection based on metabolic budget.
Spawns goals into the queue when budget conditions are met.
"""
function run_subscriber_daemon!(subscriber::EventSubscriber, db::SQLite.DB,
                               goal_queue::Vector{Dict{String,Any}}, 
                               pattern_detector::Any)
    subscriber.is_running = true
    subscriber.last_scan = now()
    
    while subscriber.is_running
        try
            # Check metabolic budget before scanning
            budget = assess_metabolic_budget()
            
            if budget >= subscriber.anomaly_threshold
                # Enforce goal queue memory bound
                if length(goal_queue) >= MAX_GOAL_QUEUE_SIZE
                    @warn "[SUBSCRIBER] Goal queue full, dropping oldest goals" queue_size=length(goal_queue)
                    splice!(goal_queue, 1:length(goal_queue) - MAX_GOAL_QUEUE_SIZE + 20)
                end
                
                # Scan for anomalies and inject goals
                anomalies = scan_recent_telemetry(db, pattern_detector)
                
                if !isempty(anomalies)
                    goal = Dict{String,Any}(
                        "type" => "investigate_anomalies",
                        "data" => anomalies,
                        "priority" => length(anomalies) > 5 ? "high" : "normal",
                        "timestamp" => string(now())
                    )
                    push!(goal_queue, goal)
                    @info "[SUBSCRIBER] Anomaly goal injected" count=length(anomalies)
                end
                
                # Check for pattern reminders
                if !isempty(pattern_detector.patterns)
                    patterns = get_identified_patterns(pattern_detector)
                    active_patterns = filter(p -> p.confidence in [HIGH_CONFIDENCE, VERIFIED_CONFIDENCE], patterns)
                    if !isempty(active_patterns)
                        for pattern in active_patterns
                            goal = Dict{String,Any}(
                                "type" => "pattern_reminder",
                                "data" => Dict("pattern_id" => string(pattern.id), "description" => pattern.description),
                                "priority" => "low",
                                "timestamp" => string(now())
                            )
                            push!(goal_queue, goal)
                        end
                    end
                end
            end
        catch e
            @warn "[SUBSCRIBER] Daemon error during scan" error=e
        end
        
        sleep(subscriber.interval_seconds)
        subscriber.last_scan = now()
    end
end

end # module ProactiveIntelligence

