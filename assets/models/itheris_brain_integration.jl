#!/usr/bin/env julia
# Itheris Brain Integration - Connects Trained Model to Core System
# Loads the trained system tasks model and makes it available to ItherisCore

using Pkg
project_path = joinpath(dirname(@__FILE__), "adaptive-kernel")
Pkg.activate(project_path)

using LinearAlgebra: dot
using JSON
using Statistics: mean

println("="^70)
println("ITHERIS BRAIN INTEGRATION")
println("="^70)
println("Loading trained model into Itheris Core system...")
println("="^70)

# Load OnlineLearning for brain structure
include(joinpath(@__DIR__, "adaptive-kernel/cognition/learning/OnlineLearning.jl"))
using .OnlineLearning

# ============================================================================
# TRAINED BRAIN MODULE
# ============================================================================

module TrainedBrain
    using LinearAlgebra: dot
    
    # Brain state (loaded from trained model)
    mutable struct BrainState
        policy_weights::Matrix{Float32}
        policy_bias::Vector{Float32}
        value_weights::Matrix{Float32}
        value_bias::Vector{Float32}
        loaded::Bool
    end
    
    const STATE_DIM = 25
    const MAX_ACTIONS = 8
    
    # Global brain instance
    global_brain = BrainState(
        zeros(Float32, MAX_ACTIONS, STATE_DIM),
        zeros(Float32, MAX_ACTIONS),
        zeros(Float32, 1, STATE_DIM),
        zeros(Float32, 1),
        false
    )
    
    function load_model(path::String)
        if !isfile(path)
            println("   ❌ Model not found: $path")
            return false
        end
        
        try
            data = JSON.parsefile(path)
            
            # Load weights
            policy_w = hcat(data["policy_weights"]...)
            global_brain.policy_weights[1:size(policy_w, 1), 1:size(policy_w, 2)] = 
                convert.(Float32, policy_w)
            
            policy_b = data["policy_bias"]
            global_brain.policy_bias[1:length(policy_b)] = convert.(Float32, policy_b)
            
            value_w = hcat(data["value_weights"]...)
            global_brain.value_weights[1:size(value_w, 1), 1:size(value_w, 2)] = 
                convert.(Float32, value_w)
            
            value_b = data["value_bias"]
            global_brain.value_bias[1:length(value_b)] = convert.(Float32, value_b)
            
            global_brain.loaded = true
            
            println("   ✅ Model loaded successfully")
            println("   📊 Policy shape: $(size(global_brain.policy_weights))")
            return true
        catch e
            println("   ❌ Failed to load model: $e")
            return false
        end
    end
    
    softmax(x::Vector{Float32}) = begin
        mx = maximum(x)
        ex = exp.(x .- mx)
        ex ./ sum(ex)
    end
    
    function select_action(state::Vector{Float32}, max_actions::Int=8; deterministic::Bool=false)
        if !global_brain.loaded
            # Fallback: random action
            return rand(1:max_actions)
        end
        
        logits = global_brain.policy_weights * state .+ global_brain.policy_bias
        probs = softmax(logits)
        
        # Mask to valid actions
        valid_probs = probs[1:max_actions]
        valid_probs ./= sum(valid_probs)
        
        if deterministic
            return argmax(valid_probs)
        else
            r = rand(Float32)
            cumsum = Float32(0.0)
            for i in 1:max_actions
                cumsum += valid_probs[i]
                if r <= cumsum
                    return i
                end
            end
            return max_actions
        end
    end
    
    function predict_value(state::Vector{Float32})::Float32
        if !global_brain.loaded
            return 0.0f0
        end
        return dot(vec(global_brain.value_weights), state) + global_brain.value_bias[1]
    end
end

# ============================================================================
# TASK DECISION INTERFACE
# ============================================================================

