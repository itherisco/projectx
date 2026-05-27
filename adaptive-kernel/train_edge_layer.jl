#!/usr/bin/env julia
# train_edge_layer.jl - Neuro-symbolic training loop
# Uses only native Julia stdlibs and ITHERISCore

using JSON, Sockets, LinearAlgebra, Statistics

# Activate project and include Core.jl
const CORE_PATH = joinpath(@__DIR__, "brain", "itheris_core", "Core.jl")
if !isfile(CORE_PATH)
    error("Core.jl not found at expected path: $CORE_PATH")
end
include(CORE_PATH)
using .ITHERISCore

const CORPUS_PATH = joinpath(homedir(), ".itheris", "run", "synaptic_corpus.json")
const WEIGHTS_PATH = joinpath(@__DIR__, "kernel", "storage", "synaptic_weights.json")
const SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", "/run/itheris/itheris.sock")
const DEFAULT_EPOCHS = 50

const _current_grad_norm::Ref{Float32} = Ref(0.0f0)

function get_last_gradient_norm()::Float32
    return _current_grad_norm[]
end

function set_last_gradient_norm(val::Float32)
    _current_grad_norm[] = val
end

# Streaming JSON reader - character-by-character parsing for low memory footprint
# Properly tracks array brackets [ ] and object boundaries { }
function stream_json_reader(path::String)
    if !isfile(path)
        @error "Corpus file not found" path=path
        return Dict{String, Any}[]
    end
    io = open(path, "r")
    obj_chars = Char[]
    obj_depth = 0
    array_depth = 0
    in_string = false
    escape = false
    chunks = Dict{String, Any}[]
    
    while !eof(io)
        c = read(io, Char)
        if c == '"' && !escape
            in_string = !in_string
        elseif c == '\\' && in_string
            escape = !escape
        else
            escape = false
        end
        
        if !in_string
            if c == '['
                array_depth += 1
            elseif c == ']'
                array_depth -= 1
            elseif c == '{'
                obj_depth += 1
            elseif c == '}'
                obj_depth -= 1
            end
        end
        
        # Collect characters only when we're inside the array and not at the opening bracket
        if array_depth > 0 && !(array_depth == 1 && c == '[')
            if !in_string && c == ',' && obj_depth == 0
                # Object separator - reset for next object, don't include comma
                empty!(obj_chars)
            elseif !(c == ',' && obj_depth == 0)
                push!(obj_chars, c)
            end
        end
        
        # Extract complete object when obj_depth returns to 0 within array context
        if array_depth > 0 && obj_depth == 0 && !isempty(obj_chars) && obj_chars[end] == '}' && !in_string
            obj_str = String(obj_chars)
            try
                obj = JSON.parse(obj_str)
                push!(chunks, obj)
            catch; end
            empty!(obj_chars)
        end
    end
    close(io)
    return chunks
end

# Initialize BrainCore with loaded weights
function init_brain(weights_path::String)::BrainCore
    brain = initialize_brain(input_size=10, hidden_size=64)
    
    if isfile(weights_path)
        wdata = JSON.parsefile(weights_path)
        for (k, v) in wdata
            idx = parse(Int, k)
            if idx >= 1 && idx <= length(brain.layers)
                brain.layers[idx].W .*= Float32(v)
            end
        end
    end
    return brain
end

# Calculate gradient norm from stored gradients (not weights)
function compute_gradient_norm()::Float32
    return get_last_gradient_norm()
end

# System metrics for telemetry (cached for zero-allocation)
function get_system_metrics()
    cpu_load = 0.5f0
    memory_usage = 0.5f0
    
    try
        stat = read("/proc/loadavg", String)
        cpu_load = parse(Float32, split(stat)[1]) / max(1, Threads.nthreads())
    catch; end
    
    try
        meminfo = read("/proc/meminfo", String)
        total = 0
        avail = 0
        for line in split(meminfo, '\n'; limit=10)
            if startswith(line, "MemTotal:")
                total = parse(Int, match(r"\d+", line).match)
            elseif startswith(line, "MemAvailable:")
                avail = parse(Int, match(r"\d+", line).match)
            end
            avail > 0 && total > 0 && break
        end
        memory_usage = total > 0 ? Float32((total - avail) / total) : 0.5f0
    catch; end
    
    return cpu_load, memory_usage
end

# Emit telemetry via IPC socket (newlines-delimited JSON)
function emit_telemetry(socket_path::String, epoch::Int, loss::Float32,
                         grad_norm::Float32, cycle_count::Int,
                         cpu_load::Float32, mem_usage::Float32)
    telemetry_data = Dict(
        "epoch" => epoch,
        "loss" => loss,
        "gradient_norm" => grad_norm,
        "cycle_count" => cycle_count,
        "cpu_load" => cpu_load,
        "memory_usage" => mem_usage
    )
    telemetry = JSON.json(Dict(
        "intent" => "training_telemetry",
        "requested_by" => "julia_brain",
        "payload" => telemetry_data
    ))

    try
        sock = Sockets.connect(socket_path)
        write(sock, telemetry * "\n")
        close(sock)
    catch e
        @debug "Telemetry emission failed" error=e socket_path=socket_path
    end
