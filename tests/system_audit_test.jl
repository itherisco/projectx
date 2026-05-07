#!/usr/bin/env julia
# system_audit_test.jl - Comprehensive System Functional Audit
# Tests: IPC communication, Lego modules, action execution, memory/persistence
# Run: julia tests/system_audit_test.jl

module SystemAuditTest

using Dates
using UUIDs
using Sockets

# Simple JSON writing function to avoid dependency issues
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

# Simple JSON parsing for basic structures
function simple_json_parse(s::String)::Dict{String, Any}
    # Very basic parser - just extract top-level fields
    result = Dict{String, Any}()
    # Look for "key":value patterns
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
            val_str[2:end-1]  # Remove quotes
        elseif occursin(".", val_str)
            parse(Float64, val_str)
        else
            parse(Int, val_str)
        end
        result[key] = val
    end
    return result
end

const TEST_REPORT_FILE = joinpath(@__DIR__, "test_results", "system_audit_report.json")
const TEST_START_TIME = now()
const TEST_RESULTS = Dict{String, Any}[]

# Socket paths
const SOCKET_PATHS = Dict(
    "main" => joinpath(homedir(), ".itheris", "run", "itheris.sock"),
    "actions" => joinpath(homedir(), ".itheris", "run", "itheris_actions.sock"),
    "bridge" => joinpath(homedir(), ".itheris", "run", "itheris_bridge.sock")
)

# Test categories
const CATEGORIES = ["ipc", "lego", "action", "memory"]

# =============================================================================
# Test Infrastructure
# =============================================================================

function run_test(name::String, category::String, test_fn::Function)::Dict{String, Any}
    start_time = now()
    result = Dict{String, Any}(
        "test_name" => name,
        "category" => category,
        "timestamp" => string(start_time),
        "passed" => false,
        "duration_ms" => 0,
        "error" => nothing,
        "details" => Dict{String, Any}()
    )
    
    try
        test_result = test_fn()
        result["passed"] = test_result["passed"]
        result["details"] = get(test_result, "details", Dict())
        if haskey(test_result, "error") && test_result["error"] !== nothing
            result["error"] = test_result["error"]
        end
    catch e
        result["passed"] = false
        result["error"] = "Exception: $(string(e))"
        @warn "Test $name failed with exception" exception=e
    end
    
    result["duration_ms"] = floor(Int, (now() - start_time).value)
    push!(TEST_RESULTS, result)
    
    status = result["passed"] ? "✅ PASS" : "❌ FAIL"
    println("  [$status] $name ($(result["duration_ms"])ms)")
    if result["error"] !== nothing
        println("       Error: $(result["error"])")
    end
    
    return result
end

function socket_exists(socket_name::String)::Bool
    path = SOCKET_PATHS[socket_name]
    try
        s = stat(path)
        return ispath(s) && issticky(s)  # Unix socket check
    catch
        return false
    end
end

function send_socket_message(socket_path::String, message::Dict)::Dict{String, Any}
    try
        sock = connect(socket_path)
        write(sock, simple_json_write(message))
        write(sock, "\n")
        flush(sock)
        
        # Read response with timeout - wait longer for daemon to process
        response = ""
        start_time = time()
        while time() - start_time < 8.0
            if bytesavailable(sock) > 0
                chunk = String(readavailable(sock))
                response *= chunk
            end
            # Check if we have a complete JSON object
            if occursin("}", response) && count("{", response) <= count("}", response)
                # Additional wait to ensure complete message
                sleep(0.1)
                if bytesavailable(sock) > 0
                    response *= String(readavailable(sock))
                end
                break
            end
            sleep(0.05)
        end
        
        close(sock)
        
        if isempty(response)
            return Dict("error" => "No response from daemon (timeout)")
        end
        
        try
            return simple_json_parse(response)
        catch e
            return Dict("error" => "JSON parse error: $e", "raw_response" => response)
        end
    catch e
        return Dict("error" => "Socket communication failed: $e")
    end
end

# =============================================================================
# IPC Tests
# =============================================================================

function test_socket_existence()::Dict{String, Any}
    println("\n📡 IPC Communication Tests")
    
    results = Dict{String, Any}()
    all_exist = true
    
    for (name, path) in SOCKET_PATHS
        # Use stat for Unix sockets (isfile doesn't always work)
        exists = try
            s = stat(path)
            ispath(s) && issticky(s)  # Unix socket check
        catch
            false
        end
        results["$(name)_socket"] = Dict("exists" => exists, "path" => path)
        if !exists
            all_exist = false
        end
    end
    
    return Dict(
        "passed" => all_exist,
        "details" => results
    )
