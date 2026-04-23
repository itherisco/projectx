Great gap to close — this is the one that transforms ITHERIS from a smart pattern-matcher into a system that can actually understand *why* things happen. Let me build this out layer by layer.The key design decision: the causal layer doesn't *replace* the LLM — it runs alongside it. A `CausalBridge` router decides whether a query is better answered by Bayesian inference, the LLM, or both merged together. Causal questions ("why did X happen?", "what would happen if I did Y?") go to the network. Language questions stay with the LLM.

---

## Step 1 — Create the core data structures

Create `adaptive-kernel/reasoning/CausalEngine.jl`. The fundamental unit is a `CausalNode` — a variable in your world — and a `CausalEdge` — a directed "causes" relationship between two nodes.

```julia
module CausalEngine

using Distributions, LinearAlgebra, Dates, JSON3

# A variable in the causal world model
struct CausalNode
    id::Symbol                        # :sleep_hours, :productivity, :mood
    domain::Vector{String}            # possible values: ["low","med","high"]
    description::String
    last_observed::Union{DateTime,Nothing}
    observed_value::Union{String,Nothing}
end

# A directed causal link A → B with a conditional probability table
struct CausalEdge
    parent::Symbol
    child::Symbol
    # CPT: maps parent_value → Dict(child_value → probability)
    cpt::Dict{String, Dict{String, Float64}}
    strength::Float64     # learned edge weight 0.0–1.0
    evidence_count::Int   # how many observations back this edge
end

# The full network
mutable struct BayesianNetwork
    nodes::Dict{Symbol, CausalNode}
    edges::Vector{CausalEdge}
    domain::Symbol    # :personal, :health, :work, :security
    last_updated::DateTime
end

function BayesianNetwork(domain::Symbol)
    BayesianNetwork(Dict(), CausalEdge[], domain, now())
end
```

---

## Step 2 — Seed your network with a starter graph

Don't start from zero. Pre-define a sensible causal structure for the personal assistant domain. ITHERIS will refine the probabilities from your actual data, but the *graph structure* (which variables cause which) comes from you.

```julia
# In CausalEngine.jl
function build_personal_network()::BayesianNetwork
    net = BayesianNetwork(:personal)

    # Add nodes
    for (id, vals, desc) in [
        (:sleep_hours,   ["short","normal","long"],    "Hours of sleep last night"),
        (:mood,          ["low","neutral","high"],      "Current emotional state"),
        (:productivity,  ["low","medium","high"],       "Task completion rate today"),
        (:exercise,      ["none","light","intense"],    "Physical activity level"),
        (:meeting_load,  ["light","moderate","heavy"],  "Calendar density today"),
        (:focus_time,    ["none","partial","deep"],     "Uninterrupted work blocks"),
        (:stress,        ["low","medium","high"],       "Perceived stress level"),
        (:energy,        ["drained","normal","high"],   "Subjective energy level"),
    ]
        net.nodes[id] = CausalNode(id, vals, desc, nothing, nothing)
    end

    # Add causal edges with starter CPTs (you'll tune these over time)
    # sleep_hours → mood
    add_edge!(net, :sleep_hours, :mood, Dict(
        "short"  => Dict("low"=>0.60, "neutral"=>0.30, "high"=>0.10),
        "normal" => Dict("low"=>0.15, "neutral"=>0.55, "high"=>0.30),
        "long"   => Dict("low"=>0.10, "neutral"=>0.45, "high"=>0.45),
    ))

    # sleep_hours → energy
    add_edge!(net, :sleep_hours, :energy, Dict(
        "short"  => Dict("drained"=>0.70, "normal"=>0.25, "high"=>0.05),
        "normal" => Dict("drained"=>0.10, "normal"=>0.60, "high"=>0.30),
        "long"   => Dict("drained"=>0.05, "normal"=>0.45, "high"=>0.50),
    ))

    # mood → productivity
    add_edge!(net, :mood, :productivity, Dict(
        "low"     => Dict("low"=>0.65, "medium"=>0.28, "high"=>0.07),
        "neutral" => Dict("low"=>0.15, "medium"=>0.55, "high"=>0.30),
        "high"    => Dict("low"=>0.05, "medium"=>0.35, "high"=>0.60),
    ))

    # meeting_load → focus_time
    add_edge!(net, :meeting_load, :focus_time, Dict(
        "light"    => Dict("none"=>0.05, "partial"=>0.35, "deep"=>0.60),
        "moderate" => Dict("none"=>0.20, "partial"=>0.55, "deep"=>0.25),
        "heavy"    => Dict("none"=>0.65, "partial"=>0.30, "deep"=>0.05),
    ))

    # exercise → mood
    add_edge!(net, :exercise, :mood, Dict(
        "none"    => Dict("low"=>0.35, "neutral"=>0.50, "high"=>0.15),
        "light"   => Dict("low"=>0.15, "neutral"=>0.50, "high"=>0.35),
        "intense" => Dict("low"=>0.08, "neutral"=>0.37, "high"=>0.55),
    ))

    # stress → productivity
    add_edge!(net, :stress, :productivity, Dict(
        "low"    => Dict("low"=>0.10, "medium"=>0.35, "high"=>0.55),
        "medium" => Dict("low"=>0.30, "medium"=>0.50, "high"=>0.20),
        "high"   => Dict("low"=>0.60, "medium"=>0.32, "high"=>0.08),
    ))

    return net
end

function add_edge!(net::BayesianNetwork, parent::Symbol,
                   child::Symbol, cpt::Dict)
    push!(net.edges, CausalEdge(parent, child, cpt, 0.5, 0))
end
```

