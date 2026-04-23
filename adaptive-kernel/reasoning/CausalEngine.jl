"""
CausalEngine.jl - Core causal reasoning and Bayesian network inference

This module provides the foundational data structures and algorithms for causal
reasoning in ITHERIS. It implements:
- CausalNode: Variables in the causal world model
- CausalEdge: Directed causal relationships with CPTs
- BayesianNetwork: The full causal graph
- query(): Belief propagation / variable elimination inference
- do_intervention(): Pearl's do-calculus for interventions
- counterfactual(): What-if analysis

The causal layer runs alongside the LLM, enabling ITHERIS to answer "why" and
"what if" questions that require accumulated personal data.
"""
module CausalEngine
export CausalNode, CausalEdge, BayesianNetwork

using Dates
using JSON3

# =============================================================================
# Core Data Structures
# =============================================================================

"""
A variable in the causal world model.
"""
struct CausalNode
    id::Symbol                        # :sleep_hours, :productivity, :mood
    domain::Vector{String}            # possible values: ["low","med","high"]
    description::String
    last_observed::Union{DateTime,Nothing}
    observed_value::Union{String,Nothing}
end

"""
A directed causal link A → B with a conditional probability table.
"""
struct CausalEdge
    parent::Symbol
    child::Symbol
    # CPT: maps parent_value => Dict(child_value => probability)
    cpt::Dict{String, Dict{String, Float64}}
    strength::Float64     # learned edge weight 0.0–1.0
    evidence_count::Int   # how many observations back this edge
end

"""
The full Bayesian network for a domain.
"""
mutable struct BayesianNetwork
    nodes::Dict{Symbol, CausalNode}
    edges::Vector{CausalEdge}
    domain::Symbol    # :personal, :health, :work, :security
    last_updated::DateTime
end

function BayesianNetwork(domain::Symbol)
    BayesianNetwork(Dict(), CausalEdge[], domain, now())
end

# =============================================================================
# Network Construction
# =============================================================================

"""
Add a causal edge to the network.
"""
function add_edge!(net::BayesianNetwork, parent::Symbol,
                   child::Symbol, cpt::Dict)
    push!(net.edges, CausalEdge(parent, child, cpt, 0.5, 0))
end

"""
Build the starter personal assistant causal network.
This provides a sensible default graph structure that ITHERIS will refine
from actual data over time.
"""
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

# =============================================================================
# Belief Propagation - Variable Elimination Inference
# =============================================================================

"""
Query the network for the probability distribution over a target variable,
given evidence about other variables.

This implements Variable Elimination for exact inference in small networks.
"""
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

"""
Convenience: get the most likely value and confidence for a target.
"""
function map_estimate(net::BayesianNetwork, target::Symbol,
                      evidence::Dict{Symbol,String})
    dist = query(net, target, evidence)
    best = argmax(dist)
    (value=best, confidence=dist[best], distribution=dist)
end

# =============================================================================
# Do-Calculus - Interventions
# =============================================================================

"""
Simulate "what if I SET variable X to value v?"

This is Pearl's key insight: the difference between *observing* "people who
carry lighters get lung cancer" and *intervening* "what if I forced everyone
to carry a lighter?" The do() operator cuts incoming edges to simulate an
intervention.
"""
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

"""
Compare factual vs counterfactual outcomes.
"""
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

# =============================================================================
# Network Learning - CPT Updates
# =============================================================================

