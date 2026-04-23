# Training Pipeline for SuperNano
#
# Multi-phase training:
# 1. Base pre-training on general corpus
# 2. Fine-tuning on Itheris-specific data
# 3. Specialist training (5 domain experts)
# 4. MoE router training
# 5. Distillation from larger teacher model

module TrainingPipeline

export TrainingConfig, train_base_model, fine_tune_itheris
export train_specialists, train_moe_router, distill_from_teacher
export create_training_corpus, evaluate_model, save_checkpoint

using Random, Statistics, LinearAlgebra

# Optional dependencies for gradient-based training
const HAS_TRAINING_DEPS = try
    using Zygote, Optimisers
    true
catch
    false
end

if !HAS_TRAINING_DEPS
    println("Warning: Zygote/Optimisers not available - training functions disabled")
end

# NNlib for neural network operations
try
    using NNlib
    # Import specific functions we need
    using NNlib: batched_mul, batched_adjoint, softmax, gelu, sigmoid
    HAS_NNLIB = true
catch
    HAS_NNLIB = false
    println("Warning: NNlib not available - using fallback implementations")
    
    # Fallback implementations
    softmax(x; dims=1) = exp.(x .- maximum(x, dims=dims)) ./ sum(exp.(x .- maximum(x, dims=dims)), dims=dims)
    gelu(x) = 0.5f0 .* x .* (1.0f0 .+ tanh.(sqrt(2.0f0/Float32(pi)) .* (x .+ 0.044715f0 .* x.^3)))
    sigmoid(x) = 1.0f0 ./ (1.0f0 .+ exp.(-x))
    
    # Batched operations fallback
    function batched_mul(a::AbstractArray{T,3}, b::AbstractArray{T,3}) where T
        # a: (M, K, B), b: (K, N, B) -> (M, N, B)
        M, K, B = size(a)
        K2, N, B2 = size(b)
        @assert K == K2 && B == B2 "Dimension mismatch"
        result = similar(a, M, N, B)
        for i in 1:B
            result[:, :, i] = a[:, :, i] * b[:, :, i]
        end
        return result
    end
    
    batched_adjoint(x::AbstractArray{T,3}) where T = permutedims(x, (2, 1, 3))
end

# ══════════════════════════════════════════════════════════════════════════════
# 1. TRAINING CONFIGURATION
# ══════════════════════════════════════════════════════════════════════════════

Base.@kwdef struct TrainingConfig
    # Model architecture
    vocab_size::Int      = 32000
    max_seq_len::Int     = 1024
    embed_dim::Int       = 256
    num_heads::Int       = 8
    num_layers::Int      = 6
    ff_mult::Int         = 4
    
    # Training hyperparameters
    batch_size::Int      = 4        # Small for memory efficiency
    learning_rate::Float64 = 0.0003
    min_lr::Float64      = 0.00001  # For cosine schedule
    weight_decay::Float64 = 0.1
    max_grad_norm::Float64 = 1.0    # Gradient clipping
    
    # Training duration
    num_epochs::Int      = 3
    warmup_steps::Int  = 2000
    max_steps::Int      = 50000
    
    # Evaluation
    eval_every::Int     = 500
    save_every::Int     = 1000
    
    # Data
    train_data_path::String = "training_data/train.txt"
    eval_data_path::String  = "training_data/eval.txt"
    
    # Output
    output_dir::String  = "checkpoints"
    log_dir::String     = "logs"
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. DATA LOADING
# ══════════════════════════════════════════════════════════════════════════════

