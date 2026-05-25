# legos/test_bridge.jl - Test script for the Cognitive Bridge
#
# This script verifies that the Unix Domain Socket connection between
# Julia Brain and the Rust Warden is functional.
#
# It sends a raw "Pulse" action through the socket to test the bridge.
# If successful, the action will appear in the Warden's TUI Decision Log.
#
# Usage:
#   julia> include("legos/test_bridge.jl")
#   julia> test_cognitive_bridge()
#
# Or run directly:
#   julia legos/test_bridge.jl

using Pkg

# Ensure required packages are available
function ensure_packages()
    required_packages = ["JSON3", "Dates", "UUIDs"]
    for pkg in required_packages
        if !haskey(Pkg.dependencies(), Base.UUID(Pkg.project().dependencies[pkg]))
            try
                Pkg.add(pkg)
            catch e
                # Package might already be installed
            end
        end
    end
end

# Include the SocketClient module
include(joinpath(@__DIR__, "SocketClient.jl"))
using .SocketClient

"""
    test_warden_availability() -> Bool

Test if the Warden is available to receive proposals.
"""
function test_warden_availability()::Bool
    println("=" ^ 60)
    println("Testing Warden Availability...")
    println("=" ^ 60)
    
    available = check_warden_available()
    
    if available
        println("✓ Warden is available at $(ACTION_SOCKET)")
    else
        println("✗ Warden is NOT available at $(ACTION_SOCKET)")
        println("  Make sure the Rust daemon is running:")
        println("    systemctl start itheris-daemon")
        println("  Or manually: cargo run --manifest-path itheris-daemon/Cargo.toml")
    end
    
    return available
end

"""
    test_basic_pulse() -> Bool

Send a basic "Pulse" action to test the socket connection.
"""
function test_basic_pulse()::Bool
    println("\n" * "=" ^ 60)
    println("Testing Basic Pulse...")
    println("=" ^ 60)
    
    success = propose_action(
        "pulse",
        "system_health_check";
        priority=1,
        metadata=Dict("test" => "basic_pulse", "purpose" => "bridge_verification")
    )
    
    if success
        println("✓ Basic pulse sent successfully")
    else
        println("✗ Failed to send basic pulse")
    end
    
    return success
end

"""
    test_recon_proposal() -> Bool

Test a reconnaissance action proposal.
Target is read from ITHERIS_RECON_TARGET environment variable (defaults to localhost for safety).
"""
function test_recon_proposal()::Bool
    println("\n" * "=" ^ 60)
    println("Testing Reconnaissance Proposal...")
    println("=" ^ 60)
    
    # Read target from environment - LEP token pattern: Julia Cortex provides target dynamically
    target = get(ENV, "ITHERIS_RECON_TARGET", "localhost")
    success = propose_recon(target; priority=5)
    
    if success
        println("✓ Reconnaissance proposal sent successfully")
        println("  Target: $target")
        println("  Priority: 5")
    else
        println("✗ Failed to send reconnaissance proposal")
    end
    
    return success
end

"""
    test_shell_proposal() -> Bool

Test a shell execution proposal.
"""
function test_shell_proposal()::Bool
    println("\n" * "=" ^ 60)
    println("Testing Shell Execution Proposal...")
    println("=" ^ 60)
    
    success = propose_shell("ls -la /tmp"; priority=3)
    
    if success
        println("✓ Shell execution proposal sent successfully")
        println("  Command: ls -la /tmp")
    else
        println("✗ Failed to send shell execution proposal")
    end
    
    return success
end

"""
    test_http_proposal() -> Bool

Test an HTTP request proposal.
"""
function test_http_proposal()::Bool
    println("\n" * "=" ^ 60)
    println("Testing HTTP Request Proposal...")
    println("=" ^ 60)
    
    success = propose_http("https://example.com"; priority=2)
    
    if success
        println("✓ HTTP request proposal sent successfully")
        println("  URL: https://example.com")
    else
        println("✗ Failed to send HTTP request proposal")
    end
    
    return success
end

"""
    test_response_handling() -> Bool

Test sending a proposal and waiting for a response.
"""
function test_response_handling()::Bool
    println("\n" * "=" ^ 60)
    println("Testing Response Handling...")
    println("=" ^ 60)
    
    response = propose_action_with_response(
        "diagnostic_ping",
        "localhost";
        priority=3,
        metadata=Dict("test" => "response_handling")
    )
    
    if response !== nothing
        println("✓ Received response from Warden")
        println("  Status: $(response.status)")
        println("  Reason: $(response.reason)")
        if response.decision_id !== nothing
            println("  Decision ID: $(response.decision_id)")
        end
        return true
    else
        println("✗ No response received (this may be expected if Warden doesn't respond)")
        return false
    end
end

"""
    test_cognitive_bridge() -> Bool

Run all bridge tests and return overall success status.
"""
function test_cognitive_bridge()::Bool
    println("\n" * "=" ^ 60)
    println("🧪 ITHERIS COGNITIVE BRIDGE TEST")
    println("=" ^ 60)
    println("Socket Path: $(ACTION_SOCKET)")
    println("=" ^ 60)
    
    results = Dict{Symbol, Bool}()
    
    # Test 1: Warden availability
    results[:availability] = test_warden_availability()
    
    # Only continue if Warden is available
    if !results[:availability]
        println("\n" * "=" ^ 60)
        println("⚠️  Warden not available - skipping remaining tests")
        println("=" ^ 60)
        return false
    end
    
    # Test 2: Basic pulse
    results[:pulse] = test_basic_pulse()
    
    # Test 3: Reconnaissance proposal
    results[:recon] = test_recon_proposal()
    
    # Test 4: Shell execution proposal
    results[:shell] = test_shell_proposal()
    
    # Test 5: HTTP request proposal
    results[:http] = test_http_proposal()
    
    # Test 6: Response handling
    results[:response] = test_response_handling()
    
    # Summary
    println("\n" * "=" ^ 60)
    println("📊 TEST SUMMARY")
    println("=" ^ 60)
    
    passed = 0
    failed = 0
    
    for (test_name, result) in results
        status = result ? "✓ PASS" : "✗ FAIL"
        println("  $test_name: $status")
        if result
            passed += 1
        else
            failed += 1
        end
    end
    
    println("=" ^ 60)
    println("Total: $passed passed, $failed failed")
    println("=" ^ 60)
    
    overall_success = failed == 0
    
    if overall_success
        println("\n🎉 COGNITIVE BRIDGE VERIFIED!")
        println("Julia Brain can now send Action Proposals to the Rust Warden.")
    else
        println("\n⚠️  Some tests failed - check configuration and Warden status")
    end
    
    return overall_success
end

# Run tests if executed directly
if abspath(PROGRAM_FILE) == @__FILE__
    test_cognitive_bridge()
end
