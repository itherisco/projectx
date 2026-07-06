# Test suite for NeuroSymbolicIntegration modules
# Run with: julia --project=. test_neurosymbolic.jl

using Test
using Dates

# Include modules from adaptive-kernel/neuro-symbolic
include("../../adaptive-kernel/neuro-symbolic/NeuralSymbolicTranslator.jl")
include("../../adaptive-kernel/neuro-symbolic/PerceptionPipeline.jl")
include("../../adaptive-kernel/neuro-symbolic/NeuralPatternAnalyzer.jl")
include("../../adaptive-kernel/neuro-symbolic/SymbolicNeuralBridge.jl")
include("../../adaptive-kernel/neuro-symbolic/NeuroSymbolicTrainer.jl")

using .NeuralSymbolicTranslator
using .PerceptionPipeline
using .NeuralPatternAnalyzer
using .SymbolicNeuralBridge
using .NeuroSymbolicTrainer

@testset "NeuralSymbolicTranslator" begin
    @testset "Softmax" begin
        probs = softmax(Float32[1.0, 2.0, 3.0])
        @test length(probs) == 3
        @test sum(probs) ≈ 1.0 atol=1e-6
        @test probs[3] > probs[2] > probs[1]
    end
    
    @testset "Bridge Creation" begin
        bridge = create_neural_symbolic_bridge(["a", "b", "c"], 3)
        @test bridge.embedding_dim == 3
        @test bridge.confidence_threshold == 0.7f0
        @test length(bridge.symbol_space) == 3
    end
    
    @testset "Translation" begin
        bridge = create_neural_symbolic_bridge(["action_a", "action_b", "action_c"])
        
        # High confidence output should generate assertions
        logits = Float32[0.1, 0.8, 0.3]
        attention = Float32[0.5, 1.0, 0.5]
        
        assertions = translate_neural_to_symbolic(bridge, logits, attention)
        @test length(assertions) >= 1  # Should have at least one assertion
    end
    
    @testset "Uncertainty Fusion" begin
        combined = fuse_uncertainties(0.2f0, 0.8f0)
        @test combined >= 0.0f0 && combined <= 1.0f0
    end
end

@testset "PerceptionPipeline" begin
    @testset "System Telemetry Processing" begin
        processor = PerceptualProcessor()
        telemetry = SystemTelemetry(0.5f0, 0.6f0, 0.1f0, 0.2f0, 1.0f0)
        
        features = process_system_telemetry(processor, telemetry)
        @test length(features) == 12
        @test features[1] == 0.5f0  # cpu_load
        @test features[2] == 0.6f0  # memory_usage
    end
    
    @testset "Visual Salience" begin
        prev = Float32[0.1, 0.2, 0.3]
        curr = Float32[0.5, 0.6, 0.7]
        
        salience = compute_visual_salience(prev, curr)
        @test salience >= 0.0f0 && salience <= 1.0f0
    end
    
    @testset "Audio Salience" begin
        salience = compute_audio_salience(0.8f0, 0.2f0)
        @test salience > 0.0f0
    end
end

@testset "NeuralPatternAnalyzer" begin
    @testset "Fact Extraction" begin
        state = Float32[0.9f0, 0.95f0, 0.1f0, 0.1f0, 0.5f0, 0.8f0]
        facts = extract_facts(state)
        
        @test any(f -> f.symbol == :high_cpu_load, facts)
        @test any(f -> f.symbol == :memory_pressure, facts)
    end
    
    @testset "Rule Generation" begin
        # Create mock neural outputs
        outputs = [
            Dict("action" => "analyze", "confidence" => 0.9f0),
            Dict("action" => "protect", "confidence" => 0.85f0),
            Dict("action" => "analyze", "confidence" => 0.88f0)
        ]
        
        rules = extract_rules_from_neural_patterns(outputs)
        @test length(rules) > 0
    end
    
    @testset "Safety Rules from Vetoes" begin
        vetoes = [
            Dict("action" => "rm -rf /", "reason" => "too dangerous")
        ]
        
        rules = generate_safety_rules_from_vetoes(vetoes)
        @test length(rules) == 1
        @test rules[1].head == :forbidden
    end
end

@testset "SymbolicNeuralBridge" begin
    @testset "Prior Computation" begin
        priors = compute_symbolic_priors(Dict{Symbol, Any}[])
        @test length(priors) == 12
    end
    
    @testset "Attention Modulation" begin
        attention_vec = Float32[0.25, 0.25, 0.25, 0.25]
        focused = [:system, :text]
        
        boosted = symbolic_attention_guided(attention_vec, focused)
        @test boosted[3] == attention_vec[3] * 1.5f0  # system channel boosted
        @test boosted[4] == attention_vec[4] * 1.5f0  # text channel boosted
        @test boosted[1] == attention_vec[1]          # visual unchanged
    end
end

@testset "NeuroSymbolicTrainer" begin
    @testset "Consistency Loss" begin
        neural = Dict("confidence" => 0.9f0)
        symbolic = [Dict("symbol" => :analyze, "confidence" => 0.3f0)]
        
        loss = compute_consistency_loss(neural, symbolic, :analyze)
        @test loss.disagreement >= 0.0f0
        @test loss.veto_penalty == 0.0f0  # Not vetoed
    end
    
    @testset "Joint Loss" begin
        config = DEFAULT_TRAINING_CONFIG
        consistency = NeuroSymbolicConsistencyLoss(0.5f0, 0.0f0, 0.0f0)
        
        total = joint_loss_function(config, 0.1f0, 0.2f0, consistency)
        @test total > 0.0f0
    end
end

println("\n✅ All neuro-symbolic tests passed!")