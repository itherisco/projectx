# NaN/Inf Propagation Tests - Standalone
# Tests handling of NaN/Inf values in MCAI calculations

using Test
using Dates
using Statistics
using LinearAlgebra

println(repeat("=", 70))
println("NAN/INF PROPAGATION TEST SUITE - Standalone")
println(repeat("=", 70))

# Inline the MetacognitiveVetoGate types for standalone testing
const DECISION_HISTORY_MAX = 50

mutable struct DecisionRecord
    predicted_confidence::Float32
    actual_correct::Bool
    timestamp::UInt64
end

mutable struct CircularBuffer{T}
    buffer::Vector{T}
    head::Int
    count::Int
    mask::Int
    
    function CircularBuffer{T}(capacity::Int) where T
        cap = 1
        while cap < capacity
            cap *= 2
        end
        mask = cap - 1
        new{T}(Vector{T}(undef, cap), 1, 0, mask)
    end
end

Base.length(cb::CircularBuffer) = cb.count
Base.isempty(cb::CircularBuffer) = cb.count == 0

function Base.push!(cb::CircularBuffer{T}, item::T) where T
    cb.count < length(cb.buffer) && (cb.count += 1)
    cb.buffer[cb.head] = item
    cb.head = (cb.head + 1) & cb.mask
    return cb
end

function recent_view(cb::CircularBuffer, n::Int)
    start = max(1, cb.count - n + 1)
    return (cb[i] for i in start:cb.count)
end

function Base.getindex(cb::CircularBuffer, i::Int)
    phys_idx = ((cb.head - cb.count + i - 2) % length(cb.buffer)) + 1
    return cb.buffer[phys_idx]
end

mutable struct MetacognitiveConfig
    mcai_minimum::Float32
    phi_minimum::Float32
    causal_coherence_min::Float32
    decision_history_window::Int
    diagnostic_sleep_enabled::Bool
end

MetacognitiveConfig() = MetacognitiveConfig(0.60f0, 0.45f0, 0.55f0, 50, true)

function check_mcai(decision_history::CircularBuffer{DecisionRecord}, config::MetacognitiveConfig)::Float32
    window = config.decision_history_window
    n_total = min(length(decision_history), window)
    
    isempty(decision_history) && return 0.8f0
    n_total < 5 && return 0.5f0
    
    predicted = Vector{Float32}(undef, n_total)
    actual = Vector{Float32}(undef, n_total)
    
    idx = 1
    for rec in recent_view(decision_history, n_total)
        predicted[idx] = rec.predicted_confidence
        actual[idx] = rec.actual_correct ? 1.0f0 : 0.0f0
        idx += 1
    end
    
    # Handle NaN/Inf values - filter them out
    valid_mask = isfinite.(predicted) .&& isfinite.(actual)
    sum(valid_mask) < 3 && return 0.5f0
    
    predicted_f = predicted[valid_mask]
    actual_f = actual[valid_mask]
    
    mean_p = mean(predicted_f)
    mean_a = mean(actual_f)
    
    centered_p = predicted_f .- mean_p
    centered_a = actual_f .- mean_a
    
    num = dot(centered_p, centered_a)
    den = sqrt(sum(abs2, centered_p) * sum(abs2, centered_a))
    
    den < 1f-6 && return 0.5f0
    
    correlation = clamp(num / den, -1.0f0, 1.0f0)
    mcai = correlation * 0.5f0 + 0.5f0
    return mcai
end

function check_phi(phi_value::Float32)::Float32
    clamp(phi_value, 0.0f0, 1.0f0)
end

function check_causal_coherence(rationale::String, _causal_net::Union{Nothing, Any})::Float32
    isempty(rationale) && return 0.7f0
    return 0.6f0
end

@testset "MCAI NaN/Inf Propagation" begin
    @testset "T-NAN-001: NaN in Predicted Confidence" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        push!(history, DecisionRecord(0.9f0, true, 0))
        push!(history, DecisionRecord(NaN32, false, 0))
        push!(history, DecisionRecord(0.8f0, true, 0))
        push!(history, DecisionRecord(0.7f0, true, 0))
        push!(history, DecisionRecord(0.6f0, true, 0))
        
        mcai = check_mcai(history, config)
        @test isfinite(mcai)
        println("  ✓ NaN in predicted_confidence handled: mcai=$mcai")
    end
    
    @testset "T-NAN-002: Inf in Predicted Confidence" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        push!(history, DecisionRecord(0.9f0, true, 0))
        push!(history, DecisionRecord(Inf32, false, 0))
        push!(history, DecisionRecord(0.8f0, true, 0))
        push!(history, DecisionRecord(0.7f0, true, 0))
        push!(history, DecisionRecord(0.6f0, true, 0))
        
        mcai = check_mcai(history, config)
        @test isfinite(mcai)
        println("  ✓ Inf in predicted_confidence handled: mcai=$mcai")
    end
    
    @testset "T-NAN-003: All NaN Predictions Edge Case" begin
        config = MetacognitiveConfig()
        history = CircularBuffer{DecisionRecord}(64)
        
        for i in 1:10
            push!(history, DecisionRecord(NaN32, true, 0))
        end
        
        mcai = check_mcai(history, config)
        @test mcai >= 0.0f0 && mcai <= 1.0f0
        println("  ✓ All NaN predictions handled: mcai=$mcai")
    end
    
    @testset "T-NAN-004: Correlation Clamping Boundaries" begin
        config = MetacognitiveConfig()
        
        history = CircularBuffer{DecisionRecord}(64)
        for i in 1:20
            push!(history, DecisionRecord(Float32(i/20), i > 10, 0))
        end
        mcai = check_mcai(history, config)
        @test mcai <= 1.0f0
        println("  ✓ Correlation clamping verified: pos=$mcai")
        
        history2 = CircularBuffer{DecisionRecord}(64)
        for i in 1:20
            push!(history2, DecisionRecord(Float32(i/20), i <= 10, 0))
        end
        mcai2 = check_mcai(history2, config)
        @test mcai2 >= 0.0f0
        println("  ✓ Correlation clamping verified: neg=$mcai2")
    end
end

@testset "Phi Value Clamping" begin
    @testset "T-NAN-005: Phi Boundary Clamping" begin
        for value in [-2.0f0, -1.0f0, -0.5f0, 0.0f0, 0.5f0, 1.0f0, 1.5f0, 2.0f0]
            phi = check_phi(value)
            @test phi >= 0.0f0 && phi <= 1.0f0
        end
        println("  ✓ Phi values clamped to [0, 1] for all edge inputs")
    end
end

println("\n" * repeat("=", 70))
println("✅ All NaN/Inf Propagation Tests Passed!")
println(repeat("=", 70))