#!/usr/bin/env julia
"""
Simple SuperNano Training - Corpus Preparation
Works around Julia 1.12 parsing issues
"""

using Random

function main()
    println("="^60)
    println("  SuperNano Training - Corpus Preparation")
    println("="^60)
    println()
    
    # Detect hardware
    println("[1/3] Detecting hardware...")
    cpu_cores = Sys.CPU_THREADS
    println("  CPU cores: $cpu_cores")
    
    # Simple memory detection
    mem_gb = 8.0
    try
        if isfile("/proc/meminfo")
            lines = readlines("/proc/meminfo")
            for line in lines
                if startswith(line, "MemTotal:")
                    parts = split(line)
                    if length(parts) >= 2
                        mem_kb = parse(Int, parts[2])
                        mem_gb = mem_kb / 1e6
                        break
                    end
                end
            end
        end
    catch
    end
    
    println("  Memory: $(round(mem_gb, digits=1)) GB")
    println()
    
    # Prepare corpus
    println("[2/3] Preparing training corpus...")
    
    base_path = "$(homedir())/projectx"
    output_dir = joinpath(@__DIR__, "training_data")
    mkpath(output_dir)
    
    # Find all source files
    sources = String[]
    
    # Key documentation files
    doc_files = [
        "README.md",
        "IMPLEMENTATION_PROMPT_AND_PLAN.md",
        "Itheris System Blueprint.md",
        "PROJECT_DOCUMENTATION.md",
        "implementation_plan.md",
        "test plan.md",
        "finl plan.md",
        "finle phase.md",
    ]
    
    for file in doc_files
        path = joinpath(base_path, file)
        if isfile(path)
            push!(sources, path)
        end
    end
    
    # Find all .md, .jl, .rs, .py files
    for (root, dirs, files) in walkdir(base_path)
        # Skip certain directories
        if occursin(".git", root) || occursin("target", root) || occursin("__pycache__", root)
            continue
        end
        
        for file in files
            if endswith(file, ".md") || endswith(file, ".jl") || 
               endswith(file, ".rs") || endswith(file, ".py") ||
               endswith(file, ".txt") || endswith(file, ".toml")
                push!(sources, joinpath(root, file))
            end
        end
    end
    
    println("  Found $(length(sources)) source files")
    println()
    
    # Process files
    println("[3/3] Processing files...")
    documents = String[]
    total_chars = 0
    
    for (i, path) in enumerate(sources)
        try
            content = read(path, String)
            
            # Skip binary files
            if isvalid(String, content)
                # Limit size
                if length(content) > 50000
                    content = content[1:50000] * "\n[truncated]"
                end
                
                rel_path = relpath(path, base_path)
                doc = "[SOURCE: $rel_path]\n\n$content"
                
                push!(documents, doc)
                total_chars += length(doc)
            end
            
            if i % 50 == 0
                println("  Processed $i/$(length(sources)) files...")
            end
            
        catch e
            # Skip problematic files
        end
    end
    
    # Shuffle and split
    shuffle!(documents)
    
    n = length(documents)
    n_train = Int(floor(n * 0.9))
    
    train_docs = documents[1:n_train]
    eval_docs = documents[n_train+1:end]
    
    # Save
    separator = "\n\n" * "="^60 * "\n[DOCUMENT BOUNDARY]\n" * "="^60 * "\n\n"
    
    train_file = joinpath(output_dir, "train.txt")
    eval_file = joinpath(output_dir, "eval.txt")
    
    write(train_file, join(train_docs, separator))
    write(eval_file, join(eval_docs, separator))
    
    println()
    println("  ✓ Corpus created!")
    println("    Total documents: $n")
    println("    Training: $n_train ($(round(total_chars * 0.9 / 1e6, digits=1))M chars)")
    println("    Evaluation: $(length(eval_docs)) ($(round(total_chars * 0.1 / 1e6, digits=1))M chars)")
    println()
    println("  Saved to:")
    println("    $train_file")
    println("    $eval_file")
    println()
    
    println("="^60)
    println("  Corpus preparation complete!")
    println("="^60)
    println()
    println("Next step: Train the model with")
    println("  julia train_supernano.jl base")
    println()
end

main()