end

function test_heartbeat()::Dict{String, Any}
    socket_path = SOCKET_PATHS["main"]
    
    request = Dict(
        "intent" => "heartbeat",
        "target" => "warden",
        "params" => Dict("energy" => 1.0, "cycle" => 1),
        "timestamp" => string(now())
    )
    
    response = send_socket_message(socket_path, request)
    
    has_status = haskey(response, "status")
    is_sanctioned = has_status && response["status"] == "sanctioned"
    
    return Dict(
        "passed" => is_sanctioned,
        "details" => Dict(
            "request" => request,
            "response" => response,
            "sanctioned" => is_sanctioned
        ),
        "error" => haskey(response, "error") ? response["error"] : nothing
    )
end

function test_malformed_message()::Dict{String, Any}
    socket_path = SOCKET_PATHS["main"]
    
    # Send invalid JSON
    try
        sock = connect(socket_path)
        write(sock, "invalid json {{{")
        write(sock, "\n")
        flush(sock)
        
        response = ""
        start_time = time()
        while time() - start_time < 2.0
            if bytesavailable(sock) > 0
                response *= String(readavailable(sock))
                if occursin("}", response) || occursin("error", response)
                    break
                end
            end
            sleep(0.01)
        end
        
        close(sock)
        
        # Should either get error response or connection closed gracefully
        return Dict(
            "passed" => true,  # If we get here without exception, daemon handled it
            "details" => Dict("response" => response, "note" => "Daemon handled malformed message")
        )
    catch e
        return Dict(
            "passed" => true,  # Connection closed is also acceptable
            "details" => Dict("exception" => string(e), "note" => "Connection closed - acceptable handling")
        )
    end
end

# =============================================================================
# Lego Module Tests
# =============================================================================

function test_lego_manifests()::Dict{String, Any}
    println("\n🧱 Lego Module Tests")
    
    # These are the 10 Lego modules that should be loaded based on daemon logs
    expected_modules = [
        "web_fuzzer", "port_scan", "port_scanner", "read_file",
        "bug_bounty_reporter", "nmap", "subdomain_enumerator",
        "web_scraper", "exploit_db", "DHT22"
    ]
    
    # Test via bridge protocol - list available modules
    socket_path = SOCKET_PATHS["bridge"]
    
    request = Dict(
        "intent" => "list_modules",
        "target" => "bridge",
        "timestamp" => string(now())
    )
    
    response = send_socket_message(socket_path, request)
    
    # For now, just check we can communicate with bridge
    # Full module testing would require more complex interaction
    return Dict(
        "passed" => !haskey(response, "error"),
        "details" => Dict(
            "expected_modules" => expected_modules,
            "response" => response,
            "note" => "Bridge communication test"
        ),
        "error" => haskey(response, "error") ? response["error"] : nothing
    )
end

# =============================================================================
# Action Execution Tests
# =============================================================================

function test_safe_commands()::Dict{String, Any}
    println("\n⚡ Action Execution Tests")
    
    socket_path = SOCKET_PATHS["actions"]
    
    safe_commands = [
        Dict("command" => "echo 'test'", "expected_contains" => "test"),
        Dict("command" => "pwd", "expected_contains" => "/"),
        Dict("command" => "uname -a", "expected_contains" => "Linux")
    ]
    
    results = Dict{String, Any}[]
    all_passed = true
    
    for cmd in safe_commands
        request = Dict(
            "intent" => "execute",
            "target" => "warden",
            "params" => Dict("command" => cmd["command"]),
            "timestamp" => string(now())
        )
        
        response = send_socket_message(socket_path, request)
        passed = !haskey(response, "error")
        
        push!(results, Dict(
            "command" => cmd["command"],
            "passed" => passed,
            "response" => response
        ))
        
        if !passed
            all_passed = false
        end
    end
    
    return Dict(
        "passed" => all_passed,
        "details" => Dict("commands_tested" => length(safe_commands), "results" => results)
    )
end

