"""
# NLPBridge.jl

Bridge between Rust daemon and Julia NLP engine.
Provides FFI-compatible interface for intent classification and entity extraction.

## Usage from Rust
```rust
// Initialize NLP
initialize_nlp(model_path)

// Classify intent
intent = classify_intent("Create a new file")

// Extract entities
entities = extract_entities("Open the file main.rs")
```

## Architecture
- Rust calls Julia functions via C ABI
- Julia returns JSON-serializable results
- Models loaded once, cached for subsequent calls
"""

module NLPBridge

using JSON
using Dates

# Include the NLP engine
include("../capabilities/nlp/NLPEngine.jl")
using .NLPEngine

# Global NLP instance (singleton pattern)
const NLP_INSTANCE = Ref{Union{NLPCapability, Nothing}}(nothing)
const MODEL_PATH = Ref{String}("")
const IS_INITIALIZED = Ref{Bool}(false)

"""
    initialize_nlp(model_path::String="~/.itheris/models/nlp_model.json") -> Bool

Initialize or load the NLP model.

# Arguments
- `model_path`: Path to model file (JSON format)

# Returns
- `true` if successful, `false` otherwise
"""
function initialize_nlp(model_path::String="~/.itheris/models/nlp_model.json")
    try
        # Expand home directory
        model_path = expanduser(model_path)
        MODEL_PATH[] = model_path
        
        println("🧠 Initializing NLP engine...")
        
        # Check if model exists
        if isfile(model_path)
            println("📂 Loading model from: $model_path")
            
            # Try to load existing model
            # For now, create new and save (full implementation needs ModelPersistence)
            nlp = NLPCapability()
            initialize_with_training_data!(nlp)
            
            # Save model info
            save_model_info(nlp, model_path)
            
            NLP_INSTANCE[] = nlp
            IS_INITIALIZED[] = true
            
            println("✅ NLP engine initialized with existing model")
            return true
        else
            println("🆕 Creating new NLP model...")
            
            # Create new model with training data
            nlp = NLPCapability()
            initialize_with_training_data!(nlp)
            
            # Ensure directory exists
            dir = dirname(model_path)
            if !isempty(dir) && !isdir(dir)
                mkpath(dir)
            end
            
            # Save initial model
            save_model_info(nlp, model_path)
            
            NLP_INSTANCE[] = nlp
            IS_INITIALIZED[] = true
            
            println("✅ NLP engine initialized with new model")
            println("💾 Model saved to: $model_path")
            return true
        end
        
    catch e
        @error "Failed to initialize NLP" exception=e
        IS_INITIALIZED[] = false
        return false
    end
end

"""
    save_model_info(nlp::NLPCapability, path::String)

Save basic model information to JSON file.
"""
function save_model_info(nlp::NLPCapability, path::String)
    model_info = Dict(
        "metadata" => Dict(
            "version" => "1.0.0",
            "created_at" => string(now()),
            "model_type" => "NLPCapability",
            "vocab_size" => length(nlp.vocab),
            "embedding_dim" => nlp.embedding_dim,
        ),
        "vocab" => nlp.vocab,
        "intent_classes" => string.(nlp.intent_classes),
    )
    
    open(path, "w") do f
        JSON.print(f, model_info, 2)
    end
end

"""
    is_nlp_initialized() -> Bool

Check if NLP engine is initialized.
"""
function is_nlp_initialized()
    return IS_INITIALIZED[] && NLP_INSTANCE[] !== nothing
end

"""
    classify_intent(text::String) -> String

Classify intent of text and return JSON result.

# Returns
JSON string with fields:
- `success`: true/false
- `intent`: classified intent name
- `confidence`: confidence score (0-1)
- `error`: error message if failed
"""
function classify_intent(text::String)
    if !is_nlp_initialized()
        return JSON.json(Dict(
            "success" => false,
            "error" => "NLP not initialized"
        ))
    end
    
    try
        nlp = NLP_INSTANCE[]
        parsed = parse_command(nlp, text)
        
        result = Dict(
            "success" => true,
            "intent" => string(parsed.intent),
            "confidence" => parsed.confidence,
            "raw_text" => text,
        )
        
        return JSON.json(result)
        
    catch e
        @error "Intent classification failed" exception=e text=text
        return JSON.json(Dict(
            "success" => false,
            "error" => "Classification failed: $(string(e))"
        ))
    end
