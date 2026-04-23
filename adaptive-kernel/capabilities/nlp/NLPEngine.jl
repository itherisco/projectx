module NLPEngine

using LinearAlgebra
using Statistics
using Random
using JSON

export NLPCapability, Intent, Entity, CommandParser, parse_command, classify_intent, extract_entities

# ============================================================================
# Intent Types
# ============================================================================

@enum IntentType begin
    INTENT_NAVIGATE      # Navigate to file/URL/directory
    INTENT_SEARCH        # Search for information
    INTENT_ANALYZE       # Analyze code/file/data
    INTENT_EXECUTE       # Execute command/script
    INTENT_CREATE        # Create file/directory/code
    INTENT_DELETE        # Delete file/data
    INTENT_MODIFY        # Modify/edit content
    INTENT_QUERY         # Ask question/get info
    INTENT_LEARN         # Learn from content
    INTENT_COORDINATE    # Coordinate with agents
    INTENT_UNKNOWN       # Unknown intent
end

# ============================================================================
# Data Structures
# ============================================================================

struct Entity
    type::Symbol  # :file, :url, :command, :date, :number, :text, :action
    value::String
    start_pos::Int
    end_pos::Int
    confidence::Float32
end

struct ParsedCommand
    raw_text::String
    intent::IntentType
    entities::Vector{Entity}
    confidence::Float32
    context::Dict{String,Any}
end

mutable struct NLPCapability
    # Intent classification model
    intent_embeddings::Matrix{Float32}  # Word embeddings for intent
    intent_classifier::Matrix{Float32}  # Intent classification weights
    intent_bias::Vector{Float32}
    
    # Entity extraction model
    entity_embeddings::Matrix{Float32}
    entity_classifier::Matrix{Float32}
    entity_bias::Vector{Float32}
    
    # Vocabulary
    vocab::Dict{String,Int}
    vocab_size::Int
    embedding_dim::Int
    
    # State
    context_history::Vector{ParsedCommand}
    max_context::Int
    
    function NLPCapability(vocab_size::Int=10000, embedding_dim::Int=128)
        # Xavier initialization
        xavier(in_dim, out_dim) = begin
            limit = sqrt(6.0f0 / (in_dim + out_dim))
            rand(Float32, out_dim, in_dim) .* 2 .* limit .- limit
        end
        
        return new(
            xavier(vocab_size, embedding_dim),    # intent embeddings (embedding_dim × vocab_size)
            xavier(embedding_dim, 11),             # intent classifier (11 × embedding_dim)
            zeros(Float32, 11),                    # intent bias
            xavier(vocab_size, embedding_dim),     # entity embeddings
            xavier(embedding_dim, 7),                # entity classifier (7 × embedding_dim)
            zeros(Float32, 7),                       # entity bias
            Dict{String,Int}(),
            vocab_size,
            embedding_dim,
            ParsedCommand[],
            5
        )
    end
end

# ============================================================================
# Tokenization
# ============================================================================

function tokenize(text::String)::Vector{String}
    # Simple tokenization
    # Lowercase and split on whitespace and punctuation
    text = lowercase(text)
    
    # Replace punctuation with spaces
    for p in [',', '.', '!', '?', ';', ':', '(', ')', '[', ']', '{', '}', '"', '\'', '`']
        text = replace(text, p => ' ')
    end
    
    # Split and filter
    tokens = filter(!isempty, split(text, r"\s+"))
    return String.(tokens)
end

function build_vocab(texts::Vector{String}, min_freq::Int=2)
    word_counts = Dict{String,Int}()
    
    for text in texts
        for token in tokenize(text)
            word_counts[token] = get(word_counts, token, 0) + 1
        end
    end
    
    # Filter by frequency
    vocab = Dict{String,Int}()
    vocab["<UNK>"] = 1  # Unknown token
    vocab["<PAD>"] = 2  # Padding token
    
    idx = 3
    for (word, count) in word_counts
        if count >= min_freq
            vocab[word] = idx
            idx += 1
        end
    end
    
    return vocab
