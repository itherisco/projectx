module AdaptationEngine

using LinearAlgebra
using Statistics
using Random
using JSON
using Dates

export AdaptationCapability, Feedback, learn_from_feedback, update_preferences, adapt_behavior

# ============================================================================
# Data Structures
# ============================================================================

@enum FeedbackType begin
    FEEDBACK_POSITIVE    # User approved or liked
    FEEDBACK_NEGATIVE    # User rejected or disliked
    FEEDBACK_CORRECTION  # User provided correct action
    FEEDBACK_IGNORE      # User ignored (neutral)
end

struct Feedback
    id::String
    context::String      # What was the situation
    action_taken::String # What action was performed
    user_intended::String # What user wanted (for corrections)
    feedback_type::FeedbackType
    confidence::Float32  # System confidence at the time
    timestamp::DateTime
    metadata::Dict{String,Any}
end

struct UserPreference
    category::String     # e.g., "file_ops", "commands", "ui_interaction"
    preference::String     # The preferred option
    strength::Float32    # 0.0 to 1.0, how strong the preference is
    evidence_count::Int  # How many data points support this
    last_updated::DateTime
end

mutable struct AdaptationCapability
    # Feedback history
    feedback_history::Vector{Feedback}
    
    # Learned preferences
    preferences::Dict{String,UserPreference}  # category -> preference
    
    # Pattern learning
    successful_patterns::Dict{String,Vector{String}}  # context -> successful actions
    failed_patterns::Dict{String,Vector{String}}    # context -> failed actions
    
    # Neural adaptation model
    preference_embeddings::Matrix{Float32}
    context_embeddings::Matrix{Float32}
    
    # Configuration
    learning_rate::Float32
    min_feedback_for_preference::Int
    
    # Statistics
    total_feedback::Int
    positive_feedback::Int
    corrections_applied::Int
    
    function AdaptationCapability(embedding_dim::Int=64)
        xavier(in_dim, out_dim) = begin
            limit = sqrt(6.0f0 / (in_dim + out_dim))
            rand(Float32, out_dim, in_dim) .* 2 .* limit .- limit
        end
        
        return new(
            Feedback[],
            Dict{String,UserPreference}(),
            Dict{String,Vector{String}}(),
            Dict{String,Vector{String}}(),
            xavier(100, embedding_dim),
            xavier(100, embedding_dim),
            0.01f0,  # learning rate
            3,       # min feedback
            0,
            0,
            0
        )
    end
end

# ============================================================================
# Feedback Processing
# ============================================================================

function learn_from_feedback(adapt::AdaptationCapability, feedback::Feedback)
    push!(adapt.feedback_history, feedback)
    adapt.total_feedback += 1
    
    println("🎓 Learning from feedback: $(feedback.feedback_type)")
    
    if feedback.feedback_type == FEEDBACK_POSITIVE
        adapt.positive_feedback += 1
        learn_success(adapt, feedback)
        
    elseif feedback.feedback_type == FEEDBACK_NEGATIVE
        learn_failure(adapt, feedback)
        
    elseif feedback.feedback_type == FEEDBACK_CORRECTION
        adapt.corrections_applied += 1
        learn_correction(adapt, feedback)
    end
    
    # Update preferences periodically
    if adapt.total_feedback % 5 == 0
        update_all_preferences(adapt)
    end
end

function learn_success(adapt::AdaptationCapability, feedback::Feedback)
    context_key = encode_context(feedback.context)
    
    # Add to successful patterns
    if !haskey(adapt.successful_patterns, context_key)
        adapt.successful_patterns[context_key] = String[]
    end
    push!(adapt.successful_patterns[context_key], feedback.action_taken)
    
    # Boost confidence for similar contexts
    println("   ✅ Recorded successful pattern for: $(feedback.context[1:min(50, end)])...")
end

function learn_failure(adapt::AdaptationCapability, feedback::Feedback)
    context_key = encode_context(feedback.context)
    
    # Add to failed patterns
    if !haskey(adapt.failed_patterns, context_key)
        adapt.failed_patterns[context_key] = String[]
    end
    push!(adapt.failed_patterns[context_key], feedback.action_taken)
    
    println("   ❌ Recorded failed pattern for: $(feedback.context[1:min(50, end)])...")
end

function learn_correction(adapt::AdaptationCapability, feedback::Feedback)
    context_key = encode_context(feedback.context)
    
    # Record what user actually wanted
    if !haskey(adapt.successful_patterns, context_key)
        adapt.successful_patterns[context_key] = String[]
    end
    push!(adapt.successful_patterns[context_key], feedback.user_intended)
    
    # Add failed action to avoid
    if !haskey(adapt.failed_patterns, context_key)
        adapt.failed_patterns[context_key] = String[]
    end
    push!(adapt.failed_patterns[context_key], feedback.action_taken)
    
    println("   📝 Learned correction: \"$(feedback.action_taken)\" → \"$(feedback.user_intended)\"")
end

# ============================================================================
# Preference Learning
# ============================================================================

function update_all_preferences(adapt::AdaptationCapability)
    println("   🔄 Updating user preferences...")
    
    # Analyze feedback to extract preferences
    categories = ["file_ops", "ui_interaction", "command_style", "timing", "verbosity"]
    
    for category in categories
        preference = infer_preference(adapt, category)
        if preference !== nothing
            adapt.preferences[category] = preference
        end
    end
    
    println("   📊 Updated $(length(adapt.preferences)) preference categories")
end

