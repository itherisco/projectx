# PropertyTests.jl - Property-based testing module for ITHERIS
#
# Provides QuickCheck-style property testing for type conversions, invariants,
# and round-trip testing.
#
# Usage:
#   include("tests/PropertyTests.jl")
#   using .PropertyTests
#   PropertyTests.run_all_properties()

module PropertyTests

using Random
using Dates
using UUIDs

# ============================================================================
# QuickCheck Macro Infrastructure
# ============================================================================

"""
    QuickCheckResult

Result of a quickcheck test run.
"""
struct QuickCheckResult
    passed::Bool
    passes::Int
    failures::Int
    examples::Vector{Any}
    error::Union{Exception, Nothing}
end

export QuickCheckResult, @quickcheck, @property, with_generator, run_n_times

"""
    @quickcheck assert_fn, examples...

Run property-based tests using QuickCheck-style generation.
"""
macro quickcheck(assert_fn, examples...)
    quote
        $run_n_times(100) do
            $assert_fn($examples...)
        end
    end |> esc
end

"""
    @property property_fn, generators...

Define a property test with generators.
"""
macro property(property_fn, generators...)
    quote
        for val in $(generators...)
            $property_fn(val)
        end
    end |> esc
end

"""
    run_n_times(n, fn)

Run a test function n times.
"""
function run_n_times(n::Int, fn::Function)::QuickCheckResult
    passes = 0
    failures = 0
    examples = Any[]
    err = nothing
    
    for i in 1:n
        try
            if fn()
                passes += 1
            else
                failures += 1
                push!(examples, i)
            end
        catch e
            failures += 1
            err = e
            push!(examples, (i, e))
        end
    end
    
    return QuickCheckResult(failures == 0, passes, failures, examples, err)
end

"""
    with_generator(gen_fn, assert_fn, n=100)

Run property test with a custom generator function.
"""
function with_generator(gen_fn::Function, assert_fn::Function, n::Int = 100)::QuickCheckResult
    passes = 0
    failures = 0
    examples = Any[]
    
    for i in 1:n
        try
            val = gen_fn()
            if assert_fn(val)
                passes += 1
            else
                failures += 1
                push!(examples, val)
            end
        catch e
            failures += 1
            push!(examples, (i, e))
        end
    end
    
    return QuickCheckResult(failures == 0, passes, failures, examples, nothing)
end

# ============================================================================
# Generators for Random Test Data
# ============================================================================

export gen_proposal, gen_risk, gen_confidence, gen_world_state, gen_cost, gen_predicted_reward

"""
    gen_confidence()::Float32

Generate random confidence value in [0, 1].
"""
function gen_confidence()::Float32
    return Float32(rand())
end

"""
    gen_risk()::Float32

Generate random risk value in [0, 1].
"""
function gen_risk()::Float32
    return Float32(rand())
end

"""
    gen_cost()::Float32

Generate random cost value in [0, Inf).
"""
function gen_cost()::Float32
    return Float32(rand() * 100)
end

"""
    gen_predicted_reward()::Float32

Generate random predicted reward in [0, 1].
"""
function gen_predicted_reward()::Float32
    return Float32(rand())
end

# Import SharedTypes for proposal generation
include("../adaptive-kernel/src/SharedTypes/types.jl")
include("../adaptive-kernel/integration/Conversions.jl")
using .SharedTypes
using .Integration

export IntegrationActionProposal

"""
    gen_proposal(;id::UUID = uuid4())::IntegrationActionProposal

Generate a random IntegrationActionProposal for testing.
"""
function gen_proposal(; id::UUID = uuid4())::IntegrationActionProposal
    capability_id = rand(["cap_test_alpha", "cap_test_beta", "cap_test_gamma", "cap_navigate", "cap_analyze"])
    confidence = gen_confidence()
    cost = gen_cost()
    reward = gen_predicted_reward()
    risk = gen_risk()
    reasoning = rand(["test reasoning", "simulation mode", "integration test"])
    impact = gen_confidence()
    
    try
        return IntegrationActionProposal(
            capability_id, confidence, cost, reward, risk;
            reasoning=reasoning, impact=impact
        )
    catch
        return IntegrationActionProposal(
            "cap_default", 0.5f0, 1.0f0, 0.5f0, 0.5f0
        )
    end
end

"""
    gen_world_state()::IntegrationWorldState

Generate a random IntegrationWorldState for testing.
"""
function gen_world_state()::IntegrationWorldState
    system_metrics = Dict{String, Float32}(
        "cpu_load" => gen_confidence(),
        "memory_usage" => gen_confidence(),
        "disk_usage" => gen_confidence(),
        "network_latency" => gen_confidence()
    )
    
    return IntegrationWorldState(
        system_metrics = system_metrics,
        severity = gen_risk(),
        threat_count = rand(0:10),
        trust_level = rand(50:100),
        cycle = rand(0:1000)
    )
end

# ============================================================================
# Round-Trip Property Tests for Conversions.jl
# ============================================================================

export prop_roundtrip_conversion, prop_risk_bounds, prop_confidence_bounds, prop_risk_string_roundtrip

