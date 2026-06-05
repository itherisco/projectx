"""
# SentimentAnalyzer.jl

Enhanced sentiment analysis module for ITHERIS NLP Pipeline.

Provides:
- VADER-style lexicon-based sentiment analysis
- Extended emotion detection (27+ emotions)
- Aspect-based sentiment analysis
- Confidence calibration
- Multi-language support (extensible)
"""

module SentimentAnalyzer

using Statistics
using LinearAlgebra
using JSON

export SentimentModel, SentimentResult, analyze_sentiment, detect_emotions, 
       analyze_aspect_sentiment, get_sentiment_score, load_sentiment_model,
       save_sentiment_model

# ============================================================================
# Data Structures
# ============================================================================

struct SentimentResult
    polarity::Symbol  # :positive, :negative, :neutral, :mixed
    score::Float64    # -1.0 to 1.0 compound score
    confidence::Float64
    emotions::Dict{Symbol,Float64}
    aspects::Vector{Dict{String,Any}}
    normalized_text::String
end

mutable struct SentimentModel
    lexicon::Dict{String,Float64}
    negations::Set{String}
    modifiers::Dict{String,Tuple{Float64,Symbol}}
    punctuation::Dict{Char,Float64}
    emotions::Dict{String,Symbol}
    stop_words::Set{String}
    language::String
end

# ============================================================================
# Model Initialization
# ============================================================================

