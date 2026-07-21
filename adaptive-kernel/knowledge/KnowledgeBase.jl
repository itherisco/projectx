# knowledge/KnowledgeBase.jl - Symbolic Knowledge Base for Neuro-Symbolic Integration
# Provides rule-based reasoning with Prolog-style constraints

module KnowledgeBase

using JSON
using Dates
using UUIDs

export SymbolicKnowledgeBase, Rule, Fact, Constraint, QueryResult,
       add_fact!, add_rule!, add_constraint!, query, check_constraint,
       get_relevant_rules, get_related_facts, update_belief_confidence!,
       check_action_compliance, suggest_actions, serialize_kb, deserialize_kb,
       evolve_rules_from_experience!, extract_facts_from_state, extract_state_symbols_from_vector

# ============================================================================
# RULE AND FACT STRUCTURES
# ============================================================================

"""
    Fact - Represents a known atomic fact
"""
mutable struct Fact
    id::String
    predicate::String
    args::Vector{String}
    confidence::Float32
    source::String
    timestamp::DateTime
    metadata::Dict{String, Any}
end

Fact(predicate::String, args::Vector{String}; confidence::Float32=1.0f0, source::String="explicit", metadata::Dict{String, Any}=Dict()) = 
    Fact(string(uuid4()), predicate, args, confidence, source, now(), metadata)

"""
    Rule - Represents a symbolic rule/axiom
"""
mutable struct Rule
    id::String
    head::String
    body::Vector{String}
    priority::Float32
    enabled::Bool
    created::DateTime
    description::String
end

Rule(head::String, body::Vector{String}; priority::Float32=0.5f0, enabled::Bool=true, description::String="") = 
    Rule(string(uuid4()), head, body, priority, enabled, now(), description)

"""
    Constraint - Safety/security constraint for actions
"""
mutable struct Constraint
    id::String
    action_pattern::String
    condition::String
    severity::Symbol  # :hard, :soft
    message::String
    created::DateTime
end

Constraint(action_pattern::String, condition::String; severity::Symbol=:hard, message::String="") = 
    Constraint(string(uuid4()), action_pattern, condition, severity, message, now())

"""
    QueryResult - Result of querying the knowledge base
"""
struct QueryResult
    query::String
    results::Vector{Dict{String, Any}}
    bindings::Dict{String, String}
    success::Bool
    confidence::Float32
end

# ============================================================================
# KNOWLEDGE BASE STATE
# ============================================================================

mutable struct SymbolicKnowledgeBase
    facts::Vector{Fact}
    rules::Vector{Rule}
    constraints::Vector{Constraint}
    fact_indices::Dict{String, Vector{Int}}
    rule_indices::Dict{String, Vector{Int}}
end

SymbolicKnowledgeBase() = SymbolicKnowledgeBase(Fact[], Rule[], Constraint[], Dict{String, Vector{Int}}(), Dict{String, Vector{Int}}())

# ============================================================================
# FACT MANAGEMENT
# ============================================================================

"""
    add_fact!(kb::SymbolicKnowledgeBase, fact::Fact)
Add a fact to the knowledge base.
"""
function add_fact!(kb::SymbolicKnowledgeBase, fact::Fact)
    push!(kb.facts, fact)
    
    if !haskey(kb.fact_indices, fact.predicate)
        kb.fact_indices[fact.predicate] = Int[]
    end
    push!(kb.fact_indices[fact.predicate], length(kb.facts))
    
    nothing
end

function add_fact!(kb::SymbolicKnowledgeBase, predicate::String, args::Vector{String}; 
                   confidence::Float32=1.0f0, source::String="explicit")
    fact = Fact(predicate, args; confidence=confidence, source=source)
    add_fact!(kb, fact)
end

# ============================================================================
# RULE MANAGEMENT
# ============================================================================