module BrainInterface
    using ..TrainedBrain
    
    @enum TaskType FILE_OP=1 SHELL_CMD=2 CODE_ANALYSIS=3 RESOURCE_MGMT=4
    
    # State encoding functions
    function encode_file_op_state(;size_mb::Real=0, age_days::Real=0, 
                                  file_type::String="text", permissions::String="rw")
        vec = zeros(Float32, 25)
        vec[1] = Float32(size_mb / 1000.0)  # Normalize
        vec[2] = Float32(age_days / 365.0)
        vec[3] = file_type == "text" ? 0.25f0 : 
                 file_type == "binary" ? 0.5f0 :
                 file_type == "log" ? 0.75f0 : 1.0f0
        vec[4] = permissions == "none" ? 1.0f0 :
                 permissions == "ro" ? 0.0f0 : 0.5f0
        vec[5] = 1.0f0  # Task indicator
        return vec
    end
    
    function encode_shell_state(;task_id::Int=1, system_load::Real=0.5, urgency::Real=0.5)
        vec = zeros(Float32, 25)
        vec[6] = Float32(task_id / 8.0)
        vec[7] = Float32(system_load)
        vec[8] = Float32(urgency)
        vec[9] = 1.0f0
        return vec
    end
    
    function encode_code_state(;complexity::Real=5.0, has_bugs::Bool=false, 
                              is_critical::Bool=false, lines::Int=100)
        vec = zeros(Float32, 25)
        vec[10] = Float32(complexity / 10.0)
        vec[11] = has_bugs ? 1.0f0 : 0.0f0
        vec[12] = is_critical ? 1.0f0 : 0.0f0
        vec[13] = Float32(lines / 1000.0)
        vec[14:18] = rand(Float32, 5)  # Pattern indicators
        vec[19] = 1.0f0
        return vec
    end
    
    function encode_resource_state(;cpu_percent::Real=50.0, mem_percent::Real=50.0,
                                  queue_depth::Int=5)
        vec = zeros(Float32, 25)
        vec[20] = Float32(cpu_percent / 100.0)
        vec[21] = Float32(mem_percent / 100.0)
        vec[22] = Float32(queue_depth / 20.0)
        vec[23] = 1.0f0
        return vec
    end
    
    # Decision functions
    const FILE_ACTIONS = ["read", "write", "delete", "ignore", "archive"]
    const SHELL_ACTIONS = ["cmd_1", "cmd_2", "cmd_3", "cmd_4", "cmd_5", "cmd_6", "cmd_7", "cmd_8"]
    const CODE_ACTIONS = ["high_priority", "medium_priority", "low_priority", "skip", "deep_analyze"]
    const RESOURCE_ACTIONS = ["execute_now", "queue", "defer", "parallelize", "reject"]
    
    function decide_file_operation(;kwargs...)
        state = encode_file_op_state(;kwargs...)
        action_idx = TrainedBrain.select_action(state, 5, deterministic=true)
        return FILE_ACTIONS[action_idx], TrainedBrain.predict_value(state)
    end
    
    function decide_shell_command(;kwargs...)
        state = encode_shell_state(;kwargs...)
        action_idx = TrainedBrain.select_action(state, 8, deterministic=true)
        return SHELL_ACTIONS[action_idx], TrainedBrain.predict_value(state)
    end
    
    function decide_code_priority(;kwargs...)
        state = encode_code_state(;kwargs...)
        action_idx = TrainedBrain.select_action(state, 5, deterministic=true)
        return CODE_ACTIONS[action_idx], TrainedBrain.predict_value(state)
    end
    
    function decide_resource_action(;kwargs...)
        state = encode_resource_state(;kwargs...)
        action_idx = TrainedBrain.select_action(state, 5, deterministic=true)
        return RESOURCE_ACTIONS[action_idx], TrainedBrain.predict_value(state)
    end
end

# ============================================================================
# MAIN INTEGRATION
# ============================================================================

println("\n[1/4] Searching for trained models...")

model_paths = [
    "itheris_system_tasks_improved.json",  # Best system tasks model
    "itheris_enhanced_trained.json",       # Enhanced gridworld
    "itheris_continuous_trained.json",     # Continuous learning
]

model_loaded = false
for path in model_paths
    full_path = joinpath(@__DIR__, path)
    if isfile(full_path)
        println("   📂 Found: $path")
        model_loaded = TrainedBrain.load_model(full_path)
        if model_loaded
            println("   ✅ Using model: $path")
            break
        end
    end
end

if !model_loaded
    println("   ⚠️  No trained model found! Using random initialization.")
    println("   Run: julia itheris_system_tasks_improved.jl first")
end

# ============================================================================
# DEMONSTRATION
# ============================================================================

println("\n[2/4] Running integration tests...")

if model_loaded
    using .BrainInterface
    
    println("\n   Test 1: File Operations")
    action, value = BrainInterface.decide_file_operation(
        size_mb=500, age_days=200, file_type="log", permissions="ro"
    )
    println("      Input: 500MB log file, 200 days old, read-only")
    println("      Decision: $action (value: $(round(value, digits=2)))")
    
    action, value = BrainInterface.decide_file_operation(
        size_mb=10, age_days=10, file_type="text", permissions="rw"
    )
    println("      Input: 10MB text file, 10 days old, read-write")
    println("      Decision: $action (value: $(round(value, digits=2)))")
    
    println("\n   Test 2: Shell Commands")
    action, value = BrainInterface.decide_shell_command(
        task_id=3, system_load=0.3, urgency=0.8
    )
    println("      Input: Task type 3, low load, high urgency")
    println("      Decision: $action (value: $(round(value, digits=2)))")
    
    println("\n   Test 3: Code Analysis")
    action, value = BrainInterface.decide_code_priority(
        complexity=8.0, has_bugs=true, is_critical=true, lines=500
    )
    println("      Input: Complex code, has bugs, critical, 500 lines")
    println("      Decision: $action (value: $(round(value, digits=2)))")
    
    action, value = BrainInterface.decide_code_priority(
        complexity=2.0, has_bugs=false, is_critical=false, lines=50
    )
    println("      Input: Simple code, no bugs, non-critical, 50 lines")
    println("      Decision: $action (value: $(round(value, digits=2)))")
    
    println("\n   Test 4: Resource Management")
    action, value = BrainInterface.decide_resource_action(
        cpu_percent=20.0, mem_percent=30.0, queue_depth=2
    )
    println("      Input: Low load (20% CPU, 30% mem), short queue")
    println("      Decision: $action (value: $(round(value, digits=2)))")
    
    action, value = BrainInterface.decide_resource_action(
        cpu_percent=90.0, mem_percent=85.0, queue_depth=15
    )
    println("      Input: High load (90% CPU, 85% mem), long queue")
    println("      Decision: $action (value: $(round(value, digits=2)))")
