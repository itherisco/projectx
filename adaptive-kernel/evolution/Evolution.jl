# Evolution.jl - Evolution Module for Genuine Self-Modification
#
# This module provides the safety infrastructure for self-modification:
# 1. ModuleProposal - Define what the Evolution agent can propose
# 2. StaticAnalyzer - Static analysis before anything runs
# 3. SandboxRunner - Process isolation with hard timeout
# 4. BenchmarkHarness - A/B comparison with historical data
# 5. SafetyVerifier - Sovereignty compliance checks
# 6. PromotionGate - Human approval UI
# 7. Promoter - Hot-swap with 48-hour shadow period
#
# Safety Design Principles:
# - The sandbox is a completely separate Julia process
# - No shared memory, no filesystem access beyond temp directory
# - Hard execution budget enforced by OS, not by the module being tested
# - Five hard gates before any new code touches the live system:
#   1. Static analysis
#   2. OS-level process isolation
#   3. Benchmarking against real historical data
#   4. Safety verification
#   5. Explicit human approval

module Evolution

# Export all submodules
export ModuleProposal, StaticAnalyzer, SandboxRunner, BenchmarkHarness, SafetyVerifier, PromotionGate, Promoter

# Load submodules (relative to this file)
include("ModuleProposal.jl")
include("StaticAnalyzer.jl")
include("SandboxRunner.jl")
include("BenchmarkHarness.jl")
include("SafetyVerifier.jl")
include("PromotionGate.jl")
include("Promoter.jl")

end # module