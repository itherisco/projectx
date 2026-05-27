#!/usr/bin/env julia
"""
ClawRunner.jl - Universal Claw Harness for ITHERIS OpenClaw Architecture

Usage: julia ClawRunner.jl --claw <id> --token <json> --task <json> --entry <path>

This harness is the first line of defense before any Lego's code executes.
It verifies the FlowToken and enforces I/O boundaries.
"""

module ClawRunner

using JSON3, SHA, Dates, Serialization

# ── FlowToken structure ───────────────────────────────────────────────

struct FlowToken
    token_id::String
    claw_id::String
    task_id::String
    issued_at::DateTime
    expires_at::DateTime
    hmac::String
    lep_score::Float64
    scope_verified::Bool
end

# ── ClawResult structure ───────────────────────────────────────────────

struct ClawResult
    task_id::String
    claw_id::String
    token_id::String
    hmac::String
    success::Bool
    output::Dict{String,Any}
    error::Union{String,Nothing}
    duration_ms::Float64
    lep_score::Float64
    executed_at::String
end

# ── Token verification ──────────────────────────────────────────────────

function verify_token!(token_json::String, secret::String)::FlowToken
    d = JSON3.read(token_json)
    
    payload  = d.token_id * d.claw_id * d.task_id * string(d.issued_at)
    expected = bytes2hex(SHA.hmac_sha256(Vector{UInt8}(secret), payload))
    
    d.hmac != expected &&
        error("FlowToken HMAC invalid — execution refused")
    
    expires = DateTime(d.expires_at)
    now() > expires &&
        error("FlowToken expired at $expires — execution refused")
    
    FlowToken(d.token_id, d.claw_id, d.task_id,
              DateTime(d.issued_at), expires,
              d.hmac, d.lep_score, d.scope_verified)
end

# ── Result emission ─────────────────────────────────────────────────────

function emit_result(result::ClawResult)
    println(JSON3.write(Dict(
        :task_id     => result.task_id,
        :claw_id     => result.claw_id,
        :token_id    => result.token_id,
        :hmac        => result.hmac,
        :success     => result.success,
        :output      => result.output,
        :error       => result.error,
        :duration_ms => result.duration_ms,
        :lep_score   => result.lep_score,
        :executed_at  => result.executed_at,
    )))
    flush(stdout)
end

# ── Argument parsing ─────────────────────────────────────────────────────

function parse_args(args::Vector{String})::Dict{String,String}
    result = Dict{String,String}()
    i = 1
    while i < length(args)
        if startswith(args[i], "--")
            key = args[i][3:end]
            if i + 1 <= length(args) && !startswith(args[i+1], "--")
                result[key] = args[i+1]
                i += 2
            else
                result[key] = ""
                i += 1
            end
        else
            i += 1
        end
    end
    result
end

# ── Main entry point ───────────────────────────────────────────────────

function main()
    args = parse_args(ARGS)
    
    claw_id     = get(args, "claw",    "")
    token_json  = get(args, "token",   "")
    task_json   = get(args, "task",    "")
    secret      = get(ENV, "ITHERIS_TOKEN_SECRET", "")
    claw_entry  = get(args, "entry",   "")
    
    isempty(claw_id)    && error("--claw required")
    isempty(token_json) && error("--token required")
    isempty(secret)     && error("ITHERIS_TOKEN_SECRET not set")
    
    # Step 1: Verify token — no token, no execution
    token = try
        verify_token!(token_json, secret)
    catch e
        emit_result(ClawResult("", claw_id, "", "", false, Dict(),
                               "Token verification failed: $(sprint(showerror, e))",
                               0.0, 0.0, string(now())))
        exit(1)
    end
    
    # Verify claw_id matches token
    token.claw_id != claw_id &&
        error("Token claw_id mismatch: got $(token.claw_id), expected $claw_id")
    
    # Step 2: Load ScopeValidator FIRST (for offensive security modules)
    scope_validator_path = joinpath(dirname(abspath(claw_entry)), "..", "ScopeValidator.jl")
    # Also try the known path
    scope_validator_path = isfile(scope_validator_path) ? scope_validator_path : 
                         "/home/badra/Documents/alpha/projectx/offensive_security/ScopeValidator.jl"
    
    if !isfile(scope_validator_path)
        # Try relative to claw_entry directory
        scope_validator_path = joinpath(dirname(claw_entry), "..", "ScopeValidator.jl")
        if !isfile(scope_validator_path)
            @warn "ScopeValidator.jl not found - scope validation will fail-closed"
        end
    end
    
    # Load ScopeValidator if it exists (pre-loading to ensure it's available for modules)
    if isfile(scope_validator_path)
        try
            include(scope_validator_path)
        catch e
            @warn "Failed to load ScopeValidator: $e"
        end
    end
    
    # Step 3: Load the Claw module
    isempty(claw_entry) && error("--entry required")
    if !isfile(claw_entry)
        emit_result(ClawResult(token.task_id, claw_id, token.token_id, token.hmac, false, Dict(),
                               "Claw entry not found: $claw_entry",
                               0.0, token.lep_score, string(now())))
        exit(1)
    end
include(claw_entry)
    
    # Step 4: Verify run_claw function exists
    if !isdefined(Main, :run_claw)
        emit_result(ClawResult(token.task_id, claw_id, token.token_id, token.hmac, false, Dict(),
                               "run_claw() function not found in $claw_entry",
                               0.0, token.lep_score, string(now())))
        exit(1)
    end
    
    # Step 5: Parse the task
    task = JSON3.read(task_json)
    
    # Step 5: Run the Claw function
    t_start = time()
    result = try
        output = Main.run_claw(task, token)
        ClawResult(
            token.task_id, claw_id, token.token_id, token.hmac,
            true, output, nothing,
            (time() - t_start) * 1000,
            token.lep_score,
            string(now())
        )
    catch e
        ClawResult(
            token.task_id, claw_id, token.token_id, token.hmac,
            false, Dict(), sprint(showerror, e),
            (time() - t_start) * 1000,
            token.lep_score,
            string(now())
        )
    end
    
    emit_result(result)
end

main()

end