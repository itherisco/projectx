#!/usr/bin/env julia
"""
Train NLP Model Script

Train or retrain the Itheris NLP model on custom data.
Supports loading from JSON/CSV files and saving trained models.

Usage:
    julia train_nlp.jl                    # Train on built-in data
    julia train_nlp.jl --data custom.json # Train on custom data
    julia train_nlp.jl --save model.json  # Save to specific path
"""

using Pkg
Pkg.activate(joinpath(@__DIR__, "adaptive-kernel"))

# Add required packages if not present
for pkg in ["JSON", "Dates"]
    try
        @eval using $(Symbol(pkg))
    catch
        println("Installing $pkg...")
        Pkg.add(pkg)
    end
end

using JSON
using Dates

# Include NLP modules
include(joinpath(@__DIR__, "adaptive-kernel", "capabilities", "nlp", "NLPEngine.jl"))

# Check for optional modules
const HAS_DATA_LOADER = isfile(joinpath(@__DIR__, "adaptive-kernel", "capabilities", "nlp", "DataLoader.jl"))
const HAS_MODEL_PERSISTENCE = isfile(joinpath(@__DIR__, "adaptive-kernel", "capabilities", "nlp", "ModelPersistence.jl"))

if HAS_DATA_LOADER
    include(joinpath(@__DIR__, "adaptive-kernel", "capabilities", "nlp", "DataLoader.jl"))
    println("✅ DataLoader module available")
end

if HAS_MODEL_PERSISTENCE
    include(joinpath(@__DIR__, "adaptive-kernel", "capabilities", "nlp", "ModelPersistence.jl"))
    println("✅ ModelPersistence module available")
end

using .NLPEngine

# Default paths
const DEFAULT_MODEL_DIR = joinpath(homedir(), ".itheris", "models")
const DEFAULT_MODEL_PATH = joinpath(DEFAULT_MODEL_DIR, "nlp_model.json")
const DEFAULT_DATA_DIR = joinpath(homedir(), ".itheris", "training_data")

"""
    parse_args() -> Dict

Parse command line arguments.
"""
function parse_args()
    args = Dict{String, Any}(
        "data" => nothing,
        "save" => DEFAULT_MODEL_PATH,
        "epochs" => 20,
        "eval" => false,
        "verbose" => true,
    )
    
    i = 1
    while i <= length(ARGS)
        arg = ARGS[i]
        
        if arg == "--data" && i < length(ARGS)
            args["data"] = ARGS[i+1]
            i += 2
        elseif arg == "--save" && i < length(ARGS)
            args["save"] = ARGS[i+1]
            i += 2
        elseif arg == "--epochs" && i < length(ARGS)
            args["epochs"] = parse(Int, ARGS[i+1])
            i += 2
        elseif arg == "--eval"
            args["eval"] = true
            i += 1
        elseif arg == "--quiet"
            args["verbose"] = false
            i += 1
        elseif arg == "--help" || arg == "-h"
            print_help()
            exit(0)
        else
            println("Unknown argument: $arg")
            print_help()
            exit(1)
        end
    end
    
    return args
end

function print_help()
    println("""
Train Itheris NLP Model

Usage: julia train_nlp.jl [OPTIONS]

Options:
    --data PATH       Path to training data file (JSON or CSV)
    --save PATH       Path to save trained model (default: ~/.itheris/models/nlp_model.json)
    --epochs N        Number of training epochs (default: 20)
    --eval            Evaluate model after training
    --quiet           Suppress verbose output
    --help, -h        Show this help message

Examples:
    # Train on built-in data
    julia train_nlp.jl

    # Train on custom data
    julia train_nlp.jl --data my_commands.json

    # Train with more epochs and evaluate
    julia train_nlp.jl --epochs 50 --eval

Data Format (JSON):
    [
      {
        "text": "Create a new file",
        "intent": "create",
        "entities": [
          {"word": "file", "type": "command"}
        ]
      }
    ]
""")
end

"""
    load_or_create_model(path::String; verbose=true) -> NLPCapability

Load existing model or create new one.
"""
function load_or_create_model(path::String; verbose=true)
    # Ensure directory exists
    dir = dirname(path)
    if !isdir(dir)
        mkpath(dir)
        verbose && println("📁 Created directory: $dir")
    end
    
    if isfile(path)
        verbose && println("📂 Loading existing model from: $path")
        
        # Try to load
        if HAS_MODEL_PERSISTENCE
            try
                nlp = ModelPersistence.load_model(path)
                if nlp !== nothing
                    verbose && println("✅ Model loaded successfully")
                    return nlp
                end
            catch e
                verbose && println("   ⚠️  Could not load model: $e")
            end
        end
        
        # Fall back to creating new
        verbose && println("   Creating new model...")
    else
        verbose && println("🆕 Creating new NLP model...")
    end
    
    # Create new model
    nlp = NLPCapability()
    initialize_with_training_data!(nlp)
    
    verbose && println("✅ Model created with $(length(nlp.vocab)) vocabulary words")
    
    return nlp
end

"""
    save_model(nlp::NLPCapability, path::String; verbose=true)

Save model to disk.
"""
function save_model(nlp, path::String; verbose=true)
    verbose && println("💾 Saving model to: $path")
    
    if HAS_MODEL_PERSISTENCE
        success = ModelPersistence.save_model(nlp, path)
        if success
            verbose && println("✅ Model saved successfully")
        else
            println("❌ Failed to save model")
        end
    else
        # Basic JSON save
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
        
        open(path, "w") do f
            JSON.print(f, model_info, 2)
        end
        
        verbose && println("✅ Model info saved (full weights require ModelPersistence)")
    end