end

# Save weights to JSON
function save_weights(brain::BrainCore, path::String)
    weights = Dict{String, Float64}()
    for (i, layer) in enumerate(brain.layers)
        @inbounds weights[string(i)] = Float64(mean(abs, layer.W))
    end
    mkpath(dirname(path))
    open(path, "w") do io
        JSON.print(io, weights)
    end
end

# Training step with gradient spike detection
function train_step!(brain::BrainCore, data_item::Any, epoch::Int)::Tuple{Float32, Bool}
    # Create robust perception from input data
    input_str = get(data_item, "input", "")
    text_len = input_str isa String ? length(input_str) : 0
    
    perception = Dict{String, Any}(
        "cpu_load" => Float64(mod(text_len, 100) / 100),
        "memory_usage" => Float64(mod(text_len * 7, 100) / 100),
        "disk_io" => 0.3,
        "network_latency" => Float64(mod(text_len, 200)),
        "overall_severity" => Float64(get(data_item, "severity", 0.0))
    )
    
    # Single forward pass through NeuralLayer matrix (stores h2 in brain.last_hidden)
    thought = infer(brain, perception)
    
    h2 = brain.last_hidden
    h1 = brain.last_h1
    
    # TD-style learning with synthetic next state
    next_perception = copy(perception)
    next_perception["cpu_load"] = mod(next_perception["cpu_load"] + 0.1, 1.0)
    next_value = 0.5f0
    reward = Float32(0.01f0 * sin(Float64(brain.cycle_count)))
    
    # Compute current value from the stored h2 (no additional forward pass needed)
    current_value = forward_pass(brain.value_net, h2)[1]
    
    td_error = reward + brain.gamma * next_value - current_value

    # Loss is the squared TD error (actual training loss metric)
    loss = Float32(td_error * td_error)
    
    # Gradient norm: value bias update + policy gradient (if h2 is non-zero)
    # Value bias gets full effective gradient: learning_rate * td_error
    # Policy gradient contributes when h2 is non-zero: learning_rate * 0.3 * td_error * norm(h2)
    grad_norm = Float32(abs(td_error * brain.learning_rate))
    if norm(h2) > 1e-10
        grad_norm += Float32(abs(td_error * brain.learning_rate * 0.3 * norm(h2)))
    end

    # Warn if gradient spike detected (abnormal increase in gradient magnitude)
    if grad_norm > 10.0f0
        @warn "Gradient spike detected" epoch=epoch grad_norm=grad_norm
    end

    # Apply learning - learn! updates weights
    learn!(brain, perception, next_perception, thought, reward, next_value)
    
    # Store last gradient norm for telemetry
    set_last_gradient_norm(grad_norm)
    
    return loss, true
end

# Main training loop
function main(epochs::Int = DEFAULT_EPOCHS)
    println("Initializing neuro-symbolic training loop...")
    
    brain = init_brain(WEIGHTS_PATH)
    println("BrainCore initialized")
    
    # Stream corpus data in chunks
    corpus = stream_json_reader(CORPUS_PATH)
    println("Loaded $(length(corpus)) training samples")
    
    if isempty(corpus)
        @error "No training data available - corpus is empty" path=CORPUS_PATH
        return 0.0f0
    end
    
    for epoch in 1:epochs
        epoch_loss = 0.0f0
        sample_count = 0
        
        for item in corpus
            loss, success = train_step!(brain, item, epoch)
            epoch_loss += loss
            sample_count += 1
            !success && break
        end
        
        # Handle empty corpus case for average loss calculation
        avg_loss = sample_count > 0 ? epoch_loss / sample_count : 0.0f0
        grad_norm = compute_gradient_norm()
        cpu_load, mem_usage = get_system_metrics()
        
        emit_telemetry(SOCKET_PATH, epoch, avg_loss, grad_norm, 
                       brain.cycle_count, cpu_load, mem_usage)
        
        println("Epoch $epoch/$epochs - Loss: $(round(avg_loss, digits=4)) - " *
                "GradNorm: $(round(grad_norm, digits=4)) - Cycles: $(brain.cycle_count)")
    end
    
    save_weights(brain, WEIGHTS_PATH)
    println("Training complete. Saved weights to $WEIGHTS_PATH")
    return 0.0f0
end

# Run training with keyword arguments (for programmatic invocation)
function run_training(; epochs::Int = DEFAULT_EPOCHS)
    return main(epochs)
end

# Entry point
if abspath(PROGRAM_FILE) == @__FILE__
    epochs = DEFAULT_EPOCHS
    for arg in ARGS
        m = match(r"--epochs=(\d+)", arg)
        if m !== nothing
            global epochs = parse(Int, m.captures[1])
        end
    end
    main(epochs)
end