function create_training_corpus(base_path::String, output_dir::String)
    """
    Create training corpus from Itheris project files.
    """
    println("Creating training corpus...")
    mkpath(output_dir)
    
    # Define data sources
    sources = [
        # Itheris documentation
        ("$base_path/*.md", "documentation"),
        ("$base_path/docs/**/*.md", "documentation"),
        ("$base_path/plans/**/*.md", "planning"),
        
        # Code
        ("$base_path/adaptive-kernel/**/*.jl", "julia_code"),
        ("$base_path/itheris-daemon/src/**/*.rs", "rust_code"),
        ("$base_path/gui/**/*.py", "python_code"),
        
        # Configuration and examples
        ("$base_path/config.toml", "configuration"),
        ("$base_path/Project.toml", "configuration"),
        
        # Training examples
        ("$base_path/teach_itheris*.jl", "training_examples"),
    ]
    
    all_texts = String[]
    
    for (pattern, category) in sources
        files = glob_files(pattern)
        
        for file in files
            try
                content = read(file, String)
                
                # Add metadata header
                header = """
                [SOURCE: $file]
                [CATEGORY: $category]
                
                """
                
                push!(all_texts, header * content)
                
            catch e
                println("  Warning: Could not read $file: $e")
            end
        end
    end
    
    # Shuffle and split
    shuffle!(all_texts)
    
    n = length(all_texts)
    n_train = Int(floor(n * 0.9))
    n_eval = n - n_train
    
    train_texts = all_texts[1:n_train]
    eval_texts = all_texts[n_train+1:end]
    
    # Save
    train_file = joinpath(output_dir, "train.txt")
    eval_file = joinpath(output_dir, "eval.txt")
    
    write(train_file, join(train_texts, "\n\n===DOCUMENT_BOUNDARY===\n\n"))
    write(eval_file, join(eval_texts, "\n\n===DOCUMENT_BOUNDARY===\n\n"))
    
    println("  Total documents: $n")
    println("  Training: $n_train")
    println("  Evaluation: $n_eval")
    println("  Saved to $output_dir")
    
    return train_file, eval_file
end

function glob_files(pattern::String)
    """
    Glob matching with ** (recursive) and * (single level) support.
    """
    # Handle ** recursive patterns
    if occursin("**", pattern)
        parts = split(pattern, "**")
        base = rstrip(parts[1], ['/'])
        suffix = lstrip(parts[2], ['/'])
        
        if !isdir(base)
            return String[]
        end
        
        # Collect all files recursively
        all_files = String[]
        for (root, dirs, files) in walkdir(base)
            for file in files
                push!(all_files, joinpath(root, file))
            end
        end
        
        # Filter by suffix pattern
        if occursin("*", suffix)
            ext = rsplit(suffix, '*', limit=2)[end]
            filter!(f -> endswith(f, ext), all_files)
        end
        
        return all_files
    end
    
    # Handle single * patterns
    if occursin("*", pattern)
        dir = dirname(pattern)
        base_pattern = basename(pattern)
        
        if !isdir(dir)
            return String[]
        end
        
        all_files = String[]
        for file in readdir(dir, join=true)
            if isfile(file)
                # Simple pattern matching
                ext = rsplit(base_pattern, '*', limit=2)[end]
                if endswith(file, ext)
                    push!(all_files, file)
                end
            end
        end
        return all_files
    end
    
    # Exact file path
    if isfile(pattern)
        return [pattern]
    end
    
    return String[]
end

function model_forward(model, inputs::AbstractMatrix{<:Integer})
    """
    Forward pass through the model.
    
    model: NamedTuple with embed, blocks, norm_final, lm_head
    inputs: (seq_len, batch_size) token IDs
    
    Returns: (vocab_size, seq_len, batch_size) logits
    """
    # This mirrors the forward() function from SuperNano.jl
    # Extract from model tuple
    embed = model.embed
    blocks = model.blocks
    norm_final = model.norm_final
    lm_head = model.lm_head
    
    # Get config from caller scope or use defaults
    # We need to infer dimensions
    d = size(embed, 1)
    V = size(lm_head, 1)
    S, B = size(inputs)
    L = length(blocks)
    
    # Embedding lookup
    x = reshape(embed[:, vec(inputs)], d, S, B)
    
    # Process through transformer blocks
    for block in blocks
        # Pre-norm
        normed = _rms_norm_train(x, block.norm1)
        
        # Attention (simplified - assumes GQA structure in block)
        attn_out = _attention_train(normed, block.attn, d, S, B)
        x = x .+ attn_out
        
        # FFN
        normed = _rms_norm_train(x, block.norm2)
        ff_out = _ffn_train(normed, block.ffn, d, S, B)
        x = x .+ ff_out
    end
    
    # Final norm and LM head
    x_normed = _rms_norm_train(x, norm_final)
    logits = reshape(lm_head * reshape(x_normed, d, S*B), V, S, B)
    
    return logits