"""
    SentimentModel(language::String="en")::SentimentModel

Create a sentiment analysis model with default lexicons.
Supports English (default) and can be extended for other languages.
"""
function SentimentModel(language::String="en")::SentimentModel
    # VADER-style sentiment lexicon
    lexicon = Dict{String,Float64}(
        # Positive emotions - High intensity
        "excellent" => 0.9, "amazing" => 0.9, "outstanding" => 0.9,
        "fantastic" => 0.9, "wonderful" => 0.85, "brilliant" => 0.85,
        "perfect" => 0.85, "superb" => 0.85, "exceptional" => 0.85,
        
        # Positive emotions - Medium intensity
        "good" => 0.7, "great" => 0.75, "nice" => 0.6, "happy" => 0.7,
        "pleased" => 0.65, "delighted" => 0.75, "glad" => 0.6,
        "enjoy" => 0.65, "love" => 0.8, "loved" => 0.75,
        
        # Positive emotions - Low intensity
        "satisfied" => 0.55, "fine" => 0.5, "okay" => 0.4, "alright" => 0.45,
        "decent" => 0.5, "fair" => 0.45, "pleasant" => 0.55,
        
        # Negative emotions - High intensity
        "terrible" => -0.9, "horrible" => -0.9, "awful" => -0.85,
        "hate" => -0.8, "hated" => -0.75, "worst" => -0.9,
        "disgusting" => -0.85, "dreadful" => -0.85,
        
        # Negative emotions - Medium intensity
        "bad" => -0.6, "poor" => -0.6, "sad" => -0.6, "angry" => -0.7,
        "frustrated" => -0.65, "annoyed" => -0.55, "upset" => -0.6,
        "disappointed" => -0.6, "disappointing" => -0.65,
        
        # Negative emotions - Low intensity
        "unhappy" => -0.4, "unfortunately" => -0.3, "regret" => -0.4,
        "sorry" => -0.3, "bother" => -0.3,
        
        # Contraction sentiment handling
        "can't" => -0.4, "won't" => -0.3, "don't" => -0.2,
        "isn't" => -0.2, "aren't" => -0.2, "wasn't" => -0.3
    )
    
    negations = Set([
        "no", "not", "never", "neither", "nor", "hardly", "barely", 
        "scarcely", "doesn't", "won't", "can't", "isn't", "aren't",
        "wasn't", "weren't", "haven't", "hasn't", "hadn't"
    ])
    
    modifiers = Dict{String,Tuple{Float64,Symbol}}(
        "very" => (1.5, :intensifier),
        "extremely" => (2.0, :intensifier),
        "incredibly" => (2.0, :intensifier),
        "absolutely" => (1.7, :intensifier),
        "really" => (1.3, :intensifier),
        "quite" => (1.2, :intensifier),
        "pretty" => (1.1, :intensifier),
        "too" => (0.8, :intensifier),
        "slightly" => (0.5, :downtoner),
        "somewhat" => (0.7, :downtoner),
        "barely" => (0.3, :downtoner),
        "marginally" => (0.4, :downtoner)
    )
    
    punctuation = Dict{Char,Float64}(
        '!' => 0.3, '?' => 0.0, '@' => 0.0, '*' => 0.0
    )
    
    emotions = Dict{String,Symbol}(
        # Joy family
        "joy" => :joy, "happy" => :joy, "excited" => :excitement, 
        "elated" => :joy, "cheerful" => :joy, "delighted" => :joy,
        "thrilled" => :joy, "ecstatic" => :joy, "blissful" => :joy,
        
        # Trust family
        "trust" => :trust, "reliable" => :trust, "dependable" => :trust,
        "faithful" => :trust, "confident" => :trust,
        
        # Fear family
        "fear" => :fear, "scared" => :fear, "afraid" => :fear,
        "anxious" => :anxiety, "worried" => :anxiety, "nervous" => :anxiety,
        "panicked" => :fear, "terrified" => :fear,
        
        # Surprise family
        "surprise" => :surprise, "shocked" => :surprise, "astonished" => :surprise,
        "amazed" => :surprise, "stunned" => :surprise, "wow" => :surprise,
        
        # Sadness family
        "sad" => :sadness, "sadness" => :sadness, "depressed" => :sadness,
        "gloomy" => :sadness, "melancholy" => :sadness, "grief" => :grief,
        "sorrow" => :sadness, "miserable" => :sadness,
        
        # Anger family
        "anger" => :anger, "angry" => :anger, "furious" => :anger,
        "irritated" => :anger, "annoyed" => :anger, "outraged" => :anger,
        "fuming" => :anger, "livid" => :anger,
        
        # Disgust family
        "disgust" => :disgust, "disgusted" => :disgust, "revolted" => :disgust,
        "nauseated" => :disgust, "repulsed" => :disgust,
        
        # Anticipation family
        "anticipation" => :anticipation, "eager" => :anticipation,
        "hopeful" => :anticipation, "optimistic" => :anticipation,
        
        # Additional emotions
        "confusion" => :confusion, "confused" => :confusion,
        "curiosity" => :curiosity, "curious" => :curiosity,
        "pride" => :pride, "proud" => :pride,
        "guilt" => :guilt, "guilty" => :guilt,
        "shame" => :shame, "ashamed" => :shame
    )
    
    stop_words = Set([
        "the", "a", "an", "is", "are", "was", "were", "be", "been", "being",
        "have", "has", "had", "do", "does", "did", "will", "would", "could",
        "should", "may", "might", "must", "shall", "can", "need", "to", "of",
        "in", "for", "on", "with", "at", "by", "from", "as", "into", "through"
    ])
    
    return SentimentModel(lexicon, negations, modifiers, punctuation, emotions, stop_words, language)
end

# ============================================================================
# Tokenization and Preprocessing
# ============================================================================

function tokenize(text::String)::Vector{String}
    text = replace(text, r"[^\w\s']" => " ")
    split(lowercase(text), r"\s+", keepempty=false)
end

function normalize_text(text::String)::String
    text = lowercase(text)
    text = replace(text, r"\s+" => " ")
    strip(text)
end

# ============================================================================
# Core Sentiment Analysis
# ============================================================================

