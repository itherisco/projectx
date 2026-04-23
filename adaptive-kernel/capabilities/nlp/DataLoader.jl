"""
# DataLoader.jl

Load training data from external files for NLP training.
Supports multiple formats and data augmentation.

## Supported Formats
- JSON: Array of training examples
- CSV: Text,Intent,Entities format
- TOML: Structured training data

## Usage
```julia
using .DataLoader

# Load from JSON file
data = load_training_data("~/.itheris/training_data/commands.json")

# Train NLP with loaded data
train_on_dataset!(nlp, data)
```
"""

module DataLoader

using JSON
using Dates

# Entity type mapping from string to symbol
const ENTITY_TYPE_MAP = Dict(
    "person" => :person,
    "organization" => :organization,
    "location" => :location,
    "time" => :time,
    "number" => :number,
    "command" => :command,
    "filename" => :filename,
    "datetime" => :datetime,
    "url" => :url,
    "email" => :email,
)

# Intent type mapping from string to symbol
const INTENT_TYPE_MAP = Dict(
    "create" => :create,
    "delete" => :delete,
    "modify" => :modify,
    "query" => :query,
    "execute" => :execute,
    "learn" => :learn,
    "coordinate" => :coordinate,
    "none" => :none,
)

"""
    TrainingExample

Single training example for NLP.
"""
struct TrainingExample
    text::String
    intent::Symbol
    entities::Vector{Tuple{String, Symbol}}  # [(word, type), ...]
    metadata::Dict{String, Any}
end

function TrainingExample(text::String, intent::Symbol, entities::Vector{Tuple{String, Symbol}})
    TrainingExample(text, intent, entities, Dict())
end

"""
    TrainingDataset

Collection of training examples with metadata.
"""
struct TrainingDataset
    examples::Vector{TrainingExample}
    name::String
    created_at::DateTime
    source::String
    version::String
end

function TrainingDataset(examples::Vector{TrainingExample}; name="dataset", source="unknown")
    TrainingDataset(examples, name, now(), source, "1.0")
end

"""
    load_training_data(path::String) -> TrainingDataset

Load training data from a file.
Auto-detects format based on file extension.

# Supported Formats
- `.json`: JSON array of examples
- `.csv`: CSV with headers: text,intent,entities
- `.toml`: TOML table with examples array
"""
function load_training_data(path::String)
    if !isfile(path)
        error("Training data file not found: $path")
    end
    
    ext = lowercase(splitext(path)[2])
    
    if ext == ".json"
        return load_json_data(path)
    elseif ext == ".csv"
        return load_csv_data(path)
    elseif ext == ".toml"
        return load_toml_data(path)
    else
        error("Unsupported file format: $ext")
    end
end

"""
    load_json_data(path::String) -> TrainingDataset

Load training data from JSON format.

Expected format:
```json
[
  {
    "text": "Create a new file",
    "intent": "create",
    "entities": [
      {"word": "file", "type": "command"}
    ]
  }
]
```
"""
function load_json_data(path::String)
    data = open(path, "r") do f
        JSON.parse(f)
    end
    
    examples = TrainingExample[]
    
    for item in data
        text = get(item, "text", "")
        intent_str = get(item, "intent", "none")
        intent = get(INTENT_TYPE_MAP, intent_str, Symbol(intent_str))
        
        # Parse entities
        entities = Tuple{String, Symbol}[]
        entity_list = get(item, "entities", [])
        for ent in entity_list
            word = get(ent, "word", "")
            type_str = get(ent, "type", "")
            etype = get(ENTITY_TYPE_MAP, type_str, Symbol(type_str))
            push!(entities, (word, etype))
        end
        
        metadata = Dict{String, Any}(
            "source" => path,
        )
        
        push!(examples, TrainingExample(text, intent, entities, metadata))
    end
    
    println("📂 Loaded $(length(examples)) examples from JSON: $path")
    
    return TrainingDataset(examples, name=basename(path), source=path)
end

"""
    load_csv_data(path::String) -> TrainingDataset

Load training data from CSV format.

Expected format:
```csv
text,intent,entities
"Create a new file",create,"file:command"
"Delete the document",delete,"document:command"
```
"""
function load_csv_data(path::String)
    lines = open(path, "r") do f
        readlines(f)
    end
    
    # Skip header
    isempty(lines) && return TrainingDataset(TrainingExample[])
    
    examples = TrainingExample[]
    
    for i in 2:length(lines)  # Skip header
        line = lines[i]
        isempty(strip(line)) && continue
        
        # Simple CSV parsing (no quoted commas)
        parts = split(line, ",")
        length(parts) < 2 && continue
        
        text = strip(parts[1], ['"', ' '])
        intent_str = strip(parts[2])
        intent = get(INTENT_TYPE_MAP, intent_str, Symbol(intent_str))
        
        # Parse entities (format: "word1:type1;word2:type2")
        entities = Tuple{String, Symbol}[]
        if length(parts) >= 3
            entity_str = strip(parts[3])
            if !isempty(entity_str)
                for ent_pair in split(entity_str, ";")
                    ent_parts = split(ent_pair, ":")
                    if length(ent_parts) == 2
                        word = strip(ent_parts[1])
                        type_str = strip(ent_parts[2])
                        etype = get(ENTITY_TYPE_MAP, type_str, Symbol(type_str))
                        push!(entities, (word, etype))
                    end
                end
            end
        end
        
        push!(examples, TrainingExample(text, intent, entities))
    end
    
    println("📂 Loaded $(length(examples)) examples from CSV: $path")
    
    return TrainingDataset(examples, name=basename(path), source=path)