end

"""
    load_training_data(path::String)

Load training data from file.
"""
function load_training_data(path::String)
    if !isfile(path)
        error("Training data file not found: $path")
    end
    
    if HAS_DATA_LOADER
        return DataLoader.load_training_data(path)
    else
        # Basic JSON loading
        data = open(path, "r") do f
            JSON.parse(f)
        end
        
        println("📂 Loaded $(length(data)) examples from: $path")
        return data
    end
end

"""
    train_on_data!(nlp::NLPCapability, data; epochs=20, verbose=true)

Train model on data.
"""
function train_on_data!(nlp, data; epochs=20, verbose=true)
    verbose && println("🧠 Training on $(length(data)) examples for $epochs epochs...")
    
    # Training loop
    for epoch in 1:epochs
        correct = 0
        
        for item in data
            text = get(item, "text", "")
            intent_str = get(item, "intent", "none")
            intent = get(NLPEngine.INTENT_TYPE_MAP, intent_str, NLPEngine.INTENT_UNKNOWN)
            
            # Train intent
            for _ in 1:5
                train_intent!(nlp, text, intent, 0.001f0)
            end
            
            # Train entities
            entities = get(item, "entities", [])
            for ent in entities
                word = get(ent, "word", "")
                type_str = get(ent, "type", "")
                etype = Symbol(type_str)
                for _ in 1:3
                    train_entity!(nlp, text, [word], etype, 0.001f0)
                end
            end
            
            # Evaluate
            parsed = parse_command(nlp, text)
            if parsed.intent == intent
                correct += 1
            end
        end
        
        accuracy = correct / length(data)
        
        if verbose && (epoch % 5 == 0 || epoch == 1 || epoch == epochs)
            println("   Epoch $epoch: accuracy=$(round(accuracy, digits=3))")
        end
    end
    
    verbose && println("✅ Training complete")
end

"""
    evaluate_model(nlp::NLPCapability, data) -> Dict

Evaluate model accuracy.
"""
function evaluate_model(nlp, data)
    correct = 0
    
    for item in data
        text = get(item, "text", "")
        intent_str = get(item, "intent", "none")
        expected_intent = get(NLPEngine.INTENT_TYPE_MAP, intent_str, NLPEngine.INTENT_UNKNOWN)
        
        parsed = parse_command(nlp, text)
        if parsed.intent == expected_intent
            correct += 1
        end
    end
    
    accuracy = correct / length(data)
    
    return Dict(
        "accuracy" => accuracy,
        "correct" => correct,
        "total" => length(data),
    )
end

"""
    test_parsing(nlp::NLPCapability)

Test model with example commands.
"""
function test_parsing(nlp::NLPCapability)
    println("\n🧪 Testing model with example commands:")
    
    test_commands = [
        "Create a new file called test.jl",
        "Open the document at /home/user",
        "Search for julia tutorials",
        "Delete the old backups",
        "Run the test suite",
    ]
    
    for cmd in test_commands
        parsed = parse_command(nlp, cmd)
        println("\n   Command: $cmd")
        println("   Intent: $(parsed.intent) (confidence: $(round(parsed.confidence, digits=2)))")
        if !isempty(parsed.entities)
            println("   Entities: ", join(["$(e.type):$(e.value)" for e in parsed.entities], ", "))
        end
    end
end

"""
    main()

Main training routine.
"""
function main()
    args = parse_args()
    
    verbose = args["verbose"]
    
    verbose && println("="^60)
    verbose && println("ITHERIS NLP Training")
    verbose && println("="^60)
    
    # Load or create model
    model = load_or_create_model(args["save"]; verbose=verbose)
    
    # Load training data if provided
    training_data = nothing
    if args["data"] !== nothing
        try
            training_data = load_training_data(args["data"])
        catch e
            println("❌ Error loading training data: $e")
            exit(1)
        end
    else
        verbose && println("📚 Using built-in training data")
        # Use built-in data (already initialized)
        training_data = []
        for (text, intent, entity_words, entity_types) in NLPEngine.TRAINING_COMMANDS
            item = Dict(
                "text" => text,
                "intent" => string(intent),
                "entities" => [
                    Dict("word" => word, "type" => string(etype))
                    for (word, etype) in zip(entity_words, entity_types)
                ]
            )
            push!(training_data, item)
        end
    end
    
    # Train
    if !isempty(training_data)
        train_on_data!(model, training_data, epochs=args["epochs"], verbose=verbose)
    end
    
    # Evaluate if requested
    if args["eval"] && !isempty(training_data)
        println("\n📊 Evaluating model...")
        results = evaluate_model(model, training_data)
        println("   Accuracy: $(round(results["accuracy"]*100, digits=1))%")
        println("   Correct: $(results["correct"])/$(results["total"])")
    end
    
    # Test parsing
    if verbose
        test_parsing(model)
    end
    
    # Save model
    save_model(model, args["save"]; verbose=verbose)
    
    verbose && println("\n" * "="^60)
    verbose && println("Training complete! Model saved to: $(args["save"])")
    verbose && println("="^60)
end

# Run main function
main()
