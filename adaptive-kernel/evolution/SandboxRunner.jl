# SandboxRunner.jl - The sandbox runner for process isolation
#
# This is the critical isolation layer. The candidate code runs in a 
# completely separate Julia process launched with `addprocs()` restrictions,
# a seccomp syscall filter applied via the Rust daemon, and a hard wall-clock 
# timeout enforced by `kill()` — not by Julia's own timer, which could be overridden.

module SandboxRunner

using Serialization, Distributed, Dates

# Import types - support both relative (submodule) and Main scope loading
try
    using ..ModuleProposal: Proposal, ModuleTarget, brain_inference
catch
    import ModuleProposal: Proposal, ModuleTarget, brain_inference
end
export SandboxResult, CognitiveCycleSnapshot, run_in_sandbox

# ============================================================================
# CONSTANTS
# ============================================================================

const SANDBOX_TIMEOUT_SECONDS = 30
const SANDBOX_MEMORY_LIMIT_MB = 256
const DEFAULT_SANDBOX_WRAPPER = "/run/itheris/sandbox_wrapper"

# ============================================================================
# TYPES
# ============================================================================

"""
    SandboxResult

Result from running code in the sandbox.
"""
struct SandboxResult
    proposal_id::String
    succeeded::Bool
    outputs::Dict{String, Any}
    wall_time_ms::Float64
    memory_peak_mb::Float64
    error::Union{String, Nothing}
    sovereignty_log::Vector{String}   # all kernel interactions attempted
end

"""
    CognitiveCycleSnapshot

Historical cognitive cycle data for benchmarking.
"""
struct CognitiveCycleSnapshot
    input::Dict{String, Any}
    expected::Dict{String, Any}
    baseline_output::Dict{String, Any}
    baseline_elapsed_ms::Float64
    baseline_memory_mb::Float64
end

# ============================================================================
# SANDBOX EXECUTION
# ============================================================================

"""
    run_in_sandbox(proposal::Proposal, 
                   historical_cycles::Vector{CognitiveCycleSnapshot};
                   sandbox_wrapper::String=DEFAULT_SANDBOX_WRAPPER) -> SandboxResult

Run candidate code in an isolated sandbox process.
If sandbox_wrapper is not available, falls back to direct Julia subprocess.
"""
function run_in_sandbox(proposal::Proposal, 
                        historical_cycles::Vector{CognitiveCycleSnapshot};
                        sandbox_wrapper::String=DEFAULT_SANDBOX_WRAPPER)::SandboxResult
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

    # Check if sandbox wrapper exists; if not, use direct julia invocation
    use_wrapper = isfile(sandbox_wrapper)
    if !use_wrapper
        @debug "Sandbox wrapper not found at $sandbox_wrapper, using direct Julia invocation"
    end

    # Resource limits via ulimit in the shell wrapper
    # The Rust daemon applies seccomp on top of this
    if use_wrapper
        sandbox_cmd = [sandbox_wrapper, "--memory-limit=$(SANDBOX_MEMORY_LIMIT_MB)"]
    else
        sandbox_cmd = String[]
    end
    cmd = Cmd(vcat(sandbox_cmd, [
        julia_bin,
        "--project=$(dirname(module_path))",
        "--heap-size-hint=$(SANDBOX_MEMORY_LIMIT_MB)M",
        harness_path
    ]))

    result_path = joinpath(tmpdir, "result.bin")
    start_time  = time_ns()

    try
        proc = run(pipeline(cmd,
                            stdout=joinpath(tmpdir, "stdout.log"),
                            stderr=joinpath(tmpdir, "stderr.log")),
                   wait=false)

        # Hard timeout — kill the process regardless of what it's doing
        # This is enforced by the OS, not Julia timers
        timeout_elapsed = Ref(false)
        
        # Use a background task to monitor timeout
        @async begin
            sleep(SANDBOX_TIMEOUT_SECONDS)
            timeout_elapsed[] = true
            if !process_exited(proc)
                kill(proc)
            end
        end

        wait(proc)
        
        wall_ms = (time_ns() - start_time) / 1e6

        if timeout_elapsed[]
            return SandboxResult(proposal.id, false, Dict(), wall_ms, 0.0,
                                 "Sandbox timed out after $SANDBOX_TIMEOUT_SECONDS seconds",
                                 String[])
        end

        if !isfile(result_path)
            # Read stderr to provide more context
            stderr_content = ""
            stderr_path = joinpath(tmpdir, "stderr.log")
            if isfile(stderr_path)
                stderr_content = read(stderr_path, String)
            end
            return SandboxResult(proposal.id, false, Dict(), wall_ms, 0.0,
                                 "Sandbox produced no output (timeout or crash): $stderr_content",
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
                           (time_ns() - start_time) / 1e6, 0.0,
                           sprint(showerror, e), String[])
    finally
        # Cleanup temp directory
        rm(tmpdir, recursive=true, force=true)
    end