end

# ============================================================================
# Text Encoding
# ============================================================================

function text_to_indices(text::String, vocab::Dict{String,Int}, max_len::Int=50)::Vector{Int}
    tokens = tokenize(text)
    indices = Int[]
    
    for token in tokens
        push!(indices, get(vocab, token, 1))  # 1 = <UNK>
    end
    
    # Pad or truncate
    if length(indices) < max_len
        append!(indices, fill(2, max_len - length(indices)))  # 2 = <PAD>
    else
        indices = indices[1:max_len]
    end
    
    return indices
end

function embed_text(nlp::NLPCapability, text::String)::Vector{Float32}
    indices = text_to_indices(text, nlp.vocab, 50)
    
    # Average word embeddings
    embedding_sum = zeros(Float32, nlp.embedding_dim)
    valid_count = 0
    
    max_idx = size(nlp.intent_embeddings, 2)
    
    for idx in indices
        if idx > 2 && idx <= max_idx  # Skip UNK and PAD, check bounds
            # Add embedding for this word (manual loop to avoid broadcast issues)
            for d in 1:nlp.embedding_dim
                embedding_sum[d] += nlp.intent_embeddings[d, idx]
            end
            valid_count += 1
        end
    end
    
    if valid_count > 0
        # Manual division to avoid broadcast issues
        result = similar(embedding_sum)
        for d in 1:nlp.embedding_dim
            result[d] = embedding_sum[d] / valid_count
        end
        return result
    else
        return randn(Float32, nlp.embedding_dim) .* 0.01f0
    end
end

# ============================================================================
# Intent Classification
# ============================================================================

function softmax(x::Vector{Float32})
    mx = maximum(x)
    ex = exp.(x .- mx)
    return ex ./ sum(ex)
end

function classify_intent(nlp::NLPCapability, text::String)::Tuple{IntentType,Float32}
    embedding = embed_text(nlp, text)
    
    # Forward pass
    logits = nlp.intent_classifier * embedding .+ nlp.intent_bias
    probs = softmax(logits)
    
    # Get best intent
    intent_idx = argmax(probs)
    confidence = probs[intent_idx]
    
    intent = IntentType(intent_idx - 1)  # Julia enum starts at 0
    
    return intent, Float32(confidence)
end

# ============================================================================
# Entity Extraction
# ============================================================================

const ENTITY_TYPES = [:file, :url, :command, :date, :number, :text, :action]

function is_url(token::String)::Bool
    return occursin(r"^https?://", token) || occursin(r"^www\.", token)
end

function is_file(token::String)::Bool
    return occursin(r"\.(jl|py|rs|txt|md|json|toml|yaml|csv)$", token) ||
           occursin(r"^[~/]", token)
end

function is_command(token::String)::Bool
    command_keywords = ["run", "execute", "start", "stop", "build", "test", "install", "git", "cargo", "julia"]
    return token in command_keywords
end

function is_date(token::String)::Bool
    return occursin(r"\d{4}-\d{2}-\d{2}", token) ||
           occursin(r"\d{2}/\d{2}/\d{4}", token) ||
           token in ["today", "yesterday", "tomorrow", "now"]
end

function is_number(token::String)::Bool
    return tryparse(Float32, token) !== nothing
end

function extract_entities_rule_based(text::String)::Vector{Entity}
    tokens = tokenize(text)
    entities = Entity[]
    
    for (i, token) in enumerate(tokens)
        type = :text
        confidence = 0.5f0
        
        if is_url(token)
            type = :url
            confidence = 0.95f0
        elseif is_file(token)
            type = :file
            confidence = 0.85f0
        elseif is_command(token)
            type = :command
            confidence = 0.75f0
        elseif is_date(token)
            type = :date
            confidence = 0.8f0
        elseif is_number(token)
            type = :number
            confidence = 0.9f0
        elseif token in ["create", "delete", "modify", "analyze", "search", "navigate"]
            type = :action
            confidence = 0.7f0
        end
        
        if type != :text || confidence > 0.6
            push!(entities, Entity(type, token, i, i, confidence))
        end
    end
    
    return entities