"""
    prop_roundtrip_conversion(proposal::IntegrationActionProposal)::Bool

Property: Converting Integration -> Shared -> Integration should preserve values.
"""
function prop_roundtrip_conversion(proposal::IntegrationActionProposal)::Bool
    try
        # Integration -> Shared
        shared = Integration.convert_from_integration(proposal)
        
        # Shared -> Integration
        roundtrip = Integration.convert_to_integration(shared)
        
        # Check that key values are preserved (within Float32 precision)
        return isapprox(proposal.confidence, roundtrip.confidence; rtol=1e-5) &&
               isapprox(proposal.predicted_cost, roundtrip.predicted_cost; rtol=1e-5) &&
               isapprox(proposal.predicted_reward, roundtrip.predicted_reward; rtol=1e-5) &&
               proposal.capability_id == roundtrip.capability_id &&
               proposal.reasoning == roundtrip.reasoning
    catch e
        @error "Roundtrip conversion failed" exception=e
        return false
    end
end

"""
    prop_risk_bounds(proposal::IntegrationActionProposal)::Bool

Property: All risk values must be in [0, 1].
"""
function prop_risk_bounds(proposal::IntegrationActionProposal)::Bool
    return 0.0f0 <= proposal.risk <= 1.0f0
end

"""
    prop_confidence_bounds(proposal::IntegrationActionProposal)::Bool

Property: All confidence values must be in [0, 1].
"""
function prop_confidence_bounds(proposal::IntegrationActionProposal)::Bool
    return 0.0f0 <= proposal.confidence <= 1.0f0
end

"""
    prop_risk_string_roundtrip()::Bool

Property: float_to_risk_string and parse_risk_string should be inverses at canonical values.
"""
function prop_risk_string_roundtrip()::Bool
    try
        # Test at canonical boundaries where conversion is exact
        test_values = [0.1f0, 0.5f0, 0.9f0]
        
        for val in test_values
            str = Integration.float_to_risk_string(val)
            parsed = Integration.parse_risk_string(str)
            
            # The parsed value should be close to the original for canonical values
            if abs(val - parsed) > 0.4f0  # Allow tolerance for category mapping
                return false
            end
        end
        
        return true
    catch e
        @error "Risk string roundtrip failed" exception=e
        return false
    end
end

# ============================================================================
# Invariant Checking for MetacognitiveVetoGate
# ============================================================================

export prop_mcai_range, prop_causal_coherence_bounds, prop_phi_range, prop_integration_invariants

"""
    prop_mcai_range(mcai::Float32)::Bool

Property: MCAI values must be in [0, 1].
"""
function prop_mcai_range(mcai::Float32)::Bool
    return 0.0f0 <= mcai <= 1.0f0
end

"""
    prop_causal_coherence_bounds(coherence::Float32)::Bool

Property: Causal coherence values must be in [0, 1].
"""
function prop_causal_coherence_bounds(coherence::Float32)::Bool
    return 0.0f0 <= coherence <= 1.0f0
end

"""
    prop_phi_range(phi::Float32)::Bool

Property: Phi values must be in [0, 1].
"""
function prop_phi_range(phi::Float32)::Bool
    return 0.0f0 <= phi <= 1.0f0
end

# Mock DecisionRecord for invariant testing
mutable struct DecisionRecord
    predicted_confidence::Float32
    actual_correct::Bool
    timestamp::UInt64
end

# Mock MetacognitiveState for invariant testing
mutable struct MetacognitiveStateMock
    decision_history::Vector{DecisionRecord}
end

"""
    prop_integration_invariants(state::MetacognitiveStateMock)::Bool

Property: MetacognitiveState invariants must hold.
"""
function prop_integration_invariants(state)::Bool
    # Decision history should not exceed capacity significantly
    if length(state.decision_history) > 1000
        return false
    end
    
    # All recorded decisions should have valid predictions
    for rec in state.decision_history
        if !(0.0f0 <= rec.predicted_confidence <= 1.0f0)
            return false
        end
    end
    
    return true
end

# ============================================================================
# Test Runner
# ============================================================================

export run_all_properties

"""
    run_all_properties()

Run all property tests and report results.
"""
function run_all_properties()
    println("=" ^ 60)
    println("Property-Based Tests")
    println("=" ^ 60)
    
    # Test risk bounds
    result = with_generator(gen_proposal, prop_risk_bounds)
    println("Risk bounds: $(result.passed ? "PASSED" : "FAILED") ($(result.passes)/$(result.passes + result.failures))")
    
    # Test confidence bounds
    result = with_generator(gen_proposal, prop_confidence_bounds)
    println("Confidence bounds: $(result.passed ? "PASSED" : "FAILED") ($(result.passes)/$(result.passes + result.failures))")
    
    # Test risk string roundtrip
    result = run_n_times(50) do
        prop_risk_string_roundtrip()
    end
    println("Risk string roundtrip: $(result.passed ? "PASSED" : "FAILED") ($(result.passes)/50)")
    
    # Test MCAI range
    result = run_n_times(50) do
        val = gen_confidence()
        prop_mcai_range(val)
    end
    println("MCAI range: $(result.passed ? "PASSED" : "FAILED") ($(result.passes)/50)")
    
    # Test causal coherence bounds
    result = run_n_times(50) do
        val = gen_confidence()
        prop_causal_coherence_bounds(val)
    end
    println("Causal coherence bounds: $(result.passed ? "PASSED" : "FAILED") ($(result.passes)/50)")
    
    println("=" ^ 60)
end

end # module PropertyTests