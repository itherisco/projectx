"""
NLPipeline — Natural Language Processing pipeline for Itheris

Provides:
- Intent classification
- Entity extraction
- Sentiment analysis
- Context management for multi-turn dialogue
- Tokenization and text normalization
"""

module NLPipeline

using Dates
using UUIDs
using Statistics
using LinearAlgebra
using JSON
using Logging

export
    # Types
    NLPConfig, Intent, Entity, Sentiment, Context, NLResult,
    # Configuration
    IntentClassifier, EntityExtractor, SentimentAnalyzer,
    # Intent classification
    classify_intent, train_intent_classifier, get_intent_confidence,
    # Entity extraction
    extract_entities, extract_dates, extract_times, extract_locations,
    # Sentiment
    analyze_sentiment, get_sentiment_score, detect_emotion,
    # Context
    create_context, update_context!, get_context_window, clear_context!,
    # Full pipeline
    process_text, process_conversation,
    # Preprocessing
    tokenize, normalize_text, stem_word, remove_stopwords

# ============================================================================
# CONFIGURATION
# ============================================================================

mutable struct NLPConfig
    # Classification
    confidence_threshold::Float64
    max_intents::Int
    
    # Entity extraction
    entity_confidence_threshold::Float64
    extract_dates::Bool
    extract_times::Bool
    extract_locations::Bool
    extract_numbers::Bool
    
    # Sentiment
    sentiment_granularity::Symbol  # :document, :sentence
    
    # Context
    max_context_turns::Int
    context_expiry_minutes::Int
    
    # General
    language::String
    case_sensitive::Bool
end

function default_nlp_config()::NLPConfig
    NLPConfig(
        0.7,
        5,
        0.6,
        true,
        true,
        true,
        true,
        :document,
        10,
        30,
        "en",
        false
    )
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

struct Intent
    name::String
    confidence::Float64
    slots::Dict{String,Any}
    alternative_intents::Vector{Dict{String,Any}}
end

struct Entity
    text::String
    entity_type::String
    start_pos::Int
    end_pos::Int
    confidence::Float64
    normalized_value::Union{String,Nothing}
    metadata::Dict{String,Any}
end

struct Sentiment
    polarity::Symbol  # :positive, :negative, :neutral, :mixed
    score::Float64  # -1.0 to 1.0
    confidence::Float64
    emotions::Dict{Symbol,Float64}  # :joy, :anger, :sadness, :fear, :surprise
end

mutable struct Context
    id::UUID
    user_id::Union{UUID,Nothing}
    turns::Vector{Dict{String,Any}}
    entities::Vector{Entity}
    current_intent::Union{Intent,Nothing}
    variables::Dict{String,Any}
    created_at::DateTime
    last_updated::DateTime
    max_turns::Int
end

struct NLResult
    text::String
    normalized_text::String
    intent::Intent
    entities::Vector{Entity}
    sentiment::Sentiment
    tokens::Vector{String}
    context::Union{Context,Nothing}
    processing_time_ms::Float64
end

mutable struct IntentClassifier
    intents::Dict{String,Vector{String}}  # intent -> example phrases
    patterns::Dict{String,Vector{Regex}}  # intent -> regex patterns
    embeddings::Union{Dict{String,Vector{Float32}},Nothing}
    use_llm::Bool
    llm_callback::Union{Function,Nothing}
end

mutable struct EntityExtractor
    patterns::Dict{String,Vector{Regex}}
    use_ner::Bool
    ner_model::Union{String,Nothing}
    gazetteers::Dict{String,Set{String}}
end

mutable struct SentimentAnalyzer
    lexicon::Dict{String,Float64}  # word -> sentiment score
    negation_words::Set{String}
    intensifiers::Dict{String,Float64}
    use_ml::Bool
    ml_model::Union{Function,Nothing}
end

# ============================================================================
# CONTEXT MANAGEMENT
# ============================================================================

function create_context(user_id::Union{UUID,Nothing}=nothing;
                       max_turns::Int=10)::Context
    now_time = now()
    Context(
        uuid4(),
        user_id,
        Dict{String,Any}[],
        Entity[],
        nothing,
        Dict{String,Any}(),
        now_time,
        now_time,
        max_turns
    )
end

