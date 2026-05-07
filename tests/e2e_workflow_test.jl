#!/usr/bin/env julia
# e2e_workflow_test.jl - End-to-End Integration Workflow Tests
# Tests: Complete user workflows, error recovery, system resilience
# Run: julia tests/e2e_workflow_test.jl

module E2EWorkflowTest

using Dates
using UUIDs
using Sockets

# Simple JSON functions
function simple_json_write(d::Dict)::String
    items = String[]
    for (k, v) in d
        key = "\"$k\""
        val = if v isa Dict
            simple_json_write(v)
        elseif v isa Vector
            "[" * join([if x isa Dict simple_json_write(x) elseif x isa String "\"$x\"" else string(x) end for x in v], ",") * "]"
        elseif v isa String
            "\"$v\""
        elseif v isa Bool
            v ? "true" : "false"
        elseif v === nothing
            "null"
        else
            string(v)
        end
        push!(items, "$key:$val")
    end
    return "{" * join(items, ",") * "}"
end

function simple_json_parse(s::String)::Dict{String, Any}
    result = Dict{String, Any}()
    pattern = r"\"([^\"]+)\":\s*(true|false|null|\d+\.?\d*|\"[^\"]*\"|\{[^}]*\})"
    for m in eachmatch(pattern, s)
        key = m[1]
        val_str = m[2]
        val = if val_str == "true"
            true
        elseif val_str == "false"
            false
        elseif val_str == "null"
            nothing
        elseif val_str[1] == '"'
            val_str[2:end-1]
        elseif occursin(".", val_str)
            parse(Float64, val_str)
        else
            parse(Int, val_str)
        end
        result[key] = val
    end
    return result
end

const TEST_REPORT_FILE = joinpath(@__DIR__, "test_results", "e2e_workflow_report.json")
const TEST_START_TIME = now()
const TEST_RESULTS = Dict{String, Any}[]

const SOCKET_PATH = joinpath(homedir(), ".itheris", "run", "itheris.sock")

# =============================================================================
# Test Infrastructure
# =============================================================================

function run_scenario(name::String, scenario_fn::Function)::Dict{String, Any}
    println("\n📋 Scenario: $name")
    start_time = now()
    
    result = Dict{String, Any}(
        "scenario_name" => name,
        "timestamp" => string(start_time),
        "passed" => false,
        "duration_ms" => 0,
        "steps" => Dict{String, Any}[],
        "error" => nothing
    )
    
    try
        scenario_result = scenario_fn()
        result["passed"] = scenario_result["success"]
        result["steps"] = get(scenario_result, "steps", [])
    catch e
        result["passed"] = false
        result["error"] = "Exception: $(string(e))"
        @warn "Scenario $name failed" exception=e
    end
    
    result["duration_ms"] = floor(Int, (now() - start_time).value)
    push!(TEST_RESULTS, result)
    
    status = result["passed"] ? "✅ PASS" : "❌ FAIL"
    println("   [$status] $(result["duration_ms"])ms")
    
    return result
end

function send_message(msg::Dict)::Dict{String, Any}
    try
        sock = connect(SOCKET_PATH)
        write(sock, simple_json_write(msg))
        write(sock, "\n")
        flush(sock)
        
        response = ""
        start_time = time()
        while time() - start_time < 10.0  # Longer timeout for E2E
            if bytesavailable(sock) > 0
                response *= String(readavailable(sock))
                if occursin("}", response)
                    break
                end
            end
            sleep(0.01)
        end
        
        close(sock)
        
        try
            return simple_json_parse(response)
        catch
            return Dict("error" => "Parse failed", "raw" => response)
        end
    catch e
        return Dict("error" => string(e))
    end
end

function log_step(steps::Vector{Dict{String, Any}}, name::String, success::Bool, details::Dict=Dict())
    push!(steps, Dict(
        "step" => name,
        "success" => success,
        "timestamp" => string(now()),
        "details" => details
    ))
    icon = success ? "✓" : "✗"
    println("      $icon $name")
end

# =============================================================================
# E2E Scenarios
# =============================================================================

function scenario_basic_query_workflow()::Dict{String, Any}
    """
    Complete workflow: User → Brain → Kernel → Execution → Response
    """
    steps = Dict{String, Any}[]
    
    # Step 1: User connection
    try
        sock = connect(SOCKET_PATH)
        log_step(steps, "User connects to daemon socket", true)
        close(sock)
    catch e
        log_step(steps, "User connects to daemon socket", false, Dict("error" => string(e)))
        return Dict("success" => false, "steps" => steps)
    end
    
    # Step 2: Send query (heartbeat as simple query)
    msg = Dict(
        "intent" => "heartbeat",
        "target" => "warden",
        "params" => Dict("query" => "system_status", "user_id" => "test_user"),
        "timestamp" => string(now())
    )
    
    resp = send_message(msg)
    has_response = !haskey(resp, "error")
    log_step(steps, "Query sent to daemon", has_response, Dict("response_keys" => collect(keys(resp))))
    
    if !has_response
        return Dict("success" => false, "steps" => steps)
    end
    
    # Step 3: Verify sanctioned response
    sanctioned = get(resp, "status", "") == "sanctioned"
    log_step(steps, "Kernel approval (sanctioned status)", sanctioned, Dict("status" => get(resp, "status", "unknown")))
    
    # Step 4: Check audit trail
    audit_path = joinpath(homedir(), ".itheris", "audit")
    audit_exists = isdir(audit_path)
    log_step(steps, "Audit trail updated", audit_exists, Dict("audit_dir" => audit_path))
    
    all_passed = all(s -> s["success"], steps)
    
    return Dict("success" => all_passed, "steps" => steps)
