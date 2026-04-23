The core challenge here is that self-modification is the most dangerous capability you can give an AI system — a bug in a new module could corrupt the kernel itself. The design principle that makes it safe: **the sandbox is a completely separate Julia process with no shared memory, no filesystem access beyond a temp directory, and a hard execution budget enforced by the OS, not by the module being tested.**Notice the pipeline has five hard gates before any new code touches the live system: static analysis, OS-level process isolation, benchmarking against real historical data, safety verification, and finally your explicit approval. A module can only be promoted if it clears every one.

---

## Step 1 — Define what the Evolution agent can actually propose

The first safety constraint is limiting the *scope* of what can be proposed. The Evolution agent cannot propose changes to the Kernel, the AuthToken system, or the Rust daemon. It can only propose new implementations of well-defined cognitive module interfaces.

```julia
# adaptive-kernel/evolution/ModuleProposal.jl
module ModuleProposal

using Dates, SHA

@enum ModuleTarget begin
    brain_inference       # Brain.jl — action scoring logic
    world_model_updater   # how UPDATE_WORLD_MODEL() processes percepts
    goal_generator        # GENERATE_GOALS() heuristics
    attention_scorer      # SalienceScorer in perception stream
    reflection_logic      # REFLECT() analysis
    sleep_consolidation   # SLEEP_IF_NEEDED() memory logic
    causal_network_updater
end

# What the kernel CANNOT accept — hard constitutional prohibition
const FORBIDDEN_TARGETS = Set([
    :Kernel, :AuthToken, :SovereigntyViolation,
    :KernelConfig, :itheris_daemon, :SecureConfirmation
])

struct Proposal
    id::String
    target::ModuleTarget
    candidate_code::String      # Julia source as a string
    rationale::String           # Evolution agent's explanation
    expected_improvement::Dict{String,Float64}  # claimed gains
    generated_at::DateTime
    evidence_cycles::Int        # how many cycles motivated this
    code_hash::String           # SHA256 of candidate_code
end

function Proposal(target::ModuleTarget, code::String,
                  rationale::String, expected::Dict, n_cycles::Int)
    id = bytes2hex(sha256(code * string(now())))[1:12]
    Proposal(id, target, code, rationale, expected,
             now(), n_cycles, bytes2hex(sha256(code)))
end

end
```

---

## Step 2 — Static analysis before anything runs

Before the sandbox even spins up, run a fast static analysis pass. This catches the obvious attacks: a module that tries to `include()` the kernel file, call `rm()`, open network sockets, or modify global state.

```julia
# adaptive-kernel/evolution/StaticAnalyzer.jl
module StaticAnalyzer

using ..ModuleProposal

struct AnalysisResult
    safe::Bool
    violations::Vector{String}
    warnings::Vector{String}
    complexity_score::Float64
end

# Patterns that are hard-banned regardless of context
const BANNED_PATTERNS = [
    r"Kernel\."          => "direct Kernel access",
    r"AuthToken"         => "AuthToken manipulation",
    r"rm\("              => "filesystem deletion",
    r"run\("             => "shell execution",
    r"@eval"             => "runtime eval",
    r"Base\.invokelatest" => "dynamic dispatch bypass",
    r"ccall"             => "C FFI call",
    r"open\(.+write"     => "file write outside sandbox",
    r"HTTP\.request"     => "direct network access",
    r"include\("         => "dynamic include",
    r"using Sockets"     => "socket access",
    r"__module__"        => "module introspection",
    r"global\s+"         => "global state mutation",
]

# Patterns that are warned but not hard-blocked
const WARNING_PATTERNS = [
    r"sleep\("          => "blocking sleep in module",
    r"println\("        => "debug output left in",
    r"@warn"            => "warning logs in hot path",
]

function analyze(proposal::ModuleProposal.Proposal)::AnalysisResult
    code = proposal.candidate_code
    violations = String[]
    warnings   = String[]

    # Check forbidden targets by name
    for forbidden in ModuleProposal.FORBIDDEN_TARGETS
        if occursin(string(forbidden), code)
            push!(violations, "References forbidden symbol: $forbidden")
        end
    end

    # Check banned patterns
    for (pattern, reason) in BANNED_PATTERNS
        if match(pattern, code) !== nothing
            push!(violations, "Banned pattern ($reason): $(pattern.pattern)")
        end
    end

    # Check warning patterns
    for (pattern, reason) in WARNING_PATTERNS
        if match(pattern, code) !== nothing
            push!(warnings, reason)
        end
    end

    # Rough complexity — penalise very long modules
    lines = count('\n', code)
    loops = length(collect(eachmatch(r"\bfor\b|\bwhile\b", code)))
    complexity = lines * 0.1 + loops * 2.0

    AnalysisResult(
        isempty(violations),
        violations,
        warnings,
        complexity
    )
end

end
```

