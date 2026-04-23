"""
CausalBridge.jl - Router between causal and LLM reasoning

This module sits between the Integrator and the LLM layer, classifying queries
and routing them to either:
- Pure causal inference (for "why" and "what if" questions)
- Pure LLM (for language, facts, creativity)
- Both merged (for complex questions requiring both)

The CausalBridge makes the causal layer transparent to the rest of ITHERIS.
"""
module CausalBridge

using ..CausalEngine

export CausalBridge, QueryType, CausalResponse

# =============================================================================
# Query Classification
# =============================================================================

"""
Query type classification enum.
"""
@enum QueryType causal_why causal_what_if causal_how predictive factual creative

"""
Classify a user query to determine which reasoning path to use.
"""
function classify_query(text::String)::QueryType
    t = lowercase(text)

    # Causal "why" questions
    if any(w -> occursin(w, t), ["why did", "why does", "why am i", "why are",
                                   "what caused", "reason for", "because of"])
        return causal_why
    end

    # Counterfactual "what if"
    if any(w -> occursin(w, t), ["what if", "what would happen",
                                   "if i", "suppose i", "hypothetically"])
        return causal_what_if
    end

    # "How to" — procedural causal
    if any(w -> occursin(w, t), ["how do i improve", "how can i increase",
                                   "how to boost", "what helps"])
        return causal_how
    end

    # Predictive
    if any(w -> occursin(w, t), ["will i", "predict", "forecast",
                                   "likely to", "chance of"])
        return predictive
    end

    # Default to LLM
    return factual
end

# =============================================================================
# Response Types
# =============================================================================

"""
Response from CausalBridge.
"""
struct CausalResponse
    answer::String
    source::Symbol          # :causal, :llm, :merged
    confidence::Float64
    causal_evidence::Union{Dict,Nothing}
end

"""
Fallback to LLM when causal path cannot handle the query.
"""
function llm_fallback(text::String)::CausalResponse
    # In production, this would call the actual LLM
    # For now, return a placeholder response
    CausalResponse(
        "I need more information to answer that question. " *
        "This would be answered by the LLM in production.",
        :llm,
        0.5,
        nothing
    )
end

"""
Merge causal and LLM responses for complex queries.
"""
function merge_responses(llm_response::CausalResponse,
                         causal_response::CausalResponse,
                         net::BayesianNetwork)::CausalResponse
    # Prefer causal for factual claims, LLM for natural language
    if causal_response.confidence > 0.7
        return CausalResponse(
            causal_response.answer * "\n\n" *
            "(Augmented: $(llm_response.answer))",
            :merged,
            causal_response.confidence,
            causal_response.causal_evidence
        )
    else
        return CausalResponse(
            llm_response.answer * "\n\n" *
            "(Causal context: $(causal_response.answer))",
            :merged,
            llm_response.confidence,
            causal_response.causal_evidence
        )
    end
end

# =============================================================================
# Query Handlers
# =============================================================================

"""
Extract the target variable from a "why" question.
"""
function extract_target_variable(text::String, net::BayesianNetwork)::Union{Symbol,Nothing}
    t = lowercase(text)

    # Map common phrases to node IDs
    mappings = [
        ("productive" => :productivity),
        ("productivity" => :productivity),
        ("mood" => :mood),
        ("energy" => :energy),
        ("stress" => :stress),
        ("sleep" => :sleep_hours),
        ("focus" => :focus_time),
        ("meeting" => :meeting_load),
        ("exercise" => :exercise),
    ]

    for (phrase, node_id) in mappings
        if occursin(phrase, t) && haskey(net.nodes, node_id)
            return node_id
        end
    end

    # Default to first node if no match
    if !isempty(net.nodes)
        return first(keys(net.nodes))
    end

    return nothing
end

"""
Extract intervention from a counterfactual question.
"""
function extract_intervention(text::String, net::BayesianNetwork)::Tuple{Union{Symbol,Nothing}, Union{Dict{Symbol,String},Nothing}}
    t = lowercase(text)

    # Try to find intervention patterns
    # "what if I [action]?" -> maps to node
    intervention = Dict{Symbol,String}()

    # Check for exercise patterns
    if occursin("exercise", t) || occursin("workout", t)
        if occursin("more", t) || occursin("increase", t)
            intervention[:exercise] = "intense"
        elseif occursin("light", t)
            intervention[:exercise] = "light"
        else
            intervention[:exercise] = "none"
        end
    end

    # Check for sleep patterns
    if occursin("sleep", t)
        if occursin("more", t) || occursin("8", t) || occursin("long", t)
            intervention[:sleep_hours] = "long"
        elseif occursin("less", t) || occursin("5", t) || occursin("short", t)
            intervention[:sleep_hours] = "short"
        else
            intervention[:sleep_hours] = "normal"
        end
    end

    # Check for meeting patterns
    if occursin("meeting", t)
        if occursin("block", t) || occursin("cancel", t) || occursin("no", t)
            intervention[:meeting_load] = "light"
        elseif occursin("heavy", t) || occursin("many", t)
            intervention[:meeting_load] = "heavy"
        else
            intervention[:meeting_load] = "moderate"
        end
    end

    # Check for focus patterns
    if occursin("focus", t) || occursin("deep work", t)
        if occursin("block", t) || occursin("no", t)
            intervention[:focus_time] = "deep"
        else
            intervention[:focus_time] = "partial"
        end
    end

    if isempty(intervention)
        return (nothing, nothing)
    end

    # Determine target (usually the outcome variable)
    target = :productivity  # Default target
    if haskey(intervention, :productivity)
        target = :productivity
    elseif haskey(intervention, :mood)
        target = :mood
    elseif haskey(intervention, :energy)
        target = :energy
    elseif haskey(intervention, :focus_time)
        target = :focus_time
    end

    return (target, intervention)