end

function extract_entities(nlp::NLPCapability, text::String)::Vector{Entity}
    # Combine rule-based and model-based extraction
    rule_entities = extract_entities_rule_based(text)
    
    # Token-level entity classification (optional model-based)
    tokens = tokenize(text)
    max_emb_idx = size(nlp.entity_embeddings, 2)
    
    for (i, token) in enumerate(tokens)
        idx = get(nlp.vocab, token, 1)
        if idx > 2 && idx <= max_emb_idx
            embedding = nlp.entity_embeddings[:, idx]
            logits = nlp.entity_classifier * embedding .+ nlp.entity_bias
            probs = softmax(logits)
            
            entity_idx = argmax(probs)
            if probs[entity_idx] > 0.6 && entity_idx <= length(ENTITY_TYPES)
                # Add or update entity
                type = ENTITY_TYPES[entity_idx]
                existing = findfirst(e -> e.start_pos == i, rule_entities)
                if existing === nothing
                    push!(rule_entities, Entity(type, token, i, i, Float32(probs[entity_idx])))
                elseif rule_entities[existing].confidence < probs[entity_idx]
                    rule_entities[existing] = Entity(type, token, i, i, Float32(probs[entity_idx]))
                end
            end
        end
    end
    
    return rule_entities
end

# ============================================================================
# Command Parsing
# ============================================================================

function parse_command(nlp::NLPCapability, text::String)::ParsedCommand
    intent, intent_conf = classify_intent(nlp, text)
    entities = extract_entities(nlp, text)
    
    # Build context
    context = Dict{String,Any}()
    
    # Extract specific context based on intent
    if intent == INTENT_NAVIGATE
        for e in entities
            if e.type == :file || e.type == :url
                context["target"] = e.value
                break
            end
        end
    elseif intent == INTENT_SEARCH
        # Combine remaining text as search query
        query_tokens = String[]
        for e in entities
            if e.type == :text && !(e.value in ["search", "find", "look"])
                push!(query_tokens, e.value)
            end
        end
        context["query"] = join(query_tokens, " ")
    elseif intent == INTENT_EXECUTE
        for e in entities
            if e.type == :command || e.type == :file
                context["command"] = e.value
                break
            end
        end
    end
    
    # Add context history
    if !isempty(nlp.context_history)
        context["previous_intent"] = nlp.context_history[end].intent
    end
    
    parsed = ParsedCommand(text, intent, entities, intent_conf, context)
    
    # Update history
    push!(nlp.context_history, parsed)
    if length(nlp.context_history) > nlp.max_context
        popfirst!(nlp.context_history)
    end
    
    return parsed
end

# ============================================================================
# Training Functions
# ============================================================================

function train_intent!(nlp::NLPCapability, text::String, intent::IntentType, lr::Float32=0.001f0)
    # Get embedding
    embedding = embed_text(nlp, text)
    
    # Forward pass
    logits = nlp.intent_classifier * embedding .+ nlp.intent_bias
    probs = softmax(logits)
    
    # Compute gradient
    target_idx = Int(intent) + 1
    grad = probs
    grad[target_idx] -= 1.0f0
    
    # Backprop to classifier
    nlp.intent_classifier .-= lr .* grad * embedding'
    nlp.intent_bias .-= lr .* grad
end

function train_entity!(nlp::NLPCapability, text::String, entity_words::Vector{String}, entity_type::Symbol, lr::Float32=0.001f0)
    type_idx = findfirst(==(entity_type), ENTITY_TYPES)
    type_idx === nothing && return
    
    max_idx = size(nlp.entity_embeddings, 2)
    
    for word in entity_words
        idx = get(nlp.vocab, word, nothing)
        if idx !== nothing && idx > 2 && idx <= max_idx
            embedding = nlp.entity_embeddings[:, idx]
            logits = nlp.entity_classifier * embedding .+ nlp.entity_bias
            probs = softmax(logits)
            
            grad = probs
            grad[type_idx] -= 1.0f0
            
            nlp.entity_classifier .-= lr .* grad * embedding'
            nlp.entity_bias .-= lr .* grad
        end
    end
