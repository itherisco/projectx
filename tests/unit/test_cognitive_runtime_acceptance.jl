using Test
using Dates

ENV["JARVIS_KERNEL_SECRET"] = get(ENV, "JARVIS_KERNEL_SECRET", "test-kernel-secret-for-runtime-acceptance")

state_dir = mktempdir()
ENV["ITHERIS_STATE_DIR"] = state_dir
ENV["ITHERIS_CHECKPOINT_INTERVAL"] = "1"

include("../src/CognitiveRuntime.jl")
using .CognitiveRuntime

@testset "Cognitive Runtime Acceptance" begin
    rt = CognitiveRuntime.create_runtime_state()
    @test rt.cycle_count == 0

    # Run a few cycles without sleeps so tests remain fast.
    CognitiveRuntime.run_cognitive_cycles!(rt, 3; sleep_seconds=0.0)

    stats = CognitiveRuntime.get_integration_stats(rt)
    @test stats["cycles"] >= 3
    @test 0.0 <= stats["brain_ratio"] <= 1.0
    @test stats["learning_attempts"] >= 0
    @test stats["learning_successes"] >= 0

    acceptance = CognitiveRuntime.evaluate_cognitive_acceptance(rt; target_brain_ratio=0.0)
    @test acceptance["brain_ratio_ok"] == true
    @test acceptance["learning_triggered_ok"] == (stats["learning_attempts"] > 0)
    @test acceptance["memory_checkpoint_ok"] == true
end