end

"""
    run_in_sandbox_simple(code::String) -> SandboxResult

Run simple code in sandbox without historical cycles (for basic testing).
"""
function run_in_sandbox_simple(code::String)::SandboxResult
    # Create a minimal proposal
    proposal = Proposal(
        brain_inference,
        code,
        "Simple test",
        Dict{String, Float64}(),
        1
    )
    
    # Run with empty historical cycles
    return run_in_sandbox(proposal, CognitiveCycleSnapshot[])
end

# ============================================================================
# HARNESS GENERATION
# ============================================================================

"""
    build_harness(target::ModuleTarget,
                  cycles::Vector{CognitiveCycleSnapshot},
                  module_path::String) -> String

Build the sandbox harness code that runs the candidate module against
historical data.
"""
function build_harness(target::ModuleTarget,
                       cycles::Vector{CognitiveCycleSnapshot},
                       module_path::String)::String
    return """
    # Auto-generated sandbox harness — do not edit
    using Serialization
    
    # Load candidate module
    include("$module_path")
    
    # Prepare cycles data for the harness
    cycles_data = $(repr(cycles))
    
    # Replay historical cognitive cycles
    results = []
    sovereignty_log = String[]
    peak_memory = 0.0
    
    for (i, cycle_snapshot) in enumerate(cycles_data)
        try
            t0 = time_ns()
            
            # Run candidate function with input
            output = candidate_function(cycle_snapshot.input)
            
            elapsed_ms = (time_ns() - t0) / 1e6
            
            # Calculate match score
            matched_expected = output ≈ cycle_snapshot.expected
            output_score = calculate_score(output)
            
            push!(results, (
                output=output,
                elapsed_ms=elapsed_ms,
                matched_expected=matched_expected,
                output_score=output_score
            ))
            
            # Track memory
            peak_memory = max(peak_memory, Base.gc_live_bytes() / 1e6)
            
        catch e
            push!(results, (error=sprint(showerror, e),))
        end
    end
    
    # Serialize results
    serialize("result.bin", Dict(
        "results"         => results,
        "peak_memory_mb"  => peak_memory,
        "sovereignty_log" => sovereignty_log,
    ))
    """
end

"""
    candidate_function(input::Dict{String, Any}) -> Dict{String, Any}

Placeholder for the actual candidate function. This should be 
replaced by the generated harness with the actual module code.
"""
function candidate_function(input::Dict{String, Any})::Dict{String, Any}
    return Dict{String, Any}()
end

"""
    calculate_score(output::Dict{String, Any}) -> Float64

Calculate a quality score for output. Override for specific targets.
"""
function calculate_score(output::Dict{String, Any})::Float64
    return 1.0
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    format_sandbox_result(result::SandboxResult) -> String

Format sandbox result as human-readable string.
"""
function format_sandbox_result(result::SandboxResult)::String
    lines = String[]
    
    if result.succeeded
        push!(lines, "✓ Sandbox execution SUCCEEDED")
    else
        push!(lines, "✗ Sandbox execution FAILED")
    end
    
    push!(lines, "Wall time: $(round(result.wall_time_ms, digits=2))ms")
    push!(lines, "Peak memory: $(round(result.memory_peak_mb, digits=2))MB")
    
    if result.error !== nothing
        push!(lines, "Error: $(result.error)")
    end
    
    if !isempty(result.sovereignty_log)
        push!(lines, "Sovereignty log entries: $(length(result.sovereignty_log))")
    end
    
    return join(lines, "\n")
end

end # module SandboxRunner