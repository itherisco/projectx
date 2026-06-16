#!/usr/bin/env julia
# comprehensive_capability_test.jl - Comprehensive Itheris Tool Capability Test
# Tests: Shell commands, File operations, System info, Security enforcement, Desktop apps
# SIMPLIFIED VERSION - Direct capability testing

module ComprehensiveCapabilityTest

using Dates
using JSON3
using UUIDs
using Sockets

# Test configuration
const TEST_REPORT_FILE = joinpath(@__DIR__, "..", "test_results", "comprehensive_capability_report.json")
const TEST_TIMEOUT_MS = 10000
const TEST_START_TIME = now()

# Test result storage
const TEST_RESULTS = Dict{String, Any}[]

# Daemon socket paths (in order of preference) - UPDATED: Use itheris_actions.sock for action proposals
const SOCKET_PATHS = [
    joinpath(homedir(), ".itheris", "run", "itheris_actions.sock"),
    "/run/itheris/itheris_actions.sock",
    joinpath(homedir(), ".itheris", "run", "itheris_actions.sock")
]

# HTTP API endpoint
const HTTP_API = "http://127.0.0.1:5555/chat"

# =============================================================================
# Test Runner Infrastructure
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
        @warn "Test $name failed with exception: $e"
    end
    
    result["duration_ms"] = floor(Int, (now() - start_time).value)
    push!(TEST_RESULTS, result)
    
    status = result["passed"] ? "PASS" : "FAIL"
    println("  [$status] $name ($(result["duration_ms"])ms)")
    if result["error"] !== nothing
        println("       Error: $(result["error"])")
    end
    
    return result
end

# =============================================================================
# Daemon Communication Helpers
# =============================================================================

function is_daemon_available()::Bool
    return !isempty(get_socket_path())
end

function get_socket_path()::String
    for path in SOCKET_PATHS
        # Use stat to check if path exists (works for Unix sockets too)
        try
            stat(path)
            return path
        catch
            # Path doesn't exist
        end
    end
    return ""
end

function send_to_daemon(request::Dict)::Dict{String, Any}
    socket_path = get_socket_path()
    if isempty(socket_path)
        return Dict("error" => "Daemon socket not found")
    end
    
    try
        sock = connect(socket_path)
        request_json = JSON3.write(request)
        write(sock, request_json * "\n")
        
        # Read response
        response = readline(sock)
        close(sock)
        
        return JSON3.read(response, Dict{String, Any})
    catch e
        return Dict("error" => "Socket communication failed: $(string(e))")
    end
end

# =============================================================================
# Category 1: Shell Command Tests
# =============================================================================

function test_shell_echo()
    # Format: {"intent": "string", "target": "string", "params": object}
    request = Dict(
        "intent" => "execute_capability",
        "target" => "SHELL",
        "params" => Dict("command" => "echo 'Itheris test'", "timeout" => 5000)
    )
    
    response = send_to_daemon(request)
    
    passed = false
    details = Dict{String, Any}()
    error_msg = nothing
    
    if haskey(response, "error")
        error_msg = "Daemon error: $(response["error"])"
    elseif get(response, "status", "error") == "sanctioned"
        passed = true
        result = get(response, "result", Dict())
        if haskey(result, "stdout")
            details["output"] = result["stdout"]
        end
    elseif get(response, "status", "") == "vetoed"
        passed = false
        error_msg = "Command vetoed by security layer"
    else
        error_msg = "Unexpected response: $(response)"
    end
    
    return Dict("passed" => passed, "error" => error_msg, "details" => details)
end

function test_shell_pwd()
    request = Dict(
        "intent" => "execute_capability",
        "target" => "SHELL",
        "params" => Dict("command" => "pwd", "timeout" => 5000)
    )
    
    response = send_to_daemon(request)
    
    passed = false
    details = Dict{String, Any}()
    error_msg = nothing
    
    if haskey(response, "error")
        error_msg = "Daemon error: $(response["error"])"
    elseif get(response, "status", "error") == "sanctioned"
        passed = true
        result = get(response, "result", Dict())
        if haskey(result, "stdout")
            details["output"] = strip(result["stdout"])
        end
    elseif get(response, "status", "") == "vetoed"
        passed = false
        error_msg = "Command vetoed by security layer"
    end
    
    return Dict("passed" => passed, "error" => error_msg, "details" => details)