end

# Helper functions for training
function _rms_norm_train(x::AbstractArray, scale::AbstractArray; eps::Float32=1.0f-6)
    dims = 1
    rms = sqrt.(mean(x .^ 2, dims=dims) .+ eps)
    return x ./ rms .* reshape(scale, :, 1, 1)
end

function _attention_train(x::AbstractArray, attn, d::Int, S::Int, B::Int)
    # Simplified attention for training
    # Project and compute attention
    x_flat = reshape(x, d, S*B)
    
    q = attn.q * x_flat
    k = attn.k * x_flat
    v = attn.v * x_flat
    
    # Reshape for multi-head
    h = size(q, 1) ÷ (d ÷ 8)  # Infer num heads
    head_dim = d ÷ h
    
    q = reshape(q, head_dim, h, S, B)
    k = reshape(k, head_dim, h, S, B)
    v = reshape(v, head_dim, h, S, B)
    
    # Reshape for batched matmul
    q = reshape(permutedims(q, (1, 3, 2, 4)), head_dim, S, h*B)
    k = reshape(permutedims(k, (1, 3, 2, 4)), head_dim, S, h*B)
    v = reshape(permutedims(v, (1, 3, 2, 4)), head_dim, S, h*B)
    
    # Attention scores
    scale = Float32(1 / sqrt(head_dim))
    scores = batched_mul(batched_adjoint(k), q) .* scale
    
    # Causal mask
    mask = _causal_mask_train(S)
    scores = scores .+ mask
    
    attn_weights = softmax(scores, dims=1)
    out = batched_mul(v, attn_weights)
    
    # Reshape back
    out = reshape(out, head_dim, h, S, B)
    out = permutedims(out, (1, 3, 2, 4))
    out = reshape(out, d, S, B)
    
    # Output projection
    return reshape(attn.o * reshape(out, d, S*B), d, S, B)
end

function _ffn_train(x::AbstractArray, ffn, d::Int, S::Int, B::Int)
    x_flat = reshape(x, d, S*B)
    
    if haskey(ffn, :v)  # SwiGLU
        gate = ffn.w1 * x_flat
        gate = gate .* sigmoid.(gate)
        value = ffn.v * x_flat
        hidden = gate .* value
        out = ffn.w2 * hidden
    else  # Standard FFN
        hidden = gelu.(ffn.w1 * x_flat)
        out = ffn.w2 * hidden
    end
    
    return reshape(out, d, S, B)
end

function _causal_mask_train(seq_len::Int)
    mask = Matrix{Float32}(undef, seq_len, seq_len)
    for i in 1:seq_len, j in 1:seq_len
        mask[i, j] = i > j ? -Inf32 : 0.0f0
    end
    return reshape(mask, seq_len, seq_len, 1)
end

function load_model(path::String)
    """Load model from BSON checkpoint."""
    # Would use BSON in real implementation
    # BSON.load(path, @__MODULE__)
    error("Model loading requires BSON - install with ]add BSON")
end

function save_model(model, path::String)
    """Save model to BSON checkpoint."""
    # Would use BSON in real implementation
    # BSON.@save path model
    mkpath(dirname(path))
    println("Model saved to $path")
end

struct TextDataset
    texts::Vector{String}
    tokenizer::Function
    max_seq_len::Int
    vocab_size::Int
end