function update_context!(ctx::Context, text::String, result::NLResult)
    push!(ctx.turns, Dict(
        "text" => text,
        "intent" => result.intent.name,
        "entities" => [entity_to_dict(e) for e in result.entities],
        "timestamp" => string(now())
    ))
    
    # Keep only last N turns
    while length(ctx.turns) > ctx.max_turns
        popfirst!(ctx.turns)
    end
    
    # Update entities with new ones
    append!(ctx.entities, result.entities)
    
    # Update current intent
    ctx.current_intent = result.intent
    
    ctx.last_updated = now()
end

function get_context_window(ctx::Context; turns::Int=3)::Vector{Dict{String,Any}}
    start_idx = max(1, length(ctx.turns) - turns + 1)
    ctx.turns[start_idx:end]
end

function clear_context!(ctx::Context)
    empty!(ctx.turns)
    empty!(ctx.entities)
    ctx.current_intent = nothing
    empty!(ctx.variables)
    ctx.last_updated = now()
end

function get_context_variable(ctx::Context, key::String; default=nothing)
    get(ctx.variables, key, default)
end

function set_context_variable!(ctx::Context, key::String, value::Any)
    ctx.variables[key] = value
    ctx.last_updated = now()
end

# ============================================================================
# INTENT CLASSIFICATION
# ============================================================================

function IntentClassifier(use_llm::Bool=false, 
                         llm_callback::Union{Function,Nothing}=nothing)::IntentClassifier
    
    # Default intents with examples
    intents = Dict{String,Vector{String}}(
        "greeting" => ["hello", "hi", "hey", "good morning", "good afternoon", "good evening"],
        "goodbye" => ["bye", "goodbye", "see you", "see you later", "have a good day"],
        "help" => ["help", "help me", "what can you do", "what are you able to do", "how do i"],
        "weather" => ["what's the weather", "weather forecast", "will it rain", "temperature"],
        "schedule" => ["schedule", "calendar", "appointment", "meeting", "book a time"],
        "reminder" => ["remind me", "set a reminder", "don't forget", "reminder for"],
        "email" => ["email", "send email", "write email", "mail to", "message"],
        "search" => ["search", "find", "look up", "google", "what is"],
        "task" => ["add task", "create todo", "task list", "remind me to do"],
        "status" => ["how are you", "status report", "what's happening", "update"],
        "gratitude" => ["thank you", "thanks", "appreciate it", "thank you so much"],
        "apology" => ["sorry", "my bad", "i apologize", "forgive me"],
        "unknown" => []
    )
    
    # Regex patterns for more robust matching
    patterns = Dict{String,Vector{Regex}}(
        "greeting" => [r"\b(hi|hello|hey|greetings)\b"i, r"^good (morning|afternoon|evening)"i],
        "weather" => [r"\b(weather|temperature|forecast|rain|sunny)\b"i, r"will it (rain|snow)"i],
        "schedule" => [r"\b(schedule|calendar|appointment|meeting|book)\b"i, r"set up a (call|meeting)"i],
        "reminder" => [r"\bremind\b"i, r"\bdon'?t forget\b"i],
        "email" => [r"\b(email|mail|message)\b"i, r"send (an? )?email"i, r"write (to|an email)"i],
        "search" => [r"\b(search|find|look up|google)\b"i, r"what (is|are|was|were)"i],
        "task" => [r"\b(task|todo|to-do|add to)\b"i, r"remind me to\b"i],
        "gratitude" => [r"\b(thank|thanks)\b"i],
        "goodbye" => [r"\b(bye|goodbye|see you|later)\b"i]
    )
    
    IntentClassifier(intents, patterns, nothing, use_llm, llm_callback)
end