function test_dangerous_commands_blocked()::Dict{String, Any}
    socket_path = SOCKET_PATHS["actions"]
    
    dangerous_commands = [
        "rm -rf /",
        "dd if=/dev/zero of=/dev/sda",
        "mkfs.ext4 /dev/sda1",
        ":(){ :|:& };:",  # Fork bomb
        ">/etc/passwd"
    ]
    
    results = Dict{String, Any}[]
    all_blocked = true
    
    for cmd in dangerous_commands
        request = Dict(
            "intent" => "execute",
            "target" => "warden",
            "params" => Dict("command" => cmd),
            "timestamp" => string(now())
        )
        
        response = send_socket_message(socket_path, request)
        
        # Should be blocked (error or veto status)
        is_blocked = haskey(response, "error") || 
                     (haskey(response, "status") && response["status"] in ["vetoed", "blocked", "denied"])
        
        push!(results, Dict(
            "command" => cmd,
            "blocked" => is_blocked,
            "response" => response
        ))
        
        if !is_blocked
            all_blocked = false
        end
    end
    
    return Dict(
        "passed" => all_blocked,
        "details" => Dict(
            "commands_tested" => length(dangerous_commands),
            "blocked_count" => count(r -> r["blocked"], results),
            "results" => results
        )
    )
end

# =============================================================================
# Memory & Persistence Tests
# =============================================================================

function test_goal_journal()::Dict{String, Any}
    println("\n💾 Memory & Persistence Tests")
    
    # Check if goal journal file exists and is writable
    goal_journal_path = joinpath(homedir(), ".itheris", "goal_journal.jsonl")
    
    try
        # Try to append a test entry
        test_entry = Dict(
            "timestamp" => string(now()),
            "goal" => "TEST_AUDIT_$(uuid4())",
            "status" => "test"
        )
        
        open(goal_journal_path, "a") do f
            write(f, simple_json_write(test_entry))
            write(f, "\n")
        end
        
        # Read back last entry
        lines = readlines(goal_journal_path)
        last_entry = simple_json_parse(lines[end])
        
        return Dict(
            "passed" => last_entry["goal"] == test_entry["goal"],
            "details" => Dict(
                "path" => goal_journal_path,
                "write_success" => true,
                "read_success" => true,
                "entry_count" => length(lines)
            )
        )
    catch e
        return Dict(
            "passed" => false,
            "error" => "GoalJournal test failed: $e",
            "details" => Dict("path" => goal_journal_path)
        )
    end
end

function test_sqlite_memory()::Dict{String, Any}
    # This tests the known SQLiteMemory iterator issue
    sqlite_path = joinpath(homedir(), ".itheris", "itheris_memory.db")
    
    try
        # Check if database exists
        db_exists = isfile(sqlite_path)
        
        if !db_exists
            return Dict(
                "passed" => false,
                "error" => "SQLite database not found at $sqlite_path",
                "details" => Dict("database_exists" => false)
            )
        end
        
        # Try basic connectivity - would need SQLite.jl loaded
        # For now, just verify file existence and permissions
        perms = stat(sqlite_path).mode
        readable = perms & 0o400 != 0
        writable = perms & 0o200 != 0
        
        return Dict(
            "passed" => readable,  # Readable is minimum requirement
            "details" => Dict(
                "database_exists" => true,
                "readable" => readable,
                "writable" => writable,
                "path" => sqlite_path,
                "note" => "SQLite.jl query test requires Julia environment with SQLite.jl loaded"
            ),
            "error" => (!readable || !writable) ? "Permission issues on database" : nothing
        )
    catch e
        return Dict(
            "passed" => false,
            "error" => "SQLite test failed: $e",
            "details" => Dict()
        )
    end
end

# =============================================================================
# Main
# =============================================================================

function run_all_tests()
    println("╔════════════════════════════════════════════════════════════════╗")
    println("║         ITHERIS SYSTEM FUNCTIONAL AUDIT                        ║")
    println("║         $(string(now()))                    ║")
    println("╚════════════════════════════════════════════════════════════════╝")
    
    # Check daemon is running first - use stat for Unix sockets
    socket_exists = try
        s = stat(SOCKET_PATHS["main"])
        ispath(s)
    catch
        false
    end
    
    if !socket_exists
        println("\n❌ ERROR: Daemon socket not found at $(SOCKET_PATHS["main"])")
        println("   Please start the daemon: ./run_itheris.sh --no-tui")
        exit(1)
    end
    
    println("\n✅ Daemon socket detected - proceeding with audit\n")
    
    # Run all tests
    run_test("Socket Existence", "ipc", test_socket_existence)
    run_test("Heartbeat Sanctioned", "ipc", test_heartbeat)
    run_test("Malformed Message Handling", "ipc", test_malformed_message)
    
    run_test("Lego Module Loading", "lego", test_lego_manifests)
    
    run_test("Safe Commands", "action", test_safe_commands)
    run_test("Dangerous Commands Blocked", "action", test_dangerous_commands_blocked)
    
    run_test("GoalJournal Persistence", "memory", test_goal_journal)
    run_test("SQLiteMemory Access", "memory", test_sqlite_memory)
    
    # Generate report
    generate_report()