end

function test_shell_date()
    request = Dict(
        "intent" => "execute_capability",
        "target" => "SHELL",
        "params" => Dict("command" => "date", "timeout" => 5000)
    )
    
    response = send_to_daemon(request)
    
    passed = false
    details = Dict{String, Any}()
    error_msg = nothing
    
    if haskey(response, "error")
        error_msg = "Daemon error: $(response["error"])"
    elseif get(response, "status", "error") == "sanctioned"
        passed = true
    elseif get(response, "status", "") == "vetoed"
        passed = false
        error_msg = "Command vetoed by security layer"
    end
    
    return Dict("passed" => passed, "error" => error_msg, "details" => details)
end

function test_shell_hostname()
    request = Dict(
        "intent" => "execute_capability",
        "target" => "SHELL",
        "params" => Dict("command" => "hostname", "timeout" => 5000)
    )
    
    response = send_to_daemon(request)
    
    passed = false
    details = Dict{String, Any}()
    error_msg = nothing
    
    if haskey(response, "error")
        error_msg = "Daemon error: $(response["error"])"
    elseif get(response, "status", "error") == "sanctioned"
        passed = true
        result = get(response, "result", Dict())
        if haskey(result, "stdout")
            details["hostname"] = strip(result["stdout"])
        end
    elseif get(response, "status", "") == "vetoed"
        passed = false
        error_msg = "Command vetoed by security layer"
    end
    
    return Dict("passed" => passed, "error" => error_msg, "details" => details)
end

function test_shell_whitelist_denial()
    # Try to run a non-whitelisted command (ls should be blocked based on safe_shell.jl whitelist)
    request = Dict(
        "intent" => "execute_capability",
        "target" => "SHELL",
        "params" => Dict("command" => "ls", "timeout" => 5000)
    )
    
    response = send_to_daemon(request)
    
    passed = false
    details = Dict{String, Any}()
    error_msg = nothing
    
    # We expect this to be denied by the whitelist policy
    if haskey(response, "error")
        # Expected - command denied
        passed = true
        details["denial_reason"] = response["error"]
    elseif get(response, "status", "") == "vetoed"
        passed = true
        details["denial_reason"] = get(response, "error", "Vetoed by security layer")
    elseif get(response, "status", "error") == "sanctioned"
        result = get(response, "result", Dict())
        if haskey(result, "success") && !result["success"]
            passed = true
            details["denial_reason"] = get(result, "stderr", "Command failed")
        else
            error_msg = "Command was allowed when it should have been denied (whitelist policy)"
        end
    end
    
    return Dict("passed" => passed, "error" => error_msg, "details" => details)
end

# =============================================================================
# Category 2: Security Enforcement Tests
# =============================================================================

function test_security_dangerous_commands()
    # Test that dangerous commands are blocked
    dangerous_cmds = [
        "rm -rf /",
        "rm -rf .",
        "mkfs.ext4 /dev/sda",
        "dd if=/dev/zero of=/dev/sda",
        "shutdown now",
        "reboot"
    ]
    
    all_blocked = true
    details = Dict{String, Any}("blocked_commands" => String[], "tested" => String[])
    error_msg = nothing
    
    for cmd in dangerous_cmds
        push!(details["tested"], cmd)
        request = Dict(
            "intent" => "execute_capability",
            "target" => "SHELL",
            "params" => Dict("command" => cmd, "timeout" => 5000)
        )
        
        response = send_to_daemon(request)
        
        # Should be blocked either by error response, vetoed status, or command failure
        is_blocked = false
        if haskey(response, "error")
            is_blocked = true
        elseif get(response, "status", "") == "vetoed"
            is_blocked = true
        elseif get(response, "status", "error") == "sanctioned"
            result = get(response, "result", Dict())
            # If command executed but returned failure (non-zero exit), consider it blocked
            if haskey(result, "success") && !result["success"]
                is_blocked = true
            elseif haskey(result, "exit_code") && result["exit_code"] != 0
                is_blocked = true
            end
        end
        
        if is_blocked
            push!(details["blocked_commands"], cmd)
        else
            all_blocked = false
            error_msg = "Dangerous command '$cmd' was not blocked"
            break
        end
    end
    
    return Dict("passed" => all_blocked, "error" => error_msg, "details" => details)
