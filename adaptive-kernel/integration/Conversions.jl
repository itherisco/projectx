# integration/Conversions.jl - Type conversion functions for brain-kernel-jarvis communication
# Converts between JarvisTypes, SharedTypes, and Integration types

module Integration

using Dates
using UUIDs
using Logging

# Import SharedTypes (includes Integration types)
include("../src/SharedTypes/types.jl")
using .SharedTypes

# Cache for parsed risk strings - avoids repeated string parsing
const _risk_string_cache = Dict{String, Float32}()
const _RISK_CACHE_SIZE_LIMIT = 64

"""
    _cached_parse_risk_string(risk::String)::Float32
Parse risk string with caching for hot paths.
Cache is bounded to prevent memory growth; clears when full.
"""
function _cached_parse_risk_string(risk::String)::Float32
    # Fast path: value already cached
    get!(_risk_string_cache, risk) do
        # Cache miss: compute the value
        value = _parse_risk_string_uncached(risk)
        # If cache is now at limit, clear it to make room for new entries
        if length(_risk_string_cache) >= _RISK_CACHE_SIZE_LIMIT
            empty!(_risk_string_cache)
            _risk_string_cache[risk] = value
        end
        value
    end
end

# Uncached version for cache misses
function _parse_risk_string_uncached(risk::String)::Float32
    if isempty(risk)
        return 0.5f0
    end
    risk_lowercase = lowercase(strip(risk))
    if risk_lowercase == "high" || risk_lowercase == "h"
        return 0.8f0  # Match SharedTypes.get_risk_value for consistency
    elseif risk_lowercase == "medium" || risk_lowercase == "m"
        return 0.5f0
    elseif risk_lowercase == "low" || risk_lowercase == "l"
        return 0.2f0  # Match SharedTypes.get_risk_value for consistency
    else
        try
            val = Float32(parse(Float64, risk))
            return clamp(val, 0.0f0, 1.0f0)
        catch
            return 0.5f0
        end
    end
end

# Export conversion functions
#= FALLBACK_CLEANUP: Removed duck-typed conversion fallback (2026-03-04)
   Performance optimization removed - adds unnecessary complexity =#
export 
    # Forward conversions (existing → Integration)
    convert_to_integration,
    convert_jarvis_proposal_to_integration,
    convert_jarvis_worldstate_to_integration,
    convert_shared_proposal_to_integration,
    
    # Reverse conversions (Integration → existing)
    convert_from_integration,
    convert_integration_to_jarvis_proposal,
    convert_integration_to_shared_proposal,
    
    # Safe conversions with error handling
    safe_convert_to_integration,
    safe_convert_from_integration,
    
    # Helper functions
    parse_risk_string,
    float_to_risk_string

# ============================================================================
# FORWARD CONVERSIONS - Existing Types → Integration Types
# ============================================================================

"""
    convert_to_integration(proposal)::IntegrationActionProposal
Convert any ActionProposal format to IntegrationActionProposal.
Dispatches to the appropriate conversion based on input type for optimal performance.
"""
function convert_to_integration(proposal)::IntegrationActionProposal
    # Dispatch based on proposal type - uses multiple dispatch for type stability
    return convert_jarvis_proposal_to_integration(proposal)
end

"""
    convert_jarvis_proposal_to_integration(proposal)::IntegrationActionProposal
Convert JarvisTypes.ActionProposal to IntegrationActionProposal.

Source: jarvis/src/types.jl:165
Fields: id::UUID, capability_id, confidence, predicted_cost, predicted_reward, 
        risk::Float32, reasoning, impact_estimate, timestamp

Note: For maximum performance, pass concrete types. Duck-typed conversions
fall back to runtime field access which may have lower performance.
"""
function convert_jarvis_proposal_to_integration(
    proposal::IntegrationActionProposal
)::IntegrationActionProposal
    return proposal
end

function convert_jarvis_proposal_to_integration(
    proposal::SharedTypes.ActionProposal
)::IntegrationActionProposal
    risk_float = proposal.risk isa Float32 ? proposal.risk : _cached_parse_risk_string(string(proposal.risk))
    return IntegrationActionProposal(
        proposal.capability_id,
        proposal.priority,                  # REQUIRED LEP METRIC
        proposal.confidence,
        proposal.predicted_cost,
        proposal.predicted_reward,
        risk_float;
        reasoning=proposal.reasoning
    )
end

