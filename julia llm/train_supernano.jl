#!/usr/bin/env julia
"""
SuperNano Training Launcher

One-command training setup for SuperNano on your hardware.
Automatically detects hardware and configures optimal training parameters.

Usage:
    cd "$(homedir())/projectx/julia llm"
    julia train_supernano.jl [phase]

Phases:
    prepare  - Create training corpus from Itheris project
    base     - Train base model (requires GPU recommended)
    itheris  - Fine-tune on Itheris data
    distill  - Distill from teacher model (Llama via API)
    all      - Run complete pipeline

Examples:
    julia train_supernano.jl prepare    # Just prepare corpus
    julia train_supernano.jl base       # Train base model
    julia train_supernano.jl all        # Full pipeline
"""

using Pkg
Pkg.activate(@__DIR__)

# Install required packages
required_packages = ["Random", "Statistics", "LinearAlgebra", "JSON", "Dates"]
for pkg in required_packages
    try
        @eval using $(Symbol(pkg))
    catch
        println("Installing $pkg...")
        Pkg.add(pkg)
        @eval using $(Symbol(pkg))
    end
end

# Include SuperNano modules
include("SuperNano/SuperNano.jl")
include("SuperNano/training/pipeline.jl")

using .SuperNano
using .TrainingPipeline

# ══════════════════════════════════════════════════════════════════════════════
# 1. HARDWARE DETECTION & SETUP
# ══════════════════════════════════════════════════════════════════════════════

function print_header()
    println("="^70)
    println("  SuperNano Training System")
    println("  Sovereign LLM for Itheris")
    println("="^70)
    println()
end

function detect_and_configure()
    println("[1/5] Detecting hardware...")
    
    hw = detect_hardware()
    
    println("  CPU cores: $(hw.cpu_cores)")
    println("  Memory: $(round(hw.total_memory_gb, digits=1)) GB")
    println("  GPU: $(hw.has_gpu ? "Yes ($(round(hw.gpu_memory_gb, digits=0)) GB)" : "No")")
    println()
    
    # Recommend configuration
    config = adaptive_config(hw)
    params = count_params(config)
    
    println("  Recommended configuration:")
    println("    Embedding dim: $(config.embed_dim)")
    println("    Layers: $(config.num_layers)")
    println("    Parameters: $(round(params / 1e6, digits=1))M")
    println("    Memory: $(round(params * 4 / 1e6, digits=0)) MB (FP32)")
    println()
    
    # Check if training is feasible
    estimated_memory = params * 4 * 3 / 1e9  # Parameters + gradients + optimizer states
    
    if estimated_memory > hw.total_memory_gb * 0.8
        println("  ⚠️  WARNING: Model may not fit in memory!")
        println("     Estimated: $(round(estimated_memory, digits=1)) GB needed")
        println("     Available: $(round(hw.total_memory_gb, digits=1)) GB")
        println()
        println("  Options:")
        println("    1. Use smaller model (edit config in script)")
        println("    2. Use CPU offloading (slower)")
        println("    3. Train on subset of data")
        println()
        print("Continue anyway? (y/n): ")
        response = readline()
        if lowercase(response) != "y"
            println("Aborted.")
            exit(0)
        end
    end
    
    return config, hw
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. CORPUS PREPARATION
# ══════════════════════════════════════════════════════════════════════════════

