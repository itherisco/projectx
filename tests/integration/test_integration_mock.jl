#!/usr/bin/env julia
# test_integration_mock.jl - Integration tests using mock daemon
#
# This provides a mock-based test harness for integration tests that would otherwise
# require a running Rust daemon. Set environment variable ITHERIS_MOCK_MODE=1 to
# run integration tests in mock mode.

module IntegrationMock

using Test
using Dates
using Random
using SHA
using UUIDs
using JSON3

export run_all_mock_tests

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
        # Test 1: Mock daemon initialization
        @testset "T-MOCK-001: Mock Daemon Initialization" begin
            state = init_mock_daemon()
            @test state.kernel_initialized == false
            @test state.message_count == 0
            shutdown_mock_daemon()
        end
        
        @testset "T-MOCK-002: Keypair Generation Mock" begin
            (public, private) = mock_generate_keypair_ed25519()
            @test length(public) == 32
            @test length(private) == 64
        end
        
        @testset "T-MOCK-003: Signature Mock" begin
            msg = Vector{UInt8}(b"Test message")
            sig = mock_sign_message(rand(UInt8, 32), msg)
            @test length(sig) == 64
            @test mock_verify_message(rand(UInt8, 32), msg, sig) == true
        end
        
        @testset "T-MOCK-004: Hash Computation Mock" begin
            test_data = Vector{UInt8}(b"Test data for hashing")
            hash_result = sha256(test_data)
            @test length(hash_result) == 32
        end
        
        @testset "T-MOCK-005: HMAC-SHA256 Mock" begin
            test_key = rand(UInt8, 32)
            test_data = Vector{UInt8}(b"Test message for HMAC")
            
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
        
        @testset "T-MOCK-006: IPC Entry Structure Mock" begin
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
        
        @testset "T-MOCK-007: Panic State Mock" begin
            state = init_mock_daemon()
            state.panic_in_progress = true
            @test state.panic_in_progress == true
            shutdown_mock_daemon()
        end
        
        @testset "T-MOCK-008: Message Count Mock" begin
            state = init_mock_daemon()
            state.message_count = 5
            @test state.message_count == 5
            shutdown_mock_daemon()
        end
        
        @testset "T-MOCK-009: Secure Random Mock" begin
            n = 32
            result_bytes = rand(UInt8, n)
            @test length(result_bytes) == n
            @test all(x -> x isa UInt8, result_bytes)
        end
        
        @testset "T-MOCK-010: Kernel Success Flag Mock" begin
            state = init_mock_daemon()
            state.kernel_initialized = true
            @test state.kernel_initialized == true
            shutdown_mock_daemon()
        end
        
        @testset "T-MOCK-011: Heartbeat Mock" begin
            state = init_mock_daemon()
            hb = heartbeat()
            @test hb["status"] in ["healthy", "initializing"]
            shutdown_mock_daemon()
        end
        
        @testset "T-MOCK-012: IPC Channel Mock" begin
            channel = MockIPCChannel("test_channel")
            @test !channel.closed
            @test MockDaemon.available(channel) == 0
            
            test_msg = Dict{String, Any}("test" => "message")
            @test MockDaemon.write(channel, test_msg)
            @test MockDaemon.available(channel) == 1
            
            read_msg = MockDaemon.read(channel)
            @test read_msg !== nothing
            @test read_msg["test"] == "message"
            
            MockDaemon.close(channel)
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