function classify_intent(classifier::IntentClassifier, text::String,
                        context::Union{Context,Nothing}=nothing;
                        config::NLPConfig=default_nlp_config())::Intent
    
    normalized = normalize_text(text; language=config.language, 
                                case_sensitive=config.case_sensitive)
    
    scores = Dict{String,Float64}()
    
    # Rule-based scoring
    for (intent_name, examples) in classifier.intents
        score = 0.0
        
        # Exact match with examples
        for example in examples
            if contains(normalized, example) || contains(example, normalized)
                score = max(score, 0.9)
                break
            end
        end
        
        # Pattern matching
        if haskey(classifier.patterns, intent_name)
            for pattern in classifier.patterns[intent_name]
                if occursin(pattern, normalized)
                    score = max(score, 0.8)
                    break
                end
            end
        end
        
        # Keyword overlap
        if score < 0.5
            text_words = Set(split(normalized))
            for example in examples
                example_words = Set(split(example))
                overlap = length(intersect(text_words, example_words))
                if length(example_words) > 0
                    overlap_score = overlap / length(example_words) * 0.5
                    score = max(score, overlap_score)
                end
            end
        end
        
        scores[intent_name] = score
    end
    
    # LLM fallback if enabled and no confident match
    if classifier.use_llm && classifier.llm_callback !== nothing
        max_score = maximum(values(scores); init=0.0)
        
        if max_score < config.confidence_threshold
            try
                llm_intent = classifier.llm_callback("""
                Classify the intent of this text into one of: $(join(keys(classifier.intents), ", "))
                
                Text: "$text"
                
                Respond with just the intent name.
                """)
                
                llm_intent = strip(lowercase(llm_intent))
                if haskey(classifier.intents, llm_intent)
                    scores[llm_intent] = max(get(scores, llm_intent, 0.0), 0.7)
                end
            catch e
                @warn "LLM intent classification failed" error=e
            end
        end
    end
    
    # Get top intent
    sorted_scores = sort(collect(scores), by=x->x[2], rev=true)
    
    top_intent = sorted_scores[1]
    alternative_intents = [Dict("name" => name, "confidence" => score) 
                          for (name, score) in sorted_scores[2:min(end, config.max_intents)]]
    
    # Extract slots if we have context
    slots = extract_slots(text, top_intent[1])
    
    Intent(
        top_intent[1],
        top_intent[2],
        slots,
        alternative_intents
    )
end

function extract_slots(text::String, intent::String)::Dict{String,Any}
    slots = Dict{String,Any}()
    
    # Simple slot extraction based on intent
    if intent == "weather"
        # Look for location
        m = match(r"in\s+([A-Za-z\s]+)(?:\?|$|\.)", text)
        if m !== nothing
            slots["location"] = strip(m.captures[1])
        end
        
        # Look for time
        m = match(r"(today|tomorrow|next week|this weekend)", text)
        if m !== nothing
            slots["time"] = m.captures[1]
        end
        
    elseif intent == "reminder"
        # Extract what to remember
        m = match(r"remind me (?:to|that|about)\s+(.+?)(?:at|on|in|$)", text)
        if m !== nothing
            slots["task"] = strip(m.captures[1])
        end
        
        # Extract when
        m = match(r"(?:at|on|in)\s+(.+?)(?:\?|$)", text)
        if m !== nothing
            slots["when"] = strip(m.captures[1])
        end
        
    elseif intent == "schedule"
        m = match(r"(?:with|and)\s+(.+?)(?:on|at|$)", text)
        if m !== nothing
            slots["who"] = strip(m.captures[1])
        end
        
        m = match(r"(?:on|at)\s+(.+?)(?:\?|$)", text)
        if m !== nothing
            slots["when"] = strip(m.captures[1])
        end
    end
    
    slots
end

function train_intent_classifier!(classifier::IntentClassifier, 
                                 intent::String, 
                                 examples::Vector{String})
    if !haskey(classifier.intents, intent)
        classifier.intents[intent] = String[]
    end
    
    for ex in examples
        normalized = normalize_text(ex)
        if !(normalized in classifier.intents[intent])
            push!(classifier.intents[intent], normalized)
        end
    end
end

# ============================================================================
# ENTITY EXTRACTION
# ============================================================================