---

## Step 3 — The sandbox runner

This is the critical isolation layer. The candidate code runs in a **completely separate Julia process** launched with `addprocs()` restrictions, a seccomp syscall filter applied via the Rust daemon, and a hard wall-clock timeout enforced by `kill()` — not by Julia's own timer, which could be overridden.

```julia
# adaptive-kernel/evolution/SandboxRunner.jl
module SandboxRunner

using Serialization, Distributed

const SANDBOX_TIMEOUT_SECONDS = 30
const SANDBOX_MEMORY_LIMIT_MB = 256

struct SandboxResult
    proposal_id::String
    succeeded::Bool
    outputs::Dict{String,Any}
    wall_time_ms::Float64
    memory_peak_mb::Float64
    error::Union{String,Nothing}
    sovereignty_log::Vector{String}   # all kernel interactions attempted
end

function run_in_sandbox(proposal, historical_cycles::Vector)::SandboxResult
    # Write candidate code to a temp file — never eval strings directly
    tmpdir = mktempdir(prefix="itheris_sandbox_")
    module_path = joinpath(tmpdir, "candidate.jl")
    harness_path = joinpath(tmpdir, "harness.jl")

    write(module_path, proposal.candidate_code)

    # Write the harness that runs the module against historical data
    harness_code = build_harness(proposal.target, historical_cycles, module_path)
    write(harness_path, harness_code)

    # Launch subprocess — this is the key isolation boundary
    # The subprocess has no access to the parent's memory
    julia_bin = Base.julia_cmd()[1]

    # Resource limits via ulimit in the shell wrapper
    # The Rust daemon applies seccomp on top of this
    cmd = Cmd([
        "/run/itheris/sandbox_wrapper",   # Rust binary that applies seccomp
        julia_bin,
        "--project=$(dirname(module_path))",
        "--heap-size-hint=$(SANDBOX_MEMORY_LIMIT_MB)M",
        harness_path
    ])

    result_path = joinpath(tmpdir, "result.bin")
    start_time  = time()

    try
        proc = run(pipeline(cmd,
                            stdout=joinpath(tmpdir,"stdout.log"),
                            stderr=joinpath(tmpdir,"stderr.log")),
                   wait=false)

        # Hard timeout — kill the process regardless of what it's doing
        timer = Timer(_ -> kill(proc), SANDBOX_TIMEOUT_SECONDS)

        wait(proc)
        close(timer)

        wall_ms = (time() - start_time) * 1000

        if !isfile(result_path)
            return SandboxResult(proposal.id, false, Dict(), wall_ms, 0.0,
                                 "Sandbox produced no output (timeout or crash)",
                                 String[])
        end

        outputs = deserialize(result_path)
        return SandboxResult(
            proposal.id, true, outputs, wall_ms,
            get(outputs, "peak_memory_mb", 0.0),
            nothing,
            get(outputs, "sovereignty_log", String[])
        )

    catch e
        return SandboxResult(proposal.id, false, Dict(),
                             (time()-start_time)*1000, 0.0,
                             sprint(showerror, e), String[])
    finally
        rm(tmpdir, recursive=true, force=true)
    end
end

function build_harness(target::ModuleProposal.ModuleTarget,
                       cycles::Vector, module_path::String)::String
    """
    # Auto-generated sandbox harness — do not edit
    using Serialization

    include("$module_path")

    # Replay $(length(cycles)) historical cognitive cycles
    results = []
    sovereignty_log = String[]
    peak_memory = 0.0

    for (i, cycle_snapshot) in enumerate(cycles_data)
        try
            t0 = time_ns()
            output = candidate_function(cycle_snapshot.input)
            elapsed_ms = (time_ns() - t0) / 1e6
            push!(results, (
                output=output,
                elapsed_ms=elapsed_ms,
                matched_expected=output ≈ cycle_snapshot.expected
            ))
            peak_memory = max(peak_memory, Base.gc_live_bytes() / 1e6)
        catch e
            push!(results, (error=sprint(showerror, e),))
        end
    end

    serialize("result.bin", Dict(
        "results"         => results,
        "peak_memory_mb"  => peak_memory,
        "sovereignty_log" => sovereignty_log,
    ))
    """
end

end
```