end

"""
    load_toml_data(path::String) -> TrainingDataset

Load training data from TOML format.

Expected format:
```toml
name = "my_dataset"
version = "1.0"

[[examples]]
text = "Create a new file"
intent = "create"
entities = [
    {word = "file", type = "command"}
]
```
"""
function load_toml_data(path::String)
    # TOML parsing would require TOML.jl
    # For now, error with helpful message
    error("TOML format requires TOML.jl package. Use JSON or CSV instead.")
end

"""
    save_training_data(dataset::TrainingDataset, path::String; format=:json)

Save training dataset to file.
"""
function save_training_data(dataset::TrainingDataset, path::String; format=:json)
    dir = dirname(path)
    if !isempty(dir) && !isdir(dir)
        mkpath(dir)
    end
    
    if format == :json
        data = Dict[]
        
        for ex in dataset.examples
            item = Dict(
                "text" => ex.text,
                "intent" => string(ex.intent),
                "entities" => [
                    Dict("word" => word, "type" => string(etype))
                    for (word, etype) in ex.entities
                ]
            )
            push!(data, item)
        end
        
        open(path, "w") do f
            JSON.print(f, data, 2)
        end
        
        println("💾 Saved $(length(dataset.examples)) examples to: $path")
    else
        error("Unsupported save format: $format")
    end
end

"""
    merge_datasets(datasets::Vector{TrainingDataset}) -> TrainingDataset

Merge multiple datasets into one.
"""
function merge_datasets(datasets::Vector{TrainingDataset})
    all_examples = TrainingExample[]
    
    for ds in datasets
        append!(all_examples, ds.examples)
    end
    
    return TrainingDataset(
        all_examples,
        name="merged",
        source="multiple"
    )
end

"""
    split_dataset(dataset::TrainingDataset; train_ratio=0.8, val_ratio=0.1) -> Tuple

Split dataset into train/validation/test sets.

Returns: (train_set, val_set, test_set)
"""
function split_dataset(dataset::TrainingDataset; train_ratio=0.8, val_ratio=0.1)
    n = length(dataset.examples)
    n_train = floor(Int, n * train_ratio)
    n_val = floor(Int, n * val_ratio)
    
    # Shuffle indices
    indices = shuffle(1:n)
    
    train_indices = indices[1:n_train]
    val_indices = indices[n_train+1:n_train+n_val]
    test_indices = indices[n_train+n_val+1:end]
    
    train_set = TrainingDataset(
        dataset.examples[train_indices],
        name="$(dataset.name)_train",
        source=dataset.source
    )
    
    val_set = TrainingDataset(
        dataset.examples[val_indices],
        name="$(dataset.name)_val",
        source=dataset.source
    )
    
    test_set = TrainingDataset(
        dataset.examples[test_indices],
        name="$(dataset.name)_test",
        source=dataset.source
    )
    
    return (train_set, val_set, test_set)
end

"""
    augment_data(dataset::TrainingDataset; variations_per_example=3) -> TrainingDataset

Augment dataset by creating variations of examples.
Currently supports simple synonym replacement and word order variations.
"""
function augment_data(dataset::TrainingDataset; variations_per_example=3)
    augmented = TrainingExample[]
    
    # Simple variations
    prefix_variations = [
        "",
        "Please ",
        "Can you ",
        "I want to ",
    ]
    
    suffix_variations = [
        "",
        " now",
        " immediately",
        " please",
    ]
    
    for ex in dataset.examples
        # Always include original
        push!(augmented, ex)
        
        # Add variations
        for i in 1:variations_per_example
            prefix = prefix_variations[mod1(i, length(prefix_variations))]
            suffix = suffix_variations[mod1(i, length(suffix_variations))]
            
            new_text = prefix * ex.text * suffix
            
            push!(augmented, TrainingExample(
                new_text,
                ex.intent,
                ex.entities,
                merge(ex.metadata, Dict("augmented" => true, "original" => ex.text))
            ))
        end
    end
    
    return TrainingDataset(
        augmented,
        name="$(dataset.name)_augmented",
        source=dataset.source
    )
end

"""
    load_directory(directory::String) -> TrainingDataset

Load all training data files from a directory.
"""
function load_directory(directory::String)
    if !isdir(directory)
        println("⚠️  Training data directory not found: $directory")
        return TrainingDataset(TrainingExample[])
    end
    
    datasets = TrainingDataset[]
    
    for file in readdir(directory)
        path = joinpath(directory, file)
        
        if isfile(path)
            ext = lowercase(splitext(file)[2])
            
            if ext in [".json", ".csv"]
                try
                    ds = load_training_data(path)
                    push!(datasets, ds)
                catch e
                    @warn "Failed to load $file" exception=e
                end
            end
        end
    end
    
    if isempty(datasets)
        return TrainingDataset(TrainingExample[])
    end
    
    return merge_datasets(datasets)
end

# Make TrainingDataset behave like a vector
Base.length(ds::TrainingDataset) = length(ds.examples)
Base.getindex(ds::TrainingDataset, i::Int) = ds.examples[i]
Base.iterate(ds::TrainingDataset) = iterate(ds.examples)
Base.iterate(ds::TrainingDataset, state) = iterate(ds.examples, state)

end # module