end

"""
Handle "why" questions - explain causes of observed outcomes.
"""
function handle_why(text::String, net::BayesianNetwork,
                    obs::Dict{Symbol,String})::CausalResponse
    # Extract which variable the user is asking about
    target = extract_target_variable(text, net)
    target === nothing && return llm_fallback(text)

    dist = CausalEngine.query(net, target, obs)
    best = argmax(dist)

    # Find the strongest causal parents
    parent_edges = CausalEngine.get_strongest_causes(net, target, obs)

    explanation = if isempty(parent_edges)
        "No strong causal factors identified for $(target) in my current model."
    else
        top = parent_edges[1]
        obs_val = get(obs, top.parent, "unknown")
        "The strongest causal factor for $(target) is $(top.parent) " *
        "(edge strength: $(round(top.strength, digits=2))). " *
        "Current observed value: $(obs_val). " *
        "This predicts $(target) = $(best) with " *
        "$(round(dist[best]*100, digits=1))% confidence."
    end

    # In production, augment with LLM for natural language
    # For now, return the causal explanation
    CausalResponse(explanation, :causal, dist[best],
                   Dict("distribution"=>dist, "top_cause"=>parent_edges[1].parent))
end

"""
Handle counterfactual "what if" questions.
"""
function handle_counterfactual(text::String, net::BayesianNetwork,
                                obs::Dict{Symbol,String})::CausalResponse
    target, intervention = extract_intervention(text, net)
    (target === nothing || intervention === nothing) && return llm_fallback(text)

    result = CausalEngine.counterfactual(net, target, obs, intervention)

    summary = if result.changed
        "Intervening on $(keys(intervention)) would change $(target) from " *
        "'$(result.actual_outcome)' to '$(result.counter_outcome)' " *
        "(confidence: $(round(result.counter_confidence*100, digits=1))%)"
    else
        "Even with the proposed intervention, $(target) would likely remain " *
        "'$(result.actual_outcome)' ($(round(result.actual_confidence*100, digits=1))% confidence). " *
        "The intervention has limited causal effect on this outcome."
    end

    CausalResponse(summary, :causal, result.counter_confidence,
                   Dict("result"=>result))
end

"""
Handle predictive questions.
"""
function handle_prediction(text::String, net::BayesianNetwork,
                          obs::Dict{Symbol,String})::CausalResponse
    # Extract target variable
    target = extract_target_variable(text, net)
    target === nothing && return llm_fallback(text)

    dist = CausalEngine.query(net, target, obs)
    best = argmax(dist)

    summary = "Predicted $(target) = $(best) with " *
              "$(round(dist[best]*100, digits=1))% confidence. " *
              "Full distribution: $(dist)"

    CausalResponse(summary, :causal, dist[best],
                   Dict("distribution"=>dist))
end

"""
Handle "how" questions - recommendations for improvement.
"""
function handle_how(text::String, net::BayesianNetwork,
                     obs::Dict{Symbol,String})::CausalResponse
    t = lowercase(text)

    # Determine what the user wants to improve
    target = :productivity
    if occursin("mood", t)
        target = :mood
    elseif occursin("energy", t)
        target = :energy
    elseif occursin("focus", t)
        target = :focus_time
    end

    # Find what influences this target
    parent_edges = CausalEngine.get_strongest_causes(net, target, obs)

    if isempty(parent_edges)
        return llm_fallback(text)
    end

    # Generate recommendations based on strongest causal paths
    recommendations = String[]
    for edge in parent_edges[1:min(3, length(parent_edges))]
        parent_val = get(obs, edge.parent, nothing)

        if parent_val !== nothing
            # Current state
            push!(recommendations, "Your $(edge.parent) is currently $(parent_val). ")
        else
            # Suggest improvement
            push!(recommendations, "Consider improving $(edge.parent) " *
                  "(edge strength: $(round(edge.strength, digits=2))). ")
        end
    end

    summary = "To improve $(target), consider: " * join(recommendations, "\n")

    CausalResponse(summary, :causal, 0.6,
                   Dict("target"=>target, "recommendations"=>recommendations))
end

# =============================================================================
# Main Query Interface
# =============================================================================

"""
Main entry point for CausalBridge queries.
Routes the query to either causal inference, LLM, or both.
"""
function query(text::String, net::BayesianNetwork,
               current_observations::Dict{Symbol,String})::CausalResponse

    qtype = classify_query(text)

    # Pure LLM path — language, facts, creativity
    if qtype in [factual, creative]
        return llm_fallback(text)
    end

    # Causal path
    if qtype == causal_why
        return handle_why(text, net, current_observations)
    elseif qtype in [causal_what_if]
        return handle_counterfactual(text, net, current_observations)
    elseif qtype == causal_how
        return handle_how(text, net, current_observations)
    elseif qtype == predictive
        return handle_prediction(text, net, current_observations)
    end

    # Fallback: ask both and merge
    llm_ans   = llm_fallback(text)
    causal_ans = handle_prediction(text, net, current_observations)
    return merge_responses(llm_ans, causal_ans, net)
end

"""
Predict all target variables given current observations.
This enriches the brain context with causal predictions.
"""
function predict_all(net::BayesianNetwork,
                     observations::Dict{Symbol,String})::Dict{Symbol, Any}
    CausalEngine.predict_all(net, observations)
end

end # module CausalBridge