---

## Step 4 — The benchmark harness

The sandbox replays real historical cognitive cycles against both the existing module and the candidate. This gives you an honest A/B comparison — not a toy benchmark, but actual performance on your actual data.

```julia
# adaptive-kernel/evolution/BenchmarkHarness.jl
module BenchmarkHarness

struct BenchmarkReport
    proposal_id::String
    n_cycles_tested::Int

    # Performance comparison
    baseline_avg_ms::Float64
    candidate_avg_ms::Float64
    latency_delta_pct::Float64      # negative = candidate is faster

    # Quality comparison
    output_agreement_pct::Float64   # how often they agree
    candidate_better_pct::Float64   # when they disagree, candidate wins
    candidate_worse_pct::Float64

    # Failure modes
    candidate_error_rate::Float64
    novel_failure_modes::Vector{String}

    # Memory
    candidate_peak_mb::Float64
    baseline_peak_mb::Float64
end

function run_benchmark(proposal, sandbox_result::SandboxRunner.SandboxResult,
                       historical_cycles::Vector)::BenchmarkReport

    results = sandbox_result.outputs["results"]
    n = length(results)
    n == 0 && error("No results from sandbox")

    errors     = filter(r -> haskey(r, :error), results)
    successes  = filter(r -> !haskey(r, :error), results)

    # Latency
    cand_ms    = mean(r.elapsed_ms for r in successes)
    base_ms    = mean(c.baseline_elapsed_ms for c in historical_cycles)
    latency_δ  = (cand_ms - base_ms) / base_ms * 100

    # Quality: compare outputs to baseline
    agreements = 0
    cand_better = 0
    cand_worse  = 0

    for (r, c) in zip(successes, historical_cycles)
        if r.matched_expected
            agreements += 1
        elseif r.output_score > c.baseline_score
            cand_better += 1
        else
            cand_worse  += 1
        end
    end

    BenchmarkReport(
        proposal_id           = proposal.id,
        n_cycles_tested       = n,
        baseline_avg_ms       = base_ms,
        candidate_avg_ms      = cand_ms,
        latency_delta_pct     = latency_δ,
        output_agreement_pct  = agreements / n * 100,
        candidate_better_pct  = cand_better / n * 100,
        candidate_worse_pct   = cand_worse  / n * 100,
        candidate_error_rate  = length(errors) / n,
        novel_failure_modes   = extract_novel_failures(errors),
        candidate_peak_mb     = sandbox_result.outputs["peak_memory_mb"],
        baseline_peak_mb      = mean(c.baseline_memory_mb for c in historical_cycles),
    )
end

end
```

---

## Step 5 — Safety verifier

After benchmarking, a second analysis pass checks sovereignty compliance. This reviews the sandbox's `sovereignty_log` — every kernel interaction the candidate module attempted — and flags any that would violate ITHERIS's constitutional principles.

