#!/usr/bin/env julia
# enable_self_improvement.jl - Initialize and enable autonomous self-improvement

using Pkg
Pkg.activate(dirname(@__DIR__))

# Ensure required packages are available
try
    using Parameters
    using JSON
    using UUIDs
    using Statistics
    using LinearAlgebra
    using Dates
    using Random
    using Logging
catch
    @info "Installing required packages..."
    Pkg.add("Parameters")
    Pkg.add("JSON")
    Pkg.add("UUIDs")
    using Parameters
    using JSON
    using UUIDs
    using Statistics
    using LinearAlgebra
    using Dates
    using Random
    using Logging
end

# Import required modules
include(joinpath(@__DIR__, "SelfImprovementEngine.jl"))
include(joinpath(@__DIR__, "BayesianHyperparameterTuner.jl"))
include(joinpath(@__DIR__, "HardwareDeploymentVerifier.jl"))
include(joinpath(@__DIR__, "SovereignWatchdog.jl"))

using .SelfImprovementEngine
using .BayesianHyperparameterTuner
using .HardwareDeploymentVerifier
using .SovereignWatchdog

println("="^70)
println("ITHERIS Autonomous Self-Improvement Initialization")
println("="^70)

# Stage 5: Hardware Deployment Verification
println("\n[1/5] Running Hardware Deployment Verification...")

verification_config = VerificationConfig()
verification = run_deployment_verification(verification_config)

# Assert verification passed (fail-closed safety)
try
    assert_deployment_verified(verification)
    println("   ✅ Hardware deployment verified - System ready for sovereign autonomy")
catch e
    println("   ❌ Hardware deployment verification FAILED")
    println("   Error: $e")
    println("\n⚠️  Cannot enable self-improvement without verified hardware deployment.")
    println("   Fix the issues above and re-run this script.")
    exit(1)
end

# Save verification report for audit trail
verification_report_path = joinpath(dirname(@__DIR__), "deployment_verification_report.json")
save_verification_results(verification, verification_report_path)
println("   📁 Verification report saved: $verification_report_path")

# Configure Self-Improvement Engine
println("\n[2/5] Configuring Self-Improvement Engine...")

config = SelfImprovementConfig(
    enabled = true,
    max_proposals_per_day = 50,
    min_confidence = 0.85,
    analysis_interval_seconds = 300.0,  # 5 minutes
    enable_pruning = true,
    enable_hyperparameter_tuning = true,
    enable_refactoring = true,
    min_entropy_for_pruning = 0.3,
    max_inference_cost_increase = 0.05,  # 5% max increase
    hyperparameter_bounds = Dict(
        :learning_rate => (0.0001, 0.1),
        :dropout_rate => (0.0, 0.5),
        :batch_size => (16, 256),
        :hidden_dim => (64, 1024),
        :num_layers => (1, 8)
    )
)

# Create and enable the engine
engine = create_engine(config)
enable_engine()

status = get_engine_status()
println("   ✅ Engine enabled: $(status[:enabled])")
println("   📊 Max proposals/day: $(status[:max_proposals])")
println("   🎯 Min confidence: 0.85")
println("   🔧 Features: Pruning=$(config.enable_pruning), HP_Tuning=$(config.enable_hyperparameter_tuning), Refactoring=$(config.enable_refactoring)")

# Configure Bayesian Hyperparameter Tuner
println("\n[3/5] Configuring Bayesian Hyperparameter Tuner...")

tuner_config = BayesianTunerConfig(
    enabled = true,
    slow_path_interval = 73.5,  # ~73.5 seconds (10000 metabolic ticks)
    min_entropy = 0.3,
    max_entropy = 4.5,
    acquisition_function = :ei,  # Expected Improvement
    max_iterations = 50,
    convergence_threshold = 1e-4,
    xi = 0.01,
    verbose = true
)

tuner_state = create_tuner_state(tuner_config)