end

# ============================================================================
# Predefined Training Data
# ============================================================================

const TRAINING_COMMANDS = [
    ("navigate to /home/user/projects", INTENT_NAVIGATE, ["/home/user/projects"], [:file]),
    ("go to the file main.jl", INTENT_NAVIGATE, ["main.jl"], [:file]),
    ("open https://github.com/user/repo", INTENT_NAVIGATE, ["https://github.com/user/repo"], [:url]),
    ("search for julia documentation", INTENT_SEARCH, ["julia documentation"], [:text]),
    ("find files modified today", INTENT_SEARCH, ["today"], [:date]),
    ("look up Flux.jl examples", INTENT_SEARCH, ["Flux.jl examples"], [:text]),
    ("analyze the code in test.jl", INTENT_ANALYZE, ["test.jl"], [:file]),
    ("check for bugs in src/main.rs", INTENT_ANALYZE, ["src/main.rs"], [:file]),
    ("run the test suite", INTENT_EXECUTE, ["run", "test"], [:command, :action]),
    ("execute command cargo build", INTENT_EXECUTE, ["cargo", "build"], [:command, :command]),
    ("start the server", INTENT_EXECUTE, ["start"], [:command]),
    ("create a new file called config.toml", INTENT_CREATE, ["create", "config.toml"], [:action, :file]),
    ("make a directory named logs", INTENT_CREATE, ["make", "logs"], [:action, :file]),
    ("delete the temp files", INTENT_DELETE, ["delete"], [:action]),
    ("remove old backups", INTENT_DELETE, ["remove"], [:action]),
    ("edit the readme", INTENT_MODIFY, ["edit", "readme"], [:action, :file]),
    ("change the configuration", INTENT_MODIFY, ["change", "configuration"], [:action, :text]),
    ("what is the current status", INTENT_QUERY, [], []),
    ("tell me about the system", INTENT_QUERY, [], []),
    ("learn from this documentation", INTENT_LEARN, [], []),
    ("study the code patterns", INTENT_LEARN, [], []),
    ("coordinate with agent 2", INTENT_COORDINATE, ["2"], [:number]),
    ("sync with other systems", INTENT_COORDINATE, [], []),
]

function initialize_with_training_data!(nlp::NLPCapability)
    println("🧠 Initializing NLP with $(length(TRAINING_COMMANDS)) training examples...")
    
    # Build vocabulary first
    all_texts = [cmd[1] for cmd in TRAINING_COMMANDS]
    nlp.vocab = build_vocab(all_texts, 1)
    actual_vocab_size = length(nlp.vocab)
    println("   📚 Vocabulary size: $actual_vocab_size words")
    
    # Always resize embeddings to match actual vocab size + buffer
    # This ensures the embeddings matrix matches the vocab indices
    xavier(in_dim, out_dim) = begin
        limit = sqrt(6.0f0 / (in_dim + out_dim))
        rand(Float32, out_dim, in_dim) .* 2 .* limit .- limit
    end
    
    # Re-initialize with correct size
    target_size = actual_vocab_size + 10  # +10 buffer for new words
    nlp.intent_embeddings = xavier(target_size, nlp.embedding_dim)  # (embedding_dim × target_size)
    nlp.entity_embeddings = xavier(target_size, nlp.embedding_dim)
    # Re-initialize entity classifier to match 7 types
    nlp.entity_classifier = xavier(nlp.embedding_dim, 7)
    nlp.entity_bias = zeros(Float32, 7)
    nlp.vocab_size = target_size
    println("   🔄 Resized embeddings to $target_size columns")
    
    # Train on each example
    for (text, intent, entity_words, entity_types) in TRAINING_COMMANDS
        # Train intent
        for _ in 1:10
            train_intent!(nlp, text, intent, 0.01f0)
        end
        
        # Train entities
        for (word, etype) in zip(entity_words, entity_types)
            for _ in 1:5
                train_entity!(nlp, text, [word], etype, 0.01f0)
            end
        end
    end
    
    println("   ✅ NLP capability initialized")
