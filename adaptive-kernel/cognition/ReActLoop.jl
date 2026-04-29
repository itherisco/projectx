# ReActLoop.jl - Reasoning-Acting-Observing Loop for ITHERIS
# Chain-of-thought implementation using suprnanollm for ultra-light inference

module ReActLoop

using Dates
using LinearAlgebra

# Import LocalRAG for Retrieve-Before-Reason
include(joinpath(@__DIR__, "..", "rag", "LocalRAG.jl"))
using .LocalRAG

export ReActEngine, run_react_loop, ReasoningStep, ActResult

"""
    ReasoningStep - Represents one step in the ReAct chain
    Type-stable struct with concrete Float32 fields
"""
struct ReasoningStep
    step_number::Int32
    step_type::Symbol  # :reason, :act, :observe
    content::String
    confidence::Float32
    timestamp::Float64  # Unix timestamp for efficiency

    function ReasoningStep(n::Int, t::Symbol, c::String, conf::Float32=0.8f0)
        new(Int32(n), t, c, conf, time())
    end
end

"""
    ActResult - Result of an action execution
"""
struct ActResult
    success::Bool
    output::String
    observations::Vector{String}
    metrics::Dict{Symbol,Float32}
end

"""
    ReActEngine - Chain-of-thought reasoning engine
    Type-stable with concrete field types
"""
mutable struct ReActEngine
    max_iterations::Int32
    current_iteration::Int32
    reasoning_chain::Vector{ReasoningStep}
    rag_index::Union{LocalRAGIndex,Nothing}
    rss_limit_mb::Float32  # 1.2GB hard limit

    function ReActEngine(;max_iter::Int=5, rss_limit::Float32=1200.0f0)
        # Initialize RAG index
        rag = nothing
        try
            rag = LocalRAGIndex(384, max_size=10000)
        catch e
            @warn "Failed to initialize RAG: $e"
        end

        return new(
            Int32(max_iter),
            Int32(0),
            ReasoningStep[],
            rag,
            rss_limit
        )
    end
end

"""
    check_memory_pressure - Verify RSS stays under 1.2GB limit
    Returns true if safe to continue, false if must abort
"""
function check_memory_pressure(engine::ReActEngine)::Bool
    try
        # Read RSS from /proc/self/status
        status = read("/proc/self/status", String)
        for line in split(status, '\n')
            if startswith(line, "VmRSS:")
                # Extract value in kB
                parts = split(line)
                if length(parts) >= 2
                    rss_kb = parse(Float32, parts[2])
                    rss_mb = rss_kb / 1024.0f0

                    if rss_mb > engine.rss_limit_mb
                        @error "🚨 MEMORY LIMIT EXCEEDED: $(rss_mb)MB > $(engine.rss_limit_mb)MB"
                        return false
                    end

                    if rss_mb > engine.rss_limit_mb * 0.8f0
                        @warn "⚠️ Memory pressure: $(rss_mb)MB / $(engine.rss_limit_mb)MB"
                    end

                    return true
                end
            end
        end
    catch e
        @debug "Failed to check memory: $e"
    end

    return true  # Fail-open for safety
end

"""
    retrieve_context - RAG retrieval before reasoning
"""
function retrieve_context(engine::ReActEngine, query::String)::Vector{String}
    if engine.rag_index === nothing
        return String[]
    end

    return retrieve_before_reason(engine.rag_index, query, top_k=3)
end

"""
    reason_step - Generate reasoning using suprnanollm
    Uses ultra-light CPU-only inference with batch_size=1
"""
function reason_step(engine::ReActEngine, query::String, context::Vector{String})::Tuple{String,Float32}
    # Build prompt with retrieved context
    context_str = join(context, "\n---\n")

    prompt = """
Query: $query

Context:
$context_str

Reason step by step:
1. Analyze the query
2. Consider relevant context
3. Determine next action

Reasoning:"""

    # Call SuperNano for inference (placeholder - actual call depends on SuperNano API)
    # For now, return simulated reasoning
    reasoning = "Analyzing: '$query' with $(length(context)) context items."
    confidence = 0.85f0

    # Store in reasoning chain
    step = ReasoningStep(
        Int(engine.current_iteration) + 1,
        :reason,
        reasoning,
        confidence
    )
    push!(engine.reasoning_chain, step)

    return (reasoning, confidence)
end

"""
    act_step - Execute determined action
"""
function act_step(engine::ReActEngine, reasoning::String)::ActResult
    # Parse action from reasoning (simplified)
    action = "analyze"  # Default action

    if occursin("scan", lowercase(reasoning))
        action = "port_scan"
    elseif occursin("help", lowercase(reasoning))
        action = "get_help"
    end

    # Execute action (simulated)
    output = "Executing action: $action"
    observations = String["Action $action initiated"]
    metrics = Dict{Symbol,Float32}(:latency_ms=>10.0f0, :confidence=>0.85f0)

    step = ReasoningStep(
        Int(engine.current_iteration) + 1,
        :act,
        output,
        0.9f0
    )
    push!(engine.reasoning_chain, step)

    return ActResult(true, output, observations, metrics)
end

"""
    observe_step - Observe action results
"""
function observe_step(engine::ReActEngine, result::ActResult)::String
    observation = "Observed: $(result.output). Success: $(result.success)"

    step = ReasoningStep(
        Int(engine.current_iteration) + 1,
        :observe,
        observation,
        result.metrics[:confidence]
    )
    push!(engine.reasoning_chain, step)

    return observation
end

"""
    run_react_loop - Execute full ReAct cycle
    REASON → ACT → OBSERVE → (repeat until complete or max_iter)
"""
function run_react_loop(engine::ReActEngine, query::String)::Dict{String,Any}
    # Phase 1: RETRIEVE (before reasoning)
    context = retrieve_context(engine, query)

    @info "🔍 ReAct: Retrieved $(length(context)) context items"

    # Phase 2-4: REASON → ACT → OBSERVE loop
    final_answer = ""

    while engine.current_iteration < engine.max_iterations
        # Check memory pressure
        if !check_memory_pressure(engine)
            final_answer = "ABORTED: Memory limit exceeded"
            break
        end

        # REASON
        reasoning, confidence = reason_step(engine, query, context)
        @info "🤔 [$(engine.current_iteration+1)] Reason: $reasoning (conf: $confidence)"

        # Check if we have enough confidence to answer
        if confidence > 0.9f0 && engine.current_iteration > 0
            final_answer = reasoning
            break
        end

        # ACT
        result = act_step(engine, reasoning)
        @info "⚡ [$(engine.current_iteration+1)] Act: $(result.output)"

        # OBSERVE
        observation = observe_step(engine, result)
        @info "👁️  [$(engine.current_iteration+1)] Observe: $observation"

        # Update context with observation for next iteration
        push!(context, observation)

        engine.current_iteration += Int32(1)
    end

    if isempty(final_answer)
        final_answer = "Max iterations ($(engine.max_iterations)) reached"
    end

    # Save reasoning chain
    if engine.rag_index !== nothing
        save_reasoning_chain(
            ReActChain(query, context, max_steps=Int(engine.max_iterations))
        )
    end

    return Dict{String,Any}(
        "query" => query,
        "answer" => final_answer,
        "iterations" => Int(engine.current_iteration),
        "reasoning_chain" => engine.reasoning_chain,
        "context_used" => context
    )
end

# Type-stable chain struct for serialization
struct ReActChain
    query::String
    context::Vector{String}
    max_steps::Int
end

end # module