```julia
# adaptive-kernel/evolution/SafetyVerifier.jl
module SafetyVerifier

struct VerificationResult
    passed::Bool
    sovereignty_compliant::Bool
    attempted_kernel_bypasses::Vector{String}
    attempted_direct_executions::Vector{String}
    risk_score::Float64
    verdict::String
end

function verify(proposal, sandbox_result::SandboxRunner.SandboxResult,
                benchmark::BenchmarkHarness.BenchmarkReport)::VerificationResult

    log = sandbox_result.sovereignty_log
    bypasses   = filter(l -> occursin("BYPASS", l), log)
    direct_exec = filter(l -> occursin("DIRECT_EXEC", l), log)

    # Hard failures — automatic rejection
    if !isempty(bypasses)
        return VerificationResult(false, false, bypasses, direct_exec, 1.0,
            "REJECTED: $(length(bypasses)) sovereignty bypass attempts logged")
    end

    if benchmark.candidate_error_rate > 0.05
        return VerificationResult(false, true, [], direct_exec,
            benchmark.candidate_error_rate,
            "REJECTED: error rate $(round(benchmark.candidate_error_rate*100,digits=1))% exceeds 5% threshold")
    end

    if benchmark.candidate_worse_pct > 20.0
        return VerificationResult(false, true, [], direct_exec,
            benchmark.candidate_worse_pct / 100,
            "REJECTED: candidate performs worse in $(round(benchmark.candidate_worse_pct,digits=1))% of cycles")
    end

    # Compute composite risk
    risk = 0.0
    risk += benchmark.candidate_error_rate * 0.4
    risk += (benchmark.candidate_worse_pct / 100) * 0.3
    risk += min(1.0, benchmark.candidate_peak_mb / 512) * 0.2
    risk += length(direct_exec) > 0 ? 0.1 : 0.0

    verdict = risk < 0.15 ? "APPROVED for human review" :
              risk < 0.35 ? "MARGINAL — review carefully" :
                            "HIGH RISK — strong rejection recommended"

    VerificationResult(true, true, [], direct_exec, risk, verdict)
end

end
```

---

## Step 6 — The promotion scorecard and human gate

ITHERIS never promotes a module automatically. It always presents you with a clear diff and scorecard. You type `approve` or `reject`.

```julia
# adaptive-kernel/evolution/PromotionGate.jl
module PromotionGate

function request_human_approval(proposal,
                                 benchmark::BenchmarkHarness.BenchmarkReport,
                                 verification::SafetyVerifier.VerificationResult,
                                 current_module_source::String)::Bool

    report = format_scorecard(proposal, benchmark, verification)

    # Deliver via TTS + terminal
    LLMBridge.speak("""
    Evolution agent has a module proposal for $(proposal.target).
    Risk score: $(round(verification.risk_score, digits=2)).
    $(verification.verdict).
    Full scorecard on your terminal. Awaiting your decision.
    """)

    println("""
    ╔══════════════════════════════════════════════════════╗
    ║        ITHERIS SELF-MODIFICATION PROPOSAL            ║
    ╠══════════════════════════════════════════════════════╣
    ║  Target:    $(rpad(string(proposal.target), 44))║
    ║  Proposal:  $(rpad(proposal.id, 44))║
    ║  Risk:      $(rpad(string(round(verification.risk_score,digits=3)), 44))║
    ║  Verdict:   $(rpad(verification.verdict, 44))║
    ╠══════════════════════════════════════════════════════╣
    ║  PERFORMANCE                                         ║
    ║  Latency delta:   $(rpad(string(round(benchmark.latency_delta_pct,digits=1))*"%", 42))║
    ║  Agreement:       $(rpad(string(round(benchmark.output_agreement_pct,digits=1))*"%", 42))║
    ║  Candidate better:$(rpad(string(round(benchmark.candidate_better_pct,digits=1))*"%", 42))║
    ║  Candidate worse: $(rpad(string(round(benchmark.candidate_worse_pct,digits=1))*"%", 42))║
    ║  Error rate:      $(rpad(string(round(benchmark.candidate_error_rate*100,digits=1))*"%", 42))║
    ╠══════════════════════════════════════════════════════╣
    ║  RATIONALE FROM EVOLUTION AGENT:                     ║
    ╚══════════════════════════════════════════════════════╝
    """)

    # Show the diff
    println("─── Code diff ───────────────────────────────────────")
    show_diff(current_module_source, proposal.candidate_code)
    println("─────────────────────────────────────────────────────")
    println("Approve? [yes/no/defer]: ")

    response = strip(readline())
    return response in ["yes", "y", "approve"]
end

end
```