function add_rule!(kb::SymbolicKnowledgeBase, rule::Rule)
    push!(kb.rules, rule)
    
    if !haskey(kb.rule_indices, rule.head)
        kb.rule_indices[rule.head] = Int[]
    end
    push!(kb.rule_indices[rule.head], length(kb.rules))
    
    nothing
end

function add_rule!(kb::SymbolicKnowledgeBase, head::String, body::Vector{String}; 
                    priority::Float32=0.5f0, description::String="")
    rule = Rule(head, body; priority=priority, description=description)
    add_rule!(kb, rule)
end

# ============================================================================
# CONSTRAINT MANAGEMENT
# ============================================================================

function add_constraint!(kb::SymbolicKnowledgeBase, constraint::Constraint)
    push!(kb.constraints, constraint)
    nothing
end

function add_constraint!(kb::SymbolicKnowledgeBase, action_pattern::String, condition::String; 
                         severity::Symbol=:hard, message::String="")
    constraint = Constraint(action_pattern, condition; severity=severity, message=message)
    add_constraint!(kb, constraint)
end

# ============================================================================
# QUERYING
# ============================================================================

function query(kb::SymbolicKnowledgeBase, predicate::String, args::Vector{String})::Vector{Fact}
    results = Fact[]
    
    indices = get(kb.fact_indices, predicate, Int[])
    for idx in indices
        fact = kb.facts[idx]
        if length(fact.args) == length(args)
            push!(results, fact)
        end
    end
    
    return results
end

function query(kb::SymbolicKnowledgeBase, head::String)::Vector{Rule}
    indices = get(kb.rule_indices, head, Int[])
    return [kb.rules[i] for i in indices if kb.rules[i].enabled]
end

# ============================================================================
# CONSTRAINT CHECKING
# ============================================================================

function check_constraint(kb::SymbolicKnowledgeBase, action::String, context::Dict{String, Any})::Tuple{Bool, String}
    for constraint in kb.constraints
        if action_pattern_matches(action, constraint.action_pattern)
            if evaluate_condition(constraint.condition, context)
                return (false, constraint.message)
            end
        end
    end
    return (true, "No constraints violated")
end

function action_pattern_matches(action::String, pattern::String)::Bool
    return occursin(pattern, action) || pattern == "*"
end

function evaluate_condition(condition::String, context::Dict{String, Any})::Bool
    if occursin("memory_usage", condition)
        mem = get(context, "memory_usage", 0.0)
        m = match(r"memory_usage\s*>\s*([\d.]+)", condition)
        if m !== nothing
            threshold = parse(Float64, m.captures[1])
            return mem > threshold
        end
    end
    
    if occursin("cpu_load", condition)
        cpu = get(context, "cpu_load", 0.0)
        m = match(r"cpu_load\s*>\s*([\d.]+)", condition)
        if m !== nothing
            threshold = parse(Float64, m.captures[1])
            return cpu > threshold
        end
    end
    
    return false
end

# ============================================================================
# SYMBOLIC REASONING FOR ACTIONS
# ============================================================================

function check_action_compliance(kb::SymbolicKnowledgeBase, action_proposal::Dict{String, Any})::Tuple{Bool, Float32, Vector{String}}
    action_id = get(action_proposal, "capability_id", get(action_proposal, "action", ""))
    risk_score = get(action_proposal, "risk", get(action_proposal, "risk_score", 0.5f0))
    context = get(action_proposal, "context", Dict{String, Any}())
    
    veto_reasons = String[]
    
    compliant, reason = check_constraint(kb, action_id, context)
    if !compliant
        push!(veto_reasons, reason)
        for constraint in kb.constraints
            if action_pattern_matches(action_id, constraint.action_pattern)
                if constraint.severity == :hard
                    return (false, 1.0f0, veto_reasons)
                end
            end
        end
    end
    
    return (compliant, risk_score, veto_reasons)
end