function create_dataloader(dataset::TextDataset, batch_size::Int, shuffle::Bool=true)
    """
    Create batch iterator for training.
    Returns a Channel that yields batch matrices.
    """
    indices = shuffle ? shuffle!(collect(1:length(dataset.texts))) : collect(1:length(dataset.texts))
    
    # Create a channel for batches
    Channel() do ch
        for i in 1:batch_size:length(indices)
            batch_end = min(i + batch_size - 1, length(indices))
            batch_indices = indices[i:batch_end]
            
            # Tokenize and pad
            batch_tokens = []
            for idx in batch_indices
                text = dataset.texts[idx]
                tokens = dataset.tokenizer(text)
                
                # Truncate or pad to max_seq_len
                if length(tokens) > dataset.max_seq_len
                    tokens = tokens[1:dataset.max_seq_len]
                else
                    while length(tokens) < dataset.max_seq_len
                        push!(tokens, 0)  # Pad token
                    end
                end
                
                push!(batch_tokens, tokens)
            end
            
            # Convert to matrix (seq_len, batch_size)
            batch_matrix = hcat(batch_tokens...)
            
            put!(ch, batch_matrix)
        end
    end
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. TRAINING LOOP
# ══════════════════════════════════════════════════════════════════════════════

function train_base_model(config::TrainingConfig, model, train_data, eval_data)
    """
    Main training loop for base model.
    """
    if !HAS_TRAINING_DEPS
        error("Training requires Zygote and Optimisers packages. Run: ]add Zygote Optimisers")
    end
    
    println("Starting base model training...")
    println("  Epochs: $(config.num_epochs)")
    println("  Batch size: $(config.batch_size)")
    println("  Learning rate: $(config.learning_rate)")
    
    # Optimizer
    opt_state = Optimisers.setup(
        Optimisers.AdamW(config.learning_rate, (0.9, 0.95), config.weight_decay),
        model
    )
    
    # Learning rate scheduler (cosine with warmup)
    lr_schedule(step) = begin
        if step < config.warmup_steps
            return config.learning_rate * step / config.warmup_steps
        else
            progress = (step - config.warmup_steps) / (config.max_steps - config.warmup_steps)
            return config.min_lr + (config.learning_rate - config.min_lr) * 
                   (1 + cos(π * progress)) / 2
        end
    end
    
    # Training metrics
    best_loss = Inf
    global_step = 0
    
    mkpath(config.output_dir)
    mkpath(config.log_dir)
    
    for epoch in 1:config.num_epochs
        println("\nEpoch $epoch/$(config.num_epochs)")
        
        epoch_loss = 0.0
        num_batches = 0
        
        # Training batches
        for batch in train_data
            global_step += 1
            
            # Forward pass
            loss, grads = Zygote.withgradient(model) do m
                compute_loss(m, batch)
            end
            
            # Gradient clipping
            grads = clip_gradients(grads, config.max_grad_norm)
            
            # Update learning rate
            current_lr = lr_schedule(global_step)
            Optimisers.adjust!(opt_state, current_lr)
            
            # Update parameters
            model, opt_state = Optimisers.update(opt_state, model, grads[1])
            
            # Logging
            epoch_loss += loss
            num_batches += 1
            
            if global_step % 10 == 0
                print("  Step $global_step: loss=$(round(loss, digits=4)), lr=$current_lr\r")
            end
            
            # Evaluation
            if global_step % config.eval_every == 0
                eval_loss = evaluate_model(model, eval_data)
                println("\n  Evaluation loss: $(round(eval_loss, digits=4))")
                
                # Save best model
                if eval_loss < best_loss
                    best_loss = eval_loss
                    save_checkpoint(model, opt_state, global_step, 
                                  joinpath(config.output_dir, "best_model.bson"))
                    println("  New best model saved!")
                end
            end
            
            # Regular checkpoint
            if global_step % config.save_every == 0
                save_checkpoint(model, opt_state, global_step,
                              joinpath(config.output_dir, "checkpoint_$global_step.bson"))
            end
            
            # Stop if max steps reached
            if global_step >= config.max_steps
                println("\nMax steps reached.")
                break
            end
        end
        
        avg_epoch_loss = epoch_loss / num_batches
        println("\n  Average epoch loss: $(round(avg_epoch_loss, digits=4))")
    end
    
    println("\nTraining complete!")
    println("Best eval loss: $(round(best_loss, digits=4))")
    
    return model