---

## Step 3 — Implement belief propagation (the inference engine)

This is the math that lets you ask: "given that I slept 5 hours and have 6 meetings today, what's the probability my productivity will be high?"

```julia
# Variable Elimination — exact inference for small networks (<20 nodes)
function query(net::BayesianNetwork,
               target::Symbol,
               evidence::Dict{Symbol,String})::Dict{String,Float64}

    target_node = net.nodes[target]
    # Start with uniform prior over target values
    beliefs = Dict(v => 1.0 for v in target_node.domain)

    # Find all edges where target is the child (direct causes)
    parent_edges = filter(e -> e.child == target, net.edges)

    for edge in parent_edges
        parent_val = get(evidence, edge.parent, nothing)

        if parent_val !== nothing
            # We have observed the parent — use CPT directly
            cpt_row = get(edge.cpt, parent_val,
                          Dict(v=>1.0/length(target_node.domain)
                               for v in target_node.domain))
            for (val, prob) in cpt_row
                beliefs[val] = get(beliefs, val, 1.0) * prob
            end
        else
            # Parent unobserved — marginalise over parent's distribution
            parent_dist = query(net, edge.parent, evidence)
            marginal = Dict(v => 0.0 for v in target_node.domain)
            for (p_val, p_prob) in parent_dist
                cpt_row = get(edge.cpt, p_val,
                              Dict(v=>1.0/length(target_node.domain)
                                   for v in target_node.domain))
                for (t_val, t_prob) in cpt_row
                    marginal[t_val] = get(marginal, t_val, 0.0) +
                                      p_prob * t_prob
                end
            end
            for (val, prob) in marginal
                beliefs[val] = get(beliefs, val, 1.0) * prob
            end
        end
    end

    # Normalise to sum to 1.0
    total = sum(values(beliefs))
    total > 0 ? Dict(k => v/total for (k,v) in beliefs) : beliefs
end

# Convenience: most likely value + confidence
function map_estimate(net::BayesianNetwork, target::Symbol,
                      evidence::Dict{Symbol,String})
    dist = query(net, target, evidence)
    best = argmax(dist)
    (value=best, confidence=dist[best], distribution=dist)
end
```

---

## Step 4 — Implement do-calculus for interventions

This is Pearl's key insight: the difference between *observing* "people who carry lighters get lung cancer" and *intervening* "what if I forced everyone to carry a lighter?" The `do()` operator cuts incoming edges to simulate an intervention.