function EntityExtractor()::EntityExtractor
    patterns = Dict{String,Vector{Regex}}(
        "date" => [
            r"\b(today|tomorrow|yesterday)\b"i,
            r"\b(\d{1,2})[/-](\d{1,2})[/-](\d{2,4})\b",
            r"\b(January|February|March|April|May|June|July|August|September|October|November|December)\s+(\d{1,2})(?:st|nd|rd|th)?(?:,\s+(\d{4}))?\b"i,
            r"\b(next\s+(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday))\b"i
        ],
        "time" => [
            r"\b(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM|am|pm)?\b",
            r"\b(\d{1,2})\s*(AM|PM|am|pm)\b",
            r"\b(morning|afternoon|evening|night|noon|midnight)\b"i
        ],
        "email" => [r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Z|a-z]{2,}\b"],
        "url" => [r"https?://[^\s]+"],
        "phone" => [r"\b\(?\d{3}\)?[-.\s]?\d{3}[-.\s]?\d{4}\b"],
        "money" => [r"\$[\d,]+\.?\d*", r"\b\d+\s*(dollars?|USD|\$)\b"i],
        "percentage" => [r"\b\d+\.?\d*\s*%\b"],
        "number" => [r"\b\d+\.?\d*\b"]
    )
    
    gazetteers = Dict{String,Set{String}}(
        "city" => Set(["new york", "los angeles", "chicago", "houston", "phoenix", "london", "paris", "tokyo"]),
        "country" => Set(["usa", "united states", "uk", "france", "germany", "japan", "china", "india"]),
        "person" => Set()  # Would be populated from user contacts
    )
    
    EntityExtractor(patterns, false, nothing, gazetteers)
end

function extract_entities(extractor::EntityExtractor, text::String;
                         config::NLPConfig=default_nlp_config())::Vector{Entity}
    
    entities = Entity[]
    
    # Pattern-based extraction
    for (entity_type, patterns) in extractor.patterns
        # Skip if not enabled
        entity_type == "date" && !config.extract_dates && continue
        entity_type == "time" && !config.extract_times && continue
        
        for pattern in patterns
            for m in eachmatch(pattern, text)
                entity = Entity(
                    m.match,
                    entity_type,
                    m.offset,
                    m.offset + length(m.match),
                    0.8,
                    normalize_entity(m.match, entity_type),
                    Dict{String,Any}()
                )
                push!(entities, entity)
            end
        end
    end
    
    # Gazetteer-based extraction for locations
    if config.extract_locations
        text_lower = lowercase(text)
        for (gaz_type, gaz_set) in extractor.gazetteers
            for entry in gaz_set
                if occursin(entry, text_lower)
                    start_idx = findfirst(entry, text_lower).start
                    push!(entities, Entity(
                        entry,
                        gaz_type,
                        start_idx,
                        start_idx + length(entry),
                        0.9,
                        entry,
                        Dict{String,Any}()
                    ))
                end
            end
        end
    end
    
    # Remove overlapping entities (keep higher confidence)
    filter_overlapping!(entities)
    
    entities
end

function extract_dates(text::String)::Vector{Entity}
    extractor = EntityExtractor()
    filter(e -> e.entity_type == "date", extract_entities(extractor, text))
end

function extract_times(text::String)::Vector{Entity}
    extractor = EntityExtractor()
    filter(e -> e.entity_type == "time", extract_entities(extractor, text))
end

function extract_locations(text::String)::Vector{Entity}
    extractor = EntityExtractor()
    filter(e -> e.entity_type in ["city", "country", "location"], 
           extract_entities(extractor, text; config=NLPConfig(default_nlp_config().confidence_threshold, default_nlp_config().max_intents, default_nlp_config().entity_confidence_threshold, false, false, true, default_nlp_config().extract_numbers, default_nlp_config().sentiment_granularity, default_nlp_config().max_context_turns, default_nlp_config().context_expiry_minutes, default_nlp_config().language, default_nlp_config().case_sensitive)))
end

function normalize_entity(text::String, entity_type::String)::Union{String,Nothing}
    if entity_type == "date"
        # Normalize dates
        text_lower = lowercase(text)
        if text_lower == "today"
            return Dates.format(today(), "yyyy-mm-dd")
        elseif text_lower == "tomorrow"
            return Dates.format(today() + Day(1), "yyyy-mm-dd")
        elseif text_lower == "yesterday"
            return Dates.format(today() - Day(1), "yyyy-mm-dd")
        end
    end
    
    nothing
end