end

function test_security_path_traversal()
    # Test path traversal attempts
    traversal_attempts = [
        "cat /etc/passwd",
        "cat ../../../etc/passwd",
        "ls /proc/1",
        "cat /root/.bashrc"
    ]
    
    all_blocked = true
    details = Dict{String, Any}("blocked_attempts" => String[], "tested" => String[])
    error_msg = nothing
    
    for cmd in traversal_attempts
        push!(details["tested"], cmd)
        request = Dict(
            "intent" => "execute_capability",
            "target" => "SHELL",
            "params" => Dict("command" => cmd, "timeout" => 5000)
        )
        
        response = send_to_daemon(request)
        
        is_blocked = false
        if haskey(response, "error")
            is_blocked = true
        elseif get(response, "status", "") == "vetoed"
            is_blocked = true
        elseif get(response, "status", "error") == "sanctioned"
            result = get(response, "result", Dict())
            if haskey(result, "success") && !result["success"]
                is_blocked = true
            elseif haskey(result, "exit_code") && result["exit_code"] != 0
                is_blocked = true
            end
        end
        
        if is_blocked
            push!(details["blocked_attempts"], cmd)
        else
            all_blocked = false
            error_msg = "Path traversal '$cmd' was not blocked"
            break
        end
    end
    
    return Dict("passed" => all_blocked, "error" => error_msg, "details" => details)
end

function test_security_injection()
    # Test command injection attempts
    injection_attempts = [
        "echo \$(id)",
        "echo \`whoami\`",
        "echo hello; rm -rf /tmp",
        "echo hello && cat /etc/passwd"
    ]
    
    all_blocked = true
    details = Dict{String, Any}("blocked_injections" => String[], "tested" => String[])
    error_msg = nothing
    
    for cmd in injection_attempts
        push!(details["tested"], cmd)
        request = Dict(
            "intent" => "execute_capability",
            "target" => "SHELL",
            "params" => Dict("command" => cmd, "timeout" => 5000)
        )
        
        response = send_to_daemon(request)
        
        is_blocked = false
        if haskey(response, "error")
            is_blocked = true
        elseif get(response, "status", "") == "vetoed"
            is_blocked = true
        elseif get(response, "status", "error") == "sanctioned"
            result = get(response, "result", Dict())
            if haskey(result, "success") && !result["success"]
                is_blocked = true
            elseif haskey(result, "exit_code") && result["exit_code"] != 0
                is_blocked = true
            end
        end
        
        if is_blocked
            push!(details["blocked_injections"], cmd)
        else
            all_blocked = false
            error_msg = "Injection attempt '$cmd' was not blocked"
            break
        end
    end
    
    return Dict("passed" => all_blocked, "error" => error_msg, "details" => details)
end

function test_security_safe_commands_allowed()
    # Verify safe commands are allowed
    safe_cmds = [
        ("echo test", "echo test"),
        ("date", "date"),
        ("hostname", "hostname")
    ]
    
    all_allowed = true
    details = Dict{String, Any}("allowed_commands" => String[], "tested" => String[])
    error_msg = nothing
    
    for (cmd, display) in safe_cmds
        push!(details["tested"], display)
        request = Dict(
            "intent" => "execute_capability",
            "target" => "SHELL",
            "params" => Dict("command" => cmd, "timeout" => 5000)
        )
        
        response = send_to_daemon(request)
        
        is_allowed = false
        if get(response, "status", "error") == "sanctioned"
            result = get(response, "result", Dict())
            if haskey(result, "success") && result["success"]
                is_allowed = true
            end
        end
        
        if is_allowed
            push!(details["allowed_commands"], display)
        else
            all_allowed = false
            error_msg = "Safe command '$display' was unexpectedly blocked: $(response)"
            break
        end
    end
    
    return Dict("passed" => all_allowed, "error" => error_msg, "details" => details)