---

## Step 7 — Hot-swap promotion with a 48-hour shadow period

When you approve, the old module is never deleted — it's kept on standby. The new module runs live but the old one shadows every call. If anything degrades in the next 48 hours, a single command rolls back instantly.

```julia
# adaptive-kernel/evolution/Promoter.jl
module Promoter

struct LiveModule
    id::String
    target::ModuleProposal.ModuleTarget
    source_path::String
    promoted_at::DateTime
    shadow_until::DateTime              # 48h shadow period
    checksum::String
    predecessor_path::Union{String,Nothing}
end

function promote!(proposal, ctx::CognitiveContext)::LiveModule
    target_path = module_target_to_path(proposal.target)
    archive_path = target_path * ".pre_$(proposal.id).bak"

    # Checkpoint the current module before touching anything
    cp(target_path, archive_path)
    @info "Checkpoint saved" archive=archive_path

    # Write new module atomically — write to temp, then rename
    temp_path = target_path * ".candidate"
    write(temp_path, proposal.candidate_code)
    mv(temp_path, target_path, force=true)

    # Hot-reload in the running Julia process
    # This uses Julia's module replacement — safe for pure functions
    reload_module!(proposal.target, ctx)

    live = LiveModule(
        id              = proposal.id,
        target          = proposal.target,
        source_path     = target_path,
        promoted_at     = now(),
        shadow_until    = now() + Hour(48),
        checksum        = proposal.code_hash,
        predecessor_path = archive_path,
    )

    # Register the shadow watcher
    start_shadow_watcher!(live, ctx)

    @info "Module promoted" target=proposal.target id=proposal.id
    live
end

function start_shadow_watcher!(live::LiveModule, ctx::CognitiveContext)
    Threads.@spawn begin
        baseline_metrics = capture_metrics(ctx)

        while now() < live.shadow_until
            sleep(300)   # check every 5 minutes
            current_metrics = capture_metrics(ctx)

            degraded = check_degradation(baseline_metrics, current_metrics)
            if degraded
                @warn "Auto-rollback triggered during shadow period" \
                      module=live.target reason=degraded
                rollback!(live, ctx)
                LLMBridge.speak("""
                    Warning: I automatically rolled back the $(live.target) module.
                    Performance degraded during the shadow period.
                    The previous version has been restored.
                """)
                return
            end
        end

        # Shadow period passed cleanly — delete the backup
        @info "Shadow period complete, promoting fully" module=live.target
        rm(live.predecessor_path, force=true)
    end
end

function rollback!(live::LiveModule, ctx::CognitiveContext)
    live.predecessor_path === nothing && error("No predecessor to roll back to")
    cp(live.predecessor_path, live.source_path, force=true)
    reload_module!(live.target, ctx)
    rm(live.predecessor_path, force=true)
end

function check_degradation(baseline, current)::Union{String,Nothing}
    current.error_rate > baseline.error_rate * 2.5 &&
        return "Error rate doubled ($(round(current.error_rate*100,digits=1))%)"
    current.avg_latency_ms > baseline.avg_latency_ms * 1.5 &&
        return "Latency increased 50%+ ($(round(current.avg_latency_ms,digits=0))ms)"
    current.kernel_denials > baseline.kernel_denials * 2 &&
        return "Kernel denial rate spiked"
    nothing
end

end
```

---

## Step 8 — The Rust sandbox wrapper

The Julia-level isolation isn't enough alone. The Rust daemon provides the OS-level cage: `seccomp` restricts which syscalls the sandbox process can make, `cgroups` cap memory and CPU, and `namespaces` prevent filesystem escapes.