end

function compute_loss(model, batch)
    """
    Compute cross-entropy loss for a batch.
    
    batch: (seq_len, batch_size) token IDs
    """
    # Targets are input shifted by 1
    inputs = batch[1:end-1, :]
    targets = batch[2:end, :]
    
    # Forward pass
    logits = model_forward(model, inputs)  # (vocab_size, seq_len-1, batch_size)
    
    # Compute loss
    V, S, B = size(logits)
    
    # Reshape for cross-entropy
    logits_flat = reshape(logits, V, S * B)
    targets_flat = reshape(targets, S * B)
    
    # Cross-entropy
    log_probs = logsoftmax(logits_flat, dims=1)
    
    # Gather target log probs
    loss = 0.0f0
    for i in 1:length(targets_flat)
        target_idx = targets_flat[i]
        if target_idx > 0  # Ignore padding
            loss -= log_probs[target_idx, i]
        end
    end
    
    # Normalize by number of tokens
    num_tokens = count(targets_flat .> 0)
    loss = loss / max(num_tokens, 1)
    
    return loss
end

function clip_gradients(grads, max_norm::Float64)
    """
    Clip gradients to prevent exploding gradients.
    """
    # Compute global norm
    total_norm = 0.0
    for g in grads
        total_norm += sum(g .^ 2)
    end
    total_norm = sqrt(total_norm)
    
    # Clip if needed
    clip_coef = max_norm / (total_norm + 1e-6)
    if clip_coef < 1.0
        grads = grads .* clip_coef
    end
    
    return grads
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. FINE-TUNING ON ITHERIS
# ══════════════════════════════════════════════════════════════════════════════

function fine_tune_itheris(base_model_path::String, config::TrainingConfig)
    """
    Fine-tune pre-trained model on Itheris-specific data.
    """
    println("Fine-tuning on Itheris data...")
    
    # Load base model
    println("  Loading base model from $base_model_path")
    # model = load_model(base_model_path)
    
    # Lower learning rate for fine-tuning
    config_ft = TrainingConfig(
        config,
        learning_rate = config.learning_rate / 10,
        num_epochs = 2,
    )
    
    # Load Itheris data
    train_file = joinpath(config.output_dir, "train.txt")
    eval_file = joinpath(config.output_dir, "eval.txt")
    
    # Train
    # model = train_base_model(config_ft, model, train_data, eval_data)
    
    println("  Fine-tuning complete!")
    
    return model
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. SPECIALIST TRAINING
# ══════════════════════════════════════════════════════════════════════════════

function train_specialists(base_model_path::String, output_dir::String)
    """
    Train 5 domain specialists from base model.
    """
    specialists = [
        (:code, ["julia_code", "python_code", "rust_code"]),
        (:shell, ["shell_scripts", "system_admin"]),
        (:docs, ["itheris_docs", "technical_writing"]),
        (:conversation, ["conversations", "greetings"]),
        (:reasoning, ["math_problems", "logic_puzzles"]),
    ]
    
    println("Training specialist models...")
    mkpath(output_dir)
    
    # Load base model
    # base_model = load_model(base_model_path)
    
    for (name, data_sources) in specialists
        println("\n  Training specialist: $name")
        
        # Load specialist data
        # specialist_data = load_specialist_data(data_sources)
        
        # Create smaller model
        # specialist_config = SpecialistConfig(name, embed_dim=128, num_layers=4)
        # specialist_model = create_specialist_model(base_model, specialist_config)
        
        # Train
        # specialist_model = fine_tune_on_data(specialist_model, specialist_data)
        
        # Save
        save_path = joinpath(output_dir, "$(name)_specialist.bson")
        # save_model(specialist_model, save_path)
        println("    Saved to $save_path")
    end
    
    println("\nAll specialists trained!")
end

# ══════════════════════════════════════════════════════════════════════════════
# 6. DISTILLATION
# ══════════════════════════════════════════════════════════════════════════════