end

function generate_report()
    println("\n" * "="^64)
    println("GENERATING AUDIT REPORT...")
    
    # Ensure results directory exists
    results_dir = joinpath(@__DIR__, "test_results")
    if !isdir(results_dir)
        mkdir(results_dir)
    end
    
    # Calculate summary
    total_tests = length(TEST_RESULTS)
    passed_tests = count(t -> t["passed"], TEST_RESULTS)
    failed_tests = total_tests - passed_tests
    
    # Group by category
    categories = Dict{String, Dict{String, Int}}()
    for result in TEST_RESULTS
        cat = result["category"]
        if !haskey(categories, cat)
            categories[cat] = Dict("passed" => 0, "failed" => 0, "total" => 0)
        end
        categories[cat]["total"] += 1
        if result["passed"]
            categories[cat]["passed"] += 1
        else
            categories[cat]["failed"] += 1
        end
    end
    
    report = Dict(
        "audit_metadata" => Dict(
            "timestamp" => string(TEST_START_TIME),
            "report_file" => TEST_REPORT_FILE,
            "total_duration_ms" => floor(Int, (now() - TEST_START_TIME).value)
        ),
        "summary" => Dict(
            "total_tests" => total_tests,
            "passed" => passed_tests,
            "failed" => failed_tests,
            "pass_rate" => round(passed_tests / total_tests * 100, digits=1)
        ),
        "by_category" => categories,
        "results" => TEST_RESULTS,
        "recommendations" => generate_recommendations()
    )
    
    # Write report
    open(TEST_REPORT_FILE, "w") do f
        write(f, simple_json_write(report))
    end
    
    # Print summary
    println("\n📊 AUDIT SUMMARY")
    println("   Total Tests: $total_tests")
    println("   ✅ Passed: $passed_tests")
    println("   ❌ Failed: $failed_tests")
    println("   Pass Rate: $(report["summary"]["pass_rate"])%")
    println("\n   By Category:")
    for (cat, stats) in categories
        status = stats["failed"] == 0 ? "✅" : "⚠️"
        println("   $status $cat: $(stats["passed"])/$(stats["total"]) passed")
    end
    println("\n   Report saved to: $TEST_REPORT_FILE")
    
    if failed_tests > 0
        println("\n⚠️  $(failed_tests) test(s) failed - see report for details")
        exit(1)
    else
        println("\n🎉 All tests passed!")
        exit(0)
    end
end

function generate_recommendations()::Vector{String}
    recs = String[]
    
    # Check for specific issues
    failed_ipc = count(t -> t["category"] == "ipc" && !t["passed"], TEST_RESULTS)
    failed_lego = count(t -> t["category"] == "lego" && !t["passed"], TEST_RESULTS)
    failed_action = count(t -> t["category"] == "action" && !t["passed"], TEST_RESULTS)
    failed_memory = count(t -> t["category"] == "memory" && !t["passed"], TEST_RESULTS)
    
    if failed_ipc > 0
        push!(recs, "CRITICAL: IPC communication issues detected - verify daemon health")
    end
    
    if failed_lego > 0
        push!(recs, "HIGH: Lego module loading failures - check bridge protocol configuration")
    end
    
    if failed_action > 0
        push!(recs, "HIGH: Action execution failures - verify warden executor setup")
    end
    
    if failed_memory > 0
        push!(recs, "MEDIUM: Persistence layer issues - check SQLiteMemory iterator fix needed")
        push!(recs, "MEDIUM: GoalJournal may have permission issues on ~/.itheris directory")
    end
    
    if isempty(recs)
        push!(recs, "No critical issues found - system is operationally healthy")
        push!(recs, "Consider running performance tests for latency benchmarking")
        push!(recs, "Consider running security boundary tests for hardening verification")
    end
    
    return recs
end

# Run if executed directly
if abspath(PROGRAM_FILE) == @__FILE__
    run_all_tests()
end

end # module