function suggest_actions(kb::SymbolicKnowledgeBase, goal::String, context::Dict{String, Any})::Vector{Dict{String, Any}}
    suggestions = Dict{String, Any}[]
    
    relevant_rules = Dict{String, Vector{Rule}}()
    for (predicate, indices) in kb.rule_indices
        relevant_rules[predicate] = [kb.rules[i] for i in indices]
    end
    
    for rule in values(relevant_rules)
        for r in rule
            if occursin(string(goal), string(r.head)) || occursin(string(goal), string(r.description))
                push!(suggestions, Dict{String, Any}(
                    "action" => r.head,
                    "confidence" => r.priority,
                    "source" => "rule_$(r.id)",
                    "reasoning" => r.description
                ))
            end
        end
    end
    
    for fact in kb.facts
        if get(fact.metadata, "actionable", false)
            push!(suggestions, Dict{String, Any}(
                "action" => fact.predicate,
                "confidence" => fact.confidence,
                "source" => "fact_$(fact.id)",
                "reasoning" => get(fact.metadata, "justification", "Derived from available facts")
            ))
        end
    end
    
    return suggestions
end

# ============================================================================
# INTEGRATION HELPERS
# ============================================================================

function get_relevant_rules(kb::SymbolicKnowledgeBase, context::Dict{String, Any})::Vector{Rule}
    goal = get(context, "active_goal", "")
    risk_level = get(context, "risk_level", "low")
    
    rules = Rule[]
    if !isempty(goal)
        for rule in kb.rules
            if rule.enabled && (occursin(goal, rule.head) || occursin(goal, rule.description))
                push!(rules, rule)
            end
        end
    end
    
    if risk_level == "high" || risk_level == "critical"
        for constraint in kb.constraints
            if constraint.severity == :hard
                push!(rules, Rule(constraint.action_pattern, [constraint.condition]; 
                                 priority=0.9f0, description="Safety constraint: $(constraint.message)"))
            end
        end
    end
    
    return rules
end

function get_related_facts(kb::SymbolicKnowledgeBase, predicate::String)::Vector{Fact}
    return query(kb, predicate, String[])
end

function update_belief_confidence!(kb::SymbolicKnowledgeBase, predicate::String, delta::Float32)
    indices = get(kb.fact_indices, predicate, Int[])
    for idx in indices
        kb.facts[idx].confidence = clamp(kb.facts[idx].confidence + delta, 0.0f0, 1.0f0)
    end
    nothing
end

# ============================================================================
# RULE EVOLUTION FROM EXPERIENCE
# ============================================================================

"""
    evolve_rules_from_experience!(kb::SymbolicKnowledgeBase, experience::Dict{String, Any})

Evolve symbolic rules based on experience. Rules applicable to the state get their 
priority increased on positive reward, decreased on negative reward.
"""
function evolve_rules_from_experience!(kb::SymbolicKnowledgeBase, experience::Dict{String, Any})
    state = get(experience, "state", Dict{String, Any}())
    reward = Float32(get(experience, "reward", 0.0))
    
    # Extract symbols from state vector
    state_vec = if isa(state, Vector{Float32})
        state
    elseif isa(state, Dict{String, Any})
        Float32[
            get(state, "cpu_load", 0.5)...
            get(state, "memory_usage", 0.5)...
            get(state, "disk_io", 0.3)...
            get(state, "network_latency", 50.0)...
            get(state, "overall_severity", 0.0)...
            0.0...
            0.5...
            0.5...
            0.8...
            0.5...
        ]
    else
        Float32[]
    end
    
    state_symbols = extract_state_symbols_from_vector(state_vec)
    
    applicable_rules = Vector{Rule}()
    for rule in kb.rules
        if rule.enabled
            for sym in state_symbols
                if occursin(sym, rule.head)
                    push!(applicable_rules, rule)
                    break
                end
            end
        end
    end
    
    for rule in applicable_rules
        if reward > 0
            rule.priority = min(1.0f0, rule.priority + 0.05f0)
        else
            rule.priority = max(0.0f0, rule.priority - 0.1f0)
        end
    end
    
    return kb
