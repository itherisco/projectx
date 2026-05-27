#!/usr/bin/env julia

using Random

println("="^60)
println("Creating SuperNano Training Corpus (Simplified)")
println("="^60)

# Direct file collection without glob patterns
function collect_files(base_path::String)
    files = String[]
    
    # Walk through key directories
    for dir in ["docs", "plans", "adaptive-kernel", "itheris-daemon", "gui", "legos", "src"]
        path = joinpath(base_path, dir)
        if isdir(path)
            for (root, _, fnames) in walkdir(path)
                for fname in fnames
                    fpath = joinpath(root, fname)
                    if endswith(fpath, ".md") || endswith(fpath, ".jl") || 
                       endswith(fpath, ".rs") || endswith(fpath, ".py") ||
                       endswith(fpath, ".toml") || endswith(fpath, ".txt")
                        push!(files, fpath)
                    end
                end
            end
        end
    end
    
    # Add root-level files
    for fname in readdir(base_path)
        fpath = joinpath(base_path, fname)
        if isfile(fpath) && (endswith(fname, ".md") || endswith(fname, ".toml"))
            push!(files, fpath)
        end
    end
    
    return unique(files)
end

function create_corpus(base_path::String, output_dir::String)
    mkpath(output_dir)
    
    files = collect_files(base_path)
    println("Found $(length(files)) source files")
    
    all_texts = String[]
    
    for file in files
        try
            content = read(file, String)
            # Skip binary files or files that are too large
            if length(content) > 100_000
                println("  Skipping large file: $file ($(length(content)) chars)")
                continue
            end
            
            header = """
[SOURCE: $file]
[CATEGORY: $(get_category(file))]

"""
            push!(all_texts, header * content)
            println("  Added: $file")
        catch e
            println("  Warning: Could not read $file: $e")
        end
    end
    
    # Shuffle and split
    shuffle!(all_texts)
    
    n = length(all_texts)
    n_train = max(1, Int(floor(n * 0.9)))
    n_eval = n - n_train
    
    train_texts = all_texts[1:n_train]
    eval_texts = n_eval > 0 ? all_texts[n_train+1:end] : String[]
    
    # Save
    train_file = joinpath(output_dir, "train.txt")
    eval_file = joinpath(output_dir, "eval.txt")
    
    separator = "\n\n===DOCUMENT_BOUNDARY===\n\n"
    
    write(train_file, join(train_texts, separator))
    if n_eval > 0
        write(eval_file, join(eval_texts, separator))
    else
        # If no eval data, use first train doc as eval
        write(eval_file, isempty(train_texts) ? "" : first(train_texts))
    end
    
    println("\nCorpus created:")
    println("  Total documents: $n")
    println("  Training: $n_train")
    println("  Evaluation: $(max(n_eval, n_eval > 0 ? n_eval : 1))")
    println("  Train file: $train_file ($(round(stat(train_file).size / 1024, digits=1)) KB)")
    println("  Eval file: $eval_file ($(round(stat(eval_file).size / 1024, digits=1)) KB)")
    
    return train_file, eval_file
end

function get_category(file::String)
    if endswith(file, ".md")
        return "documentation"
    elseif endswith(file, ".jl")
        return "julia_code"
    elseif endswith(file, ".rs")
        return "rust_code"
    elseif endswith(file, ".py")
        return "python_code"
    elseif endswith(file, ".toml")
        return "configuration"
    else
        return "text"
    end
end

# Run
create_corpus("$(homedir())/projectx", "training_data")

println("\n" * "="^60)
println("Corpus creation complete!")
println("="^60)