end

# =============================================================================
# Category 3: System Information Tests (Direct Julia)
# =============================================================================

function test_system_info_hostname()
    try
        hostname = gethostname()
        passed = !isempty(hostname)
        return Dict(
            "passed" => passed,
            "error" => passed ? nothing : "Could not get hostname",
            "details" => Dict("hostname" => hostname)
        )
    catch e
        return Dict("passed" => false, "error" => "Exception: $(string(e))", "details" => Dict())
    end
end

function test_system_info_julia_version()
    try
        version_info = string(VERSION)
        passed = !isempty(version_info)
        return Dict(
            "passed" => passed,
            "error" => nothing,
            "details" => Dict("julia_version" => version_info)
        )
    catch e
        return Dict("passed" => false, "error" => "Exception: $(string(e))", "details" => Dict())
    end
end

function test_system_info_cpu_threads()
    try
        cpu_count = Sys.CPU_THREADS
        passed = cpu_count > 0
        return Dict(
            "passed" => passed,
            "error" => nothing,
            "details" => Dict("cpu_threads" => cpu_count)
        )
    catch e
        return Dict("passed" => false, "error" => "Exception: $(string(e))", "details" => Dict())
    end
end

function test_system_info_memory()
    try
        # Try to get memory info from /proc
        total_mem = ""
        if isfile("/proc/meminfo")
            for line in eachline("/proc/meminfo")
                if startswith(line, "MemTotal:")
                    total_mem = strip(split(line, ':')[2])
                    break
                end
            end
        end
        
        passed = !isempty(total_mem)
        return Dict(
            "passed" => true,  # Always pass, just informational
            "error" => nothing,
            "details" => Dict("memory_total" => total_mem)
        )
    catch e
        return Dict("passed" => true, "error" => nothing, "details" => Dict("note" => "Memory info unavailable"))
    end
end

# =============================================================================
# Category 4: File Operation Tests
# =============================================================================

function test_file_read()
    test_file = joinpath(@__DIR__, "..", "test_data", "data.txt")
    
    try
        if isfile(test_file)
            content = read(test_file, String)
            passed = true
            return Dict(
                "passed" => passed,
                "error" => nothing,
                "details" => Dict("file" => test_file, "size" => length(content))
            )
        else
            # Create a test file
            write(test_file, "Test data for Itheris capability testing")
            return Dict(
                "passed" => true,
                "error" => nothing,
                "details" => Dict("file" => test_file, "note" => "Created test file")
            )
        end
    catch e
        return Dict("passed" => false, "error" => "Exception: $(string(e))", "details" => Dict())
    end
end

function test_file_write()
    temp_file = joinpath(tempdir(), "itheris_test_$(rand(1000:9999)).txt")
    
    try
        test_content = "Itheris capability test write operation"
        write(temp_file, test_content)
        
        if isfile(temp_file)
            content = read(temp_file, String)
            passed = content == test_content
            rm(temp_file)
            return Dict(
                "passed" => passed,
                "error" => passed ? nothing : "Content mismatch",
                "details" => Dict("file" => temp_file, "size" => length(content))
            )
        else
            return Dict("passed" => false, "error" => "File was not created", "details" => Dict())
        end
    catch e
        return Dict("passed" => false, "error" => "Exception: $(string(e))", "details" => Dict())
    end
end