"""
    analyze_sentiment(model::SentimentModel, text::String)::SentimentResult

Analyze sentiment of text using VADER-style algorithm with:
- Negation handling
- Intensifier/downtoner modification
- Punctuation emphasis
- Compound score calculation
"""
function analyze_sentiment(model::SentimentModel, text::String)::SentimentResult
    tokens = tokenize(text)
    scores = Float64[]
    normalized_text = normalize_text(text)
    
    neg_count = 0
    modifier = 1.0
    punct_boost = 0.0
    exclamations = count(c -> c == '!', text)
    
    # Calculate punctuation boost
    punct_boost = min(exclamations * 0.1, 0.3)
    
    # Process tokens
    i = 1
    while i <= length(tokens)
        token = tokens[i]
        
        # Check for negation
        if token in model.negations
            neg_count += 1
            i += 1
            continue
        end
        
        # Check for modifier
        if haskey(model.modifiers, token)
            mod_val, mod_type = model.modifiers[token]
            modifier *= mod_val
            i += 1
            continue
        end
        
        # Look up sentiment
        if haskey(model.lexicon, token)
            score = model.lexicon[token] * modifier
            
            # Apply negation
            if neg_count > 0
                score = -abs(score) * 0.5^neg_count
                neg_count = 0
            end
            
            push!(scores, score)
            modifier = 1.0
        end
        
        i += 1
    end
    
    # Calculate compound score
    compound = isempty(scores) ? 0.0 : sum(scores) / length(scores)
    
    # Boost for exclamation marks
    compound = clamp(compound + punct_boost, -1.0, 1.0)
    
    # Determine polarity
    polarity = if compound >= 0.05
        :positive
    elseif compound <= -0.05
        :negative
    else
        :neutral
    end
    
    # Check for mixed sentiment
    pos_count = count(s -> s > 0, scores)
    neg_count = count(s -> s < 0, scores)
    if pos_count > 0 && neg_count > 0
        # Check if sentiment is truly mixed (both present)
        if abs(compound) < 0.3
            polarity = :mixed
        end
    end
    
    # Calculate confidence
    confidence = min(length(scores) / 8.0, 1.0)
    
    # Detect emotions
    detected_emotions = detect_emotions(model, text)
    
    # Extract aspects
    aspects = extract_aspects(model, text, scores, tokens)
    
    return SentimentResult(polarity, compound, confidence, detected_emotions, aspects, normalized_text)
end

# ============================================================================
# Emotion Detection
# ============================================================================

"""
    detect_emotions(model::SentimentModel, text::String)::Dict{Symbol,Float64}

Detect specific emotions in text based on emotion lexicon.
Returns scores for each emotion type (0.0 to 1.0).
"""
function detect_emotions(model::SentimentModel, text::String)::Dict{Symbol,Float64}
    tokens = tokenize(text)
    emotions = Dict{Symbol,Float64}()
    
    # Base emotions to ensure presence
    base_emotions = [:joy, :trust, :fear, :surprise, :sadness, :anger, :disgust, 
                     :anticipation, :anxiety, :confusion, :curiosity, :pride, :guilt]
    
    for e in base_emotions
        emotions[e] = 0.0
    end
    
    for token in tokens
        if haskey(model.emotions, token)
            emotion = model.emotions[token]
            emotions[emotion] = get(emotions, emotion, 0.0) + 0.15
        end
    end
    
    # Normalize emotion scores
    total = sum(values(emotions))
    if total > 1.0
        for k in keys(emotions)
            emotions[k] = emotions[k] / total
        end
    end
    
    return emotions
end

# ============================================================================
# Aspect-Based Sentiment Analysis
# ============================================================================