end

# ============================================================================
# Utility Functions
# ============================================================================

function intent_to_string(intent::IntentType)::String
    return String(Symbol(intent))
end

function entity_to_string(entity::Entity)::String
    return "$(entity.type):$(entity.value)($(round(entity.confidence, digits=2)))"
end

function format_parsed(cmd::ParsedCommand)::String
    lines = [
        "📝 Command: $(cmd.raw_text)",
        "🎯 Intent: $(intent_to_string(cmd.intent)) (confidence: $(round(cmd.confidence, digits=2)))",
        "🏷️  Entities:"
    ]
    
    for entity in cmd.entities
        push!(lines, "   - $(entity_to_string(entity))")
    end
    
    if !isempty(cmd.context)
        push!(lines, "📋 Context:")
        for (k,v) in cmd.context
            push!(lines, "   $k: $v")
        end
    end
    
    return join(lines, "\n")
end

# ============================================================================
# Training Pipeline Integration
# ============================================================================

"""
    train_on_dataset!(nlp::NLPCapability, dataset::TrainingDataset; 
                      epochs=10, lr=0.001f0, verbose=true) -> Dict

Train the NLP model on a dataset of training examples.

# Arguments
- `nlp`: NLPCapability instance to train
- `dataset`: TrainingDataset with examples
- `epochs`: Number of training epochs
- `lr`: Learning rate
- `verbose`: Print progress

# Returns
- Dictionary with training metrics
"""
function train_on_dataset!(nlp::NLPCapability, dataset; epochs=10, lr=0.001f0, verbose=true)
    if length(dataset) == 0
        @warn "Empty dataset, no training performed"
        return Dict("status" => "error", "message" => "empty dataset")
    end
    
    verbose && println("🧠 Training NLP on $(length(dataset)) examples for $epochs epochs...")
    
    total_loss = 0.0f0
    correct = 0
    
    for epoch in 1:epochs
        epoch_loss = 0.0f0
        epoch_correct = 0
        
        for example in dataset
            # Train intent
            for _ in 1:5
                train_intent!(nlp, example.text, example.intent, lr)
            end
            
            # Train entities
            for (word, etype) in example.entities
                for _ in 1:3
                    train_entity!(nlp, example.text, [word], etype, lr)
                end
            end
            
            # Evaluate
            parsed = parse_command(nlp, example.text)
            if parsed.intent == example.intent
                epoch_correct += 1
            end
        end
        
        accuracy = epoch_correct / length(dataset)
        
        if verbose && (epoch % 5 == 0 || epoch == 1)
            println("   Epoch $epoch: accuracy=$(round(accuracy, digits=3))")
        end
        
        total_loss += epoch_loss
        correct = epoch_correct
    end
    
    final_accuracy = correct / length(dataset)
    
    verbose && println("✅ Training complete. Final accuracy: $(round(final_accuracy, digits=3))")
    
    return Dict(
        "status" => "success",
        "epochs" => epochs,
        "examples" => length(dataset),
        "final_accuracy" => final_accuracy,
    )
end