end

"""
    extract_state_symbols_from_vector(state::Vector{Float32})::Vector{String}

Extract symbolic condition names from state vector based on thresholds.
"""
function extract_state_symbols_from_vector(state::Vector{Float32})::Vector{String}
    symbols = String[]
    length(state) >= 1 && state[1] > 0.8f0 && push!(symbols, "high_cpu_load")
    length(state) >= 2 && state[2] > 0.9f0 && push!(symbols, "memory_pressure")
    length(state) >= 7 && state[7] < 0.3f0 && push!(symbols, "low_energy")
    length(state) >= 6 && state[6] > 0.5f0 && push!(symbols, "threat_detected")
    return symbols
end

"""
    extract_facts_from_state(state::Vector{Float32})::Vector{Fact}

Convert numeric state features to symbolic facts using thresholding.
"""
function extract_facts_from_state(state::Vector{Float32})::Vector{Fact}
    facts = Fact[]
    
    # CPU load facts
    if length(state) >= 1 && state[1] > 0.8f0
        push!(facts, Fact("high_cpu_load", String[]; confidence=state[1]))
    end
    
    # Memory facts
    if length(state) >= 2 && state[2] > 0.9f0
        push!(facts, Fact("memory_pressure", String[]; confidence=state[2]))
    end
    
    # Energy facts (derived from system load)
    if length(state) >= 7
        energy = state[7]
        if energy < 0.3f0
            push!(facts, Fact("low_energy", String[]; confidence=1.0f0 - energy))
        end
    end
    
    # Threat detection
    if length(state) >= 6 && state[6] > 0.5f0
        push!(facts, Fact("threat_detected", String[]; confidence=state[6]))
    end
    
    return facts
end

# ============================================================================
# SERIALIZATION
# ============================================================================

function serialize_kb(kb::SymbolicKnowledgeBase)::String
    data = Dict{String, Any}(
        "facts" => [Dict{String, Any}(
            "predicate" => f.predicate,
            "args" => f.args,
            "confidence" => f.confidence,
            "source" => f.source,
            "timestamp" => string(f.timestamp),
            "metadata" => f.metadata
        ) for f in kb.facts],
        "rules" => [Dict{String, Any}(
            "head" => r.head,
            "body" => r.body,
            "priority" => r.priority,
            "enabled" => r.enabled,
            "description" => r.description
        ) for r in kb.rules],
        "constraints" => [Dict{String, Any}(
            "action_pattern" => c.action_pattern,
            "condition" => c.condition,
            "severity" => string(c.severity),
            "message" => c.message
        ) for c in kb.constraints]
    )
    return JSON.json(data)
end

function deserialize_kb(json::String)::SymbolicKnowledgeBase
    data = JSON.parse(json)
    kb = SymbolicKnowledgeBase()
    
    for fact_data in get(data, "facts", [])
        fact = Fact(
            fact_data["predicate"],
            fact_data["args"],
            Float32(fact_data["confidence"]),
            fact_data["source"],
            DateTime(fact_data["timestamp"]),
            fact_data["metadata"]
        )
        add_fact!(kb, fact)
    end
    
    for rule_data in get(data, "rules", [])
        rule = Rule(
            rule_data["head"],
            rule_data["body"],
            Float32(rule_data["priority"]),
            rule_data["enabled"],
            string(DateTime(2024, 1, 1)),
            rule_data["description"]
        )
        add_rule!(kb, rule)
    end
    
    for constraint_data in get(data, "constraints", [])
        constraint = Constraint(
            constraint_data["action_pattern"],
            constraint_data["condition"],
            Symbol(constraint_data["severity"]),
            constraint_data["message"]
        )
        push!(kb.constraints, constraint)
    end
    
    return kb
end

end # module KnowledgeBase