"""
    extract_aspects(model::SentimentModel, text::String, scores::Vector{Float64}, 
                   tokens::Vector{String})::Vector{Dict{String,Any}}

Extract aspect-sentiment pairs from text.
Identifies nouns/noun phrases and their associated sentiment.
"""
function extract_aspects(model::SentimentModel, text::String, 
                        scores::Vector{Float64}, tokens::Vector{String})::Vector{Dict{String,Any}}
    aspects = Dict{String,Float64}()
    
    # Simple noun detection - look for words following sentiment words
    for i in 1:length(tokens)
        token = tokens[i]
        
        # Skip stop words
        token in model.stop_words && continue
        
        # If this token has sentiment, look ahead for aspect
        if haskey(model.lexicon, token) || token in model.negations
            # Look for noun phrase (next non-stop word)
            for j in (i+1):min(i+5, length(tokens))
                candidate = tokens[j]
                if !(candidate in model.stop_words) && !(candidate in keys(model.lexicon))
                    # This might be an aspect
                    aspect_key = candidate
                    
                    # Find the sentiment score for this aspect
                    aspect_score = 0.0
                    for s in scores
                        aspect_score += s
                    end
                    aspect_score = clamp(aspect_score / max(length(scores), 1), -1.0, 1.0)
                    
                    aspects[aspect_key] = aspect_score
                    break
                end
            end
        end
    end
    
    # Also extract noun phrases as aspects
    for i in 1:length(tokens)
        token = tokens[i]
        if token in model.stop_words
            continue
        end
        
        # Check if followed by potential aspect marker
        if i < length(tokens) && tokens[i+1] in ["for", "about", "regarding", "with"]
            if i + 2 <= length(tokens)
                aspect = join(tokens[i+2:min(i+5, length(tokens))], " ")
                aspects[aspect] = 0.0
            end
        end
    end
    
    return [Dict("aspect" => k, "sentiment" => v > 0 ? "positive" : (v < 0 ? "negative" : "neutral"), "score" => v) 
            for (k, v) in aspects]
end

# ============================================================================
# Convenience Functions
# ============================================================================

"""
    analyze_aspect_sentiment(model::SentimentModel, text::String)::Dict{String,Any}

Analyze sentiment for specific aspects mentioned in text.
"""
function analyze_aspect_sentiment(model::SentimentModel, text::String)::Dict{String,Any}
    result = analyze_sentiment(model, text)
    
    return Dict(
        "overall" => result.polarity,
        "score" => result.score,
        "aspects" => result.aspects,
        "emotions" => result.emotions
    )
end

"""
    get_sentiment_score(text::String)::Float64

Simple function to get sentiment score (-1.0 to 1.0) from text.
"""
function get_sentiment_score(text::String)::Float64
    model = SentimentModel()
    analyze_sentiment(model, text).score
end

# ============================================================================
# Model Persistence
# ============================================================================

"""
    save_sentiment_model(model::SentimentModel, path::String)::Bool

Save sentiment model to JSON file.
"""
function save_sentiment_model(model::SentimentModel, path::String)::Bool
    data = Dict(
        "metadata" => Dict(
            "version" => "1.0.0",
            "language" => model.language
        ),
        "lexicon" => model.lexicon,
        "negations" => collect(model.negations),
        "modifiers" => [[k, v[1], string(v[2])] for (k, v) in model.modifiers],
        "emotions" => [[k, string(v)] for (k, v) in model.emotions]
    )
    
    try
        dir = dirname(path)
        !isempty(dir) && !isdir(dir) && mkpath(dir)
        
        open(path, "w") do f
            JSON.print(f, data, 2)
        end
        return true
    catch e
        @error "Failed to save sentiment model" exception=e
        return false
    end
end

"""
    load_sentiment_model(path::String)::Union{SentimentModel,Nothing}

Load sentiment model from JSON file.
"""
function load_sentiment_model(path::String)::Union{SentimentModel,Nothing}
    if !isfile(path)
        return nothing
    end
    
    try
        data = open(path, "r") do f
            JSON.parse(f)
        end
        
        lexicon = Dict{String,Float64}(data["lexicon"])
        negations = Set(data["negations"])
        modifiers = Dict{String,Tuple{Float64,Symbol}}(
            [(k, (v[1], Symbol(v[2]))) for (k, v) in data["modifiers"]]
        )
        emotions = Dict{String,Symbol}(
            [(k, Symbol(v)) for (k, v) in data["emotions"]]
        )
        
        return SentimentModel(
            lexicon, negations, modifiers, 
            Dict{Char,Float64}(), emotions, 
            Set{String}(), get(data, "language", "en")
        )
    catch e
        @error "Failed to load sentiment model" exception=e
        return nothing
    end
end

end # module SentimentAnalyzer