function infer_preference(adapt::AdaptationCapability, category::String)::Union{UserPreference,Nothing}
    # Count feedback related to this category
    relevant_feedback = filter(f -> occursin(category, lowercase(f.context)) || 
                                     occursin(category, lowercase(f.action_taken)),
                               adapt.feedback_history)
    
    if length(relevant_feedback) < adapt.min_feedback_for_preference
        return nothing
    end
    
    # Count preferences
    option_counts = Dict{String,Int}()
    
    for f in relevant_feedback
        if f.feedback_type == FEEDBACK_POSITIVE || f.feedback_type == FEEDBACK_CORRECTION
            action = f.feedback_type == FEEDBACK_CORRECTION ? f.user_intended : f.action_taken
            option_counts[action] = get(option_counts, action, 0) + 1
        end
    end
    
    if isempty(option_counts)
        return nothing
    end
    
    # Find most preferred option
    best_option = ""
    best_count = 0
    total = 0
    
    for (option, count) in option_counts
        total += count
        if count > best_count
            best_count = count
            best_option = option
        end
    end
    
    strength = Float32(best_count / total)
    
    return UserPreference(category, best_option, strength, total, now())
end

# ============================================================================
# Behavior Adaptation
# ============================================================================

function adapt_behavior(adapt::AdaptationCapability, context::String, 
                        available_actions::Vector{String})::String
    # Score each action based on learned preferences and patterns
    action_scores = Dict{String,Float32}()
    
    context_key = encode_context(context)
    
    for action in available_actions
        score = 0.0f0
        
        # Check successful patterns
        if haskey(adapt.successful_patterns, context_key)
            success_count = count(==(action), adapt.successful_patterns[context_key])
            score += Float32(success_count) * 0.3f0
        end
        
        # Check failed patterns (penalize)
        if haskey(adapt.failed_patterns, context_key)
            fail_count = count(==(action), adapt.failed_patterns[context_key])
            score -= Float32(fail_count) * 0.5f0
        end
        
        # Check general preferences
        for (category, pref) in adapt.preferences
            if occursin(category, lowercase(context)) && pref.preference == action
                score += pref.strength * 0.2f0
            end
        end
        
        action_scores[action] = score
    end
    
    # Select best action
    best_action = available_actions[1]  # Default
    best_score = action_scores[best_action]
    
    for (action, score) in action_scores
        if score > best_score
            best_score = score
            best_action = action
        end
    end
    
    return best_action
end

function get_preference(adapt::AdaptationCapability, category::String, 
                       default_value::String)::String
    if haskey(adapt.preferences, category)
        return adapt.preferences[category].preference
    end
    return default_value
end

# ============================================================================
# Few-Shot Learning
# ============================================================================

function few_shot_learn(adapt::AdaptationCapability, examples::Vector{Tuple{String,String}})
    println("🎯 Learning from $(length(examples)) examples...")
    
    for (context, correct_action) in examples
        # Create feedback for each example
        feedback = Feedback(
            "few_shot_$(now())",
            context,
            "",  # No action taken initially
            correct_action,
            FEEDBACK_CORRECTION,
            1.0f0,
            now(),
            Dict("source" => "few_shot")
        )
        
        learn_from_feedback(adapt, feedback)
    end
    
    println("   ✅ Few-shot learning complete")
end

# ============================================================================
# Helper Functions
# ============================================================================

function encode_context(context::String)::String
    # Create a simplified context key for pattern matching
    # Use first 50 chars, normalized
    key = lowercase(context)
    key = replace(key, r"[^a-z0-9\s]" => "")
    key = strip(key)
    return key[1:min(50, end)]
end

function calculate_learning_statistics(adapt::AdaptationCapability)::Dict{String,Any}
    if adapt.total_feedback == 0
        return Dict(
            "total_feedback" => 0,
            "success_rate" => 0.0,
            "preferences_learned" => 0,
            "patterns_learned" => 0
        )
    end
    
    success_rate = adapt.positive_feedback / adapt.total_feedback
    total_patterns = length(adapt.successful_patterns) + length(adapt.failed_patterns)
    
    return Dict(
        "total_feedback" => adapt.total_feedback,
        "positive_feedback" => adapt.positive_feedback,
        "negative_feedback" => adapt.total_feedback - adapt.positive_feedback,
        "success_rate" => round(success_rate, digits=3),
        "corrections_applied" => adapt.corrections_applied,
        "preferences_learned" => length(adapt.preferences),
        "patterns_learned" => total_patterns,
        "categories" => collect(keys(adapt.preferences))
    )
end

# ============================================================================
# Save/Load
# ============================================================================

function save_adaptation(adapt::AdaptationCapability, filepath::String)
    stats = calculate_learning_statistics(adapt)
    
    data = Dict(
        "feedback_count" => adapt.total_feedback,
        "preferences" => adapt.preferences,
        "successful_patterns" => adapt.successful_patterns,
        "failed_patterns" => adapt.failed_patterns,
        "statistics" => stats,
        "saved_at" => string(now())
    )
    
    open(filepath, "w") do f
        JSON.print(f, data, 2)
    end
    
    println("💾 Adaptation data saved to: $filepath")
end

# ============================================================================
# Utility Functions
# ============================================================================

function format_feedback(feedback::Feedback)::String
    type_str = String(Symbol(feedback.feedback_type))
    
    lines = [
        "📝 Feedback: $type_str",
        "   Context: $(feedback.context[1:min(50, end)])...",
        "   Action: $(feedback.action_taken)",
    ]
    
    if feedback.feedback_type == FEEDBACK_CORRECTION
        push!(lines, "   Correct: $(feedback.user_intended)")
    end
    
    push!(lines, "   Time: $(feedback.timestamp)")
    
    return join(lines, "\n")
end

function format_preference(pref::UserPreference)::String
    return "$(pref.category): \"$(pref.preference)\" (strength: $(round(pref.strength, digits=2)), " *
           "evidence: $(pref.evidence_count))"
end

end # module