"""
Update the network from observations (called at REFLECT stage).
This implements Bayesian parameter learning with Laplace smoothing.
"""
function update_from_observations!(net::BayesianNetwork,
                                   observation::Dict{Symbol,String})
    # Update observed values in nodes
    for (node_id, val) in observation
        if haskey(net.nodes, node_id)
            n = net.nodes[node_id]
            net.nodes[node_id] = CausalNode(
                n.id, n.domain, n.description, now(), val
            )
        end
    end

    # Bayesian parameter update for each edge
    for (i, edge) in enumerate(net.edges)
        parent_val = get(observation, edge.parent, nothing)
        child_val  = get(observation, edge.child,  nothing)
        parent_val === nothing || child_val === nothing && continue

        # Laplace-smoothed count update
        cpt_row = get(edge.cpt, parent_val, Dict())
        current = get(cpt_row, child_val, 0.01)
        n       = edge.evidence_count

        # Online Bayesian update: new_prob = (n*old + 1) / (n + num_values)
        num_values = length(net.nodes[edge.child].domain)
        updated_prob = (n * current + 1.0) / (n + num_values)

        new_cpt = copy(edge.cpt)
        new_cpt[parent_val] = copy(get(new_cpt, parent_val, Dict()))
        new_cpt[parent_val][child_val] = updated_prob

        # Renormalise the row
        row_sum = sum(values(new_cpt[parent_val]))
        for k in keys(new_cpt[parent_val])
            new_cpt[parent_val][k] /= row_sum
        end

        net.edges[i] = CausalEdge(
            edge.parent, edge.child, new_cpt,
            min(1.0, edge.strength + 0.01),   # edge gets stronger with evidence
            edge.evidence_count + 1
        )
    end

    net.last_updated = now()
end

# =============================================================================
# Persistence
# =============================================================================

"""
Save the network to JSON for persistence.
"""
function save(net::BayesianNetwork, filepath::String)
    data = Dict(
        "domain" => string(net.domain),
        "last_updated" => string(net.last_updated),
        "nodes" => Dict(),
        "edges" => Dict()
    )

    for (id, node) in net.nodes
        data["nodes"][string(id)] = Dict(
            "domain" => node.domain,
            "description" => node.description,
            "last_observed" => node.last_observed !== nothing ? string(node.last_observed) : nothing,
            "observed_value" => node.observed_value
        )
    end

    for (i, edge) in enumerate(net.edges)
        data["edges"][string(i)] = Dict(
            "parent" => string(edge.parent),
            "child" => string(edge.child),
            "cpt" => edge.cpt,
            "strength" => edge.strength,
            "evidence_count" => edge.evidence_count
        )
    end

    open(filepath, "w") do f
        JSON3.write(f, data)
    end
end

"""
Load the network from JSON.
"""
function load(filepath::String)::BayesianNetwork
    data = JSON3.read(filepath, Dict)

    domain = Symbol(data["domain"])
    net = BayesianNetwork(domain)

    for (id_str, node_data) in data["nodes"]
        id = Symbol(id_str)
        net.nodes[id] = CausalNode(
            id,
            node_data["domain"],
            node_data["description"],
            node_data["last_observed"] !== nothing ? DateTime(node_data["last_observed"]) : nothing,
            node_data["observed_value"]
        )
    end

    for (i_str, edge_data) in data["edges"]
        push!(net.edges, CausalEdge(
            Symbol(edge_data["parent"]),
            Symbol(edge_data["child"]),
            edge_data["cpt"],
            edge_data["strength"],
            edge_data["evidence_count"]
        ))
    end

    net.last_updated = DateTime(data["last_updated"])
    net
end

# =============================================================================
# Utility Functions
# =============================================================================

"""
Get all nodes that could influence the target variable (recursive parents).
"""
function get_all_causal_parents(net::BayesianNetwork, target::Symbol)::Set{Symbol}
    parents = Set{Symbol}()
    to_process = [target]

    while !isempty(to_process)
        current = pop!(to_process)
        for edge in net.edges
            if edge.child == current
                push!(parents, edge.parent)
                push!(to_process, edge.parent)
            end
        end
    end

    return parents
end

"""
Get the strongest causal factors for a target variable.
"""
function get_strongest_causes(net::BayesianNetwork, target::Symbol,
                              evidence::Dict{Symbol,String})::Vector{CausalEdge}
    parent_edges = filter(e -> e.child == target, net.edges)
    sort!(parent_edges, by=e->e.strength, rev=true)
    parent_edges
end

"""
Predict all target variables given current observations.
"""
function predict_all(net::BayesianNetwork,
                     observations::Dict{Symbol,String})::Dict{Symbol, Dict{String, Float64}}
    predictions = Dict{Symbol, Dict{String, Float64}}()

    for (node_id, node) in net.nodes
        if node_id ∉ keys(observations)
            predictions[node_id] = query(net, node_id, observations)
        end
    end

    predictions
end

end # module CausalEngine