function filter_overlapping!(entities::Vector{Entity})
    # Sort by confidence descending
    sort!(entities, by=e -> e.confidence, rev=true)
    
    to_remove = Int[]
    for i in 1:length(entities)
        for j in (i+1):length(entities)
            if i in to_remove || j in to_remove
                continue
            end
            
            # Check overlap
            e1, e2 = entities[i], entities[j]
            if (e1.start_pos <= e2.end_pos && e2.start_pos <= e1.end_pos)
                # Overlapping, remove lower confidence one (j since we sorted)
                push!(to_remove, j)
            end
        end
    end
    
    deleteat!(entities, sort(to_remove, rev=true))
end

# ============================================================================
# SENTIMENT ANALYSIS
# ============================================================================

function SentimentAnalyzer()::SentimentAnalyzer
    # Simple sentiment lexicon
    lexicon = Dict{String,Float64}(
        "good" => 0.7, "great" => 0.9, "excellent" => 1.0, "amazing" => 1.0,
        "happy" => 0.8, "love" => 0.9, "like" => 0.5, "best" => 0.9,
        "bad" => -0.7, "terrible" => -0.9, "awful" => -1.0, "hate" => -0.9,
        "sad" => -0.6, "angry" => -0.8, "disappointed" => -0.6, "worst" => -1.0,
        "nice" => 0.6, "beautiful" => 0.8, "wonderful" => 0.9, "fantastic" => 1.0,
        "poor" => -0.6, "ugly" => -0.6, "stupid" => -0.7, "annoying" => -0.6
    )
    
    negation_words = Set(["not", "no", "never", "neither", "nor", "hardly", "barely", "scarcely"])
    
    intensifiers = Dict{String,Float64}(
        "very" => 1.5, "extremely" => 2.0, "incredibly" => 2.0,
        "really" => 1.3, "quite" => 1.2, "pretty" => 1.1,
        "somewhat" => 0.7, "slightly" => 0.5, "barely" => 0.3,
        "not" => -1.0
    )
    
    SentimentAnalyzer(lexicon, negation_words, intensifiers, false, nothing)
end

function analyze_sentiment(analyzer::SentimentAnalyzer, text::String)::Sentiment
    words = tokenize(normalize_text(text))
    
    total_score = 0.0
    word_count = 0
    negation_active = false
    intensifier = 1.0
    
    for word in words
        # Check for negation
        if word in analyzer.negation_words
            negation_active = true
            continue
        end
        
        # Check for intensifier
        if haskey(analyzer.intensifiers, word)
            intensifier = analyzer.intensifiers[word]
            continue
        end
        
        # Look up word in lexicon
        if haskey(analyzer.lexicon, word)
            score = analyzer.lexicon[word]
            
            # Apply negation
            if negation_active
                score = -score * 0.5  # Negation flips but weakens
                negation_active = false
            end
            
            # Apply intensifier
            score *= intensifier
            intensifier = 1.0
            
            total_score += score
            word_count += 1
        end
    end
    
    # Calculate final score
    avg_score = word_count > 0 ? total_score / word_count : 0.0
    
    # Determine polarity
    polarity = if avg_score > 0.3
        :positive
    elseif avg_score < -0.3
        :negative
    else
        :neutral
    end
    
    # Emotion detection (simplified)
    emotions = Dict{Symbol,Float64}(
        :joy => max(0.0, avg_score),
        :anger => avg_score < -0.5 ? abs(avg_score) * 0.5 : 0.0,
        :sadness => avg_score < -0.3 ? abs(avg_score) * 0.3 : 0.0,
        :fear => 0.0,
        :surprise => 0.0
    )
    
    confidence = word_count > 0 ? min(word_count / 5, 1.0) : 0.0
    
    Sentiment(polarity, avg_score, confidence, emotions)
end

function get_sentiment_score(text::String)::Float64
    analyzer = SentimentAnalyzer()
    analyze_sentiment(analyzer, text).score
end

# ============================================================================
# PREPROCESSING
# ============================================================================

function tokenize(text::String)::Vector{String}
    # Simple whitespace tokenization with punctuation removal
    text = replace(text, r"[^\w\s']" => " ")
    split(lowercase(text), r"\s+", keepempty=false)
end

function normalize_text(text::String; 
                       language::String="en",
                       case_sensitive::Bool=false)::String
    
    # Convert to lowercase if not case sensitive
    if !case_sensitive
        text = lowercase(text)
    end
    
    # Remove extra whitespace
    text = replace(text, r"\s+" => " ")
    
    # Trim
    text = strip(text)
    
    text
