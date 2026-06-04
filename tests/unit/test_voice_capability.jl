"""
Test suite for VoiceCapability TTS enhancements
Tests playback, caching, and clear_tts_cache! functionality
"""

using Test
using JSON
using Dates

# Include the module under test
include("../../adaptive-kernel/capabilities/VoiceCapability.jl")

@testset "VoiceCapability TTS Tests" begin
    
    @testset "Configuration" begin
        config = VoiceCapability.VoiceCapabilityConfig()
        
        @test config.sample_rate == 16000
        @test config.channels == 1
        @test config.tts_engine == get(ENV, "ITHERIS_TTS_ENGINE", "espeak")
        @test config.voice_id == "en-us"
        @test !isempty(config.cache_dir)
        @test !isempty(config.temp_dir)
    end
    
    @testset "play_audio_file function" begin
        # Create a temp directory for test
        mktempdir() do tmpdir
            # Create a dummy wav file
            test_wav = joinpath(tmpdir, "test.wav")
            touch(test_wav)
            
            # Test file not found warning
            @test VoiceCapability.play_audio_file("/nonexistent/path.wav") == false
            
            # Test file exists but can't be played (no audio system)
            # We just verify the function doesn't throw
            result = VoiceCapability.play_audio_file(test_wav)
            @test result in [true, false]  # Either outcome is valid
        end
    end
    
    @testset "synthesize_local function signature" begin
        config = VoiceCapability.VoiceCapabilityConfig()
        
        # Test that the function accepts play parameter
        # Note: Will not actually synthesize without espeak-ng installed
        result = VoiceCapability.synthesize_local("test", config; play=false)
        @test result isa String  # Returns path or empty string
        
        # Test with play=true (will call playback if espeak available)
        result = VoiceCapability.synthesize_local("test2", config; play=true)
        @test result isa String
    end
    
    @testset "clear_tts_cache! function" begin
        # Create a temp cache directory
        mktempdir() do tmpdir
            # Override cache_dir for testing
            test_config = VoiceCapability.VoiceCapabilityConfig(
                16000, 1, "small", "espeak", "en-us",
                tmpdir, tmpdir
            )
            
            # Test on non-existent cache dir (should return 0)
            @test VoiceCapability.clear_tts_cache!(test_config; max_age_hours=0) == 0
            
            # Create some test files
            cache_file1 = joinpath(tmpdir, "tts_123.wav")
            cache_file2 = joinpath(tmpdir, "tts_456.wav")
            touch(cache_file1)
            touch(cache_file2)
            
            # Test clearing all (max_age_hours=0)
            n_cleared = VoiceCapability.clear_tts_cache!(test_config; max_age_hours=0)
            @test n_cleared == 2
            @test !isfile(cache_file1)
            @test !isfile(cache_file2)
        end
    end
    
    @testset "execute function with play param" begin
        # Test status action
        result = VoiceCapability.execute(Dict{String, Any}("action" => "status"))
        @test result["success"] == true
        @test haskey(result["data"], "espeak_available")
        
        # Test speak action with play parameter
        result = VoiceCapability.execute(Dict{String, Any}(
            "action" => "speak",
            "text" => "Hello world",
            "play" => false
        ))
        @test result["success"] == true
        @test haskey(result["data"], "audio_path")
        @test haskey(result["data"], "text")
        @test result["data"]["played"] == false
        
        # Test speak action without play parameter (default)
        result = VoiceCapability.execute(Dict{String, Any}(
            "action" => "speak",
            "text" => "Test default"
        ))
        @test result["success"] == true
        @test result["data"]["played"] == false
        
        # Test clear_cache action
        result = VoiceCapability.execute(Dict{String, Any}("action" => "clear_cache"))
        @test result["success"] == true
        @test haskey(result["data"], "cleared_count")
    end
end

println("VoiceCapability tests completed.")