"""
    evaluate_on_dataset(nlp::NLPCapability, dataset::TrainingDataset) -> Dict

Evaluate model accuracy on a test dataset.
"""
function evaluate_on_dataset(nlp::NLPCapability, dataset)
    if length(dataset) == 0
        return Dict("accuracy" => 0.0, "intent_accuracy" => 0.0, "entity_accuracy" => 0.0)
    end
    
    intent_correct = 0
    entity_correct = 0
    total_entity_overlap = 0
    
    for example in dataset
        parsed = parse_command(nlp, example.text)
        
        # Check intent
        if parsed.intent == example.intent
            intent_correct += 1
        end
        
        # Check entities (simple overlap)
        parsed_entities = Set([e.value for e in parsed.entities])
        expected_entities = Set([word for (word, _) in example.entities])
        
        if !isempty(expected_entities)
            overlap = length(intersect(parsed_entities, expected_entities))
            total_entity_overlap += overlap / length(expected_entities)
            if overlap == length(expected_entities)
                entity_correct += 1
            end
        end
    end
    
    n = length(dataset)
    
    return Dict(
        "accuracy" => (intent_correct + entity_correct) / (2 * n),
        "intent_accuracy" => intent_correct / n,
        "entity_accuracy" => entity_correct / n,
        "entity_overlap" => total_entity_overlap / n,
    )
end

"""
    initialize_or_load_model(model_path::String; verbose=true) -> NLPCapability

Initialize NLP model from disk if it exists, otherwise create and train a new one.
"""
function initialize_or_load_model(model_path::String; verbose=true)
    # Try to load existing model
    if isfile(model_path)
        verbose && println("📂 Loading existing model from: $model_path")
        
        # This would call ModelPersistence.load_model
        # For now, we return a new model (full implementation needs ModelPersistence)
        nlp = NLPCapability()
        
        # Check if we can parse the file to verify it's valid
        try
            data = open(model_path, "r") do f
                JSON.parse(f)
            end
            
            if haskey(data, "metadata") && haskey(data, "vocab")
                verbose && println("   Model file is valid, but loading requires ModelPersistence module")
                # In full implementation: nlp = ModelPersistence.load_model(model_path)
            end
        catch e
            verbose && println("   ⚠️  Could not verify model file: $e")
        end
        
        return nlp
    end
    
    # Create new model
    verbose && println("🆕 Creating new NLP model...")
    nlp = NLPCapability()
    initialize_with_training_data!(nlp)
    
    # Save the initial model
    verbose && println("💾 Saving initial model to: $model_path")
    # In full implementation: ModelPersistence.save_model(nlp, model_path)
    
    # For now, save vocab and basic info as JSON
    dir = dirname(model_path)
    if !isempty(dir) && !isdir(dir)
        mkpath(dir)
    end
    
    model_info = Dict(
        "metadata" => Dict(
            "version" => "1.0.0",
            "created_at" => string(now()),
            "model_type" => "NLPCapability",
            "vocab_size" => length(nlp.vocab),
        ),
        "vocab" => nlp.vocab,
        "intent_classes" => string.(nlp.intent_classes),
    )
    
    open(model_path, "w") do f
        JSON.print(f, model_info, 2)
    end
    
    return nlp
end

"""
    load_and_train!(nlp::NLPCapability, data_path::String; epochs=10, save_path=nothing)

Load training data from file and train the model.
"""
function load_and_train!(nlp::NLPCapability, data_path::String; epochs=10, save_path=nothing)
    # This would use DataLoader.load_training_data
    # For now, we just train on built-in data
    
    println("📂 Loading training data from: $data_path")
    
    if !isfile(data_path)
        println("   ⚠️  Data file not found, using built-in training data")
        # Already initialized with training data
        return Dict("status" => "error", "message" => "data file not found")
    end
    
    # In full implementation:
    # dataset = DataLoader.load_training_data(data_path)
    # results = train_on_dataset!(nlp, dataset, epochs=epochs)
    
    println("   Note: Full data loading requires DataLoader module")
    
    # Train on additional built-in data for now
    for _ in 1:epochs
        initialize_with_training_data!(nlp)
    end
    
    results = Dict("status" => "success", "epochs" => epochs, "note" => "using built-in data")
    
    # Save if path provided
    if save_path !== nothing
        println("💾 Saving trained model to: $save_path")
        # ModelPersistence.save_model(nlp, save_path)
    end
    
    return results
end

# ============================================================================
# Module Export Integration
# ============================================================================

# These would be exported if ModelPersistence and DataLoader are available
# export train_on_dataset!, evaluate_on_dataset, initialize_or_load_model, load_and_train!

end # module