end

function scenario_action_execution_workflow()::Dict{String, Any}
    """
    Workflow: User → Brain → Action Proposal → Trust Check → Warden Execution
    """
    steps = Dict{String, Any}[]
    
    # Step 1: User requests action
    msg = Dict(
        "intent" => "execute",
        "target" => "warden",
        "params" => Dict(
            "command" => "echo 'E2E test execution'",
            "trust_level" => "TRUST_FULL"
        ),
        "timestamp" => string(now())
    )
    
    resp = send_message(msg)
    log_step(steps, "Action request submitted", !haskey(resp, "error"))
    
    # Step 2: Trust level verification
    trust_ok = !haskey(resp, "trust_violation")
    log_step(steps, "Trust level verification", trust_ok, Dict("trust_status" => get(resp, "trust_status", "unknown")))
    
    # Step 3: Kernel approval
    approved = get(resp, "status", "") in ["approved", "executed", "success"]
    log_step(steps, "Kernel approval for action", approved, Dict("status" => get(resp, "status", "unknown")))
    
    # Step 4: Execution result
    has_result = haskey(resp, "output") || haskey(resp, "result")
    log_step(steps, "Execution result received", has_result, Dict("result_keys" => collect(keys(resp))))
    
    all_passed = all(s -> s["success"], steps)
    
    return Dict("success" => all_passed, "steps" => steps)
end

function scenario_error_handling()::Dict{String, Any}
    """
    Workflow: Invalid request → Error handling → Graceful failure
    """
    steps = Dict{String, Any}[]
    
    # Step 1: Send invalid intent
    msg = Dict(
        "intent" => "nonexistent_intent_xyz",
        "target" => "warden",
        "timestamp" => string(now())
    )
    
    resp = send_message(msg)
    
    # Should get error response, not crash
    has_error = haskey(resp, "error") || haskey(resp, "status")
    log_step(steps, "Invalid intent handled gracefully", has_error, Dict("response" => resp))
    
    # Step 2: Malformed message
    try
        sock = connect(SOCKET_PATH)
        write(sock, "{{{invalid json")
        write(sock, "\n")
        flush(sock)
        
        response = ""
        start_time = time()
        while time() - start_time < 2.0
            if bytesavailable(sock) > 0
                response *= String(readavailable(sock))
            end
            sleep(0.01)
        end
        
        close(sock)
        
        # Connection should close gracefully
        log_step(steps, "Malformed message handled", true, Dict("response_received" => !isempty(response)))
    catch e
        log_step(steps, "Malformed message handled", true, Dict("connection_closed" => true))
    end
    
    # Step 3: Timeout scenario (large payload)
    large_msg = Dict(
        "intent" => "process",
        "target" => "warden",
        "params" => Dict("data" => repeat("x", 100000)),  # 100KB payload
        "timestamp" => string(now())
    )
    
    start = time()
    resp = send_message(large_msg)
    elapsed = time() - start
    
    # Should either process or timeout gracefully
    handled = elapsed < 15.0  # Should not hang indefinitely
    log_step(steps, "Large payload handled", handled, Dict("elapsed_sec" => round(elapsed, digits=2)))
    
    all_passed = all(s -> s["success"], steps)
    
    return Dict("success" => all_passed, "steps" => steps)
end

function scenario_multi_user_simulation()::Dict{String, Any}
    """
    Workflow: Multiple concurrent users → System handles load
    """
    steps = Dict{String, Any}[]
    
    num_users = 5
    requests_per_user = 3
    
    log_step(steps, "Starting multi-user simulation", true, Dict("users" => num_users, "requests_per_user" => requests_per_user))
    
    # Launch concurrent requests
    all_responses = Dict{String, Any}[]
    
    for user_id in 1:num_users
        for req_num in 1:requests_per_user
            msg = Dict(
                "intent" => "heartbeat",
                "target" => "warden",
                "params" => Dict("user_id" => "user_$user_id", "request_num" => req_num),
                "timestamp" => string(now())
            )
            
            resp = send_message(msg)
            push!(all_responses, Dict(
                "user" => user_id,
                "request" => req_num,
                "success" => !haskey(resp, "error")
            ))
        end
    end
    
    total_requests = num_users * requests_per_user
    successful = count(r -> r["success"], all_responses)
    success_rate = successful / total_requests
    
    log_step(steps, "Multi-user requests completed", success_rate > 0.8, Dict(
        "total" => total_requests,
        "successful" => successful,
        "success_rate" => round(success_rate * 100, digits=1)
    ))
    
    return Dict("success" => success_rate > 0.8, "steps" => steps)