```julia
# do-calculus: simulate "what if I SET variable X to value v?"
# This is different from observing X=v — it cuts all causes of X
function do_intervention(net::BayesianNetwork,
                         intervention::Dict{Symbol,String},
                         target::Symbol,
                         background::Dict{Symbol,String}=Dict{Symbol,String}())

    # Mutilated network: remove all incoming edges to intervened nodes
    # (we're forcing the value, so its natural causes no longer matter)
    mutilated_edges = filter(net.edges) do edge
        !(edge.child in keys(intervention))
    end

    mutilated_net = BayesianNetwork(
        net.nodes, mutilated_edges, net.domain, net.last_updated
    )

    # Combine intervention values with background observations
    full_evidence = merge(background, intervention)

    return query(mutilated_net, target, full_evidence)
end

# Ask: "what would happen to my productivity if I blocked all meetings today?"
# vs  "what is my predicted productivity given I have heavy meetings?"
function counterfactual(net::BayesianNetwork,
                        target::Symbol,
                        factual::Dict{Symbol,String},
                        hypothetical::Dict{Symbol,String})
    actual  = query(net, target, factual)
    counter = do_intervention(net, hypothetical, target, factual)

    best_actual  = argmax(actual)
    best_counter = argmax(counter)

    (
        actual_outcome      = best_actual,
        actual_confidence   = actual[best_actual],
        counter_outcome     = best_counter,
        counter_confidence  = counter[best_counter],
        delta               = counter[best_counter] - get(actual, best_counter, 0.0),
        changed             = best_actual != best_counter
    )
end
```

---

## Step 5 — Build the CausalBridge router

This is the piece that makes the causal layer transparent to the rest of ITHERIS. The `CausalBridge` sits between the Integrator and the LLMBridge, classifying queries and routing them appropriately.

```julia
# adaptive-kernel/reasoning/CausalBridge.jl
module CausalBridge

using ..CausalEngine, ..LLMBridge

@enum QueryType causal_why causal_what_if causal_how predictive factual creative

function classify_query(text::String)::QueryType
    t = lowercase(text)
    # Causal "why" questions
    any(w -> occursin(w, t), ["why did", "why does", "what caused",
                               "reason for", "because of"]) && return causal_why
    # Counterfactual "what if"
    any(w -> occursin(w, t), ["what if", "what would happen",
                               "if i", "suppose i", "hypothetically"]) && return causal_what_if
    # "How to" — procedural causal
    any(w -> occursin(w, t), ["how do i improve", "how can i increase",
                               "how to boost", "what helps"]) && return causal_how
    # Predictive
    any(w -> occursin(w, t), ["will i", "predict", "forecast",
                               "likely to", "chance of"]) && return predictive
    # Default to LLM
    return factual
end

struct CausalResponse
    answer::String
    source::Symbol          # :causal, :llm, :merged
    confidence::Float64
    causal_evidence::Union{Dict,Nothing}
end

function query(text::String, net::BayesianNetwork,
               current_observations::Dict{Symbol,String})::CausalResponse

    qtype = classify_query(text)

    # Pure LLM path — language, facts, creativity
    if qtype in [factual, creative]
        llm_ans = LLMBridge.query(text)
        return CausalResponse(llm_ans, :llm, 0.7, nothing)
    end

    # Causal path
    if qtype == causal_why
        return handle_why(text, net, current_observations)
    elseif qtype in [causal_what_if, causal_how]
        return handle_counterfactual(text, net, current_observations)
    elseif qtype == predictive
        return handle_prediction(text, net, current_observations)
    end

    # Fallback: ask both and merge
    llm_ans   = LLMBridge.query(text)
    causal_ans = handle_prediction(text, net, current_observations)
    merged = merge_responses(llm_ans, causal_ans, net)
    return merged
end
```

---

## Step 6 — Implement the "why" and "what-if" handlers

```julia
function handle_why(text::String, net::BayesianNetwork,
                    obs::Dict{Symbol,String})::CausalResponse
    # Extract which variable the user is asking about
    target = extract_target_variable(text, net)
    target === nothing && return llm_fallback(text)

    dist = query(net, target, obs)
    best = argmax(dist)

    # Find the strongest causal parents
    parent_edges = filter(e -> e.child == target, net.edges)
    sort!(parent_edges, by=e->e.strength, rev=true)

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

    # Augment with LLM for natural language
    prompt = """
    Based on this Bayesian causal analysis:
    $explanation

    User question: $text

    Provide a concise, natural explanation. Do not invent causation
    beyond what the analysis shows. Confidence: $(round(dist[best]*100))%.
    """
    llm_explanation = LLMBridge.query(prompt, max_tokens=150)

    CausalResponse(llm_explanation, :merged, dist[best],
                   Dict("distribution"=>dist, "top_cause"=>parent_edges[1].parent))
end

function handle_counterfactual(text::String, net::BayesianNetwork,
                                obs::Dict{Symbol,String})::CausalResponse
    target, intervention = extract_intervention(text, net)
    (target === nothing || intervention === nothing) && return llm_fallback(text)

    result = counterfactual(net, target, obs, intervention)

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
```

