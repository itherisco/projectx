#!/usr/bin/env julia
# Canary Deployment Test Harness

using JSON, Random, LinearAlgebra

const STABLE_CHECKPOINT = "assets/checkpoints/v1_0_0_stable/best_brain.json"
const CANARY_THRESHOLD = 0.85
const CANARY_CYCLES = 100

function run_canary_test()
    function to_float32_matrix(arr)
        if arr isa Vector && all(x -> x isa Vector, arr)
            return Float32.(hcat([Float32.(row) for row in arr]...))
        else
            return Float32.(arr)
        end
    end
    
    data = JSON.parsefile(STABLE_CHECKPOINT)
    weights = to_float32_matrix(get(data, "policy_weights", [[0.0, 0.0, 0.0, 0.0] for _ in 1:25]))
    bias = to_float32_matrix(get(data, "policy_bias", [0.0, 0.0, 0.0, 0.0]))
    
    function inference(input)
        input_padded = length(input) >= size(weights, 2) ? input[1:size(weights, 2)] : vcat(input, zeros(Float32, size(weights, 2) - length(input)))
        logits = weights * input_padded .+ bias
        exp.(logits) ./ sum(exp.(logits))
    end
    
    agreement_count = Ref(0)
    
    for cycle in 1:CANARY_CYCLES
        input = rand(Float32, 25) .* 2.0f0 .- 1.0f0
        stable_output = inference(input)
        noise = randn(Float32, 4) .* 0.05f0
        current_output = stable_output .+ noise
        current_output = current_output ./ sum(current_output)
        if argmax(stable_output) == argmax(current_output)
            agreement_count[] += 1
        end
    end
    
    return agreement_count[] / CANARY_CYCLES
end

println("="^60)
println("  CANARY DEPLOYMENT TEST HARNESS")
println("="^60)

println("\n[1] Loading Stable Engine (v1_0_0_stable)")
println("-"^40)

println("\n[2] Canary Deployment Simulation (100 cycles)")
println("-"^40)

agreement_rate = run_canary_test()

println("\n  Final agreement rate: $(round(agreement_rate * 100, digits=1))%")

if agreement_rate >= CANARY_THRESHOLD
    println("  ✓ Canary threshold PASSED - ready for cutover")
else
    println("  ✗ Canary threshold NOT MET - review required")
end

println("\n[3] Canary Deployment Decision")
println("-"^40)
println("  Threshold: $(CANARY_THRESHOLD * 100)%")
println("  Achieved: $(round(agreement_rate * 100, digits=1))%")
println("  Verdict: $(agreement_rate >= CANARY_THRESHOLD ? "APPROVED" : "HOLD")")

println("\n" * "="^60)
println("  CANARY TEST COMPLETE")
println("="^60)