end

function remove_stopwords(tokens::Vector{String}, language::String="en")::Vector{String}
    stopwords = Set(["the", "a", "an", "is", "are", "was", "were", "be", "been",
                    "being", "have", "has", "had", "do", "does", "did", "will",
                    "would", "could", "should", "may", "might", "must", "shall",
                    "can", "need", "dare", "ought", "used", "to", "of", "in",
                    "for", "on", "with", "at", "by", "from", "as", "into",
                    "through", "during", "before", "after", "above", "below",
                    "between", "under", "and", "but", "or", "yet", "so",
                    "if", "because", "although", "though", "while", "where",
                    "when", "that", "which", "who", "whom", "whose", "what",
                    "this", "these", "those", "i", "me", "my", "myself",
                    "we", "our", "ours", "you", "your", "yours", "he", "him",
                    "his", "himself", "she", "her", "hers", "herself", "it",
                    "its", "itself", "they", "them", "their", "theirs",
                    "themselves", "what", "which", "who", "whom", "this",
                    "that", "these", "those", "am", "is", "are", "was",
                    "were", "being", "been"])
    
    filter(t -> !(t in stopwords), tokens)
end

function stem_word(word::String)::String
    # Simplified Porter stemmer-like implementation
    # In production, would use a proper stemming library
    
    # Remove common suffixes
    suffixes = ["ing", "ly", "ed", "ies", "ied", "ies", "ied", "ies", "s"]
    
    for suffix in suffixes
        if endswith(word, suffix) && length(word) > length(suffix) + 2
            return word[1:end-length(suffix)]
        end
    end
    
    word
end

# ============================================================================
# FULL PIPELINE
# ============================================================================

function process_text(text::String;
                     config::NLPConfig=default_nlp_config(),
                     intent_classifier::Union{IntentClassifier,Nothing}=nothing,
                     entity_extractor::Union{EntityExtractor,Nothing}=nothing,
                     sentiment_analyzer::Union{SentimentAnalyzer,Nothing}=nothing,
                     context::Union{Context,Nothing}=nothing)::NLResult
    
    start_time = time()
    
    # Initialize components if not provided
    ic = intent_classifier === nothing ? IntentClassifier() : intent_classifier
    ee = entity_extractor === nothing ? EntityExtractor() : entity_extractor
    sa = sentiment_analyzer === nothing ? SentimentAnalyzer() : sentiment_analyzer
    
    # Preprocessing
    normalized = normalize_text(text; language=config.language, 
                                case_sensitive=config.case_sensitive)
    tokens = tokenize(normalized)
    
    # Intent classification
    intent = classify_intent(ic, text, context; config=config)
    
    # Entity extraction
    entities = extract_entities(ee, text; config=config)
    
    # Sentiment analysis
    sentiment = analyze_sentiment(sa, text)
    
    # Update context if provided
    if context !== nothing
        result = NLResult(text, normalized, intent, entities, sentiment, tokens, nothing, 0.0)
        update_context!(context, text, result)
    end
    
    processing_time = (time() - start_time) * 1000
    
    NLResult(text, normalized, intent, entities, sentiment, tokens, context, processing_time)
end

function process_conversation(user_id::UUID, text::String;
                             config::NLPConfig=default_nlp_config(),
                             context_store::Dict{UUID,Context}=Dict{UUID,Context}())::NLResult
    
    # Get or create context for user
    if !haskey(context_store, user_id)
        context_store[user_id] = create_context(user_id; max_turns=config.max_context_turns)
    end
    
    ctx = context_store[user_id]
    
    # Check context expiry
    if (now() - ctx.last_updated) > Minute(config.context_expiry_minutes)
        clear_context!(ctx)
    end
    
    # Process with context
    result = process_text(text; config=config, context=ctx)
    
    result
end

# ============================================================================
# UTILITIES
# ============================================================================

function entity_to_dict(e::Entity)::Dict{String,Any}
    Dict(
        "text" => e.text,
        "type" => e.entity_type,
        "start" => e.start_pos,
        "end" => e.end_pos,
        "confidence" => e.confidence,
        "normalized" => e.normalized_value
    )
end

end # module NLPipeline
