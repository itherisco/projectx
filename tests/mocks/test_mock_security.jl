# test_mock_security.jl - Mock-based security tests for IPC layer
#
# These tests verify security features without requiring a running Rust daemon
# by using the MockDaemon infrastructure.
#
# Usage:
#   julia --project=. tests/mocks/test_mock_security.jl

using Test
using SHA
using Dates

# Include the mock daemon
include(joinpath(@__DIR__, "MockDaemon.jl"))
using .MockDaemon

println("\n" * "="^70)
println("MOCK-BASED SECURITY TEST SUITE")
println("="^70)

@testset "MockDaemon Security Tests" begin
    
    @testset "Daemon Initialization" begin
        # Initialize mock daemon
        state = init_mock_daemon()
        
        @test is_mock_active()
        @test state.kernel_initialized == false
        @test state.panic_in_progress == false
        @test state.message_count == 0
        
        @test MockDaemon.is_mock_active()
        println("  ✓ Mock daemon initialized correctly")
    end
    
    @testset "Mock Kernel Calls" begin
        state = get_mock_state()
        
        # Test kernel_init
        result = mock_kernel_call("kernel_init", [])
        @test result[:success] == true
        @test result[:return_value] == 0
        @test state.kernel_initialized == true
        
        # Test kernel_ready
        result = mock_kernel_call("kernel_ready", [])
        @test result[:return_value] == 1
        
        # Test get_message_count
        result = mock_kernel_call("get_message_count", [])
        @test result[:return_value] == 3  # We made 3 calls
        
        println("  ✓ Mock kernel calls working correctly")
    end
    
    @testset "Mock Panic Handling" begin
        state = get_mock_state()
        state.panic_in_progress = true
        
        result = mock_kernel_call("panic_in_progress", [])
        @test result[:return_value] == true
        
        state.panic_in_progress = false
        result = mock_kernel_call("panic_in_progress", [])
        @test result[:return_value] == false
        
        println("  ✓ Mock panic handling works")
    end
    
    @testset "Mock Secure Random" begin
        result = mock_kernel_call("get_secure_random", [16])
        @test result[:success] == true
        @test length(result[:return_value]) == 16
        
        # Test different sizes
        result = mock_kernel_call("get_secure_random", [32])
        @test length(result[:return_value]) == 32
        
        result = mock_kernel_call("get_secure_random", [0])
        @test length(result[:return_value]) == 0
        
        println("  ✓ Mock secure random working")
    end
    
    @testset "Mock Ed25519 Signing" begin
        key = rand(UInt8, 32)
        msg = b"test message"
        
        sig = mock_sign_message(key, msg)
        @test length(sig) == 64
        
        public = rand(UInt8, 32)
        @test mock_verify_message(public, msg, sig) == true
        
        # Invalid signature length should fail
        @test mock_verify_message(public, msg, rand(UInt8, 32)) == false
        @test mock_verify_message(public, msg, rand(UInt8, 100)) == false
        
        println("  ✓ Mock Ed25519 signing/verification working")
    end
    
    @testset "Mock Keypair Generation" begin
        public, private = mock_generate_keypair_ed25519()
        
        @test length(public) == 32
        @test length(private) == 64
        
        # Generate multiple keypairs - should be different
        public2, private2 = mock_generate_keypair_ed25519()
        @test public != public2
        
        println("  ✓ Mock keypair generation working")
    end
    
    @testset "IPC Signature Validation (Mock)" begin
        # Create mock state with signature capability
        state = get_mock_state()
        
        # Test signature mock
        test_data = b"test payload"
        result = mock_kernel_call("sign_message", [[0x01, 0x02], test_data])
        @test result[:success] == true
        @test length(result[:return_value]) == 64
        
        # Verification should pass in mock mode
        verify_result = mock_kernel_call("verify_message", [[0x01, 0x02], test_data, result[:return_value]])
        @test verify_result[:success] == true
        
        println("  ✓ Mock signature operations working")
    end
    
    @testset "Mock IPC Availability" begin
        mock_init_rust_ipc()
        @test mock_is_brain_available() == true
        
        state = get_mock_state()
        state.kernel_initialized = false
        @test mock_is_brain_available() == false
        
        state.kernel_initialized = true
        state.panic_in_progress = true
        @test mock_is_brain_available() == false
        
        println("  ✓ Mock IPC availability checks working")
    end
    
    @testset "Mock Response Delay" begin
        state = get_mock_state()
        
        # Test that delay is simulated
        start_time = time()
        mock_kernel_call("test_delay", [1])
        elapsed = time() - start_time
        
        @test elapsed >= state.response_delay
        
        # Adjust delay and test again
        state.response_delay = 0.01  # 10ms
        start_time = time()
        mock_kernel_call("test_delay2", [2])
        elapsed = time() - start_time
        
        @test elapsed >= 0.01
        
        println("  ✓ Mock response delay simulation working")
    end
end

@testset "Cleanup" begin
    shutdown_mock_daemon()
    @test !is_mock_active()
    println("  ✓ Mock daemon shutdown successfully")
end

println("\n" * "="^70)
println("MOCK SECURITY TEST SUMMARY")
println("="^70)
println("✅ All mock-based security tests passed")
println("  • Daemon initialization and state management")
println("  • Mock kernel function calls")
println("  • Panic state handling")
println("  • Secure random generation simulation")
println("  • Ed25519 signing and verification mocks")
println("  • Keypair generation")
println("  • IPC availability checks")
println("="^70 * "\n")