else
    println("   ⚠️  Skipping tests - no model loaded")
end

# ============================================================================
# EXPORT TO ITHERISCORE
# ============================================================================

println("\n[3/4] Exporting interface functions...")

# These functions can be called from ItherisCore.jl
function itheris_decide_file_operation(;kwargs...)
    using .BrainInterface
    return BrainInterface.decide_file_operation(;kwargs...)
end

function itheris_decide_shell_command(;kwargs...)
    using .BrainInterface
    return BrainInterface.decide_shell_command(;kwargs...)
end

function itheris_decide_code_priority(;kwargs...)
    using .BrainInterface
    return BrainInterface.decide_code_priority(;kwargs...)
end

function itheris_decide_resource_action(;kwargs...)
    using .BrainInterface
    return BrainInterface.decide_resource_action(;kwargs...)
end

function itheris_brain_status()
    return Dict(
        "loaded" => TrainedBrain.global_brain.loaded,
        "state_dim" => TrainedBrain.STATE_DIM,
        "max_actions" => TrainedBrain.MAX_ACTIONS,
        "model_path" => model_loaded ? "found" : "not_found"
    )
end

println("   ✅ Export functions ready:")
println("      - itheris_decide_file_operation()")
println("      - itheris_decide_shell_command()")
println("      - itheris_decide_code_priority()")
println("      - itheris_decide_resource_action()")
println("      - itheris_brain_status()")

# ============================================================================
# SAVE INTEGRATION MODULE
# ============================================================================

println("\n[4/4] Saving integration module...")

# Write a wrapper file that ItherisCore can include
wrapper_code = """
# Auto-generated brain integration wrapper
# Include this in ItherisCore.jl to enable trained brain

include("itheris_brain_integration.jl")

# Brain decision functions are now available:
# - itheris_decide_file_operation()
# - itheris_decide_shell_command()
# - itheris_decide_code_priority()
# - itheris_decide_resource_action()
# - itheris_brain_status()

function brain_powered_dispatch(event_type::String, data::Dict)
    if event_type == "FILE_OPERATION"
        action, value = itheris_decide_file_operation(
            size_mb=get(data, "size_mb", 0),
            age_days=get(data, "age_days", 0),
            file_type=get(data, "file_type", "text"),
            permissions=get(data, "permissions", "rw")
        )
        return Dict("action" => action, "confidence" => value)
        
    elseif event_type == "SHELL_COMMAND"
        action, value = itheris_decide_shell_command(
            task_id=get(data, "task_id", 1),
            system_load=get(data, "system_load", 0.5),
            urgency=get(data, "urgency", 0.5)
        )
        return Dict("command" => action, "confidence" => value)
        
    elseif event_type == "CODE_ANALYSIS"
        action, value = itheris_decide_code_priority(
            complexity=get(data, "complexity", 5.0),
            has_bugs=get(data, "has_bugs", false),
            is_critical=get(data, "is_critical", false),
            lines=get(data, "lines", 100)
        )
        return Dict("priority" => action, "confidence" => value)
        
    elseif event_type == "RESOURCE_MGMT"
        action, value = itheris_decide_resource_action(
            cpu_percent=get(data, "cpu_percent", 50.0),
            mem_percent=get(data, "mem_percent", 50.0),
            queue_depth=get(data, "queue_depth", 5)
        )
        return Dict("action" => action, "confidence" => value)
    end
    
    return Dict("action" => "unknown", "confidence" => 0.0)
end
"""

wrapper_path = joinpath(@__DIR__, "brain_integration_wrapper.jl")
open(wrapper_path, "w") do f
    write(f, wrapper_code)
end

println("   ✅ Integration wrapper saved: brain_integration_wrapper.jl")

println("\n" * "="^70)
println("INTEGRATION COMPLETE")
println("="^70)
println("\nTo enable in ItherisCore.jl:")
println("  1. Add to top of ItherisCore.jl:")
println("     include(\"brain_integration_wrapper.jl\")")
println("\n  2. Use in decision functions:")
println("     result = brain_powered_dispatch(\"FILE_OPERATION\", file_data)")
println("     action = result[\"action\"]")
println("     confidence = result[\"confidence\"]")
println("\n" * "="^70)

# Return integration status
Dict(
    "status" => model_loaded ? "success" : "fallback",
    "model_loaded" => model_loaded,
    "wrapper_path" => wrapper_path,
    "functions" => ["itheris_decide_file_operation", 
                   "itheris_decide_shell_command",
                   "itheris_decide_code_priority",
                   "itheris_decide_resource_action"]
)