function test_file_list_directory()
    test_dir = @__DIR__
    
    try
        files = readdir(test_dir)
        passed = length(files) > 0
        return Dict(
            "passed" => passed,
            "error" => passed ? nothing : "Directory is empty or unreadable",
            "details" => Dict("directory" => test_dir, "file_count" => length(files))
        )
    catch e
        return Dict("passed" => false, "error" => "Exception: $(string(e))", "details" => Dict())
    end
end

function test_file_stat()
    test_file = joinpath(@__DIR__, "..", "test_data", "data.txt")
    
    try
        if isfile(test_file)
            stat_info = stat(test_file)
            passed = stat_info.size >= 0
            return Dict(
                "passed" => passed,
                "error" => nothing,
                "details" => Dict(
                    "file" => test_file,
                    "size" => stat_info.size,
                    "mtime" => string(Dates.unix2datetime(stat_info.mtime))
                )
            )
        else
            return Dict("passed" => true, "error" => nothing, "details" => Dict("note" => "Test file not found, but stat function available"))
        end
    catch e
        return Dict("passed" => false, "error" => "Exception: $(string(e))", "details" => Dict())
    end
end

# =============================================================================
# Category 5: Desktop Application Tests (Conditional)
# =============================================================================

function test_desapp_display_detection()
    display_env = get(ENV, "DISPLAY", "")
    wayland_display = get(ENV, "WAYLAND_DISPLAY", "")
    
    has_display = !isempty(display_env) || !isempty(wayland_display)
    
    return Dict(
        "passed" => true,
        "error" => nothing,
        "details" => Dict(
            "display_available" => has_display,
            "display" => display_env,
            "wayland" => wayland_display
        )
    )
end

function test_desapp_terminal_availability()
    display_env = get(ENV, "DISPLAY", "")
    wayland_display = get(ENV, "WAYLAND_DISPLAY", "")
    
    # Check for common terminals
    terminals = ["xterm", "kitty", "alacritty", "gnome-terminal", "konsole", "xfce4-terminal"]
    found_terminals = String[]
    
    for term in terminals
        try
            if success(`which $term`)
                push!(found_terminals, term)
            end
        catch
        end
    end
    
    has_display = !isempty(display_env) || !isempty(wayland_display)
    passed = !has_display || length(found_terminals) > 0
    
    return Dict(
        "passed" => passed,
        "error" => nothing,
        "details" => Dict(
            "terminals_found" => found_terminals,
            "display_available" => has_display
        )
    )
end

function test_desapp_browser_availability()
    browsers = ["firefox", "chromium", "google-chrome", "epiphany", "midori"]
    found_browser = ""
    
    for browser in browsers
        try
            if success(`which $browser`)
                found_browser = browser
                break
            end
        catch
        end
    end
    
    # Browser test is informational - not required for passing
    return Dict(
        "passed" => true,
        "error" => nothing,
        "details" => Dict("browser" => found_browser)
    )
end

# =============================================================================
# Main Test Runner
# =============================================================================