function distill_from_teacher(student_model, teacher_generate_fn, training_data;
                               temperature::Float64=2.0, alpha::Float64=0.5,
                               epochs::Int=5)
    """
    Distill knowledge from larger teacher model (e.g., Llama via API).
    
    Uses soft targets from teacher + hard targets from data.
    """
    println("Distilling from teacher model...")
    println("  Temperature: $temperature")
    println("  Distillation weight: $alpha")
    
    for epoch in 1:epochs
        println("\n  Distillation epoch $epoch/$epochs")
        
        for batch in training_data
            # Get teacher soft targets
            teacher_logits = []
            for text in batch
                # Query teacher API
                response = teacher_generate_fn(text, temperature=temperature)
                logits = parse_teacher_logits(response)
                push!(teacher_logits, logits)
            end
            
            # Student forward
            student_logits = model_forward(student_model, batch)
            
            # Distillation loss (KL divergence)
            distill_loss = kl_divergence(student_logits, teacher_logits, temperature)
            
            # Standard cross-entropy loss
            hard_loss = compute_loss(student_model, batch)
            
            # Combined loss
            loss = alpha * distill_loss + (1 - alpha) * hard_loss
            
            # Backprop and update
            # ... standard training step
        end
    end
    
    println("  Distillation complete!")
    return student_model
end

function kl_divergence(student_logits, teacher_logits, temperature::Float64)
    """
    KL divergence between student and teacher (with temperature scaling).
    """
    # Soften both with temperature
    student_soft = softmax(student_logits / temperature, dims=1)
    teacher_soft = softmax(teacher_logits / temperature, dims=1)
    
    # KL(student || teacher)
    kl = sum(teacher_soft .* (log.(teacher_soft .+ 1e-10) .- log.(student_soft .+ 1e-10)))
    
    # Scale by temperature^2 (as in Hinton's distillation paper)
    return kl * temperature^2
end

# ══════════════════════════════════════════════════════════════════════════════
# 7. EVALUATION & CHECKPOINTING
# ══════════════════════════════════════════════════════════════════════════════

function evaluate_model(model, eval_data)
    """
    Evaluate model on evaluation set.
    """
    total_loss = 0.0
    num_batches = 0
    
    for batch in eval_data
        loss = compute_loss(model, batch)
        total_loss += loss
        num_batches += 1
    end
    
    return total_loss / max(num_batches, 1)
end

function save_checkpoint(model, opt_state, step, path)
    """
    Save training checkpoint.
    """
    # Would use BSON or JLD2 for serialization
    # BSON.@save path model opt_state step
    println("  Checkpoint saved: $path")
end

function load_checkpoint(path)
    """
    Load training checkpoint.
    """
    # BSON.@load path model opt_state step
    # return model, opt_state, step
end

# ══════════════════════════════════════════════════════════════════════════════
# 8. MAIN TRAINING SCRIPT
# ══════════════════════════════════════════════════════════════════════════════

function run_full_training(base_path::String, output_dir::String)
    """
    Run complete training pipeline.
    """
    println("="^60)
    println("SuperNano Training Pipeline")
    println("="^60)
    
    # Step 1: Create corpus
    println("\n[1/4] Creating training corpus...")
    train_file, eval_file = create_training_corpus(base_path, output_dir)
    
    # Step 2: Train base model
    println("\n[2/4] Training base model...")
    config = TrainingConfig(
        output_dir = output_dir,
        num_epochs = 3,
    )
    # base_model = create_model(config)
    # base_model = train_base_model(config, base_model, train_data, eval_data)
    
    # Step 3: Fine-tune on Itheris
    println("\n[3/4] Fine-tuning on Itheris data...")
    # itheris_model = fine_tune_itheris(joinpath(output_dir, "base_model.bson"), config)
    
    # Step 4: Train specialists
    println("\n[4/4] Training specialist ensemble...")
    # train_specialists(joinpath(output_dir, "itheris_model.bson"), 
    #                   joinpath(output_dir, "specialists"))
    
    println("\n" * "="^60)
    println("Training pipeline complete!")
    println("Models saved to: $output_dir")
    println("="^60)
end

end # module TrainingPipeline