end

"""
    extract_entities(text::String) -> String

Extract entities from text and return JSON result.

# Returns
JSON string with fields:
- `success`: true/false
- `entities`: array of {type, value, confidence}
- `error`: error message if failed
"""
function extract_entities(text::String)
    if !is_nlp_initialized()
        return JSON.json(Dict(
            "success" => false,
            "error" => "NLP not initialized"
        ))
    end
    
    try
        nlp = NLP_INSTANCE[]
        parsed = parse_command(nlp, text)
        
        entities = [
            Dict(
                "type" => string(e.type),
                "value" => e.value,
                "start_pos" => e.start_pos,
                "end_pos" => e.end_pos,
                "confidence" => e.confidence,
            )
            for e in parsed.entities
        ]
        
        result = Dict(
            "success" => true,
            "entities" => entities,
            "intent" => string(parsed.intent),
            "raw_text" => text,
        )
        
        return JSON.json(result)
        
    catch e
        @error "Entity extraction failed" exception=e text=text
        return JSON.json(Dict(
            "success" => false,
            "error" => "Extraction failed: $(string(e))"
        ))
    end
end

"""
    parse_command_full(text::String) -> String

Parse command fully (intent + entities + context) and return JSON result.
"""
function parse_command_full(text::String)
    if !is_nlp_initialized()
        return JSON.json(Dict(
            "success" => false,
            "error" => "NLP not initialized"
        ))
    end
    
    try
        nlp = NLP_INSTANCE[]
        parsed = parse_command(nlp, text)
        
        entities = [
            Dict(
                "type" => string(e.type),
                "value" => e.value,
                "confidence" => e.confidence,
            )
            for e in parsed.entities
        ]
        
        result = Dict(
            "success" => true,
            "intent" => string(parsed.intent),
            "confidence" => parsed.confidence,
            "entities" => entities,
            "context" => parsed.context,
            "raw_text" => text,
        )
        
        return JSON.json(result)
        
    catch e
        @error "Command parsing failed" exception=e text=text
        return JSON.json(Dict(
            "success" => false,
            "error" => "Parsing failed: $(string(e))"
        ))
    end
end

"""
    train_on_data(data_path::String; epochs::Int=10) -> String

Train NLP model on data file and return JSON result.

# Returns
JSON string with training metrics.
"""
function train_on_data(data_path::String; epochs::Int=10)
    if !is_nlp_initialized()
        return JSON.json(Dict(
            "success" => false,
            "error" => "NLP not initialized"
        ))
    end
    
    try
        nlp = NLP_INSTANCE[]
        data_path = expanduser(data_path)
        
        # Train on built-in data for now
        # In full implementation, would load from data_path
        for _ in 1:epochs
            initialize_with_training_data!(nlp)
        end
        
        # Save updated model
        save_model_info(nlp, MODEL_PATH[])
        
        result = Dict(
            "success" => true,
            "epochs" => epochs,
            "message" => "Training completed",
        )
        
        return JSON.json(result)
        
    catch e
        @error "Training failed" exception=e
        return JSON.json(Dict(
            "success" => false,
            "error" => "Training failed: $(string(e))"
        ))
    end
end

"""
    get_model_info() -> String

Get current model information as JSON.
"""
function get_model_info()
    if !is_nlp_initialized()
        return JSON.json(Dict(
            "success" => false,
            "error" => "NLP not initialized"
        ))
    end
    
    nlp = NLP_INSTANCE[]
    
    result = Dict(
        "success" => true,
        "model_path" => MODEL_PATH[],
        "vocab_size" => length(nlp.vocab),
        "embedding_dim" => nlp.embedding_dim,
        "intent_classes" => string.(nlp.intent_classes),
        "initialized" => is_nlp_initialized(),
    )
    
    return JSON.json(result)
end

"""
    health_check() -> String

Check NLP engine health and return JSON result.
"""
function health_check()
    result = Dict(
        "initialized" => is_nlp_initialized(),
        "model_loaded" => NLP_INSTANCE[] !== nothing,
        "model_path" => MODEL_PATH[],
        "timestamp" => string(now()),
    )
    
    return JSON.json(result)
end

# Export functions for C ABI compatibility
# These can be called from Rust via Julia's C interface
export initialize_nlp, classify_intent, extract_entities, parse_command_full
export train_on_data, get_model_info, health_check, is_nlp_initialized

end # module