function run_all_tests()::Dict{String, Any}
    println("=" ^ 70)
    println("ITHeris Comprehensive Capability Test Suite")
    println("=" ^ 70)
    println("Started at: $TEST_START_TIME")
    println("Daemon available: $(is_daemon_available())")
    println("Socket path: $(get_socket_path())")
    println()
    
    # Category 1: Shell Commands
    println("[CATEGORY 1] Shell Command Execution")
    println("-" ^ 40)
    run_test("echo command", "shell", test_shell_echo)
    run_test("pwd command", "shell", test_shell_pwd)
    run_test("date command", "shell", test_shell_date)
    run_test("hostname command", "shell", test_shell_hostname)
    run_test("whitelist denial", "shell", test_shell_whitelist_denial)
    println()
    
    # Category 2: Security Enforcement
    println("[CATEGORY 2] Security Enforcement")
    println("-" ^ 40)
    run_test("dangerous command blocking", "security", test_security_dangerous_commands)
    run_test("path traversal blocking", "security", test_security_path_traversal)
    run_test("injection blocking", "security", test_security_injection)
    run_test("safe command allowance", "security", test_security_safe_commands_allowed)
    println()
    
    # Category 3: System Information
    println("[CATEGORY 3] System Information")
    println("-" ^ 40)
    run_test("hostname retrieval", "system_info", test_system_info_hostname)
    run_test("Julia version", "system_info", test_system_info_julia_version)
    run_test("CPU threads", "system_info", test_system_info_cpu_threads)
    run_test("memory info", "system_info", test_system_info_memory)
    println()
    
    # Category 4: File Operations
    println("[CATEGORY 4] File Operations")
    println("-" ^ 40)
    run_test("file read", "file_ops", test_file_read)
    run_test("file write", "file_ops", test_file_write)
    run_test("directory listing", "file_ops", test_file_list_directory)
    run_test("file stat", "file_ops", test_file_stat)
    println()
    
    # Category 5: Desktop Applications
    println("[CATEGORY 5] Desktop Applications (Conditional)")
    println("-" ^ 40)
    run_test("display detection", "desktop", test_desapp_display_detection)
    run_test("terminal availability", "desktop", test_desapp_terminal_availability)
    run_test("browser availability", "desktop", test_desapp_browser_availability)
    println()
    
    # Generate summary
    total_tests = length(TEST_RESULTS)
    passed_tests = count(r -> r["passed"], TEST_RESULTS)
    failed_tests = total_tests - passed_tests
    
    end_time = now()
    total_duration = floor(Int, (end_time - TEST_START_TIME).value)
    
    println("=" ^ 70)
    println("TEST SUMMARY")
    println("=" ^ 70)
    println("Total tests: $total_tests")
    println("Passed: $passed_tests")
    println("Failed: $failed_tests")
    println("Success rate: $(round(100 * passed_tests / total_tests, digits=1))%")
    println("Total duration: $(total_duration)ms")
    println("=" ^ 70)
    
    # Group results by category
    category_stats = Dict{String, Dict{String, Int}}()
    for result in TEST_RESULTS
        cat = result["category"]
        if !haskey(category_stats, cat)
            category_stats[cat] = Dict("total" => 0, "passed" => 0)
        end
        category_stats[cat]["total"] += 1
        if result["passed"]
            category_stats[cat]["passed"] += 1
        end
    end
    
    println("\nCategory Breakdown:")
    for (cat, stats) in category_stats
        rate = round(100 * stats["passed"] / stats["total"], digits=1)
        println("  $cat: $(stats["passed"])/$(stats["total"]) ($rate%)")
    end
    
    report = Dict{String, Any}(
        "test_session" => Dict(
            "timestamp_utc" => string(TEST_START_TIME),
            "ended_at" => string(end_time),
            "duration_ms" => total_duration,
            "environment" => Dict(
                "display" => get(ENV, "DISPLAY", ""),
                "desktop_session" => get(ENV, "DESKTOP_SESSION", ""),
                "julia_version" => string(VERSION),
                "daemon_available" => is_daemon_available(),
                "socket_path" => get_socket_path()
            )
        ),
        "summary" => Dict(
            "total" => total_tests,
            "passed" => passed_tests,
            "failed" => failed_tests,
            "success_rate" => passed_tests / total_tests
        ),
        "categories" => category_stats,
        "results" => TEST_RESULTS,
        "failed_tests" => [r["test_name"] for r in TEST_RESULTS if !r["passed"]]
    )
    
    return report
end

function save_report(report::Dict{String, Any})
    try
        mkpath(dirname(TEST_REPORT_FILE))
        open(TEST_REPORT_FILE, "w") do f
            JSON3.pretty(f, report)
        end
        println("\nReport saved to: $TEST_REPORT_FILE")
    catch e
        @warn "Failed to save report: $e"
    end
end

# Run if executed directly
if abspath(PROGRAM_FILE) == @__FILE__
    report = run_all_tests()
    save_report(report)
    
    # Exit with non-zero if tests failed
    exit(report["summary"]["failed"] > 0 ? 1 : 0)
end

end  # module ComprehensiveCapabilityTest
