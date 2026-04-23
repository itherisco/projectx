using Test

include("../sandbox/ExecutionSandbox.jl")
using .ExecutionSandbox

@testset "ExecutionSandbox shell routing" begin
    cfg = default_sandbox_config()
    cfg.timeout_ms = 3000

    @testset "shell path is capability-gated or fail-closed" begin
        out = execute_code_sandbox("echo hello", "shell", cfg)
        @test out.execution_time_ms <= 5000
        @test out.exit_code in (-1, 0, 127)

        # If SafeShell isn't available in this runtime path, sandbox must deny execution.
        if out.exit_code == -1
            @test !isempty(strip(out.stderr))
        end
    end

    @testset "dangerous shell payload is denied" begin
        out = execute_code_sandbox("echo safe; uname -a", "shell", cfg)
        @test out.execution_time_ms <= 5000
        @test out.exit_code != 0
    end
end