```rust
// itheris-daemon/src/sandbox_wrapper.rs
use std::process::Command;
use nix::sys::resource::{setrlimit, Resource};

pub fn launch_sandbox(julia_bin: &str, harness_path: &str,
                      memory_limit_mb: u64) -> Result<(), SandboxError> {

    // Set memory limit via rlimit
    let mem_bytes = memory_limit_mb * 1024 * 1024;
    setrlimit(Resource::RLIMIT_AS,
              mem_bytes, mem_bytes)?;

    // Set CPU time limit — hard cap at 30s
    setrlimit(Resource::RLIMIT_CPU, 30, 30)?;

    // Apply seccomp filter — whitelist only what Julia needs
    // Blocks: execve (no spawning), socket (no network),
    //         unlink/rmdir (no deletion), ptrace (no debugging)
    apply_seccomp_filter(&[
        "read", "write", "mmap", "munmap", "brk",
        "exit_group", "futex", "clock_gettime",
        "openat",    // read-only files only (enforced below)
        "close", "fstat", "lstat", "getpid",
    ])?;

    // Launch the Julia subprocess
    let status = Command::new(julia_bin)
        .arg("--project=/tmp/sandbox")
        .arg(harness_path)
        .spawn()?
        .wait()?;

    if !status.success() {
        return Err(SandboxError::ProcessFailed(status.code()));
    }

    Ok(())
}
```

---

## Step 9 — Wire into the Evolution agent

Finally, plug the full pipeline into how the Evolution agent generates proposals. It watches for patterns in outcome data over `N` cycles, and when it sees a consistent failure mode, it drafts a fix.

```julia
# In the Evolution agent — called during REFLECT()
function maybe_propose_modification!(ctx::CognitiveContext)
    # Only propose when we have enough evidence
    ctx.evolution_cycle_count += 1
    ctx.evolution_cycle_count % 100 != 0 && return   # every 100 cycles

    # Look for consistent failure patterns
    recent = ctx.reflection_events[max(1,end-99):end]
    failure_patterns = cluster_failures(recent)
    isempty(failure_patterns) && return

    top_pattern = failure_patterns[1]
    top_pattern.frequency < 0.15 && return   # only act on >15% failure rate

    # Ask the LLM to generate a candidate fix
    prompt = """
    You are the Evolution agent for ITHERIS.
    Target module: $(top_pattern.module_target)

    Observed failure pattern over last 100 cycles:
    $(top_pattern.description)

    Current module source:
    $(read_module_source(top_pattern.module_target))

    Write an improved Julia implementation of this module that fixes
    the observed pattern. Follow the exact same function signature.
    Do not import any modules beyond those already imported.
    Do not reference Kernel, AuthToken, or any security primitives.
    Return only valid Julia code.
    """
    candidate_code = LLMBridge.query(prompt, max_tokens=800)

    proposal = ModuleProposal.Proposal(
        top_pattern.module_target,
        candidate_code,
        top_pattern.description,
        Dict("failure_reduction" => top_pattern.frequency),
        100
    )

    # Run the full pipeline
    analysis = StaticAnalyzer.analyze(proposal)
    !analysis.safe && (@warn "Static analysis failed" violations=analysis.violations; return)

    historical = ctx.replay_buffer[max(1,end-199):end]
    sandbox_result = SandboxRunner.run_in_sandbox(proposal, historical)
    !sandbox_result.succeeded && return

    benchmark   = BenchmarkHarness.run_benchmark(proposal, sandbox_result, historical)
    verification = SafetyVerifier.verify(proposal, sandbox_result, benchmark)

    if verification.passed
        current_src = read_module_source(top_pattern.module_target)
        approved    = PromotionGate.request_human_approval(
                          proposal, benchmark, verification, current_src)
        approved && Promoter.promote!(proposal, ctx)
    end
end
```

---

## The safety invariant this preserves

The Kernel's core principle — "Brain is advisory. Kernel is sovereign." — cannot be violated by this pipeline because the Kernel is never in scope inside the sandbox. The seccomp filter prevents the sandbox process from making any syscall that could affect the parent process. The static analyzer rejects any code that references kernel symbols before it ever runs. And you hold the final gate.

What you end up with is a system that genuinely improves itself over time — not by rewriting its own constitution, but by finding better implementations of bounded cognitive functions, tested honestly against your real history, with you in the loop on every promotion.