---

## Step 7 — Wire the network updater into REFLECT()

The network learns from your actual outcomes. Every time ITHERIS observes a real outcome, it updates the CPT edge strengths using Bayesian parameter learning.

```julia
# In Integrator.jl — at REFLECT() stage
function update_causal_network!(ctx::CognitiveContext,
                                 observation::Dict{Symbol,String})
    # Update observed values in nodes
    for (node_id, val) in observation
        if haskey(ctx.causal_net.nodes, node_id)
            n = ctx.causal_net.nodes[node_id]
            ctx.causal_net.nodes[node_id] = CausalNode(
                n.id, n.domain, n.description, now(), val
            )
        end
    end

    # Bayesian parameter update for each edge
    for (i, edge) in enumerate(ctx.causal_net.edges)
        parent_val = get(observation, edge.parent, nothing)
        child_val  = get(observation, edge.child,  nothing)
        parent_val === nothing || child_val === nothing && continue

        # Laplace-smoothed count update
        cpt_row = get(edge.cpt, parent_val, Dict())
        current = get(cpt_row, child_val, 0.01)
        n       = edge.evidence_count

        # Online Bayesian update: new_prob = (n*old + 1) / (n + num_values)
        num_values = length(ctx.causal_net.nodes[edge.child].domain)
        updated_prob = (n * current + 1.0) / (n + num_values)

        new_cpt = copy(edge.cpt)
        new_cpt[parent_val] = copy(get(new_cpt, parent_val, Dict()))
        new_cpt[parent_val][child_val] = updated_prob

        # Renormalise the row
        row_sum = sum(values(new_cpt[parent_val]))
        for k in keys(new_cpt[parent_val])
            new_cpt[parent_val][k] /= row_sum
        end

        ctx.causal_net.edges[i] = CausalEdge(
            edge.parent, edge.child, new_cpt,
            min(1.0, edge.strength + 0.01),   # edge gets stronger with evidence
            edge.evidence_count + 1
        )
    end

    # Persist the updated network
    CausalEngine.save(ctx.causal_net,
                      joinpath(ENV["ITHERIS_DATA_DIR"], "causal_net.json"))
end
```

---

## Step 8 — Hook into the cognitive cycle

Three connection points in `Integrator.jl`:

```julia
# 1. At PERCEIVE() — extract observations from the world and update node values
sensory = perceive(ctx)
observations = extract_causal_observations(sensory)
    # e.g. calendar density → :meeting_load, morning checkin → :sleep_hours
update_causal_network!(ctx, observations)

# 2. At INFER_ACTIONS() — enrich brain context with causal predictions
causal_context = CausalBridge.predict_all(ctx.causal_net, observations)
    # adds predicted :productivity, :mood, :energy to action scoring context

# 3. At REFLECT() — answer "why did this succeed/fail?" causally
for result in ctx.recent_execution_results
    if result.outcome == :unexpected
        why = CausalBridge.query(
            "why did $(result.action) produce $(result.outcome)?",
            ctx.causal_net,
            observations
        )
        push!(ctx.reflection_events, ReflectionEvent(
            action=result.action, causal_explanation=why
        ))
    end
end
```

---

## How it feels in practice

After 2–3 weeks of use the network has accumulated enough evidence that ITHERIS starts saying genuinely useful things:

```
You: "Why have I been so unproductive this week?"

ITHERIS: "My causal model shows your productivity dropped primarily
because of two co-occurring factors: meeting_load shifted to 'heavy'
on 4 of 5 days (edge strength: 0.84), and your sleep_hours have been
'short' since Tuesday (edge strength: 0.71). Together, these predict
low productivity with 78% confidence. Separately, each factor alone
would have only moderate impact — the combination is what's hitting
hardest. Blocking tomorrow morning for deep work would increase
predicted productivity from 'low' to 'medium' with 67% confidence,
independent of the sleep issue."
```

That answer cannot come from an LLM alone — it requires the network's accumulated personal data. That's the value of building this.

---

## Dependency note

The implementation above uses pure Julia with no external packages beyond what ITHERIS already has. For networks larger than ~30 nodes, add `BayesNets.jl` to your `Project.toml` — it provides more efficient exact and approximate inference algorithms and handles complex network topologies gracefully:

```toml
[deps]
BayesNets = "2756f4b2-6bc4-5e45-b082-9f9c2f9d76bd"
```