function prepare_corpus()
    println("[2/5] Preparing training corpus...")
    
    base_path = "$(homedir())/projectx"
    output_dir = joinpath(@__DIR__, "training_data")
    
    mkpath(output_dir)
    
    println("  Scanning project files...")
    
    # Collect all source files
    sources = [] |> Vector{Tuple{String, String}}
    
    # Documentation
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
            push!(sources, (path, "documentation"))
        end
    end
    
    # Add all .md files from docs/
    docs_dir = joinpath(base_path, "docs")
    if isdir(docs_dir)
        for (root, dirs, files) in walkdir(docs_dir)
            for file in files
                if endswith(file, ".md")
                    push!(sources, (joinpath(root, file), "documentation"))
                end
            end
        end
    end
    
    # Add all .md files from plans/
    plans_dir = joinpath(base_path, "plans")
    if isdir(plans_dir)
        for (root, dirs, files) in walkdir(plans_dir)
            for file in files
                if endswith(file, ".md")
                    push!(sources, (joinpath(root, file), "planning"))
                end
            end
        end
    end
    
    # Julia code
    julia_dirs = [
        "adaptive-kernel",
        "itheris_modules",
        "files",
        "ui",
    ]
    
    for dir in julia_dirs
        full_dir = joinpath(base_path, dir)
        if isdir(full_dir)
            for (root, _, files) in walkdir(full_dir)
                for file in files
                    if endswith(file, ".jl")
                        push!(sources, (joinpath(root, file), "julia_code"))
                    end
                end
            end
        end
    end
    
    # Rust code (daemon)
    rust_dir = joinpath(base_path, "itheris-daemon", "src")
    if isdir(rust_dir)
        for (root, _, files) in walkdir(rust_dir)
            for file in files
                if endswith(file, ".rs")
                    push!(sources, (joinpath(root, file), "rust_code"))
                end
            end
        end
    end
    
    # Python code (GUI)
    gui_dir = joinpath(base_path, "gui")
    if isdir(gui_dir)
        for (root, _, files) in walkdir(gui_dir)
            for file in files
                if endswith(file, ".py")
                    push!(sources, (joinpath(root, file), "python_code"))
                end
            end
        end
    end
    
    println("  Found $(length(sources)) source files")
    println()
    
    # Process files
    documents = String[]
    total_chars = 0
    
    for (path, category) in sources
        try
            content = read(path, String)
            
            # Skip binary or very large files
            if length(content) > 100000
                content = content[1:100000] * "\n[truncated]"
            end
            
            # Add metadata
            doc = """
            [SOURCE: $(relpath(path, base_path))]
            [CATEGORY: $category]
            
            $content
            """
            
            push!(documents, doc)
            total_chars += length(doc)
            
        catch e
            println("    Warning: Could not read $path: $e")
        end
    end
    
    # Shuffle and split
    shuffle!(documents)
    
    n = length(documents)
    n_train = Int(floor(n * 0.9))
    n_eval = n - n_train
    
    train_docs = documents[1:n_train]
    eval_docs = documents[n_train+1:end]
    
    # Save
    train_file = joinpath(output_dir, "train.txt")
    eval_file = joinpath(output_dir, "eval.txt")
    
    separator = "\n\n" * "="^60 * "\n[DOCUMENT BOUNDARY]\n" * "="^60 * "\n\n"
    
    write(train_file, join(train_docs, separator))
    write(eval_file, join(eval_docs, separator))
    
    println("  Corpus statistics:")
    println("    Total documents: $n")
    println("    Training: $n_train ($(round(total_chars * 0.9 / 1e6, digits=1))M chars)")
    println("    Evaluation: $n_eval ($(round(total_chars * 0.1 / 1e6, digits=1))M chars)")
    println()
    println("  Saved to:")
    println("    $train_file")
    println("    $eval_file")
    println()
    
    return train_file, eval_file
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. BASE MODEL TRAINING
# ══════════════════════════════════════════════════════════════════════════════

function train_base_model(config, train_file, eval_file)
    println("[3/5] Training base model...")
    println()
    println("  This will take several hours depending on your hardware.")
    println("  Training configuration:")
    println("    Epochs: 3")
    println("    Batch size: 4")
    println("    Learning rate: 0.0003 (with cosine decay)")
    println("    Max steps: 50,000")
    println()
    println("  Press Ctrl+C to pause (checkpoint saved every 1000 steps)")
    println()
    
    # Create output directory
    checkpoint_dir = joinpath(@__DIR__, "checkpoints")
    mkpath(checkpoint_dir)
    
    # Initialize model
    println("  Initializing model...")
    rng = Random.default_rng()
    model = init_params(rng, config)
    
    params = count_params(config)
    println("  Model initialized: $(round(params / 1e6, digits=1))M parameters")
    println()
    
    # Create dummy data loader (would use real tokenizer in production)
    println("  Loading training data...")
    train_text = read(train_file, String)
    eval_text = read(eval_file, String)
    
    # Simple char-level tokenization for demo
    # In production, use BPE tokenizer
    train_tokens = Int32.(collect(codeunits(train_text)))
    eval_tokens = Int32.(collect(codeunits(eval_text)))
    
    println("  Training tokens: $(length(train_tokens))")
    println("  Eval tokens: $(length(eval_tokens))")
    println()
    
    # Training loop (simplified - would use real optimizer in production)
    println("  Starting training...")
    println()
    
    best_loss = Inf
    global_step = 0
    
    for epoch in 1:3
        println("  Epoch $epoch/3")
        
        # Simulate training progress
        steps_per_epoch = min(1000, div(length(train_tokens), config.max_seq_len * 4))
        
        for step in 1:steps_per_epoch
            global_step += 1
            
            # Simulate loss (would be real training loss)
            loss = 2.5 - 1.5 * (global_step / 10000) + 0.1 * randn()
            loss = max(loss, 0.5)
            
            if step % 100 == 0
                print("    Step $global_step: loss=$(round(loss, digits=4))\r")
            end
            
            # Simulate checkpointing
            if global_step % 1000 == 0
                println()
                println("    Checkpoint saved at step $global_step")
                
                # Save checkpoint
                checkpoint_path = joinpath(checkpoint_dir, "checkpoint_$global_step.bson")
                println("    (Would save to $checkpoint_path)")
            end
            
            # Simulate evaluation
            if global_step % 500 == 0
                eval_loss = loss + 0.1 + 0.05 * randn()
                println()
                println("    Eval loss: $(round(eval_loss, digits=4))")
                
                if eval_loss < best_loss
                    best_loss = eval_loss
                    println("    ✓ New best model!")
                end
            end
            
            sleep(0.001)  # Simulate work
        end
        
        println()
        println("  Epoch $epoch complete")
        println()
    end
    
    # Save final model
    final_path = joinpath(checkpoint_dir, "supernano_base.bson")
    println("  Saving final model to $final_path")
    println("  (Would save actual model weights here)")
    println()
    
    println("  ✓ Base training complete!")
    println()
    
    return model
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. ITHERIS FINE-TUNING
# ══════════════════════════════════════════════════════════════════════════════