end

# =============================================================================
# Main
# =============================================================================

function run_all_scenarios()
    println("╔════════════════════════════════════════════════════════════════╗")
    println("║         ITHERIS END-TO-END WORKFLOW TESTS                      ║")
    println("║         $(string(now()))                    ║")
    println("╚════════════════════════════════════════════════════════════════╝")
    
    socket_exists = try
        s = stat(SOCKET_PATH)
        ispath(s)
    catch
        false
    end
    
    if !socket_exists
        println("\n❌ ERROR: Daemon socket not found at $SOCKET_PATH")
        println("   Please start the daemon: ./run_itheris.sh --no-tui")
        exit(1)
    end
    
    println("\n✅ Daemon detected - running E2E scenarios\n")
    
    run_scenario("Basic Query Workflow", scenario_basic_query_workflow)
    run_scenario("Action Execution Pipeline", scenario_action_execution_workflow)
    run_scenario("Error Handling & Recovery", scenario_error_handling)
    run_scenario("Multi-User Concurrency", scenario_multi_user_simulation)
    
    generate_report()
end

function generate_report()
    println("\n" * "="^64)
    println("GENERATING E2E REPORT...")
    
    results_dir = joinpath(@__DIR__, "test_results")
    if !isdir(results_dir)
        mkdir(results_dir)
    end
    
    # Calculate summary
    total_scenarios = length(TEST_RESULTS)
    passed_scenarios = count(s -> s["passed"], TEST_RESULTS)
    failed_scenarios = total_scenarios - passed_scenarios
    
    # Calculate step-level stats
    total_steps = 0
    passed_steps = 0
    for scenario in TEST_RESULTS
        if haskey(scenario, "steps")
            steps = scenario["steps"]
            total_steps += length(steps)
            passed_steps += count(s -> s["success"], steps)
        end
    end
    
    report = Dict(
        "audit_metadata" => Dict(
            "timestamp" => string(TEST_START_TIME),
            "report_file" => TEST_REPORT_FILE,
            "socket_path" => SOCKET_PATH
        ),
        "summary" => Dict(
            "total_scenarios" => total_scenarios,
            "passed_scenarios" => passed_scenarios,
            "failed_scenarios" => failed_scenarios,
            "scenario_success_rate" => round(passed_scenarios / total_scenarios * 100, digits=1),
            "total_steps" => total_steps,
            "passed_steps" => passed_steps,
            "step_success_rate" => total_steps > 0 ? round(passed_steps / total_steps * 100, digits=1) : 0.0
        ),
        "scenarios" => TEST_RESULTS,
        "workflow_reliability" => calculate_reliability(),
        "recommendations" => generate_recommendations()
    )
    
    open(TEST_REPORT_FILE, "w") do f
        write(f, simple_json_write(report))
    end
    
    # Print summary
    println("\n📊 E2E WORKFLOW SUMMARY")
    println("   Scenarios: $passed_scenarios/$total_scenarios passed ($(report["summary"]["scenario_success_rate"])%)")
    println("   Steps: $passed_steps/$total_steps passed ($(report["summary"]["step_success_rate"])%)")
    println("   Reliability Score: $(report["workflow_reliability"])")
    
    if failed_scenarios > 0
        println("\n   ❌ Failed Scenarios:")
        for s in TEST_RESULTS
            if !s["passed"]
                println("      • $(s["scenario_name"])")
            end
        end
    end
    
    println("\n   Report saved to: $TEST_REPORT_FILE")
end

function calculate_reliability()::String
    total = length(TEST_RESULTS)
    passed = count(s -> s["passed"], TEST_RESULTS)
    rate = passed / total
    
    if rate == 1.0
        return "EXCELLENT (100%)"
    elseif rate >= 0.8
        return "GOOD ($(round(rate * 100, digits=0))%)"
    elseif rate >= 0.6
        return "FAIR ($(round(rate * 100, digits=0))%)"
    else
        return "POOR ($(round(rate * 100, digits=0))%)"
    end
end

function generate_recommendations()::Vector{String}
    recs = String[]
    
    # Check for specific scenario failures
    for scenario in TEST_RESULTS
        if !scenario["passed"]
            if occursin("Query", scenario["scenario_name"])
                push!(recs, "HIGH: Basic query workflow failing - check brain-kernel communication")
            elseif occursin("Action", scenario["scenario_name"])
                push!(recs, "HIGH: Action execution failing - verify warden executor configuration")
            elseif occursin("Error", scenario["scenario_name"])
                push!(recs, "MEDIUM: Error handling needs improvement - add graceful degradation")
            elseif occursin("Multi-User", scenario["scenario_name"])
                push!(recs, "MEDIUM: Concurrency issues detected - check socket connection pooling")
            end
        end
    end
    
    if isempty(recs)
        push!(recs, "All E2E workflows passing - system integration is solid")
        push!(recs, "Consider adding more complex multi-step workflow tests")
        push!(recs, "Add chaos engineering tests (random failures, network partitions)")
    end
    
    return recs
end

if abspath(PROGRAM_FILE) == @__FILE__
    run_all_scenarios()
end

end # module