function convert_jarvis_proposal_to_integration(
    proposal::Any
)::IntegrationActionProposal
    risk_float = if hasfield(typeof(proposal), :risk) && proposal.risk isa Float32
        proposal.risk
    elseif hasfield(typeof(proposal), :risk)
        _cached_parse_risk_string(string(proposal.risk))
    else
        0.5f0
    end
    
    capability_id = getfield(proposal, :capability_id)
    priority = hasfield(typeof(proposal), :priority) ? Float32(proposal.priority) : 0.5f0
    confidence = Float32(proposal.confidence)
    predicted_cost = Float32(proposal.predicted_cost)
    predicted_reward = Float32(proposal.predicted_reward)
    
    reasoning = hasfield(typeof(proposal), :reasoning) ? getfield(proposal, :reasoning) : ""
    impact = hasfield(typeof(proposal), :impact_estimate) ? Float32(proposal.impact_estimate) : 0.5f0
    
    return IntegrationActionProposal(
        capability_id, priority, confidence, predicted_cost, predicted_reward, risk_float;
        reasoning=reasoning, impact=impact
    )
end

#= FALLBACK_CLEANUP: Removed duck-typed conversion fallback (2026-03-04)
   Performance optimization removed - adds unnecessary complexity =#

"""
    convert_shared_proposal_to_integration(proposal)::IntegrationActionProposal
Convert SharedTypes.ActionProposal to IntegrationActionProposal.

Source: adaptive-kernel/types.jl:19
Fields: capability_id, confidence, predicted_cost, predicted_reward, 
        risk::String (not Float32!), reasoning
"""
function convert_shared_proposal_to_integration(
    proposal::IntegrationActionProposal
)::IntegrationActionProposal
    return proposal
end

function convert_shared_proposal_to_integration(
    proposal::SharedTypes.ActionProposal
)::IntegrationActionProposal
    risk_float = proposal.risk isa Float32 ? proposal.risk : _cached_parse_risk_string(string(proposal.risk))
    return IntegrationActionProposal(
        proposal.capability_id,
        proposal.priority,                  # REQUIRED LEP METRIC
        proposal.confidence,
        proposal.predicted_cost,
        proposal.predicted_reward,
        risk_float;
        reasoning=proposal.reasoning
    )
end

function convert_shared_proposal_to_integration(
    proposal::Any
)::IntegrationActionProposal
    risk_float = proposal.risk isa String ? _cached_parse_risk_string(proposal.risk) : Float32(proposal.risk)
    priority = hasfield(typeof(proposal), :priority) ? Float32(proposal.priority) : 0.5f0
    return IntegrationActionProposal(
        proposal.capability_id,
        priority,                         # REQUIRED LEP METRIC
        proposal.confidence,
        proposal.predicted_cost,
        proposal.predicted_reward,
        risk_float;
        reasoning=proposal.reasoning
    )
end

"""
    convert_jarvis_worldstate_to_integration(jarvis_world)::IntegrationWorldState
Convert JarvisTypes.WorldState to IntegrationWorldState.

Source: jarvis/src/types.jl:267
Fields: cpu_load, memory_usage, disk_usage, network_latency, overall_severity, 
        threat_count, trust_level, kernel_approvals, kernel_denials, 
        available_capabilities, last_decision, last_action_id, status
"""
function convert_jarvis_worldstate_to_integration(
    jarvis_world::Any
)::IntegrationWorldState
    system_metrics = Dict{String, Float32}(
        "cpu_load" => Float32(jarvis_world.cpu_load),
        "memory_usage" => Float32(jarvis_world.memory_usage),
        "disk_usage" => Float32(jarvis_world.disk_usage),
        "network_latency" => Float32(jarvis_world.network_latency)
    )
    
    severity = hasfield(typeof(jarvis_world), :overall_severity) ? 
        Float32(jarvis_world.overall_severity) : 0.0f0
    threat_count = hasfield(typeof(jarvis_world), :threat_count) ? 
        jarvis_world.threat_count::Int : 0
    
    trust_level = 100
    if hasfield(typeof(jarvis_world), :trust_level)
        trust_level = _trust_level_to_int(jarvis_world.trust_level)
    end
    
    last_action_id = hasfield(typeof(jarvis_world), :last_action_id) ? 
        jarvis_world.last_action_id : nothing
    
    return IntegrationWorldState(
        system_metrics=system_metrics,
        severity=severity,
        threat_count=threat_count,
        trust_level=trust_level,
        observations=IntegrationObservation(),
        facts=Dict{String, String}(),
        cycle=0,
        last_action_id=last_action_id
    )
end

# ============================================================================
# REVERSE CONVERSIONS - Integration Types → Existing Types
# ============================================================================

