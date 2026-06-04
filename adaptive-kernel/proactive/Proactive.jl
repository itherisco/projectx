# Proactive.jl - Parent module for Proactive Intelligence System
# Gatekeeper pattern: single point of entry, re-exports public API

module Proactive

using Dates
using UUIDs
using Statistics
using Base.Threads

# ============================================================================
# Include internal components (they become nested submodules)
# ============================================================================

include("PatternDetector.jl")
include("PredictiveAssistant.jl")
include("ProactiveEngine.jl")
include("ProactiveIntelligence.jl")

# ============================================================================
# Re-export public API (Gatekeeper exports)
# This allows parent modules to access symbols without deep qualification
# ============================================================================

# Make submodules accessible and import their symbols for re-export
import .PatternDetector: PatternDetectorState, UserPattern, PatternType, PatternConfidence
import .PatternDetector: HIGH_CONFIDENCE, VERIFIED_CONFIDENCE, MEDIUM_CONFIDENCE, LOW_CONFIDENCE
import .PatternDetector: TEMPORAL_ACCESS, PREFERENCE_SIGNAL, SEQUENTIAL_WORKFLOW
import .PatternDetector: BehavioralSignal, PatternSnapshot
import .PatternDetector: create_pattern_detector, record_user_action
import .PatternDetector: detect_temporal_patterns, detect_preference_signals, analyze_task_repetition
import .PatternDetector: get_identified_patterns, identify_recent_patterns, export_patterns

import .PredictiveAssistant: Prediction, PredictionType, PreparationAction, PredictiveSuggestion
import .PredictiveAssistant: AssistantState
import .PredictiveAssistant: create_predictive_assistant, integrate_patterns
import .PredictiveAssistant: generate_predictions, get_active_predictions, suggest_preparations
import .PredictiveAssistant: prepare_resources, get_prediction_confidence, export_predictions

import .ProactiveEngine: EngineConfig
import .ProactiveEngine: create_proactive_engine, analyze_user_behavior, process_user_action
import .ProactiveEngine: start_engine, stop_engine, reset_engine, get_engine_status
import .ProactiveEngine: get_recent_patterns, get_pending_suggestions
import .ProactiveEngine: integrate_with_cognition, export_engine_state

import .ProactiveIntelligence: ProactiveConfig, BehaviorPattern, UserHabit, Suggestion
import .ProactiveIntelligence: PatternAnalyzer, PreferenceModel, EventSubscriber
import .ProactiveIntelligence: analyze_behavior, detect_anomalies, explain_anomaly
import .ProactiveIntelligence: learn_preferences, predict_preference
import .ProactiveIntelligence: generate_suggestions, score_suggestion, apply_suggestion_feedback
import .ProactiveIntelligence: track_habit, get_habits, habit_strength
import .ProactiveIntelligence: check_triggers, register_trigger, unregister_trigger
import .ProactiveIntelligence: assess_metabolic_budget, scan_recent_telemetry, run_subscriber_daemon!

# Re-export the imported symbols
# Note: ProactiveEngine struct is accessed via Proactive.ProactiveEngine.ProactiveEngine due to naming conflict
export PatternDetectorState, UserPattern, PatternType, PatternConfidence
export VERIFIED_CONFIDENCE, HIGH_CONFIDENCE, MEDIUM_CONFIDENCE, LOW_CONFIDENCE
export TEMPORAL_ACCESS, PREFERENCE_SIGNAL, SEQUENTIAL_WORKFLOW
export BehavioralSignal, PatternSnapshot
export create_pattern_detector, record_user_action
export detect_temporal_patterns, detect_preference_signals, analyze_task_repetition
export get_identified_patterns, identify_recent_patterns, export_patterns

export Prediction, PredictionType, PreparationAction, PredictiveSuggestion
export AssistantState
export create_predictive_assistant, integrate_patterns
export generate_predictions, get_active_predictions, suggest_preparations
export prepare_resources, get_prediction_confidence, export_predictions

export EngineConfig
export create_proactive_engine, analyze_user_behavior, process_user_action
export start_engine, stop_engine, reset_engine, get_engine_status
export get_recent_patterns, get_pending_suggestions
export integrate_with_cognition, export_engine_state

export ProactiveConfig, BehaviorPattern, UserHabit, Suggestion
export PatternAnalyzer, PreferenceModel, EventSubscriber
export analyze_behavior, detect_anomalies, explain_anomaly
export learn_preferences, predict_preference
export generate_suggestions, score_suggestion, apply_suggestion_feedback
export track_habit, get_habits, habit_strength
export check_triggers, register_trigger, unregister_trigger
export assess_metabolic_budget, scan_recent_telemetry, run_subscriber_daemon!

end # module Proactive