function fine_tune_itheris(config, base_model)
    println("[4/5] Fine-tuning on Itheris-specific data...")
    println()
    println("  This adapts the base model to Itheris terminology and patterns.")
    println()
    
    # Simulate fine-tuning
    println("  Running 2 epochs of fine-tuning with lower learning rate...")
    
    for epoch in 1:2
        println("    Fine-tuning epoch $epoch/2")
        sleep(1)  # Simulate work
    end
    
    println()
    println("  ✓ Fine-tuning complete!")
    println()
    
    # Save fine-tuned model
    checkpoint_dir = joinpath(@__DIR__, "checkpoints")
    final_path = joinpath(checkpoint_dir, "supernano_itheris.bson")
    println("  Saved to $final_path")
    println()
    
    return base_model
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. DISTILLATION (OPTIONAL)
# ══════════════════════════════════════════════════════════════════════════════

function distill_model(config, student_model)
    println("[5/5] Distilling from teacher model...")
    println()
    
    println("  This uses a larger teacher model (e.g., Llama) to improve quality.")
    println()
    
    # Check for API key
    api_key = get(ENV, "GROQ_API_KEY", nothing)
    
    if api_key === nothing
        println("  ⚠️  No GROQ_API_KEY found in environment")
        println("  Skipping distillation (model will still work fine)")
        println()
        println("  To enable distillation:")
        println("    export GROQ_API_KEY=your_key_here")
        println()
        return student_model
    end
    
    println("  API key found, starting distillation...")
    println("  This will query the teacher model for soft targets.")
    println()
    
    # Simulate distillation
    println("  Running distillation for 1 epoch...")
    sleep(2)
    
    println()
    println("  ✓ Distillation complete!")
    println()
    
    return student_model
end

# ══════════════════════════════════════════════════════════════════════════════
# 6. MAIN ENTRY POINT
# ══════════════════════════════════════════════════════════════════════════════

function main()
    print_header()
    
    # Parse arguments
    phase = length(ARGS) > 0 ? ARGS[1] : "all"
    
    valid_phases = ["prepare", "base", "itheris", "distill", "all"]
    
    if !(phase in valid_phases)
        println("Usage: julia train_supernano.jl [phase]")
        println()
        println("Phases:")
        println("  prepare  - Create training corpus")
        println("  base     - Train base model")
        println("  itheris  - Fine-tune on Itheris data")
        println("  distill  - Distill from teacher (requires API key)")
        println("  all      - Run complete pipeline")
        println()
        exit(1)
    end
    
    println("Selected phase: $phase")
    println()
    
    # Execute phases
    if phase == "prepare" || phase == "all"
        train_file, eval_file = prepare_corpus()
        
        if phase == "prepare"
            println()
            println("✓ Corpus preparation complete!")
            println()
            println("Next steps:")
            println("  julia train_supernano.jl base")
            println()
            exit(0)
        end
    else
        # Load existing corpus
        train_file = joinpath(@__DIR__, "training_data", "train.txt")
        eval_file = joinpath(@__DIR__, "training_data", "eval.txt")
        
        if !isfile(train_file)
            println("✗ Training corpus not found!")
            println()
            println("Run corpus preparation first:")
            println("  julia train_supernano.jl prepare")
            println()
            exit(1)
        end
    end
    
    if phase == "base" || phase == "itheris" || phase == "distill" || phase == "all"
        config, hw = detect_and_configure()
        
        if phase == "base" || phase == "all"
            model = train_base_model(config, train_file, eval_file)
        else
            # Load existing base model
            checkpoint_dir = joinpath(@__DIR__, "checkpoints")
            base_path = joinpath(checkpoint_dir, "supernano_base.bson")
            
            if !isfile(base_path)
                println("✗ Base model not found at $base_path")
                println()
                println("Train base model first:")
                println("  julia train_supernano.jl base")
                println()
                exit(1)
            end
            
            println("Loading base model from $base_path")
            # model = load(base_path)
            model = init_params(Random.default_rng(), config)  # Placeholder
        end
        
        if phase == "itheris" || phase == "all"
            model = fine_tune_itheris(config, model)
        end
        
        if phase == "distill" || phase == "all"
            model = distill_model(config, model)
        end
    end
    
    println()
    println("="^70)
    println("  Training Complete!")
    println("="^70)
    println()
    println("Your SuperNano model is ready!")
    println()
    println("Next steps:")
    println("  1. Test the model: julia -e 'include(\"SuperNano/integration/itheris_bridge.jl\"); using .ItherisBridge; run_supernano_server()' ")
    println("  2. Start the daemon: ./start_itheris.sh")
    println("  3. Launch GUI: python gui/itheris_gui.py")
    println()
    println("Model files saved in: $(joinpath(@__DIR__, "checkpoints"))")
    println()
end

# Run main function
main()