println("   ✅ Tuner enabled: $(tuner_config.enabled)")
println("   ⏱️  Slow path interval: $(tuner_config.slow_path_interval)s")
println("   🎯 Entropy bounds: [$(tuner_config.min_entropy), $(tuner_config.max_entropy)]")
println("   📈 Acquisition function: $(tuner_config.acquisition_function)")
println("   🔁 Max iterations: $(tuner_config.max_iterations)")

# Initialize first architecture analysis
println("\n[4/5] Performing initial architecture analysis...")

initial_metrics = analyze_architecture()
println("   📊 Initial metrics captured:")
println("      - Gradient norm: $(round(initial_metrics.gradient_norm, digits=4))")
println("      - Entropy: $(round(initial_metrics.entropy, digits=4))")
println("      - Latency: $(round(initial_metrics.latency_ms, digits=2))ms")
println("      - Memory: $(round(initial_metrics.memory_mb, digits=2))MB")
println("      - Inference cost: $(round(initial_metrics.inference_cost, digits=6))")

# Generate initial proposals
println("\n[5/5] Generating initial self-improvement proposals...")

proposals = propose_modification(initial_metrics)

if isempty(proposals)
    println("   ℹ️  No proposals generated (system may already be optimized)")
else
    println("   📝 Generated $(length(proposals)) proposals:")
    for (i, p) in enumerate(proposals)
        println("      $(i). $(p.proposal_type): $(p.description)")
        println("         Expected reward: $(round(p.expected_reward * 100, digits=1))%")
        println("         Risk score: $(round(p.risk_score * 100, digits=1))%")
        println("         Priority: $(round(p.priority, digits=3))")
    end
end

println("\n" * "="^70)
println("✅ Self-Improvement System Active")
println("="^70)
println("\n🔄 The system will now:")
println("   • Analyze architecture every $(config.analysis_interval_seconds)s")
println("   • Generate up to $(config.max_proposals_per_day) proposals per day")
println("   • Run Bayesian optimization every $(tuner_config.slow_path_interval)s")
println("   • Validate all changes through Warden (LEP Veto Equation)")
println("   • Gradually apply approved modifications (max 10% change)")
println("\n📊 Current status:")
println("   Engine enabled: $(status[:enabled])")
println("   System stable: $(status[:is_stable])")
println("   Proposals today: $(status[:proposals_today])/$(status[:max_proposals])")
println("\n⚠️  Safety constraints:")
println("   • Risk threshold: 0.01 (hard veto)")
println("   • Test coverage required: 94%")
println("   • Daily proposal limit: 50")
println("   • Min confidence: 85%")
println("\n" * "="^70)

# Save state for monitoring
state_file = joinpath(dirname(@__DIR__), "self_improvement_state.json")
tuner_status = BayesianHyperparameterTuner.get_tuner_status(tuner_state)
open(state_file, "w") do f
    # Convert Inf to null for JSON compatibility
    tuner_status_safe = Dict{Symbol, Any}()
    for (k, v) in tuner_status
        tuner_status_safe[k] = (v == Inf || v == -Inf) ? nothing : v
    end
    write(f, JSON.json(Dict(
        :initialized => true,
        :timestamp => string(now()),
        :engine_status => status,
        :tuner_status => tuner_status_safe,
        :initial_metrics => Dict(
            :gradient_norm => initial_metrics.gradient_norm,
            :entropy => initial_metrics.entropy,
            :latency_ms => initial_metrics.latency_ms,
            :memory_mb => initial_metrics.memory_mb,
            :inference_cost => initial_metrics.inference_cost
        ),
        :proposals_generated => length(proposals)
    )))
end
println("📁 State saved to: $state_file")

println("\n🚀 Self-improvement engine ready. The system will optimize continuously.")
println("💡 Use 'include(\"autonomy/enable_self_improvement.jl\")' to re-initialize.")
