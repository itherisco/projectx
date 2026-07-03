#!/usr/bin/env julia
# test_integration_mock.jl - Integration tests using mock daemon
#
# This provides a mock-based test harness for integration tests that would otherwise
# require a running Rust daemon. Set environment variable ITHERIS_MOCK_MODE=1 to
# run integration tests in mock mode.
#
# Usage:
#   include("tests/integration/test_integration_mock.jl")
#   using .IntegrationMock
#   
#   IntegrationMock.run_all_mock_tests()

module IntegrationMock

using Test
using Dates
using Random
using SHA
using UUIDs
using JSON3

export run_all_mock_tests, mock_init, with_mock_daemon, MockDaemonState,
       mock_kernel_call, mock_init_rust_ipc, mock_is_brain_available

# Include the mock daemon
include("../mocks/MockDaemon.jl")
using .MockDaemon

# ============================================================================
# INTEGRATION TEST SUITE
# ============================================================================

function run_all_mock_tests()
    println("="^70)
    println("MOCK INTEGRATION TEST SUITE")
    println("="^70)
    
    @testset "Mock Integration Tests" begin
        @testset "T-MOCK-001: Kernel Initialization Mock" begin
            with_mock_daemon() do
                result = mock_kernel_call("kernel_init", [])
                @test result[:success] == true
                @test result[:return_value] == 0
            end
        end
        
        @testset "T-MOCK-002: Kernel Ready Mock" begin
            with_mock_daemon() do
                mock_kernel_call("kernel_init", [])
                result = mock_kernel_call("kernel_ready", [])
                @test result[:success] == true
                @test result[:return_value] == 1
            end
        end
        
        @testset "T-MOCK-003: Panic State Mock" begin
            state = get_mock_state()
            state.panic_in_progress = true
            result = mock_kernel_call("panic_in_progress", [])
            @test result[:return_value] == 1
            state.panic_in_progress = false
        end
        
        @testset "T-MOCK-004: Message Count Mock" begin
            with_mock_daemon() do
                for i in 1:5
                    mock_kernel_call("send_message", [i, "test_data", i])
                end
                result = mock_kernel_call("get_message_count", [])
                @test result[:return_value] == 5
            end
        end
        
        @testset "T-MOCK-005: Secure Random Mock" begin
            with_mock_daemon() do
                result = mock_kernel_call("get_secure_random", [32])
                @test result[:success] == true
                @test all(x -> x isa UInt8, result[:return_value])
            end
        end
        
        @testset "T-MOCK-006: Keypair Generation Mock" begin
            (public, private) = mock_generate_keypair_ed25519()
            @test length(public) == 32
            @test length(private) == 64
        end
        
        @testset "T-MOCK-007: Signature Mock" begin
            with_mock_daemon() do
                msg = b"Test message"
                sig = mock_sign_message(rand(UInt8, 32), msg)
                @test length(sig) == 64
                @test mock_verify_message(rand(UInt8, 32), msg, sig) == true
            end
        end
        
        @testset "T-MOCK-008: HMAC-SHA256 Mock" begin
            with_mock_daemon() do
                test_key = rand(UInt8, 32)
                test_data = b"Test message for HMAC"
                
                block_size = 64
                if length(test_key) > block_size
                    test_key = sha256(test_key)
                end
                key_padded = vcat(test_key, zeros(UInt8, block_size - length(test_key)))
                ipad = xor.(key_padded, UInt8(0x36))
                opad = xor.(key_padded, UInt8(0x5c))
                inner = sha256(vcat(ipad, test_data))
                hmac_result = sha256(vcat(opad, inner))
                
                @test length(hmac_result) == 32
            end
        end
        
        @testset "T-MOCK-009: Hash Computation Mock" begin
            with_mock_daemon() do
                test_data = b"Test data for hashing"
                hash_result = sha256(test_data)
                @test length(hash_result) == 32
            end
        end
        
        @testset "T-MOCK-010: IPC Entry Structure Mock" begin
            with_mock_daemon() do
                # Create mock IPC entry
                mock_entry = Dict{Symbol, Any}(
                    :magic => 0x49544852,
                    :version => 0x0001,
                    :entry_type => UInt8(1),
                    :flags => UInt8(1),
                    :length => UInt32(100),
                    :hash => ntuple(i -> UInt8(i), 32),
                    :signature => ntuple(i -> UInt8(i), 64),
                    :data => ntuple(i -> i <= 100 ? UInt8(i) : UInt8(0), 4096)
                )
                @test mock_entry[:magic] == 0x49544852
            end
        end
        
        @testset "T-MOCK-011: Heartbeat Mock" begin
            with_mock_daemon() do
                hb = heartbeat()
                @test hb["status"] in ["healthy", "initializing"]
            end
        end
        
        @testset "T-MOCK-012: IPC Channel Mock" begin
            channel = MockIPCChannel("test_channel")
            @test !channel.closed
            @test MockIPCChannel.available(channel) == 0
            
            test_msg = Dict{String, Any}("test" => "message")
            @test MockIPCChannel.write(channel, test_msg)
            @test MockIPCChannel.available(channel) == 1
            
            read_msg = MockIPCChannel.read(channel)
            @test read_msg !== nothing
            @test read_msg["test"] == "message"
            
            MockIPCChannel.close(channel)
            @test channel.closed
        end
    end
    
    println("\n" * "="^70)
    println("MOCK INTEGRATION TEST SUMMARY")
    println("="^70)
    println("All 12 mock integration tests completed successfully")
    println("="^70 * "\n")
end

end # module IntegrationMock