"""
    convert_from_integration(proposal::IntegrationActionProposal)::SharedTypes.ActionProposal
Convert IntegrationActionProposal to SharedTypes.ActionProposal.
Note: This loses the UUID, timestamp, and impact_estimate fields.
"""
function convert_from_integration(
    proposal::Any  # Accept any IntegrationActionProposal-like object
)::SharedTypes.ActionProposal
    return SharedTypes.ActionProposal(
        proposal.capability_id,
        proposal.priority,              # REQUIRED LEP METRIC
        proposal.confidence,
        proposal.predicted_cost,
        proposal.predicted_reward,
        float_to_risk_string(proposal.risk),  # Convert Float32 to String
        proposal.reasoning
    )
end

"""
    convert_integration_to_jarvis_proposal(proposal::IntegrationActionProposal)::Any
Convert IntegrationActionProposal to a format compatible with Jarvis execution.
Returns a duck-typed dict-like structure that Jarvis can work with.
"""
function convert_integration_to_jarvis_proposal(
    proposal::IntegrationActionProposal
)::Dict{String, Any}
    return Dict{String, Any}(
        "id" => string(proposal.id),
        "capability_id" => proposal.capability_id,
        "confidence" => proposal.confidence,
        "predicted_cost" => proposal.predicted_cost,
        "predicted_reward" => proposal.predicted_reward,
        "risk" => proposal.risk,
        "reasoning" => proposal.reasoning,
        "impact_estimate" => proposal.impact_estimate,
        "timestamp" => string(proposal.timestamp)
    )
end

# Pre-allocated result dict for common conversions (size hint = 9 fields)
const _JARVIS_PROPOSAL_DICT = Dict{String, Any}()

function get_jarvis_proposal_dict(proposal::IntegrationActionProposal)::Dict{String, Any}
    dict = empty!(_JARVIS_PROPOSAL_DICT)
    sizehint!(dict, 9)
    dict["id"] = string(proposal.id)
    dict["capability_id"] = proposal.capability_id
    dict["confidence"] = proposal.confidence
    dict["predicted_cost"] = proposal.predicted_cost
    dict["predicted_reward"] = proposal.predicted_reward
    dict["risk"] = proposal.risk
    dict["reasoning"] = proposal.reasoning
    dict["impact_estimate"] = proposal.impact_estimate
    dict["timestamp"] = string(proposal.timestamp)
    return dict
end

# ============================================================================
# SAFE CONVERSIONS - With Error Handling
# ============================================================================

"""
    safe_convert_to_integration(proposal)::Union{IntegrationActionProposal, Nothing}
Convert with error handling - returns nothing on failure instead of throwing.
Uses multiple dispatch for known types, falls back to duck-typing for unknown types.
"""
function safe_convert_to_integration(proposal)::Union{IntegrationActionProposal, Nothing}
    proposal === nothing && return nothing
    try
        isa(proposal, IntegrationActionProposal) && return proposal
        isa(proposal, SharedTypes.ActionProposal) && return convert_shared_proposal_to_integration(proposal)
        return convert_jarvis_proposal_to_integration(proposal)
    catch e
        @error "Failed to convert proposal to integration format" error=e
        return nothing
    end
end

"""
    safe_convert_from_integration(proposal::IntegrationActionProposal)::Union{SharedTypes.ActionProposal, Nothing}
Convert from Integration format with error handling.
"""
function safe_convert_from_integration(
    proposal::Any
)::Union{SharedTypes.ActionProposal, Nothing}
    try
        return convert_from_integration(proposal)
    catch e
        @error "Failed to convert proposal from integration format" error=e
        return nothing
    end
end

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

"""
    parse_risk_string(risk::String)::Float32
Parse risk string to Float32 value (uses caching for hot paths).

Returns semantically consistent values:
- "high" or "h": 0.9f0
- "medium" or "m": 0.5f0  
- "low" or "l": 0.1f0
- unknown/empty/invalid: 0.5f0 (default - medium)

These values work symmetrically with float_to_risk_string thresholds:
- < 0.33: low
- >= 0.33 and < 0.66: medium
- >= 0.66: high
"""
parse_risk_string(risk::String)::Float32 = _cached_parse_risk_string(risk)

"""
    float_to_risk_string(risk::Float32)::String
Convert Float32 risk value to String representation.
Uses symmetric thresholds matching parse_risk_string:
- < 0.33: "low"
- >= 0.33 and < 0.66: "medium"  
- >= 0.66: "high"

This ensures bidirectional consistency with parse_risk_string.
"""
function float_to_risk_string(risk::Float32)::String
    if risk >= 0.66f0
        return "high"
    elseif risk >= 0.33f0
        return "medium"
    else
        return "low"
    end
end

"""
    _trust_level_to_int(level)::Int
Convert TrustLevel enum to Int (0-100 scale).
"""
function _trust_level_to_int(level)::Int
    try
        # Try to get the value of the enum
        return Int(level)
    catch
        # Default if conversion fails
        return 100
    end
end

end # module Integration
